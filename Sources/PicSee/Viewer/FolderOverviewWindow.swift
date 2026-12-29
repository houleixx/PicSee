import AppKit
import AVFoundation
import Combine
import ImageIO
import SwiftUI

/// Separate, bounded thumbnail decoding. Never ask the full-size viewer to decode
/// an image just to populate the grid.
actor FolderThumbnailWorker {
    // Two serial lanes bound concurrent decodes. Route each file to the same cache.
    private static let lanes = [FolderThumbnailWorker(), FolderThumbnailWorker()]

    static func worker(for url: URL) -> FolderThumbnailWorker {
        lanes[Int(UInt(bitPattern: url.hashValue) % UInt(lanes.count))]
    }

    static func pixelLimit(points: CGFloat, scale: CGFloat) -> Int {
        // Quantize to avoid restarting every cell on each slider tick.
        min(maximumPixelSize, max(128, Int(ceil(points * scale / 64)) * 64))
    }

    static let maximumPixelSize = 512
    struct Details {
        let dimensions: String?
        let fileSize: String?

        init(videoBytes: Int?) {
            dimensions = nil
            fileSize = videoBytes.map { ByteCountFormatStyle(style: .file, spellsOutZero: false).format(Int64($0)) }
        }

        init(source: CGImageSource, bytes: Int?) {
            fileSize = bytes.map { ByteCountFormatStyle(style: .file, spellsOutZero: false).format(Int64($0)) }
            // Use the same source as the thumbnail, without requesting the full bitmap.
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0 else {
                dimensions = nil
                return
            }
            let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
            dimensions = rotated ? "\(height)×\(width)" : "\(width)×\(height)"
        }

        func text(compact: Bool) -> String {
            guard let dimensions, let fileSize else { return dimensions ?? fileSize ?? "" }
            return dimensions + (compact ? "\n" : " · ") + fileSize
        }
    }

    final class Thumbnail: @unchecked Sendable {
        let image: CGImage
        let pixelLimit: Int

        let details: Details

        init(image: CGImage, pixelLimit: Int, details: Details) {
            self.details = details
            self.image = image
            self.pixelLimit = pixelLimit
        }
    }

    private let cache = NSCache<NSString, Thumbnail>()

    init() {
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 80
    }

    // AVFoundation suspends during decoding. Keep one active generator per lane
    // while allowing photo thumbnails to proceed independently.
    private var generatingFrame = false
    private var waitingForFrame: [CheckedContinuation<Void, Never>] = []

    private func videoFrame(_ url: URL, limit: Int) async -> CGImage? {
        if generatingFrame {
            await withCheckedContinuation { waitingForFrame.append($0) }
        }
        generatingFrame = true
        defer {
            if waitingForFrame.isEmpty { generatingFrame = false }
            else { waitingForFrame.removeFirst().resume() }
        }
        guard !Task.isCancelled else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: limit, height: limit)
        return try? await generator.image(at: .zero).image
    }

    func thumbnail(for url: URL, pixelLimit: Int = maximumPixelSize) async -> Thumbnail? {
        let limit = min(Self.maximumPixelSize, max(1, pixelLimit))
        guard !Task.isCancelled,
              let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        let key = "\(url.absoluteString)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values.fileSize ?? 0)" as NSString
        let cached = cache.object(forKey: key)
        if let cached, cached.pixelLimit >= limit { return cached }
        if FolderImageNavigator.isSupportedVideo(url) {
            guard let frame = await videoFrame(url, limit: limit), !Task.isCancelled else { return nil }
            let result = Thumbnail(image: frame, pixelLimit: limit, details: Details(videoBytes: values.fileSize))
            cache.setObject(result, forKey: key, cost: frame.bytesPerRow * frame.height)
            return result
        }
        return autoreleasepool {
            guard !Task.isCancelled,
                  let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: limit,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary), !Task.isCancelled else { return nil }
            let details = cached?.details ?? Details(source: source, bytes: values.fileSize)
            let result = Thumbnail(image: thumbnail, pixelLimit: limit, details: details)
            cache.setObject(result, forKey: key, cost: thumbnail.bytesPerRow * thumbnail.height)
            return result
        }
    }
}

/// The overview is owned by exactly one viewer manager and closes with it.
@MainActor
final class FolderOverviewWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private weak var viewer: NSWindow?
    private weak var model: ImageViewerViewModel?
    private var themeObserver: AnyCancellable?
    private var languageObserver: AnyCancellable?
    private var restoreViewerFocus = true
    var onClose: (() -> Void)?
    private static let frameName = "PicSee.FolderOverview"

    init(model: ImageViewerViewModel, viewer: NSWindow, onDock: @escaping () -> Void) {
        self.viewer = viewer
        self.model = model
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.minSize = FolderOverviewPlacement.minimumSize
        window.title = L10n.text("图片总览")
        window.delegate = self
        window.appearance = ViewerTheme.current().appearance
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.contentViewController = NSHostingController(rootView: FolderOverviewView(
            model: model, onDock: onDock, onOpen: { [weak self] in self?.dismiss() }
        ))
        let saved = window.setFrameUsingName(Self.frameName) ? window.frame : nil
        placeWindow(around: viewer, saved: saved)
        themeObserver = ViewerPreferences.shared.$snapshot.map(\.theme).removeDuplicates()
            .sink { [weak window = self.window] theme in window?.appearance = theme.appearance }
        languageObserver = LanguageSettings.shared.$revision
            .sink { [weak window = self.window] _ in window?.title = L10n.text("图片总览") }
    }

    private func placeWindow(around viewer: NSWindow, saved: NSRect?) {
        let preferred = viewer.screen ?? NSScreen.main
        var screens = [NSRect]()
        if let preferred { screens.append(preferred.visibleFrame) }
        let remaining = NSScreen.screens.map(\.visibleFrame).filter { !screens.contains($0) }
        screens.append(contentsOf: remaining)
        guard !screens.isEmpty else { return }
        let frame = FolderOverviewPlacement.frame(viewer: viewer.frame, visibleFrames: screens, saved: saved)
        if window.frame != frame {
            window.setFrame(frame, display: false)
        }
    }

    func show() {
        if let viewer {
            window.level = viewer.level
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        model?.isOverviewWindowVisible = true
    }

    func windowDidMiniaturize(_ notification: Notification) {
        model?.isOverviewWindowVisible = false
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        model?.isOverviewWindowVisible = true
    }

    func dismiss(restoreViewerFocus: Bool = true) {
        self.restoreViewerFocus = restoreViewerFocus
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        model?.isOverviewWindowVisible = false
        window.saveFrame(usingName: Self.frameName)
        if restoreViewerFocus { viewer?.makeKeyAndOrderFront(nil) }
        onClose?()
    }
}

@MainActor private func overviewCount(_ count: Int, model: ImageViewerViewModel) -> String {
    if model.hasActiveFilter { return "\(count) / \(model.unfilteredCount)" }
    return count == 1 ? L10n.text("1 项") : L10n.text("%1$@ 项", String(count))
}

private struct OverviewHeaderButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .regular))
                .frame(width: ViewerToolbarMetrics.viewerButtonSize, height: ViewerToolbarMetrics.viewerButtonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(ViewerToolbarButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct FolderOverviewView: View {
    @ObservedObject var model: ImageViewerViewModel
    @ObservedObject private var language = LanguageSettings.shared
    @AppStorage("PicSee.FolderOverview.ThumbnailSize") private var thumbnailSize = 144.0
    @Environment(\.displayScale) private var displayScale
    @State private var selection: URL?
    @FocusState private var gridFocused: Bool
    let onDock: () -> Void
    let onOpen: () -> Void

    private let toolbarInset: CGFloat = 12
    private var toolbarHeight: CGFloat {
        ViewerToolbarMetrics.viewerButtonSize + 2 * ViewerToolbarMetrics.viewerVerticalPadding
    }

    private var size: CGFloat { CGFloat(min(220, max(80, thumbnailSize))) }

    var body: some View {
        let overview = model.folderOverview
        let urls = overview?.urls ?? []
        let indices = overview?.indices ?? [:]
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(model.currentURL.isFileURL ? model.currentURL.deletingLastPathComponent().lastPathComponent : "")
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text(overviewCount(urls.count, model: model))
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                RatingFilterMenu(model: model)
                OverviewHeaderButton(symbol: "sidebar.right", label: L10n.text("切换到右侧列表"), action: onDock)
                    .disabled(!model.canShowFolderOverview)
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(height: 44)
            if model.hasActiveFilter {
                ActiveRatingFilter(model: model)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            Divider()
            GeometryReader { geometry in
                let columns = max(1, Int((geometry.size.width - 24) / (size + 12)))
                let cellWidth = (geometry.size.width - 24 + 12) / CGFloat(columns) - 12
                let limit = FolderThumbnailWorker.pixelLimit(points: max(size, cellWidth), scale: displayScale)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12), count: columns), spacing: 14) {
                            ForEach(urls, id: \.self) { url in
                                FolderThumbnailCell(url: url, size: size, pixelLimit: limit,
                                                    layout: .details(compact: cellWidth < 128), selected: selection == url,
                                                    rating: model.ratings[url] ?? 0)
                                    .modifier(ThumbnailRating(model: model, url: url))
                                    .id(url)
                                    .contentShape(Rectangle())
                                    .onTapGesture { select(url) }
                                    .accessibilityAddTraits(selection == url ? .isSelected : [])
                                    .accessibilityAction { select(url) }
                            }
                        }
                        .padding(12)
                    }
                    // Only inset the scrollable content so the final row clears the floating controls.
                    .contentMargins(.bottom, toolbarHeight + toolbarInset, for: .scrollContent)
                    .overlay {
                        if urls.isEmpty {
                            Text(model.hasActiveFilter ? L10n.text("没有符合条件的项目") : L10n.text("没有可预览的图片"))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .focusable()
                    .focusEffectDisabled()
                    .focused($gridFocused)
                    .onAppear {
                        selection = indices[model.currentURL] != nil ? model.currentURL : nil
                        if let selection { proxy.scrollTo(selection) }
                        gridFocused = true
                    }
                    .onChange(of: model.currentURL) { _, current in
                        selection = indices[current] != nil ? current : nil
                        if let selection { proxy.scrollTo(selection) }
                    }
                    .onChange(of: model.isImageLoading) { _, loading in
                        if !loading && selection != model.currentURL {
                            selection = indices[model.currentURL] != nil ? model.currentURL : nil
                        }
                    }
                    .onChange(of: urls) { _, _ in
                        if let selection, indices[selection] != nil { return }
                        selection = indices[model.currentURL] != nil ? model.currentURL : nil
                        if let selection { proxy.scrollTo(selection) }
                    }
                    .onMoveCommand { direction in
                        guard !urls.isEmpty else { return }
                        let current = selection.flatMap { indices[$0] }
                        let index: Int
                        if let current {
                            switch direction {
                            case .left: index = current - 1
                            case .right: index = current + 1
                            case .up: index = current - columns
                            case .down: index = current + columns
                            @unknown default: return
                            }
                        } else { index = 0 }
                        guard urls.indices.contains(index) else { return }
                        select(urls[index])
                        proxy.scrollTo(urls[index])
                    }
                    .onKeyPress(characters: .decimalDigits, phases: .down) { key in
                        guard model.ratingsEnabled, let selection,
                              key.modifiers.intersection([.command, .shift, .control, .option]).isEmpty,
                              let n = Int(key.characters), (0...5).contains(n) else { return .ignored }
                        model.rate(n, url: selection)
                        return .handled
                    }
                    .onKeyPress(.return) {
                        guard let selection, model.canShowFolderOverview else { return .ignored }
                        select(selection)
                        onOpen()
                        return .handled
                    }
                }
            }
            .disabled(model.isScreenshotEditing)
            .overlay(alignment: .bottom) {
                zoomControls.padding(.bottom, toolbarInset)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onExitCommand(perform: onOpen)
    }

    private var zoomControls: some View {
        HStack(spacing: 8) {
            Button { thumbnailSize = max(80, Double(size) - 20) } label: {
                ViewerToolbarIcon(symbol: .zoomOut).frame(width: ViewerToolbarMetrics.viewerButtonSize, height: ViewerToolbarMetrics.viewerButtonSize)
            }
            .buttonStyle(ViewerToolbarButtonStyle())
            .accessibilityLabel(L10n.text("缩小缩略图"))
            .disabled(size <= 80)
            Slider(value: $thumbnailSize, in: 80...220)
                .frame(width: 130)
                .accessibilityLabel(L10n.text("缩略图大小"))
            Button { thumbnailSize = min(220, Double(size) + 20) } label: {
                ViewerToolbarIcon(symbol: .zoomIn).frame(width: ViewerToolbarMetrics.viewerButtonSize, height: ViewerToolbarMetrics.viewerButtonSize)
            }
            .buttonStyle(ViewerToolbarButtonStyle())
            .accessibilityLabel(L10n.text("放大缩略图"))
            .disabled(size >= 220)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, ViewerToolbarMetrics.viewerVerticalPadding)
        .background(ViewerSurface(.toolbar))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func select(_ url: URL) {
        guard model.canShowFolderOverview else { return }
        selection = url
        gridFocused = true
        model.selectOverviewImage(url)
        if !model.isImageLoading, model.currentURL != url {
            selection = model.folderOverview?.indices[model.currentURL] != nil ? model.currentURL : nil
        }
    }
}

struct FolderOverviewSidebar: View {
    @ObservedObject var model: ImageViewerViewModel
    @Environment(\.displayScale) private var displayScale
    private let tileSize: CGFloat = 54
    private let gap: CGFloat = 8
    private let columnCount = 3
    let onDetach: () -> Void
    let onClose: () -> Void

    var body: some View {
        let overview = model.folderOverview
        let urls = overview?.urls ?? []
        let limit = FolderThumbnailWorker.pixelLimit(points: tileSize, scale: displayScale)
        let columns = Array(repeating: GridItem(.fixed(tileSize), spacing: gap), count: columnCount)
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(overviewCount(urls.count, model: model))
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                RatingFilterMenu(model: model)
                OverviewHeaderButton(symbol: "rectangle.on.rectangle", label: L10n.text("在独立窗口中打开"), action: onDetach)
                    .disabled(!model.canShowFolderOverview)
                OverviewHeaderButton(symbol: "sidebar.right", label: L10n.text("收起右侧列表"), action: onClose)
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .frame(height: 44)
            if model.hasActiveFilter {
                ActiveRatingFilter(model: model)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: columns, spacing: gap) {
                        ForEach(urls, id: \.self) { url in
                            let selected = model.currentURL == url
                            Button { model.selectOverviewImage(url) } label: {
                                FolderThumbnailCell(url: url, size: tileSize, pixelLimit: limit,
                                                    layout: .square, selected: selected, rating: model.ratings[url] ?? 0)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .modifier(ThumbnailRating(model: model, url: url))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .id(url)
                        }
                    }
                    .padding(.vertical, 12)
                }
                .overlay {
                    if urls.isEmpty {
                        Text(model.hasActiveFilter ? L10n.text("没有符合条件的项目") : L10n.text("没有可预览的图片")).foregroundStyle(.secondary)
                    }
                }
                .onChange(of: model.currentURL, initial: true) { _, url in
                    if overview?.indices[url] != nil { proxy.scrollTo(url) }
                }
                .onChange(of: urls) { _, _ in
                    if overview?.indices[model.currentURL] != nil { proxy.scrollTo(model.currentURL) }
                }
            }
        }
        .frame(width: SidebarWindowPreference.sidebarWidth)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct FolderThumbnailCell: View {
    enum Layout {
        case square
        case details(compact: Bool)
    }
    let url: URL
    let size: CGFloat
    let pixelLimit: Int
    let layout: Layout
    let selected: Bool
    let rating: Int
    @State private var thumbnail: FolderThumbnailWorker.Thumbnail?
    @State private var unavailable = false

    var body: some View {
        let details = thumbnail?.details.text(compact: false) ?? ""
        Group {
            switch layout {
            case .square:
                squareTile
            case .details(let compact):
                detailedTile(compact: compact)
            }
        }
        .help(details.isEmpty ? url.lastPathComponent : url.lastPathComponent + "\n" + details)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(url.lastPathComponent)
        .accessibilityValue(details)
        .task(id: pixelLimit) {
            if let thumbnail, thumbnail.pixelLimit >= pixelLimit { return }
            let result = await FolderThumbnailWorker.worker(for: url).thumbnail(for: url, pixelLimit: pixelLimit)
            guard !Task.isCancelled else { return }
            thumbnail = result
            unavailable = result == nil
        }
        .onDisappear {
            // SwiftUI can retain off-screen cell state: keep only the bounded cache.
            thumbnail = nil
            unavailable = false
        }
    }

    @ViewBuilder private var videoBadge: some View {
        if FolderImageNavigator.isSupportedVideo(url) {
            Image(systemName: "play.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 17, height: 17)
                .background(.black.opacity(0.7), in: Circle())
                .padding(3)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var ratingBadge: some View {
        if rating > 0 {
            HStack(spacing: 2) {
                Image(systemName: "star.fill").foregroundStyle(Color.ratingGold)
                Text(String(rating)).foregroundStyle(.white)
            }
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(.black.opacity(0.75), in: Capsule())
            .padding(3)
            .allowsHitTesting(false)
        }
    }

    private var squareTile: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.06))
            .frame(width: size, height: size)
            .overlay {
                if let thumbnail {
                    Image(decorative: thumbnail.image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else if unavailable {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
            .clipped()
            .overlay(alignment: .topTrailing) { videoBadge }
            .overlay(alignment: .bottomLeading) { ratingBadge }
            .overlay {
                if selected {
                    Rectangle().strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
    }

    private func detailedTile(compact: Bool) -> some View {
        let details = thumbnail?.details.text(compact: compact) ?? ""
        return VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(0.045))
                if let thumbnail {
                    Image(decorative: thumbnail.image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .padding(4)
                } else if unavailable {
                    Image(systemName: "photo")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: size)
            .overlay(alignment: .topTrailing) { videoBadge }
            .overlay(alignment: .bottomLeading) { ratingBadge }
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2)
            }
            VStack(spacing: 2) {
                Text(url.lastPathComponent)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                Text(verbatim: details)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(compact ? 2 : 1, reservesSpace: true)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(3)
        .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
    }
}
