import AppKit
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

    func thumbnail(for url: URL, pixelLimit: Int = maximumPixelSize) -> Thumbnail? {
        let limit = min(Self.maximumPixelSize, max(1, pixelLimit))
        guard !Task.isCancelled,
              let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        let key = "\(url.absoluteString)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values.fileSize ?? 0)" as NSString
        let cached = cache.object(forKey: key)
        if let cached, cached.pixelLimit >= limit { return cached }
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
    private var themeObserver: AnyCancellable?
    private var languageObserver: AnyCancellable?
    private var restoreViewerFocus = true
    var onClose: (() -> Void)?
    private static let frameName = "PicSee.FolderOverview"

    init(model: ImageViewerViewModel, viewer: NSWindow) {
        self.viewer = viewer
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
            model: model, onOpen: { [weak self] in self?.dismiss() }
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
    }

    func dismiss(restoreViewerFocus: Bool = true) {
        self.restoreViewerFocus = restoreViewerFocus
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        window.saveFrame(usingName: Self.frameName)
        if restoreViewerFocus { viewer?.makeKeyAndOrderFront(nil) }
        onClose?()
    }
}

private struct FolderOverviewView: View {
    @ObservedObject var model: ImageViewerViewModel
    @ObservedObject private var language = LanguageSettings.shared
    @AppStorage("PicSee.FolderOverview.ThumbnailSize") private var thumbnailSize = 144.0
    @Environment(\.displayScale) private var displayScale
    @State private var selection: URL?
    @FocusState private var gridFocused: Bool
    let onOpen: () -> Void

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
                Text(L10n.text("%1$@ 张图片", String(urls.count)))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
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
                                                    compact: cellWidth < 128, selected: selection == url)
                                    .id(url)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) {
                                        guard model.canShowFolderOverview else { return }
                                        select(url); onOpen()
                                    }
                                    .onTapGesture { select(url) }
                                    .accessibilityAddTraits(selection == url ? .isSelected : [])
                                    .accessibilityAction {
                                        guard model.canShowFolderOverview else { return }
                                        select(url); onOpen()
                                    }
                            }
                        }
                        .padding(12)
                    }
                    .overlay {
                        if urls.isEmpty {
                            Text(L10n.text("没有可预览的图片"))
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
                    .onKeyPress(.return) {
                        guard let selection, model.canShowFolderOverview else { return .ignored }
                        select(selection)
                        onOpen()
                        return .handled
                    }
                }
            }
            .disabled(model.isScreenshotEditing)
            HStack(spacing: 8) {
                Button { thumbnailSize = max(80, Double(size) - 20) } label: {
                    ViewerToolbarIcon(symbol: .zoomOut).frame(width: 30, height: 30)
                }
                .buttonStyle(ViewerToolbarButtonStyle())
                .accessibilityLabel(L10n.text("缩小缩略图"))
                .disabled(size <= 80)
                Slider(value: $thumbnailSize, in: 80...220)
                    .frame(width: 130)
                    .accessibilityLabel(L10n.text("缩略图大小"))
                Button { thumbnailSize = min(220, Double(size) + 20) } label: {
                    ViewerToolbarIcon(symbol: .zoomIn).frame(width: 30, height: 30)
                }
                .buttonStyle(ViewerToolbarButtonStyle())
                .accessibilityLabel(L10n.text("放大缩略图"))
                .disabled(size >= 220)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(ViewerSurface(.toolbar))
            .padding(.bottom, 12)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onExitCommand(perform: onOpen)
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

private struct FolderThumbnailCell: View {
    let url: URL
    let size: CGFloat
    let pixelLimit: Int
    let compact: Bool
    let selected: Bool
    @State private var thumbnail: FolderThumbnailWorker.Thumbnail?
    @State private var unavailable = false

    var body: some View {
        let details = thumbnail?.details.text(compact: compact) ?? ""
        VStack(spacing: 5) {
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
}
