import AppKit
import Combine
import Foundation
import ImageIO
import SwiftUI

struct ImageZoomRequest: Equatable {
    let id: Int
    let multiplier: CGFloat
}

@MainActor
final class ImageViewerViewModel: ObservableObject {
    struct Toast: Identifiable {
        enum Kind { case copied, upToDate, emptyClipboard }
        let id = UUID()
        let kind: Kind
    }

    enum OverviewMode { case window, sidebar }
    var overviewMode: OverviewMode = .window
    @Published var isOverviewSidebarVisible = false {
        didSet {
            if isOverviewSidebarVisible { refreshRatings() }
            else if !isOverviewWindowVisible { batchRenameRequest = nil }
        }
    }
    @Published var isOverviewWindowVisible = false {
        didSet {
            if isOverviewWindowVisible { refreshRatings() }
            else if !isOverviewSidebarVisible { batchRenameRequest = nil }
        }
    }
    var visibleOverviewMode: OverviewMode? {
        if isOverviewSidebarVisible { return .sidebar }
        return isOverviewWindowVisible ? .window : nil
    }
    @Published var toast: Toast?
    @Published private(set) var sessionID = UUID()
    @Published private(set) var currentURL: URL {
        didSet {
            if oldValue != currentURL { overviewSelection.followCurrent(currentURL) }
        }
    }
    @Published private(set) var overviewSelection = OverviewSelection()
    @Published private(set) var overviewOrdering = OverviewOrdering()
    @Published private(set) var overviewSearch = ""
    struct BatchRenameRequest: Identifiable {
        let id = UUID()
        let sessionID: UUID
        let urls: [URL]
    }
    @Published var batchRenameRequest: BatchRenameRequest?
    @Published private(set) var isManagingOverviewFiles = false
    private let overviewFileDrag = OverviewFileDrag()
    var overviewSidebarHasKeyboardFocus = false
    @Published private(set) var isImageLoading = false
    @Published private(set) var image: NSImage?
    private var loadedMetadata: ImageParameterMetadata?
    private var loadedByteCount: Int64?
    private var loadedPixelSize: CGSize?
    var imagePixelSize: CGSize? { loadedPixelSize }
    private let loadingMode: ImageLoadingMode
    private let readImage: @Sendable (URL) async -> LoadedImage?
    private let prefetchCache: ImagePrefetchCache
    private var imageLoadTask: Task<Void, Never>?
    private var imageLoadRevision = 0
    private var requested: (url: URL, index: Int?)?

    private enum Media {
        case image(LoadedImage)
        case video
    }

    @Published private(set) var video: VideoPlayback?
    var isVideo: Bool { !isFolderEmpty && FolderImageNavigator.isSupportedVideo(currentURL) }

    private func stopVideo() {
        guard let video else { return }
        video.stop()
        self.video = nil
    }

    func closeViewer() {
        metadataSort?.cancel()
        ratingRead?.cancel()
        imageLoadTask?.cancel()
        finderOrderTask?.cancel()
        stopVideo()
    }

    @Published private var mediaOpenFailed = false
    var errorMessage: String? {
        guard mediaOpenFailed else { return nil }
        return isVideo ? L10n.text("PicSee 无法播放此视频。") : L10n.text("PicSee 无法打开此图片。")
    }
    @Published private(set) var isFolderEmpty = false
    @Published private(set) var deletionNoticeID: UUID?
    @Published private var fileOperationMessage: (() -> String)?
    var fileOperationError: String? {
        get { fileOperationMessage?() }
        set { fileOperationMessage = newValue.map { value in { value } } }
    }
    @Published private var deletions: [TrashBatch] = []
    @Published private var checkedAnnotationSession: UUID?

    // The first frame can be rendered before the view's opening task runs.
    var isPreparingAutomaticAnnotation: Bool {
        checkedAnnotationSession != sessionID && preferences.snapshot.annotateOnOpen
            && currentURL.isFileURL && !isVideo && (isImageLoading || image != nil)
    }

    func consumeAnnotationOnOpen() -> Bool {
        guard !isImageLoading, checkedAnnotationSession != sessionID else { return false }
        let shouldOpen = isPreparingAutomaticAnnotation && !isScreenshotEditing
        checkedAnnotationSession = sessionID
        return shouldOpen
    }

    @Published var isScreenshotEditing = false {
        didSet { if isScreenshotEditing { slideshow.pause() } }
    }
    let slideshow: SlideshowController
    private var slideshowObservation: AnyCancellable?
    @Published var zoomScale: CGFloat = 1
    @Published private(set) var displayMode: ImageDisplayMode = .fitWindow
    @Published private(set) var defaultDisplayRequestID = 0
    private let preferences: ViewerPreferences
    private var displayModeObservation: AnyCancellable?
    @Published var panOffset: CGSize = .zero
    @Published var displayScale: CGFloat = 1
    @Published var rotationDegrees: Int = 0
    var onUserRotation: ((Int) -> Void)?
    @Published var zoomRequest: ImageZoomRequest?
    @Published private(set) var transformAnimationID = 0
    @Published private(set) var navigationDirection: Int?
    @Published private(set) var isNavigationOrderReady: Bool
    private let finderOrderProvider: any FinderFolderOrderProviding

    @Published private var navigator: FolderImageNavigator? {
        didSet {
            prepareMetadataOrder()
            if navigator != nil { refreshRatings() }
        }
    }
    private let fileManager: FileManager
    private let imageTrash: any ImageTrashing
    private var finderOrderTask: Task<Void, Never>?
    private var pendingNavigationDirections: [NavigationDirection] = []
    private var navigationRevision = 0
    private var nextZoomRequestID = 0

    init(
        loadingMode: ImageLoadingMode = .background,
        imageURL: URL,
        initialImage: LoadedImage? = nil,
        finderOrderProvider: any FinderFolderOrderProviding = FilenameFolderOrderProvider(),
        fileManager: FileManager = .default,
        imageTrash: any ImageTrashing = ImageTrash(),
        slideshow: SlideshowController = SlideshowController(),
        readImage: @escaping @Sendable (URL) async -> LoadedImage? = ImageLoadWorker.load,
        prefetchImage: @escaping @Sendable (URL, Int) async -> LoadedImage? = ImageLoadWorker.prefetch,
        ratingStore: PhotoRatings = .shared,
        defaults: UserDefaults = .standard
    ) {
        self.ratingStore = ratingStore
        self.loadingMode = loadingMode
        self.preferences = defaults === UserDefaults.standard ? .shared : ViewerPreferences(defaults: defaults)
        self.readImage = readImage
        self.prefetchCache = ImagePrefetchCache(prefetchReader: prefetchImage)
        self.slideshow = slideshow
        self.finderOrderProvider = finderOrderProvider
        self.currentURL = imageURL.standardizedFileURL
        self.fileManager = fileManager
        self.imageTrash = imageTrash
        self.isNavigationOrderReady = finderOrderProvider.isOrderingAvailableImmediately
        if let initialImage {
            isNavigationOrderReady = true
            _ = applyLoad(imageURL: imageURL, loaded: .image(initialImage))
        } else if loadingMode == .immediate {
            establishNavigator(for: imageURL, preferredOrder: nil)
            _ = load(imageURL: imageURL)
        } else {
            isNavigationOrderReady = false
            requestMedia(imageURL) { model, loaded in
                _ = model.applyLoad(imageURL: imageURL, loaded: loaded)
                if model.isNavigationOrderReady { model.applyPendingNavigation() }
            }
        }

        slideshow.onAdvance = { [weak self] in
            guard let self else { return false }
            return self.advanceSlideshow(forward: true, wrapping: self.slideshow.loops)
        }
        slideshowObservation = slideshow.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }
        displayModeObservation = preferences.$snapshot.map(\.imageDisplayMode).removeDuplicates().dropFirst()
            .sink { [weak self] mode in
                guard let self else { return }
                self.slideshow.pause()
                self.applyDefaultDisplayMode(mode)
                self.zoomRequest = nil
            }
        observeRatings()
        if currentURL.isFileURL { startImageOrder(waitForResult: false) }
    }

    deinit {
        ratingRead?.cancel()
        finderOrderTask?.cancel()
        imageLoadTask?.cancel()
    }

    private func startImageOrder(waitForResult: Bool) {
        slideshow.setReady(false)
        finderOrderTask?.cancel()
        navigationRevision += 1
        pendingNavigationDirections.removeAll()
        let initialURL = currentURL
        let initialRevision = navigationRevision
        let folderURL = initialURL.deletingLastPathComponent()
        let provider = finderOrderProvider
        isNavigationOrderReady = loadingMode == .immediate && !waitForResult && provider.isOrderingAvailableImmediately
        let mode = loadingMode
        let files = fileManager
        finderOrderTask = Task { [weak self] in
            let result = await provider.ordering(for: folderURL)
            guard !Task.isCancelled else { return }
            let snapshot: [URL]?
            if let validated = result.navigationSnapshot {
                snapshot = validated
            } else if mode == .background {
                let preferredOrder = result.urls
                snapshot = await Task.detached(priority: .userInitiated) {
                    try? FolderImageNavigator(currentImageURL: initialURL, fileManager: FileManager(), preferredOrder: preferredOrder).images
                }.value
            } else { snapshot = nil }
            guard !Task.isCancelled, let self,
                  self.navigationRevision == initialRevision,
                  self.currentURL == initialURL else { return }
            if let snapshot {
                self.navigator = FolderImageNavigator(currentImageURL: initialURL, snapshot: snapshot, fileManager: files)
            } else { self.establishNavigator(for: initialURL, preferredOrder: result.urls) }
            self.isNavigationOrderReady = true
            if !self.isImageLoading { self.applyPendingNavigation() }
            self.slideshow.setReady(!self.isImageLoading)
        }
    }

    var currentFilename: String {
        if !currentURL.isFileURL { return L10n.text("剪贴板图片") }
        if isFolderEmpty { return currentURL.deletingLastPathComponent().lastPathComponent }
        return currentURL.lastPathComponent
    }

    var zoomPercentageText: String {
        Self.zoomPercentageText(for: displayScale)
    }

    static func zoomPercentageText(for displayScale: CGFloat) -> String {
        "\(Int((displayScale * 100).rounded()))%"
    }

    var imagePixelSizeText: String? {
        guard image != nil, let size = loadedPixelSize else { return nil }
        return "\(Int(size.width)) × \(Int(size.height)) px"
    }

    var fileSizeText: String? {
        guard let byteCount = loadedByteCount else { return nil }
        return ByteCountFormatStyle(style: .file, spellsOutZero: false, locale: L10n.locale).format(byteCount)
    }

    var imageMetadataText: String? {
        [currentFilename, fileSizeText, imagePixelSizeText]
            .compactMap { $0 }
            .joined(separator: " | ")
    }

    var imageParametersText: String? {
        loadedMetadata?.displayText
    }

    var titleBarText: String {
        titleBarText()
    }

    func titleBarText(
        fitting frameWidth: CGFloat = .infinity,
        styleMask: NSWindow.StyleMask = []
    ) -> String {
        if isFolderEmpty { return L10n.text("%1$@ — 此文件夹中没有可浏览的图片", String(describing: currentFilename)) }
        if isVideo { return currentFilename }
        return ViewerTitleBarText.fitting(
            filename: currentFilename,
            fileSize: fileSizeText,
            pixelSize: imagePixelSizeText,
            zoom: zoomPercentageText,
            frameWidth: frameWidth,
            styleMask: styleMask
        )
    }

    var previousURL: URL? {
        guard isNavigationOrderReady else { return nil }
        return usesManagedNavigation ? filteredNeighbor(-1) : navigator?.previousURL()
    }

    var nextURL: URL? {
        guard isNavigationOrderReady else { return nil }
        return usesManagedNavigation ? filteredNeighbor(1) : navigator?.nextURL()
    }

    var canTrashCurrentImage: Bool {
        currentURL.isFileURL && (image != nil || video != nil) && isNavigationOrderReady && !isImageLoading && !isManagingOverviewFiles && !isScreenshotEditing && !isFolderEmpty
    }

    var canUndoDeletion: Bool { !deletions.isEmpty && !isManagingOverviewFiles && !isScreenshotEditing && !isImageLoading }

    func trashCurrentImage() {
        guard canTrashCurrentImage else { return }
        prefetchCache.clear()
        slideshow.pause()
        let originalURL = currentURL
        let order = ratingScope == .allRated ? globalRatingURLs : navigator?.images ?? [originalURL]
        let visible = usesManagedNavigation ? folderOverviewURLs : order
        do {
            let trashedURL = try imageTrash.trash(originalURL)
            stopVideo()
            if let trashedURL {
                deletions.append(TrashBatch(items: [.init(originalURL: originalURL, trashedURL: trashedURL)],
                    folderOrder: ratingScope == .folder ? order : nil))
            }
            navigationRevision += 1
            finderOrderTask?.cancel()
            pendingNavigationDirections.removeAll()
            deletionNoticeID = UUID()
            fileOperationError = nil

            if ratingScope == .allRated { removeGlobalFiles([originalURL]) }
            else { continueAfterDeletion(originalURL: originalURL, order: order, visible: visible) }
        } catch {
            fileOperationMessage = { L10n.text("无法将“%1$@”移到废纸篓。\n%2$@", String(describing: originalURL.lastPathComponent), String(describing: L10n.errorDescription(error))) }
        }
    }

    private func continueAfterDeletion(originalURL: URL, order: [URL], visible: [URL]) {
        let folder = originalURL.deletingLastPathComponent()
        let files = fileManager
        let readAdded: @Sendable (FileManager) -> [URL] = { files in
            let existing = Set(order)
            let contents = (try? files.contentsOfDirectory(at: folder,
                includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
            return contents.map(\.standardizedFileURL).filter {
                !existing.contains($0) && FolderImageNavigator.isBrowsableMedia($0)
                && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        if loadingMode == .immediate {
            completeDeletion(originalURL: originalURL, order: order, visible: visible, added: readAdded(files))
        } else {
            imageLoadRevision += 1
            let revision = imageLoadRevision
            imageLoadTask?.cancel()
            isImageLoading = true
            imageLoadTask = Task { [weak self] in
                let added = await Task.detached(priority: .userInitiated) { readAdded(FileManager()) }.value
                guard !Task.isCancelled, let self, self.imageLoadRevision == revision else { return }
                self.isImageLoading = false
                self.completeDeletion(originalURL: originalURL, order: order, visible: visible, added: added)
            }
        }
    }

    private func completeDeletion(originalURL: URL, order: [URL], visible: [URL], added: [URL]) {
        // Navigate in the displayed order, but retain the Finder snapshot for clearing filters.
        let candidates: [URL]
        if let index = visible.firstIndex(of: originalURL) {
            candidates = Array(visible.dropFirst(index + 1)) + visible.prefix(index).reversed()
        } else {
            candidates = visible
        }
        let matches = added.filter { matchesRating($0) && OverviewOrdering.matches($0, search: overviewSearch) }
        var next = candidates + matches
        if next.isEmpty {
            // No visible item remains. Relax the search before dropping the rating filter.
            overviewSearch = ""
            let remaining = order.filter { $0 != originalURL } + added
            next = remaining.filter(matchesRating)
            if next.isEmpty {
                ratingFilter = .all
                next = remaining
            }
        }
        if loadingMode == .background {
            loadAfterDeletion(next, order: order + added, originalURL: originalURL)
            return
        }
        for candidate in next where fileManager.fileExists(atPath: candidate.path) {
            if load(imageURL: candidate) {
                establishNavigator(for: candidate, preferredOrder: order + added)
                return
            }
        }
        showEmptyFolder(originalURL: originalURL)
    }

    private func loadAfterDeletion(_ candidates: [URL], order: [URL], originalURL: URL) {
        guard let candidate = candidates.first else {
            showEmptyFolder(originalURL: originalURL)
            return
        }
        requestMedia(candidate) { model, loaded in
            if model.applyLoad(imageURL: candidate, loaded: loaded, preservesCurrentImageOnFailure: true) {
                model.navigator = FolderImageNavigator(currentImageURL: candidate,
                    snapshot: order.filter { $0 != originalURL }, fileManager: model.fileManager)
            } else {
                model.loadAfterDeletion(Array(candidates.dropFirst()), order: order, originalURL: originalURL)
            }
        }
    }

    private func showEmptyFolder(originalURL: URL) {
        slideshow.stop()
        navigator = nil
        overviewSelection = OverviewSelection()
        resetRatings()
        currentURL = originalURL
        isFolderEmpty = true
        loadedMetadata = nil
        loadedByteCount = nil
        loadedPixelSize = nil
        image = nil
        mediaOpenFailed = false
        resetViewTransform()
        rotationDegrees = 0
        zoomRequest = nil
    }

    func undoDeletion() {
        guard canUndoDeletion, let deletion = deletions.last else { return }
        prefetchCache.clear()
        slideshow.pause()
        if loadingMode == .immediate {
            finishUndo(deletion.restore(using: imageTrash), order: deletion.folderOrder)
            return
        }
        isManagingOverviewFiles = true
        isImageLoading = true
        let session = sessionID
        let revision = imageLoadRevision
        Task { [weak self, imageTrash] in
            let (result, order) = await Task.detached(priority: .userInitiated) {
                let result = deletion.restore(using: imageTrash)
                let order = deletion.folderOrder?.filter { FileManager.default.fileExists(atPath: $0.path) }
                return (result, order)
            }.value
            guard let self else { return }
            self.isManagingOverviewFiles = false
            guard self.sessionID == session else { return }
            if self.imageLoadRevision == revision { self.isImageLoading = false }
            self.finishUndo(result, order: order, displayRestored: self.imageLoadRevision == revision)
        }
    }

    private func finishUndo(_ result: (pending: [TrashBatch.Item], restored: URL?, error: String?), order: [URL]?, displayRestored: Bool = true) {
        if let failed = result.pending.first, let message = result.error {
            deletions[deletions.count - 1].items = result.pending
            fileOperationMessage = { L10n.text("无法恢复“%1$@”。\n%2$@", failed.originalURL.lastPathComponent, message) }
        } else {
            deletions.removeLast()
            deletionNoticeID = nil
            fileOperationError = nil
        }
        guard displayRestored, let url = result.restored else { return }
        navigationRevision += 1
        finderOrderTask?.cancel()
        pendingNavigationDirections.removeAll()
        isNavigationOrderReady = true
        guard ratingScope == .folder, let order else {
            // Rebuild the active scope after loading the restored file. Its folder
            // may differ from both the last preview and the other restored items.
            if loadingMode == .immediate {
                _ = load(imageURL: url, preservesGlobalScope: true)
                refreshRestoredScope()
            } else {
                requestMedia(url) { model, loaded in
                    _ = model.applyLoad(imageURL: url, loaded: loaded, preservesGlobalScope: true)
                    model.refreshRestoredScope()
                }
            }
            return
        }
        if loadingMode == .immediate {
            establishNavigator(for: url, preferredOrder: order)
            _ = load(imageURL: url)
        } else {
            navigator = FolderImageNavigator(currentImageURL: url, snapshot: order, fileManager: fileManager)
            requestMedia(url) { model, loaded in
                _ = model.applyLoad(imageURL: url, loaded: loaded)
            }
        }
    }

    var hasActiveFilter: Bool { ratingScope == .allRated || ratingFilter != .all }
    private var usesManagedNavigation: Bool {
        hasActiveFilter || overviewOrdering.key != .finder || !overviewSearch.isEmpty
    }

    private var metadataSort: Task<Void, Never>?
    @Published private var preparedOrder: [URL]? {
        didSet { globalOverviewCache = nil }
    }
    private var globalOverviewCache: FolderImageNavigator.Overview?

    // Stable tie order supplied by the rating store. Local edits preserve it
    // until the next database snapshot arrives.
    private var globalRatingURLs: [URL] = []

    private func prepareMetadataOrder() {
        metadataSort?.cancel()
        if preparedOrder != nil { preparedOrder = nil }
        let order = overviewOrdering
        let global = ratingScope == .allRated
        let urls = global ? globalRatingURLs : navigator?.images ?? []
        let stars = global && order.key == .rating ? ratings : [:]
        guard order.needsBackgroundSort(count: urls.count) || (global && urls.count > 500) else {
            if global { preparedOrder = order.sorted(urls, ratings: stars) }
            return
        }
        metadataSort = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) { order.sorted(urls, ratings: stars) }
            let sorted = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, self.overviewOrdering == order,
                  (self.ratingScope == .allRated) == global else { return }
            self.navigator?.invalidateRatings()
            self.preparedOrder = sorted
            self.reconcileOverviewSelection()
        }
    }

    func setOverviewOrdering(_ ordering: OverviewOrdering) {
        guard !isScreenshotEditing, ordering != overviewOrdering,
              ratingScope == .folder || ordering.key != .finder else { return }
        slideshow.stop()
        if requested?.index != nil { cancelPendingSelection() }
        overviewOrdering = ordering
        globalOverviewCache = nil
        prepareMetadataOrder()
        navigator?.invalidateRatings()
        if ordering.key == .rating { refreshRatings() }
        reconcileOverviewSelection()
    }

    func setOverviewSearch(_ query: String) {
        guard !isScreenshotEditing, query != overviewSearch else { return }
        slideshow.stop()
        if requested?.index != nil { cancelPendingSelection() }
        overviewSearch = query
        globalOverviewCache = nil
        navigator?.invalidateRatings()
        reconcileOverviewSelection()
    }

    private func resetOverviewManagement() {
        batchRenameRequest = nil
        overviewOrdering = OverviewOrdering()
        prepareMetadataOrder()
        overviewSearch = ""
        globalOverviewCache = nil
        navigator?.invalidateRatings()
    }

    @Published private(set) var ratingsEnabled = false
    @Published private(set) var ratingScope = RatingScope.folder
    func setRatingScope(_ scope: RatingScope) {
        guard ratingsEnabled, !isScreenshotEditing, !isManagingOverviewFiles,
              !isImageLoading, scope != ratingScope else { return }
        slideshow.stop()
        ratingRead?.cancel()
        globalRatingURLs = []
        ratings = [:]
        ratingScope = scope
        globalOverviewCache = nil
        ratingFilter = .all
        overviewSelection = OverviewSelection()
        resetOverviewManagement()
        if scope == .allRated {
            overviewOrdering = OverviewOrdering(key: .name)
            refreshRatings()
        } else {
            restoreFolderOrder()
        }
    }

    private func refreshRestoredScope() {
        if ratingScope == .allRated { refreshRatings() }
        else { restoreFolderOrder() }
    }

    private func restoreFolderOrder() {
        guard currentURL.isFileURL, !isFolderEmpty else { return }
        // Global navigation may have crossed folders. Never reuse its old
        // local snapshot when returning to Finder order.
        navigator = FolderImageNavigator(currentImageURL: currentURL, snapshot: [currentURL], fileManager: fileManager)
        startImageOrder(waitForResult: true)
        refreshRatings()
    }
    @Published private(set) var ratingFilter = RatingFilter.all {
        didSet { globalOverviewCache = nil; navigator?.invalidateRatings(); reconcileOverviewSelection() }
    }
    @Published private(set) var ratings: [URL: Int] = [:] {
        didSet {
            globalOverviewCache = nil
            navigator?.invalidateRatings()
            if ratingScope == .allRated { prepareMetadataOrder() }
            reconcileOverviewSelection()
        }
    }
    @Published private(set) var readingRatings = false
    private var ratingRead: Task<Void, Never>?
    private var ratingObservations = Set<AnyCancellable>()
    private static let ratingUpdates = PassthroughSubject<[(URL, Int)], Never>()
    private let ratingStore: PhotoRatings
    private var ratingRevision = 0

    var canRate: Bool {
        ratingsEnabled && currentURL.isFileURL && (image != nil || video != nil) && !isScreenshotEditing && !isFolderEmpty
    }

    private func observeRatings() {
        preferences.$snapshot.map(\.ratingsEnabled).removeDuplicates().sink { [weak self] enabled in
            guard let self else { return }
            ratingsEnabled = enabled
            if !enabled && overviewOrdering.key == .rating { setOverviewOrdering(OverviewOrdering()) }
            if enabled { refreshRatings() } else {
                let wasGlobal = ratingScope == .allRated
                resetRatings()
                if wasGlobal { resetOverviewManagement(); restoreFolderOrder() }
            }
        }.store(in: &ratingObservations)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.refreshRatings() }
            .store(in: &ratingObservations)
        Self.ratingUpdates.sink { [weak self] updates in
            guard let self, ratingsEnabled else { return }
            if ratingScope == .allRated {
                ratingRevision += 1
                refreshRatings()
                return
            }
            let folder = currentURL.deletingLastPathComponent()
            let matching = updates.filter { $0.0.deletingLastPathComponent() == folder }
            guard !matching.isEmpty else { return }
            ratingRevision += 1
            var values = ratings
            for (url, stars) in matching { values[url] = stars }
            ratings = values
            if readingRatings { refreshRatings() }
            if hasActiveFilter && matching.contains(where: { $0.0 == currentURL }) { selectMatchingImage() }
        }.store(in: &ratingObservations)
    }

    private func resetRatings() {
        ratingRead?.cancel()
        if readingRatings { readingRatings = false }
        ratingScope = .folder
        globalRatingURLs = []
        globalOverviewCache = nil
        if hasActiveFilter { ratingFilter = .all }
        if !ratings.isEmpty { ratings = [:] }
    }

    func refreshRatings() {
        guard ratingsEnabled, currentURL.isFileURL, !isFolderEmpty else { return }
        ratingRead?.cancel()
        let global = ratingScope == .allRated
        let full = global || visibleOverviewMode != nil || hasActiveFilter || overviewOrdering.key == .rating
        let folder = currentURL.deletingLastPathComponent()
        let urls = global ? [currentURL] : (full ? navigator?.overview(in: folder).urls ?? [currentURL] : [currentURL])
        let revision = ratingRevision
        readingRatings = full
        ratingRead = Task { [weak self, ratingStore] in
            var values: [URL: Int] = [:]
            var paths: [URL] = []
            do {
                for start in stride(from: 0, to: urls.count, by: 64) {
                    guard !Task.isCancelled else { return }
                    let chunk = Array(urls[start..<min(start + 64, urls.count)])
                    let batch = try await ratingStore.read(chunk)
                    values.merge(batch) { _, new in new }
                }
                if global { (values, paths) = try await ratingStore.globalSnapshot() }
            } catch {
                guard !Task.isCancelled else { return }
                self?.readingRatings = false
                self?.fileOperationError = L10n.text("无法读取评分。")
                return
            }
            guard !Task.isCancelled, let self, ratingRevision == revision,
                  (ratingScope == .allRated) == global else { return }
            if global { globalRatingURLs = paths }
            if full { ratings = values } else { ratings[urls[0]] = values[urls[0]] ?? 0 }
            readingRatings = false
            if hasActiveFilter { selectMatchingImage() }
        }
    }

    func rate(_ stars: Int, url: URL) {
        guard ratingsEnabled, !isScreenshotEditing, url.isFileURL, FolderImageNavigator.isBrowsableMedia(url),
              (0...5).contains(stars) else { return }
        Task { [weak self, ratingStore] in
            do {
                try await ratingStore.save(stars, for: url)
                Self.ratingUpdates.send([(url, stars)])
            } catch {
                self?.fileOperationError = L10n.text("无法保存评分。")
            }
        }
    }

    func setRatingFilter(_ filter: RatingFilter) {
        guard ratingsEnabled, !isScreenshotEditing else { return }
        slideshow.stop()
        if ratingScope == .allRated {
            if filter == .unrated { ratingFilter = .all }
            else if case .selected(let values) = filter {
                let stars = values.subtracting([0])
                ratingFilter = stars.isEmpty || stars.count == 5 ? .all :
                    (stars.count == 1 ? .exact(stars.first!) : .selected(stars))
            } else { ratingFilter = filter }
        } else { ratingFilter = filter }
        if hasActiveFilter && !readingRatings { selectMatchingImage() }
    }

    private func cancelPendingSelection() {
        imageLoadRevision += 1
        imageLoadTask?.cancel()
        imageLoadTask = nil
        requested = nil
        isImageLoading = false
        slideshow.setReady(isNavigationOrderReady)
    }

    private func selectMatchingImage() {
        guard let overview = folderOverview else { return }
        // A previous filter may still be decoding a now-excluded item.
        // Keep external opens (no snapshot index) independent of this selection.
        if let requested, requested.index == nil { return }
        if let requested, requested.index != nil {
            if overview.indices[requested.url] != nil { return }
            if overview.urls.isEmpty || overview.indices[currentURL] != nil {
                cancelPendingSelection()
                return
            }
        }
        guard overview.indices[currentURL] == nil, let first = overview.urls.first else { return }
        selectOverviewImage(first)
    }

    var unfilteredCount: Int {
        if ratingScope == .allRated { return ratings.values.filter { $0 > 0 }.count }
        return navigator?.overview(in: currentURL.deletingLastPathComponent()).urls.count ?? 0
    }

    private func matchesRating(_ url: URL) -> Bool {
        let stars = ratings[url] ?? 0
        return (ratingScope == .folder || stars > 0) && (ratingFilter == .all || ratingFilter.matches(stars))
    }

    private func filteredNeighbor(_ step: Int) -> URL? {
        guard let overview = folderOverview, !overview.urls.isEmpty else { return nil }
        guard let index = overview.indices[currentURL] else { return step > 0 ? overview.urls.first : overview.urls.last }
        let count = overview.urls.count
        return count > 1 ? overview.urls[(index + step + count) % count] : nil
    }

    /// The overview shares the viewer's Finder-ordered snapshot, not a second directory scan.
    var folderOverview: FolderImageNavigator.Overview? {
        guard currentURL.isFileURL, !isFolderEmpty else { return nil }
        let folder = currentURL.deletingLastPathComponent()
        if ratingScope == .allRated {
            if let globalOverviewCache { return globalOverviewCache }
            let ordered = preparedOrder ?? globalRatingURLs
            let visible = ordered.filter { matchesRating($0) && OverviewOrdering.matches($0, search: overviewSearch) }
            let result = FolderImageNavigator.Overview(folder: folder, urls: visible,
                indices: Dictionary(uniqueKeysWithValues: visible.enumerated().map { ($0.element, $0.offset) }))
            globalOverviewCache = result
            return result
        }
        if overviewOrdering.key != .finder || !overviewSearch.isEmpty {
            return navigator?.managed(in: folder, order: overviewOrdering, search: overviewSearch, ratings: ratings, preparedOrder: preparedOrder, matching: matchesRating)
        }
        if hasActiveFilter { return navigator?.filtered(in: folder, matching: matchesRating) }
        return navigator?.overview(in: folder)
    }

    var folderOverviewURLs: [URL] { folderOverview?.urls ?? [] }

    var canShowFolderOverview: Bool {
        currentURL.isFileURL && !isFolderEmpty && isNavigationOrderReady
            && !isScreenshotEditing && navigator != nil
            && (FolderImageNavigator.isBrowsableMedia(currentURL) || unfilteredCount > 0)
    }

    func selectThumbnail(_ url: URL, gesture: OverviewSelection.Gesture = .single) {
        guard canShowFolderOverview, !isManagingOverviewFiles, let overview = folderOverview, overview.indices[url] != nil else { return }
        overviewSelection.click(url, gesture: gesture, visible: overview.urls, current: currentURL)
        if gesture == .single {
            selectOverviewImage(url)
            if !isImageLoading && currentURL != url { finishOverviewSelectionLoad() }
        }
    }

    func setMarqueeSelection(_ selected: Set<URL>) {
        guard canShowFolderOverview, !isManagingOverviewFiles else { return }
        overviewSelection.replace(with: selected, visible: folderOverviewURLs)
    }

    func clearThumbnailSelection() {
        setMarqueeSelection([])
    }

    func overviewActionURLs(at url: URL? = nil) -> [URL] {
        let visible = folderOverviewURLs
        if let url { return overviewSelection.dragURLs(from: url, visible: visible, current: currentURL) }
        let selected = overviewSelection.selected(in: visible, current: currentURL)
        return visible.filter { selected.contains($0) }
    }

    func rateOverviewFiles(_ stars: Int, at url: URL? = nil) {
        let targets = overviewActionURLs(at: url)
        guard ratingsEnabled, !isScreenshotEditing, !isManagingOverviewFiles,
              ratingScope == .folder || !readingRatings, !targets.isEmpty, (0...5).contains(stars) else { return }
        Task { [weak self, ratingStore] in
            var updated: [URL] = []
            do {
                for target in targets {
                    try await ratingStore.save(stars, for: target)
                    updated.append(target)
                }
            } catch {
                self?.fileOperationError = L10n.text("无法保存评分。")
            }
            if !updated.isEmpty { Self.ratingUpdates.send(updated.map { ($0, stars) }) }
        }
    }

    func revealOverviewFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func copyOverviewPaths(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    func transferOverviewFiles(_ urls: [URL], move: Bool) {
        guard !isManagingOverviewFiles, !urls.isEmpty, !isScreenshotEditing, !isImageLoading else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = move ? L10n.text("移动到…") : L10n.text("复制到…")
        guard panel.runPicSeeModal() == .OK, let folder = panel.url else { return }
        executeOverviewPlan(OverviewFileManagement.transfer(urls, to: folder), operation: move ? .move : .copy)
    }

    func renameOverviewFiles(_ urls: [URL]) {
        guard !isManagingOverviewFiles, batchRenameRequest == nil, !urls.isEmpty,
              !isScreenshotEditing, !isImageLoading else { return }
        if urls.count > 1 {
            guard visibleOverviewMode != nil else { return }
            slideshow.pause()
            batchRenameRequest = BatchRenameRequest(sessionID: sessionID, urls: urls)
            return
        }
        let alert = NSAlert()
        alert.messageText = L10n.text("重命名…")
        alert.informativeText = L10n.text("输入新名称，保留原扩展名。")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = urls.first?.deletingPathExtension().lastPathComponent ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: L10n.text("重命名"))
        alert.addButton(withTitle: L10n.text("取消"))
        alert.window.initialFirstResponder = field
        guard alert.runPicSeeModal() == .alertFirstButtonReturn else { return }
        do {
            let plan = try OverviewFileManagement.rename(urls, base: field.stringValue)
            executeOverviewPlan(OverviewFileManagement.changedEntries(plan), operation: .rename)
        } catch { fileOperationError = L10n.text("文件名无效或目标已存在。") }
    }

    func confirmBatchRename(_ request: BatchRenameRequest, prefix: String) {
        guard batchRenameRequest?.id == request.id, request.sessionID == sessionID,
              !isScreenshotEditing, !isImageLoading, !isManagingOverviewFiles else { return }
        batchRenameRequest = nil
        do {
            let plan = try OverviewFileManagement.rename(request.urls, base: prefix)
            // Rebuild from the frozen selection and revalidate before any I/O,
            // even if the preview was valid when confirmation was enabled.
            executeOverviewPlan(OverviewFileManagement.changedEntries(plan), operation: .rename)
        } catch { fileOperationError = L10n.text("文件名无效或目标已存在。") }
    }

    private func executeOverviewPlan(_ plan: [OverviewFileManagement.Entry], operation: OverviewFileManagement.Operation) {
        guard !plan.isEmpty, !isManagingOverviewFiles, !isImageLoading else { return }
        isManagingOverviewFiles = true
        slideshow.pause()
        let session = sessionID
        let targets = plan.map(\.source)
        Task { [weak self, ratingStore] in
            // Read before moving or copying; same-volume moves retain the key,
            // cross-volume moves and copies receive a new file identity.
            var stars: [URL: Int] = [:]
            do { stars = try await ratingStore.read(targets) }
            catch {
                self?.isManagingOverviewFiles = false
                self?.fileOperationError = L10n.text("无法读取评分。")
                return
            }
            let result = await Task.detached(priority: .userInitiated) {
                OverviewFileManagement.execute(plan, operation: operation)
            }.value
            var ratingFailure = false
            for entry in result.completed where (stars[entry.source] ?? 0) > 0 {
                do { try await ratingStore.save(stars[entry.source] ?? 0, for: entry.destination) }
                catch { ratingFailure = true }
            }
            guard let self else { return }
            self.isManagingOverviewFiles = false
            if self.sessionID == session {
                if self.ratingScope == .allRated {
                    if operation != .copy { self.reconcileGlobalRelocations(result.completed) }
                    self.refreshRatings()
                } else {
                    switch operation {
                    case .copy: self.refreshRatings()
                    case .move: self.removeMovedOverviewFiles(Set(result.completed.map(\.source)))
                    case .rename: self.reconcileOverviewRenames(result.completed)
                    }
                }
                let changedRatings = result.completed.compactMap { entry -> (URL, Int)? in
                    guard let value = stars[entry.source], value > 0 else { return nil }
                    return (entry.destination.standardizedFileURL, value)
                }
                if !changedRatings.isEmpty { Self.ratingUpdates.send(changedRatings) }
            }
            if let problem = result.validationError {
                self.fileOperationError = problem == .invalidSource
                    ? L10n.text("源文件已不存在或不可用。") : L10n.text("文件名无效或目标已存在。")
            } else if result.failure != nil || ratingFailure {
                self.fileOperationError = L10n.text("部分文件操作或评分同步失败，已完成 %1$@/%2$@ 项。",
                    String(result.completed.count), String(plan.count))
            }
        }
    }

    private func reconcileGlobalRelocations(_ entries: [OverviewFileManagement.Entry]) {
        guard !entries.isEmpty else { return }
        let map = Dictionary(uniqueKeysWithValues: entries.map { ($0.source, $0.destination.standardizedFileURL) })
        overviewSelection.remap(map)
        var updated = ratings.filter { map[$0.key] == nil }
        for (source, destination) in map { updated[destination] = ratings[source] }
        globalRatingURLs = globalRatingURLs.map { map[$0] ?? $0 }
        ratings = updated
        if let next = map[currentURL] {
            prefetchCache.clear()
            if loadingMode == .immediate {
                _ = load(imageURL: next, preservesGlobalScope: true)
            } else {
                requestMedia(next, index: folderOverview?.indices[next]) { model, loaded in
                    _ = model.applyLoad(imageURL: next, loaded: loaded, preservesGlobalScope: true)
                    model.reconcileOverviewSelection()
                }
            }
        }
    }

    private func reconcileOverviewRenames(_ entries: [OverviewFileManagement.Entry]) {
        guard let navigator, !entries.isEmpty else { return }
        let map = Dictionary(uniqueKeysWithValues: entries.map { ($0.source, $0.destination) })
        let original = currentURL
        let order = navigator.images.map { map[$0] ?? $0 }
        overviewSelection.remap(map)
        var updated = ratings.filter { map[$0.key] == nil }
        for (source, destination) in map { updated[destination] = ratings[source] }
        let next = map[original] ?? original
        self.navigator = FolderImageNavigator(currentImageURL: next, snapshot: order, fileManager: fileManager)
        ratings = updated
        if next != original {
            prefetchCache.clear()
            if loadingMode == .immediate { _ = load(imageURL: next) }
            else {
                requestMedia(next) { model, loaded in
                    _ = model.applyLoad(imageURL: next, loaded: loaded)
                    model.reconcileOverviewSelection()
                }
            }
        }
        refreshRatings()
    }

    func trashOverviewFiles(_ urls: [URL]) {
        guard !isManagingOverviewFiles, !urls.isEmpty, !isScreenshotEditing, !isImageLoading else { return }
        let alert = NSAlert()
        alert.messageText = L10n.text("移到废纸篓")
        alert.informativeText = L10n.text("将所选 %1$@ 个文件移到废纸篓？", String(urls.count))
        alert.addButton(withTitle: L10n.text("移到废纸篓"))
        alert.addButton(withTitle: L10n.text("取消"))
        guard alert.runPicSeeModal() == .alertFirstButtonReturn else { return }
        trashConfirmedOverviewFiles(urls)
    }

    func trashConfirmedOverviewFiles(_ urls: [URL]) {
        let order = ratingScope == .allRated ? globalRatingURLs : navigator?.images ?? []
        guard !isManagingOverviewFiles, !urls.isEmpty, !isScreenshotEditing, !isImageLoading,
              Set(urls).isSubset(of: Set(order)) else { return }
        let folderOrder = ratingScope == .folder ? order : nil
        isManagingOverviewFiles = true
        slideshow.pause()
        let session = sessionID
        Task { [weak self, imageTrash] in
            let result = await Task.detached(priority: .userInitiated) {
                TrashBatch.perform(urls, using: imageTrash)
            }.value
            guard let self else { return }
            self.isManagingOverviewFiles = false
            guard self.sessionID == session else { return }
            if !result.items.isEmpty {
                self.deletions.append(TrashBatch(items: result.items, folderOrder: folderOrder))
                self.deletionNoticeID = UUID()
            }
            self.removeMovedOverviewFiles(result.removed)
            if result.removed.count != urls.count {
                self.fileOperationError = L10n.text("部分文件操作或评分同步失败，已完成 %1$@/%2$@ 项。",
                    String(result.removed.count), String(urls.count))
            }
        }
    }

    func selectAllThumbnails() {
        guard canShowFolderOverview, !readingRatings, !isManagingOverviewFiles else { return }
        overviewSelection.selectAll(folderOverviewURLs, current: currentURL)
    }

    func reconcileOverviewSelection() {
        let visible = folderOverviewURLs
        var selection = overviewSelection
        selection.prune(visible)
        if selection != overviewSelection { overviewSelection = selection }
    }

    func finishOverviewSelectionLoad() {
        if overviewSelection.explicit == nil && overviewSelection.lead != currentURL {
            overviewSelection.followCurrent(currentURL)
        }
    }

    func dragThumbnails(from url: URL, view: NSView, event: NSEvent) {
        guard canShowFolderOverview, !readingRatings, !isManagingOverviewFiles else { return }
        let visible = folderOverviewURLs
        let urls = overviewSelection.dragURLs(from: url, visible: visible, current: currentURL)
        guard !urls.isEmpty else { return }
        let session = sessionID
        if !overviewSelection.selected(in: visible, current: currentURL).contains(url) {
            selectThumbnail(url)
        }
        if !overviewFileDrag.begin(from: view, event: event, urls: urls, completion: { [weak self] operation in
            guard operation == .move else { return }
            self?.refreshAfterOverviewMove(urls, session: session)
        }) {
            fileOperationError = L10n.text("无法拖拽所选文件。")
        }
    }

    private func refreshAfterOverviewMove(_ urls: [URL], session: UUID) {
        // Finder may finish the file operation after the drag ends. Recheck the
        // actual original paths instead of assuming every selected item moved.
        Task { [weak self] in
            for delay in [100, 500, 1500, 5000, 15000, 30000] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, self.sessionID == session,
                      (self.ratingScope == .allRated || self.currentURL.deletingLastPathComponent() == urls.first?.deletingLastPathComponent()) else { return }
                let removed = await Task.detached {
                    Set(urls.filter { !FileManager.default.fileExists(atPath: $0.path) })
                }.value
                guard self.sessionID == session,
                      (self.ratingScope == .allRated || self.currentURL.deletingLastPathComponent() == urls.first?.deletingLastPathComponent()) else { return }
                self.removeMovedOverviewFiles(removed)
                if removed.count == urls.count { return }
            }
        }
    }

    private func removeGlobalFiles(_ removed: Set<URL>) {
        guard !removed.isEmpty else { return }
        if let requested, removed.contains(requested.url) { cancelPendingSelection() }
        var updated = ratings
        for url in removed { updated.removeValue(forKey: url) }
        globalRatingURLs.removeAll { removed.contains($0) }
        ratings = updated
        if removed.contains(currentURL) {
            prefetchCache.clear()
            slideshow.stop()
            stopVideo()
            if folderOverviewURLs.isEmpty { ratingFilter = .all; overviewSearch = ""; globalOverviewCache = nil }
            if let next = folderOverviewURLs.first ?? globalRatingURLs.first {
                if loadingMode == .immediate {
                    if !load(imageURL: next, preservesCurrentImageOnFailure: true, preservesGlobalScope: true) {
                        removeGlobalFiles(removed.union([next]))
                    }
                } else {
                    requestMedia(next) { model, loaded in
                        if !model.applyLoad(imageURL: next, loaded: loaded, preservesCurrentImageOnFailure: true,
                                            preservesGlobalScope: true) {
                            model.removeGlobalFiles(removed.union([next]))
                        }
                    }
                }
            } else {
                // No rated image remains; return to the actual current folder.
                let original = currentURL
                resetRatings()
                resetOverviewManagement()
                // With no local snapshot the normal deletion worker discovers the
                // entire directory in one pass, guarded by the image load revision.
                continueAfterDeletion(originalURL: original, order: [], visible: [])
            }
        } else { reconcileOverviewSelection() }
    }

    func removeMovedOverviewFiles(_ removed: Set<URL>) {
        if ratingScope == .allRated { removeGlobalFiles(removed); return }
        guard let navigator, !removed.isEmpty,
              navigator.images.contains(where: { removed.contains($0) }) else { return }
        let original = currentURL
        let order = navigator.images.filter { !removed.contains($0) || $0 == original }
        if let requested, removed.contains(requested.url) { cancelPendingSelection() }
        if removed.contains(original) {
            // Recovery is already choosing another image; don't restart it on
            // a delayed Finder completion check.
            guard navigator.images.contains(original) else { return }
            let visible = (usesManagedNavigation ? folderOverviewURLs : order).filter { !removed.contains($0) || $0 == original }
            navigator.removeFromSnapshot(removed)
            reconcileOverviewSelection()
            cancelPendingSelection()
            navigationRevision += 1
            finderOrderTask?.cancel()
            pendingNavigationDirections.removeAll()
            prefetchCache.clear()
            slideshow.pause()
            stopVideo()
            continueAfterDeletion(originalURL: original, order: order, visible: visible)
        } else {
            self.navigator = FolderImageNavigator(currentImageURL: original, snapshot: order, fileManager: fileManager)
            reconcileOverviewSelection()
        }
    }

    /// Selecting a file in the overview retains the navigation snapshot and session.
    /// Repeated selections use the standard request revision to discard stale decodes.
    func selectOverviewImage(_ url: URL) {
        guard canShowFolderOverview, let navigator, (ratingScope == .folder || !readingRatings),
              FolderImageNavigator.isBrowsableMedia(url), let visibleIndex = folderOverview?.indices[url] else { return }
        let global = ratingScope == .allRated
        guard global || url.deletingLastPathComponent() == currentURL.deletingLastPathComponent(),
              let index = global ? visibleIndex : navigator.index(of: url) else { return }
        slideshow.stop()
        pendingNavigationDirections.removeAll()
        // A second click on a thumbnail must not cancel and restart its pending decode.
        if requested?.url == url, requested?.index == index { return }
        navigationRevision += 1
        if url == currentURL, image != nil || video != nil {
            cancelPendingSelection()
            return
        }
        if loadingMode == .background {
            requestMedia(url, index: index) { model, loaded in
                guard !model.isScreenshotEditing else { return }
                if model.applyLoad(imageURL: url, loaded: loaded,
                                   preservesCurrentImageOnFailure: true, navigationIndex: index, preservesGlobalScope: global) {
                    model.fileOperationError = nil
                } else {
                    model.fileOperationMessage = { L10n.text("无法打开“%1$@”，当前图片已保留。", url.lastPathComponent) }
                }
            }
        } else if load(imageURL: url, preservesCurrentImageOnFailure: true, preservesGlobalScope: global) {
            fileOperationError = nil
        } else {
            fileOperationMessage = { L10n.text("无法打开“%1$@”，当前图片已保留。", url.lastPathComponent) }
        }
    }

    func navigateToPrevious() {
        guard isNavigationOrderReady else {
            pendingNavigationDirections.append(.previous)
            return
        }
        navigationRevision += 1
        navigateUsingSnapshot(direction: .previous)
        slideshow.restartInterval()
    }

    func navigateToNext() {
        guard isNavigationOrderReady else {
            pendingNavigationDirections.append(.next)
            return
        }
        navigationRevision += 1
        navigateUsingSnapshot(direction: .next)
        slideshow.restartInterval()
    }

    func navigate(to url: URL) {
        if loadingMode == .background {
            requestExternalImage(url, startsNewSession: false)
            return
        }
        slideshow.stop()
        let standardizedURL = url.standardizedFileURL
        let changedFolder = standardizedURL.deletingLastPathComponent() != currentURL.deletingLastPathComponent()
        let needsOrder = changedFolder || ratingScope == .allRated || !isNavigationOrderReady || navigator?.images.contains(standardizedURL) != true
        if ratingScope == .allRated { resetRatings(); resetOverviewManagement() }
        navigationRevision += 1
        pendingNavigationDirections.removeAll()
        if needsOrder { establishNavigator(for: standardizedURL, preferredOrder: nil) }
        _ = load(imageURL: standardizedURL)
        if needsOrder { startImageOrder(waitForResult: true) }
    }

    /// External opens start a fresh browsing session; failed loads leave it intact.
    @discardableResult
    func openImage(_ url: URL) -> Bool {
        if loadingMode == .background {
            // Accepted asynchronously. Session state changes only after a valid load.
            requestExternalImage(url, startsNewSession: true)
            return true
        }
        let url = url.standardizedFileURL
        if url == currentURL, image != nil, !isFolderEmpty {
            if ratingScope == .folder { refreshOrderOnReopen() }
            return true
        }
        guard load(imageURL: url, preservesCurrentImageOnFailure: true) else {
            fileOperationMessage = { L10n.text("无法打开“%1$@”，当前图片已保留。", String(describing: url.lastPathComponent)) }
            return false
        }
        slideshow.stop()
        beginNewSession()
        establishNavigator(for: url, preferredOrder: nil)
        startImageOrder(waitForResult: true)
        return true
    }

    @Published private var dismissedClipboardSession: UUID?

    var canSaveClipboardImage: Bool {
        currentURL.scheme == "picsee-clipboard" && image != nil && !isScreenshotEditing
    }

    var showsClipboardSaveNotice: Bool {
        canSaveClipboardImage && dismissedClipboardSession != sessionID
    }

    func dismissClipboardSaveNotice() {
        dismissedClipboardSession = sessionID
    }

    func saveClipboardImage() {
        guard let request = clipboardSaveRequest() else { return }
        CanvasNSView.presentExport(request, sourceURL: nil)
    }

    func clipboardSaveRequest() -> ImageSaveRequest? {
        guard canSaveClipboardImage, let image else { return nil }
        return ImageSaveRequest(image: image) { [weak self, sessionID] in
            guard let self, self.sessionID == sessionID else { return }
            self.dismissClipboardSaveNotice()
        }
    }

    func openClipboardImage(_ clipboard: ClipboardImage) {
        guard !isScreenshotEditing else { return }
        imageLoadRevision += 1
        imageLoadTask?.cancel()
        requested = nil
        isImageLoading = false
        finderOrderTask?.cancel()
        navigationRevision += 1
        pendingNavigationDirections.removeAll()
        isOverviewSidebarVisible = false
        navigator = nil
        prefetchCache.clear()
        isNavigationOrderReady = true
        slideshow.stop()
        _ = applyLoad(imageURL: clipboard.url, loaded: .image(clipboard.photo))
        beginNewSession()
    }

    private func beginNewSession() {
        if ratingScope == .allRated { resetRatings() }
        resetOverviewManagement()
        overviewSelection = OverviewSelection()
        toast = nil
        isScreenshotEditing = false
        deletions.removeAll()
        deletionNoticeID = nil
        fileOperationError = nil
        displayScale = 1
        transformAnimationID = 0
        sessionID = UUID()
    }

    func resetViewTransform() {
        displayMode = .fitWindow
        zoomScale = 1
        panOffset = .zero
    }

    func applyDefaultDisplayMode(_ mode: ImageDisplayMode) {
        resetViewTransform()
        displayMode = mode
        defaultDisplayRequestID += 1
    }

    enum AnnotationViewportAction {
        case fit, actualSize
        case zoom(CGFloat, CGPoint?)
        case pan(CGSize), handPan(CGSize)
    }

    func adjustAnnotationViewport(_ action: AnnotationViewportAction, using display: ImageDisplayGeometry) {
        switch action {
        case .fit: resetViewTransform()
        case .actualSize:
            resetViewTransform()
            displayMode = .actualSize
        case .zoom(let multiplier, let anchor):
            let geometry = ImageDisplayGeometry(
                imageSize: display.imageSize, viewportSize: display.viewportSize,
                zoomScale: zoomScale, panOffset: panOffset, rotationDegrees: rotationDegrees,
                backingScaleFactor: display.backingScaleFactor,
                maximumAutomaticPixelScale: display.maximumAutomaticPixelScale, displayMode: displayMode)
            let next = ImageZoomAdjustment.adjustment(from: geometry, multiplier: multiplier, anchorPoint: anchor, annotating: true)
            zoomScale = next.zoomScale
            panOffset = next.panOffset
        case .handPan(let delta):
            panOffset = display.annotationPan(CGSize(width: panOffset.width + delta.width,
                                                    height: panOffset.height + delta.height))
        case .pan(let delta):
            panOffset = display.constrainedPan(CGSize(width: panOffset.width + delta.width,
                                                      height: panOffset.height + delta.height))
        }
    }

    func fitToWindow() {
        slideshow.pause()
        transformAnimationID += 1
        resetViewTransform()
    }

    func fitToWidth() {
        slideshow.pause()
        transformAnimationID += 1
        applyDefaultDisplayMode(.fitWidth)
    }

    func showActualSize() {
        slideshow.pause()
        transformAnimationID += 1
        applyDefaultDisplayMode(.actualSize)
    }

    func zoomIn() {
        requestZoom(multiplier: 1.25)
    }

    func zoomOut() {
        requestZoom(multiplier: 0.8)
    }

    func clearZoomRequest(id: Int) {
        if zoomRequest?.id == id {
            zoomRequest = nil
        }
    }

    func rotateLeft() {
        rotate(by: 90)
    }

    func rotateRight() {
        rotate(by: 270)
    }

    private func rotate(by degrees: Int) {
        slideshow.pause()
        rotationDegrees = (rotationDegrees + degrees) % 360
        onUserRotation?(rotationDegrees)
        panOffset = .zero
    }

    enum NavigationDirection {
        case previous
        case next
    }

    private func establishNavigator(for imageURL: URL, preferredOrder: [URL]?) {
        let standardizedURL = imageURL.standardizedFileURL
        navigator = try? FolderImageNavigator(
            currentImageURL: standardizedURL,
            fileManager: fileManager,
            preferredOrder: preferredOrder
        )
    }

    private func navigateUsingSnapshot(direction: NavigationDirection) {
        if loadingMode == .background {
            requestNavigation(direction: direction, wrapping: true, skipsInvalid: slideshow.isActive)
            return
        }
        if slideshow.isActive {
            if !advanceSlideshow(forward: direction == .next, wrapping: true) { slideshow.stop() }
            return
        }
        if usesManagedNavigation {
            if let url = filteredNeighbor(direction == .next ? 1 : -1) { selectOverviewImage(url) }
            return
        }
        while let candidate = direction == .previous ? navigator?.previousURL() : navigator?.nextURL() {
            if load(imageURL: candidate, preservesCurrentImageWhenMissing: true, direction: direction == .next ? 1 : -1) {
                return
            }
            guard !fileManager.fileExists(atPath: candidate.path) else { return }
            navigator?.removeFromSnapshot(candidate)
        }
    }

    private func applyPendingNavigation() {
        let directions = pendingNavigationDirections
        pendingNavigationDirections.removeAll()
        for direction in directions {
            navigationRevision += 1
            navigateUsingSnapshot(direction: direction)
        }
    }

    func startSlideshow() {
        guard currentURL.isFileURL, image != nil, !isFolderEmpty, !isScreenshotEditing, !isImageLoading else { return }
        applyDefaultDisplayMode(preferences.snapshot.imageDisplayMode)
        slideshow.start(ready: isNavigationOrderReady)
    }

    /// A bounded snapshot avoids wrapping forever when every remaining file is bad.
    private func advanceSlideshow(forward: Bool, wrapping: Bool) -> Bool {
        if loadingMode == .background {
            return requestNavigation(direction: forward ? .next : .previous, wrapping: wrapping, skipsInvalid: true)
        }
        guard isNavigationOrderReady, !isScreenshotEditing, !isManagingOverviewFiles, let navigator else { return false }
        let images = usesManagedNavigation ? folderOverviewURLs : navigator.images
        let index = images.firstIndex(of: currentURL) ?? (forward ? -1 : images.count)
        guard !images.isEmpty else { return false }
        let candidates: [URL]
        if forward {
            candidates = Array(images.dropFirst(index + 1)) + (wrapping ? Array(images.prefix(max(0, index))) : [])
        } else {
            candidates = Array(images.prefix(max(0, index)).reversed()) + (wrapping ? Array(images.dropFirst(index + 1).reversed()) : [])
        }
        for candidate in candidates where matchesRating(candidate) && !FolderImageNavigator.isSupportedVideo(candidate) {
            if load(imageURL: candidate, preservesCurrentImageOnFailure: true, direction: forward ? 1 : -1, preservesGlobalScope: ratingScope == .allRated) {
                navigationRevision += 1
                return true
            }
            navigator.removeFromSnapshot(candidate)
        }
        return false
    }

    @discardableResult
    private func load(
        imageURL: URL,
        preservesCurrentImageWhenMissing: Bool = false,
        preservesCurrentImageOnFailure: Bool = false,
        direction: Int? = nil, preservesGlobalScope: Bool = false
    ) -> Bool {
        let media: Media? = FolderImageNavigator.isSupportedVideo(imageURL)
            ? (fileManager.fileExists(atPath: imageURL.path) ? .video : nil)
            : LoadedImage.read(imageURL).map(Media.image)
        return applyLoad(imageURL: imageURL, loaded: media,
                  preservesCurrentImageWhenMissing: preservesCurrentImageWhenMissing,
                  preservesCurrentImageOnFailure: preservesCurrentImageOnFailure, direction: direction,
                  preservesGlobalScope: preservesGlobalScope)
    }

    @discardableResult
    private func applyLoad(
        imageURL: URL, loaded: Media?,
        preservesCurrentImageWhenMissing: Bool = false,
        preservesCurrentImageOnFailure: Bool = false,
        direction: Int? = nil, navigationIndex: Int? = nil, preservesGlobalScope: Bool = false
    ) -> Bool {
        let standardizedURL = imageURL.standardizedFileURL
        if loaded == nil {
            if preservesCurrentImageOnFailure { return false }
            if preservesCurrentImageWhenMissing, !fileManager.fileExists(atPath: standardizedURL.path) {
                return false
            }
        }

        stopVideo()
        let photo: LoadedImage?
        switch loaded {
        case .image(let image): photo = image
        case .video, nil: photo = nil
        }
        if loadingMode == .background && standardizedURL.isFileURL {
            prefetchCache.didDisplay(standardizedURL, image: photo, retainingPrevious: direction != nil && !slideshow.isActive)
        }
        isFolderEmpty = false
        let changedFolder = currentURL.deletingLastPathComponent() != standardizedURL.deletingLastPathComponent()
        if changedFolder && !(preservesGlobalScope && ratingScope == .allRated) {
            resetOverviewManagement()
            overviewSelection = OverviewSelection()
            if ratingsEnabled { resetRatings() }
        }
        currentURL = standardizedURL
        if ratingsEnabled && (changedFolder || ratings[currentURL] == nil) && !readingRatings &&
            !(preservesGlobalScope && ratingScope == .allRated) { refreshRatings() }
        if let photo {
            applyDefaultDisplayMode(preferences.snapshot.imageDisplayMode)
            TransparencyBackground.remember(photo.containsTransparency, for: photo.image)
        } else {
            resetViewTransform()
        }
        rotationDegrees = 0
        zoomRequest = nil
        navigationDirection = direction
        loadedMetadata = photo?.metadata
        loadedByteCount = photo?.byteCount
        loadedPixelSize = photo?.pixelSize
        image = photo?.image
        mediaOpenFailed = loaded == nil
        navigator?.move(to: standardizedURL, hint: navigationIndex)
        if case .video = loaded {
            video = VideoPlayback(url: standardizedURL) { [weak self] in
                guard let self, self.currentURL == standardizedURL else { return }
                self.stopVideo()
                self.mediaOpenFailed = true
            }
        }
        return loaded != nil
    }

    /// Revision checks apply even when a decoder cannot stop midway through a file.
    private func requestMedia(_ url: URL, index: Int? = nil, completion: @escaping @MainActor (ImageViewerViewModel, Media?) -> Void) {
        imageLoadRevision += 1
        let revision = imageLoadRevision
        imageLoadTask?.cancel()
        requested = (url.standardizedFileURL, index)
        isImageLoading = true
        slideshow.setReady(false)
        let reader = readImage
        let cache = prefetchCache
        imageLoadTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let loaded: Media?
            if FolderImageNavigator.isSupportedVideo(url) {
                loaded = self?.fileManager.fileExists(atPath: url.path) == true ? .video : nil
            } else {
                loaded = await cache.load(url, reader: reader).map(Media.image)
            }
            guard !Task.isCancelled, let self, self.imageLoadRevision == revision else { return }
            self.requested = nil
            self.isImageLoading = false
            completion(self, loaded)
            self.slideshow.setReady(self.isNavigationOrderReady && !self.isImageLoading)
        }
    }

    private func refreshOrderOnReopen() {
        // Don't discard queued keystrokes or interrupt an active edit.
        guard isNavigationOrderReady, !isScreenshotEditing else { return }
        startImageOrder(waitForResult: true)
    }

    private func requestExternalImage(_ url: URL, startsNewSession: Bool) {
        prefetchCache.clear()
        let url = url.standardizedFileURL
        let reopening = url == currentURL && image != nil && !isFolderEmpty
        if reopening && (isScreenshotEditing || !prefetchCache.displayedFileChanged(at: url)) {
            // Reopening the displayed file supersedes a pending replacement,
            // while preserving its zoom, editing state and session identity.
            imageLoadRevision += 1
            imageLoadTask?.cancel()
            imageLoadTask = nil
            requested = nil
            isImageLoading = false
            if startsNewSession && ratingScope == .folder { refreshOrderOnReopen() }
            slideshow.setReady(isNavigationOrderReady)
            return
        }
        slideshow.pause()
        requestMedia(url) { model, loaded in
            guard !reopening || !model.isScreenshotEditing else { return }
            guard model.applyLoad(imageURL: url, loaded: loaded, preservesCurrentImageOnFailure: true) else {
                model.fileOperationMessage = { L10n.text("无法打开“%1$@”，当前图片已保留。", String(describing: url.lastPathComponent)) }
                return
            }
            model.slideshow.stop()
            if startsNewSession && !reopening {
                model.beginNewSession()
            } else {
                if model.ratingScope == .allRated { model.resetRatings(); model.resetOverviewManagement() }
                model.fileOperationError = nil
            }
            model.startImageOrder(waitForResult: true)
        }
    }

    func overwriteAnnotation(_ document: ScreenshotDocument) throws {
        guard isScreenshotEditing, !isImageLoading, let original = document.original,
              original.url == currentURL, !prefetchCache.displayedFileChanged(at: currentURL)
        else { throw AnnotationOriginal.Failure.changed }
        guard document.hasAnnotationChanges else { return }
        let saved = try original.replace(with: document, ratings: ratingStore) {
            fileOperationError = L10n.text("原图已保存，但无法同步评分。")
        }
        prefetchCache.clear()
        _ = applyLoad(imageURL: currentURL, loaded: .image(saved))
    }

    func navigateAfterAnnotation(_ direction: NavigationDirection) {
        guard isScreenshotEditing, !isImageLoading else { return }
        navigationRevision += 1
        requestNavigation(direction: direction, wrapping: true, skipsInvalid: true, fromAnnotation: true)
    }

    @discardableResult
    private func requestNavigation(direction: NavigationDirection, wrapping: Bool, skipsInvalid: Bool,
                                   fromAnnotation: Bool = false) -> Bool {
        guard isNavigationOrderReady, ratingScope == .folder || !readingRatings, !isScreenshotEditing || fromAnnotation,
              !isManagingOverviewFiles, let navigator else { return false }
        let images = usesManagedNavigation ? folderOverviewURLs : navigator.images
        guard !images.isEmpty else { return false }
        let current = requested?.url ?? currentURL
        let position = usesManagedNavigation ? images.firstIndex(of: current) :
            navigator.index(of: current, hint: requested?.index)
        // If the current preview is excluded by search/filter, the next key
        // starts at the nearest end of the visible result without reordering Finder.
        if !usesManagedNavigation && position == nil { return false }
        let index = position ?? (direction == .next ? images.count - 1 : 0)
        guard position == nil || images.count > 1 else { return false }
        let remaining = position == nil || wrapping ? images.count : (direction == .next ? images.count - index - 1 : index)
        return loadNavigationCandidate(in: images, from: index, remaining: remaining,
                                       direction: direction, skipsInvalid: skipsInvalid)
    }

    // Walk the immutable snapshot lazily. Most key presses need only one URL.
    private func loadNavigationCandidate(in images: [URL], from start: Int, remaining: Int,
                                         direction: NavigationDirection, skipsInvalid: Bool) -> Bool {
        let step = direction == .next ? 1 : -1
        var index = start
        for left in (0..<remaining).reversed() {
            index = (index + step + images.count) % images.count
            let candidate = images[index]
            if !matchesRating(candidate) || (usesManagedNavigation && candidate == currentURL && requested == nil) { continue }
            if skipsInvalid && (candidate == currentURL || FolderImageNavigator.isSupportedVideo(candidate)) { continue }
            stopVideo()
            requestMedia(candidate, index: index) { [index] model, loaded in
                if loaded == nil, skipsInvalid || !model.fileManager.fileExists(atPath: candidate.path) {
                    if model.ratingScope == .allRated {
                        model.globalRatingURLs.removeAll { $0 == candidate }
                        model.ratings.removeValue(forKey: candidate)
                    } else { model.navigator?.removeFromSnapshot(candidate) }
                    let started = model.loadNavigationCandidate(in: images, from: index, remaining: left,
                                                                direction: direction, skipsInvalid: skipsInvalid)
                    if !started && model.slideshow.isActive { model.slideshow.stop() }
                    return
                }
                let displayed = model.applyLoad(imageURL: candidate, loaded: loaded, direction: step, navigationIndex: index,
                                                preservesGlobalScope: model.ratingScope == .allRated)
                if displayed, model.image != nil, !model.slideshow.isActive {
                    model.prefetchCache.prefetch(direction == .next ? model.nextURL : model.previousURL)
                }
            }
            return true
        }
        return false
    }

    private func requestZoom(multiplier: CGFloat) {
        slideshow.pause()
        nextZoomRequestID += 1
        zoomRequest = ImageZoomRequest(id: nextZoomRequestID, multiplier: multiplier)
    }
}
