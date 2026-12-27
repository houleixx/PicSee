import AppKit
import Combine
import ImageIO
import SwiftUI

/// Separate, bounded thumbnail decoding. Never ask the full-size viewer to decode
/// an image just to populate the grid.
actor FolderThumbnailWorker {
    static let shared = FolderThumbnailWorker()
    static let maximumPixelSize = 512
    struct Thumbnail: @unchecked Sendable {
        let image: CGImage
    }

    private let cache = NSCache<NSString, CGImage>()

    init() {
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 160
    }

    func thumbnail(for url: URL) -> Thumbnail? {
        guard !Task.isCancelled,
              let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        let key = "\(url.absoluteString)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values.fileSize ?? 0)" as NSString
        if let cached = cache.object(forKey: key) { return Thumbnail(image: cached) }
        return autoreleasepool {
            guard !Task.isCancelled,
                  let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: Self.maximumPixelSize,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary), !Task.isCancelled else { return nil }
            cache.setObject(thumbnail, forKey: key, cost: thumbnail.bytesPerRow * thumbnail.height)
            return Thumbnail(image: thumbnail)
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
        placeWindow(around: viewer, saved: saved, display: false)
        themeObserver = ViewerPreferences.shared.$snapshot.map(\.theme).removeDuplicates()
            .sink { [weak window = self.window] theme in window?.appearance = theme.appearance }
        languageObserver = LanguageSettings.shared.$revision
            .sink { [weak window = self.window] _ in window?.title = L10n.text("图片总览") }
    }

    private func placeWindow(around viewer: NSWindow, saved: NSRect?, display: Bool) {
        let preferred = viewer.screen ?? NSScreen.main
        var screens = [NSRect]()
        if let preferred { screens.append(preferred.visibleFrame) }
        let remaining = NSScreen.screens.map(\.visibleFrame).filter { !screens.contains($0) }
        screens.append(contentsOf: remaining)
        guard !screens.isEmpty else { return }
        let frame = FolderOverviewPlacement.frame(viewer: viewer.frame, visibleFrames: screens, saved: saved)
        if window.frame != frame {
            window.setFrame(frame, display: display)
        }
    }

    func show() {
        if let viewer {
            window.level = viewer.level
            // Explicitly reopening an existing overview is an opportunity to
            // resolve overlap; don't move the grid under the cursor while browsing.
            if window.isVisible || window.isMiniaturized {
                placeWindow(around: viewer, saved: window.frame, display: true)
            }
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
    @State private var selection: URL?
    @FocusState private var gridFocused: Bool
    let onOpen: () -> Void

    private var size: CGFloat { CGFloat(min(220, max(80, thumbnailSize))) }

    var body: some View {
        let urls = model.folderOverviewURLs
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
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12), count: columns), spacing: 14) {
                            ForEach(urls, id: \.self) { url in
                                FolderThumbnailCell(url: url, size: size, selected: selection == url)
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
                        selection = urls.contains(model.currentURL) ? model.currentURL : nil
                        if let selection { proxy.scrollTo(selection) }
                        gridFocused = true
                    }
                    .onChange(of: model.currentURL) { _, current in
                        selection = urls.contains(current) ? current : nil
                        if let selection { proxy.scrollTo(selection) }
                    }
                    .onChange(of: model.isImageLoading) { _, loading in
                        if !loading && selection != model.currentURL {
                            selection = urls.contains(model.currentURL) ? model.currentURL : nil
                        }
                    }
                    .onChange(of: urls) { _, updated in
                        if let selection, updated.contains(selection) { return }
                        selection = updated.contains(model.currentURL) ? model.currentURL : nil
                        if let selection { proxy.scrollTo(selection) }
                    }
                    .onMoveCommand { direction in
                        guard !urls.isEmpty else { return }
                        let current = selection.flatMap { urls.firstIndex(of: $0) }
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
            selection = model.folderOverviewURLs.contains(model.currentURL) ? model.currentURL : nil
        }
    }
}

private struct FolderThumbnailCell: View {
    let url: URL
    let size: CGFloat
    let selected: Bool
    @State private var thumbnail: FolderThumbnailWorker.Thumbnail?
    @State private var unavailable = false

    var body: some View {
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
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(height: size)
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2)
            }
            Text(url.lastPathComponent)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(selected ? Color.accentColor : .secondary)
        }
        .padding(3)
        .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .help(url.lastPathComponent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(url.lastPathComponent)
        .task(id: url) {
            let result = await FolderThumbnailWorker.shared.thumbnail(for: url)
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
