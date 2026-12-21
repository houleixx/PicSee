import AppKit
import Foundation

/// The process budget covers reusable neighbors, never the visible images.
@MainActor
final class ImageCacheBudget {
    static let shared = ImageCacheBudget(limit: 2 * ImagePrefetchCache.defaultByteLimit, monitorPressure: true)
    private let caches = NSHashTable<ImagePrefetchCache>.weakObjects()
    private let limit: Int
    private var source: DispatchSourceMemoryPressure?
    private(set) var suspended = false

    init(limit: Int, monitorPressure: Bool = false) {
        self.limit = max(0, limit)
        guard monitorPressure else { return }
        let monitor = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        monitor.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let event = self.source?.data else { return }
                self.setSuspended(!event.intersection([.warning, .critical]).isEmpty)
            }
        }
        source = monitor
        monitor.activate()
    }

    func setSuspended(_ value: Bool) {
        suspended = value
        if value { caches.allObjects.forEach { $0.releaseForPressure() } }
    }

    fileprivate func register(_ cache: ImagePrefetchCache) { caches.add(cache) }

    fileprivate func trim() {
        let windows = caches.allObjects
        var total = windows.reduce(0) { $0 + $1.cachedBytes }
        while total > limit {
            let candidates = windows.compactMap { cache in cache.oldestUse.map { (cache, $0) } }
            guard let oldest = candidates.min(by: { $0.1 < $1.1 }) else { break }
            total -= oldest.0.evictOldest()
        }
    }
}

/// Per-viewer cache. Opening a file never starts speculative work; only a
/// completed manual page turn does. Cache misses still use the foreground reader.
@MainActor
final class ImagePrefetchCache {
    static let defaultByteLimit = Int(min(UInt64(128 * 1024 * 1024), ProcessInfo.processInfo.physicalMemory / 16))
    private struct Stamp: Equatable {
        let modified: Date
        let size: UInt64
        let inode: UInt64

        init?(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let modified = attributes[.modificationDate] as? Date,
                  let size = attributes[.size] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
            self.modified = modified
            self.size = size.uint64Value
            self.inode = inode.uint64Value
        }
    }
    private struct Entry {
        let url: URL
        let stamp: Stamp
        let image: LoadedImage
        let cost: Int
        var lastUse = ContinuousClock.now
    }
    private var entries: [Entry] = []
    private var displayed: Entry?
    // Keep the file identity independently of the evictable pixel cache.
    private var displayedStamp: Stamp?

    func displayedFileChanged(at url: URL) -> Bool {
        guard let displayedStamp else { return false }
        return Stamp(url) != displayedStamp
    }

    private var speculative: (url: URL, stamp: Stamp, id: UUID, task: Task<LoadedImage?, Never>)?
    private let budget: ImageCacheBudget
    private weak var detailSource: LargeImageSource?
    fileprivate var cachedBytes: Int { entries.reduce(0) { $0 + $1.cost } }
    fileprivate var oldestUse: ContinuousClock.Instant? { entries.first?.lastUse }
    fileprivate func evictOldest() -> Int { entries.removeFirst().cost }

    fileprivate func releaseForPressure() {
        clear()
        detailSource?.discardDetailCache()
    }

    private let byteLimit: Int
    private let prefetchReader: @Sendable (URL, Int) async -> LoadedImage?

    init(byteLimit: Int = defaultByteLimit, budget: ImageCacheBudget = .shared,
         prefetchReader: @escaping @Sendable (URL, Int) async -> LoadedImage? = ImageLoadWorker.prefetch) {
        self.byteLimit = max(0, byteLimit)
        self.prefetchReader = prefetchReader
        self.budget = budget
        budget.register(self)
    }

    deinit { speculative?.task.cancel() }

    func clear() {
        cancelPrefetch()
        entries.removeAll()
        displayed = nil
    }

    private func cancelPrefetch() {
        speculative?.task.cancel()
        speculative = nil
    }

    private func cached(_ url: URL) -> LoadedImage? {
        guard let index = entries.firstIndex(where: { $0.url == url }) else { return nil }
        var entry = entries.remove(at: index)
        guard Stamp(url) == entry.stamp else { return nil }
        entry.lastUse = .now
        entries.append(entry)
        return entry.image
    }

    func load(_ url: URL, reader: @Sendable (URL) async -> LoadedImage?) async -> LoadedImage? {
        let url = url.standardizedFileURL
        if speculative?.url != url { cancelPrefetch() }
        if let image = cached(url) { return image }
        if let pending = speculative, pending.url == url, Stamp(url) == pending.stamp {
            // Awaiting the same task reuses the work already in progress.
            let image = await pending.task.value
            guard !Task.isCancelled else { return nil }
            if let image, Stamp(url) == pending.stamp { return image }
        }
        guard !Task.isCancelled else { return nil }
        return await reader(url)
    }

    func didDisplay(_ url: URL, image: LoadedImage?, retainingPrevious: Bool) {
        displayedStamp = image == nil ? nil : Stamp(url)
        detailSource = image?.image.largeImageSource
        guard !budget.suspended else { return }
        if retainingPrevious, var previous = displayed, previous.url != url,
           Stamp(previous.url) == previous.stamp {
            previous.lastUse = .now
            insert(previous)
        }
        entries.removeAll { $0.url == url }
        displayed = image.flatMap { makeEntry(url, image: $0, stamp: displayedStamp) }
    }

    func prefetch(_ url: URL?) {
        guard !budget.suspended, let url = url?.standardizedFileURL, url != displayed?.url, !FolderImageNavigator.isSupportedVideo(url),
              byteLimit > 0 else { cancelPrefetch(); return }
        if cached(url) != nil { cancelPrefetch(); return }
        if speculative?.url == url { return }
        cancelPrefetch()
        guard let stamp = Stamp(url) else { return }
        let id = UUID()
        let reader = prefetchReader
        let limit = byteLimit
        let task = Task(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return nil as LoadedImage? }
            let image = await reader(url, limit)
            guard !Task.isCancelled, let self, self.speculative?.id == id else { return nil as LoadedImage? }
            self.speculative = nil
            guard Stamp(url) == stamp else { return nil }
            if let image, let entry = self.makeEntry(url, image: image, stamp: stamp) { self.insert(entry) }
            return image
        }
        speculative = (url, stamp, id, task)
    }

    private func makeEntry(_ url: URL, image: LoadedImage, stamp: Stamp?) -> Entry? {
        guard let stamp, let size = image.pixelSize,
              size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        // Budget for decoded pixels and retained encoded data, rather than the
        // compressed file size alone. Multi-frame images are never cached.
        let cost = Double(size.width) * Double(size.height) * 8 + Double(max(0, image.byteCount ?? 0))
        guard cost <= Double(byteLimit),
              image.image.representations.allSatisfy({
                  (($0 as? NSBitmapImageRep)?.value(forProperty: .frameCount) as? Int ?? 1) <= 1
              }) else { return nil }
        return Entry(url: url, stamp: stamp, image: image, cost: Int(cost.rounded(.up)))
    }

    private func insert(_ entry: Entry) {
        entries.removeAll { $0.url == entry.url }
        entries.append(entry)
        while entries.count > 2 || cachedBytes > byteLimit {
            entries.removeFirst()
        }
        budget.trim()
    }
}
