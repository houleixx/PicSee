import Foundation

final class FolderImageNavigator {
    static let supportedExtensions = Set(ImageFormatCatalog.formats.flatMap(\.suffixes))

    private(set) var images: [URL] {
        didSet { cachedOverview = nil; filteredOverview = nil; managedOverview = nil }
    }

    struct Overview {
        let folder: URL
        var urls: [URL] = []
        var indices: [URL: Int] = [:]
    }

    private var cachedOverview: Overview?
    private var filteredOverview: Overview?

    private var managedOverview: (folder: URL, order: OverviewOrdering, search: String, result: Overview)?

    func invalidateRatings() { filteredOverview = nil; managedOverview = nil }

    func managed(in folder: URL, order: OverviewOrdering, search: String, ratings: [URL: Int],
                 preparedOrder: [URL]?, matching: (URL) -> Bool) -> Overview {
        if let cached = managedOverview, cached.folder == folder, cached.order == order, cached.search == search {
            return cached.result
        }
        let snapshot = overview(in: folder)
        let source = preparedOrder?.filter { snapshot.indices[$0] != nil } ?? snapshot.urls
        let visible = source.filter { matching($0) && OverviewOrdering.matches($0, search: search) }
        let sorted = order.needsBackgroundSort(count: images.count) ? visible : order.sorted(visible, ratings: ratings)
        let result = Overview(folder: folder, urls: sorted,
                              indices: Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($0.element, $0.offset) }))
        managedOverview = (folder, order, search, result)
        return result
    }

    func filtered(in folder: URL, matching matches: (URL) -> Bool) -> Overview {
        if let filteredOverview, filteredOverview.folder == folder { return filteredOverview }
        var result = Overview(folder: folder)
        for url in overview(in: folder).urls where matches(url) {
            result.indices[url] = result.urls.count
            result.urls.append(url)
        }
        filteredOverview = result
        return result
    }

    func overview(in folder: URL) -> Overview {
        if let cachedOverview, cachedOverview.folder == folder { return cachedOverview }
        var result = Overview(folder: folder)
        for url in images where url.deletingLastPathComponent() == folder {
            guard Self.isBrowsableMedia(url) else { continue }
            result.indices[url] = result.urls.count
            result.urls.append(url)
        }
        cachedOverview = result
        return result
    }

    private(set) var currentIndex: Int
    private let fileManager: FileManager

    init(
        currentImageURL: URL,
        fileManager: FileManager = .default,
        preferredOrder: [URL]? = nil
    ) throws {
        self.fileManager = fileManager
        let standardizedCurrent = currentImageURL.standardizedFileURL
        let folderURL = standardizedCurrent.deletingLastPathComponent()
        let preferredImages = Self.normalizedPreferredOrder(preferredOrder, in: folderURL)
        if let index = preferredImages.firstIndex(of: standardizedCurrent) {
            self.images = preferredImages
            self.currentIndex = index
            return
        }

        let media = try? Self.scan(folderURL, fileManager: fileManager)
        let sortedImages = Self.filenameOrder(media?.urls ?? [])
        if let index = sortedImages.firstIndex(of: standardizedCurrent) {
            self.images = sortedImages
            self.currentIndex = index
        } else {
            self.images = [standardizedCurrent]
            self.currentIndex = 0
        }
    }

    static func filenameOrder(_ urls: [URL]) -> [URL] {
        urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    struct DirectorySnapshot {
        let urls: [URL]
        let itemCount: Int
    }

    static func scan(_ folder: URL, fileManager: FileManager = .default) throws -> DirectorySnapshot {
        // Directory enumeration can reject a symlink as its final component.
        // Preserve the opened path so navigation and Finder use the same URLs.
        let resolved = folder.resolvingSymlinksInPath()
        let items = try fileManager.contentsOfDirectory(
            at: resolved, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        )
        let urls: [URL] = items.compactMap { item in
            guard isBrowsableMedia(item), isRegularFile(item) else { return nil }
            return resolved == folder ? item.standardizedFileURL :
                folder.appendingPathComponent(item.lastPathComponent, isDirectory: false).standardizedFileURL
        }
        return DirectorySnapshot(urls: urls, itemCount: items.count)
    }

    /// A worker has already enumerated and validated this immutable snapshot.
    init(currentImageURL: URL, snapshot: [URL], fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let current = currentImageURL.standardizedFileURL
        let index = snapshot.firstIndex(of: current)
        images = index == nil ? [current] : snapshot
        currentIndex = index ?? 0
    }

    static func isSupportedImage(_ url: URL) -> Bool {
        let pathExtension = url.pathExtension.lowercased()
        return !pathExtension.isEmpty && supportedExtensions.contains(pathExtension)
    }

    static func isSupportedVideo(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "mp4", "mov", "m4v": true
        default: false
        }
    }

    static func isBrowsableMedia(_ url: URL) -> Bool {
        isSupportedImage(url) || isSupportedVideo(url)
    }

    func previousURL() -> URL? {
        while images.count > 1 {
            let candidateIndex = (currentIndex + images.count - 1) % images.count
            let candidate = images[candidateIndex]
            if fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            images.remove(at: candidateIndex)
            if candidateIndex < currentIndex {
                currentIndex -= 1
            }
        }
        return nil
    }

    func nextURL() -> URL? {
        while images.count > 1 {
            let candidateIndex = (currentIndex + 1) % images.count
            let candidate = images[candidateIndex]
            if fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            images.remove(at: candidateIndex)
            if candidateIndex < currentIndex {
                currentIndex -= 1
            }
        }
        return nil
    }

    // A queued turn may be ahead of the displayed image. Validate the hint
    // against the live snapshot because deleted entries can shift indices.
    func index(of url: URL, hint: Int? = nil) -> Int? {
        let index = hint ?? currentIndex
        if images.indices.contains(index), images[index] == url { return index }
        return images.firstIndex(of: url)
    }

    func move(to url: URL, hint: Int? = nil) {
        let standardizedURL = url.standardizedFileURL
        guard let index = index(of: standardizedURL, hint: hint) else { return }
        let oldCurrentURL = images[currentIndex]
        currentIndex = index
        if oldCurrentURL != standardizedURL,
           !fileManager.fileExists(atPath: oldCurrentURL.path) {
            removeFromSnapshot(oldCurrentURL)
        }
    }

    func removeFromSnapshot(_ url: URL) {
        let standardizedURL = url.standardizedFileURL
        guard let index = images.firstIndex(of: standardizedURL) else { return }

        images.remove(at: index)
        if images.isEmpty {
            currentIndex = 0
        } else if index < currentIndex {
            currentIndex -= 1
        } else if currentIndex >= images.count {
            currentIndex = images.count - 1
        }
    }

    /// Prune an entire batch in one pass, rather than shifting the array once
    /// for every item moved out of a large folder.
    func removeFromSnapshot(_ urls: Set<URL>) {
        guard !urls.isEmpty, !images.isEmpty else { return }
        let preceding = images.prefix(currentIndex).filter { urls.contains($0) }.count
        let remaining = images.filter { !urls.contains($0) }
        guard remaining.count != images.count else { return }
        images = remaining
        currentIndex = images.isEmpty ? 0 : min(currentIndex - preceding, images.count - 1)
    }

    private static func normalizedPreferredOrder(_ order: [URL]?, in folderURL: URL) -> [URL] {
        guard let order else { return [] }

        let standardizedFolder = folderURL.standardizedFileURL
        var seen: Set<URL> = []
        return order.compactMap { url in
            let standardizedURL = url.standardizedFileURL
            guard
                standardizedURL.deletingLastPathComponent() == standardizedFolder,
                isBrowsableMedia(standardizedURL),
                isRegularFile(standardizedURL),
                seen.insert(standardizedURL).inserted
            else {
                return nil
            }
            return standardizedURL
        }
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
}
