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
            if VectorImagePreview.supports(url),
               let thumbnail = VectorImagePreview.thumbnail(url, maximumEdge: limit),
               !Task.isCancelled {
                let result = Thumbnail(image: thumbnail, pixelLimit: limit,
                                       details: Details(videoBytes: values.fileSize))
                cache.setObject(result, forKey: key, cost: thumbnail.bytesPerRow * thumbnail.height)
                return result
            }
            // Do not show an unrelated embedded preview or Adobe warning page for AI.
            if url.pathExtension.lowercased() == "ai" { return nil }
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

private struct OverviewSelectionHelp: View {
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: { OverviewHeaderIcon.help }
            .buttonStyle(ViewerToolbarButtonStyle(selected: showing))
            .help(L10n.text("选择与拖拽快捷键"))
            .accessibilityLabel(L10n.text("选择与拖拽快捷键"))
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                OverviewShortcutGuide()
            }
    }
}

private struct OverviewShortcutGuide: View {
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
            shortcut(L10n.text("全选"), "⌘", "A")
            shortcut(L10n.text("多选"), "⌘", L10n.text("单击"))
            shortcut(L10n.text("连续选择"), "⇧", L10n.text("单击"))
            shortcut(L10n.text("框选"), nil, L10n.text("从空白处拖动"))
            shortcut(L10n.text("切换框选"), "⌘", L10n.text("从空白处拖动"))
            Divider().gridCellUnsizedAxes(.horizontal)
            shortcut(L10n.text("复制"), nil, L10n.text("拖动到文件夹"))
            shortcut(L10n.text("移动"), "⌘", L10n.text("拖动到文件夹"))
        }
        .font(.system(size: 13))
        .fixedSize()
        .padding(16)
    }

    private func shortcut(_ action: String, _ modifier: String?, _ gesture: String) -> some View {
        GridRow {
            Text(action)
            HStack(spacing: 5) {
                if let modifier { keycap(modifier) }
                if gesture == "A" { keycap(gesture) }
                else { Text(gesture).foregroundStyle(.secondary) }
            }
            .frame(height: 20)
            .gridColumnAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func keycap(_ key: String) -> some View {
        Text(key)
            .font(.system(size: 12, weight: .medium))
            .frame(width: 21, height: 20)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.12)))
    }
}

@MainActor private func selectionCount(_ urls: [URL], model: ImageViewerViewModel, selected: Set<URL>) -> String {
    if model.overviewSelection.explicit != nil {
        return L10n.text("已选 %1$@/%2$@", String(selected.count), String(urls.count))
    }
    return overviewCount(urls.count, model: model)
}

private struct OverviewThumbnailInteraction: ViewModifier {
    let model: ImageViewerViewModel
    let url: URL
    let selected: Bool
    let focus: () -> Void

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .overlay {
                OverviewMouseSurface(click: { modifiers in
                    focus()
                    let gesture: OverviewSelection.Gesture = modifiers.contains(.shift) ? .range :
                        modifiers.contains(.command) ? .toggle : .single
                    model.selectThumbnail(url, gesture: gesture)
                }, drag: { view, event in
                    focus()
                    model.dragThumbnails(from: url, view: view, event: event)
                })
                .accessibilityHidden(true)
            }
            .contextMenu {
                OverviewManagementActions(model: model, url: url)
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction {
                focus()
                model.selectThumbnail(url)
            }
    }
}

private struct OverviewHeaderButton: View {
    let icon: OverviewHeaderIcon
    let label: String
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { icon }
            .buttonStyle(ViewerToolbarButtonStyle(selected: selected))
            .help(label)
            .accessibilityLabel(label)
    }
}

private struct FolderOverviewView: View {
    @ObservedObject var model: ImageViewerViewModel
    @ObservedObject private var language = LanguageSettings.shared
    @AppStorage("PicSee.FolderOverview.ThumbnailSize") private var thumbnailSize = 144.0
    @Environment(\.displayScale) private var displayScale
    @FocusState private var gridFocused: Bool
    @FocusState private var searchFocused: Bool
    @State private var searchVisible = false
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
        let selected = model.overviewSelection.selected(in: urls, current: model.currentURL)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(model.ratingScope == .allRated ? L10n.text("所有已评分") :
                     (model.currentURL.isFileURL ? model.currentURL.deletingLastPathComponent().lastPathComponent : ""))
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text(selectionCount(urls, model: model, selected: selected))
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                OverviewSelectionHelp()
                OverviewHeaderButton(icon: .search, label: L10n.text("搜索文件名"), selected: searchVisible) {
                    searchVisible.toggle()
                    if searchVisible { searchFocused = true }
                    else { model.setOverviewSearch(""); gridFocused = true }
                }
                OverviewSortMenu(model: model)
                RatingFilterMenu(model: model)
                OverviewMoreMenu(model: model)
                OverviewHeaderButton(icon: .sidebar, label: L10n.text("切换到右侧列表"), action: onDock)
                    .disabled(!model.canShowFolderOverview)
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(height: 44)
            if searchVisible {
                TextField(L10n.text("搜索文件名"), text: Binding(get: { model.overviewSearch }, set: { model.setOverviewSearch($0) }))
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .padding(.horizontal, 16).padding(.bottom, 8)
                    .onSubmit { gridFocused = true }
            }
            if model.hasActiveFilter || (!model.overviewSearch.isEmpty && !searchVisible) {
                HStack(spacing: 6) {
                    ActiveRatingFilter(model: model)
                    if !searchVisible { ActiveOverviewSearch(model: model) }
                }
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
                                                    layout: .details(compact: cellWidth < 128), selected: selected.contains(url),
                                                    rating: model.ratings[url] ?? 0)
                                    .modifier(OverviewThumbnailInteraction(model: model, url: url,
                                        selected: selected.contains(url), focus: { gridFocused = true }))
                                    .overviewTileFrame(url)
                                    .id(url)
                            }
                        }
                        .padding(12)
                        .frame(minHeight: max(0, geometry.size.height - toolbarHeight - toolbarInset), alignment: .top)
                        .modifier(OverviewMarquee(model: model, focus: { gridFocused = true }))
                    }
                    // Only inset the scrollable content so the final row clears the floating controls.
                    .contentMargins(.bottom, toolbarHeight + toolbarInset, for: .scrollContent)
                    .overlay {
                        if urls.isEmpty {
                            Text((model.hasActiveFilter || !model.overviewSearch.isEmpty) ? L10n.text("没有符合条件的项目") : L10n.text("没有可预览的图片"))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .focusable()
                    .focusEffectDisabled()
                    .focused($gridFocused)
                    .onAppear {
                        model.reconcileOverviewSelection()
                        if indices[model.currentURL] != nil { proxy.scrollTo(model.currentURL) }
                        gridFocused = true
                    }
                    .onChange(of: model.currentURL) { _, current in
                        if indices[current] != nil { proxy.scrollTo(current) }
                    }
                    .onChange(of: model.isImageLoading) { _, loading in
                        if !loading { model.finishOverviewSelectionLoad() }
                    }
                    .onChange(of: urls) { _, _ in
                        model.reconcileOverviewSelection()
                        if indices[model.currentURL] != nil { proxy.scrollTo(model.currentURL) }
                    }
                    .onKeyPress(characters: CharacterSet(charactersIn: "aA"), phases: .down) { key in
                        guard gridFocused, model.canShowFolderOverview, !model.readingRatings,
                              key.modifiers.intersection([.command, .shift, .control, .option]) == .command else { return .ignored }
                        model.selectAllThumbnails()
                        return .handled
                    }
                    .onMoveCommand { direction in
                        guard !urls.isEmpty else { return }
                        let current = indices[model.overviewSelection.lead ?? model.currentURL]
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
                        model.selectThumbnail(urls[index])
                        proxy.scrollTo(urls[index])
                    }
                    .onKeyPress(characters: .decimalDigits, phases: .down) { key in
                        guard model.ratingsEnabled, !selected.isEmpty,
                              key.modifiers.intersection([.command, .shift, .control, .option]).isEmpty,
                              let n = Int(key.characters), (0...5).contains(n) else { return .ignored }
                        model.rateOverviewFiles(n)
                        return .handled
                    }
                    .onKeyPress(.delete, phases: .down) { key in
                        guard gridFocused, key.modifiers.contains(.command), !selected.isEmpty else { return .ignored }
                        model.trashOverviewFiles(model.overviewActionURLs())
                        return .handled
                    }
                    .onKeyPress(characters: CharacterSet(charactersIn: "zZ"), phases: .down) { key in
                        guard gridFocused, model.canUndoDeletion,
                              key.modifiers.intersection([.command, .shift, .control, .option]) == .command else { return .ignored }
                        model.undoDeletion()
                        return .handled
                    }
                    .onKeyPress(.return) {
                        guard selected.count == 1, let selection = selected.first, model.canShowFolderOverview else { return .ignored }
                        model.selectThumbnail(selection)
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
        .onAppear { searchVisible = !model.overviewSearch.isEmpty }
        .modifier(OverviewRenamePresentation(model: model) { gridFocused = true })
        .alert(L10n.text("文件操作失败"), isPresented: Binding(
            get: { model.fileOperationError != nil && model.isOverviewWindowVisible },
            set: { if !$0 { model.fileOperationError = nil } }
        )) {
            Button(L10n.text("好")) { model.fileOperationError = nil }
        } message: { Text(model.fileOperationError ?? "") }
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
}

struct FolderOverviewSidebar: View {
    @ObservedObject var model: ImageViewerViewModel
    @ObservedObject private var language = LanguageSettings.shared
    @Environment(\.displayScale) private var displayScale
    @FocusState private var gridFocused: Bool
    private let tileSize: CGFloat = 54
    private let gap: CGFloat = 8
    private let columnCount = 3
    let onDetach: () -> Void
    let onClose: () -> Void

    var body: some View {
        let overview = model.folderOverview
        let urls = overview?.urls ?? []
        let selected = model.overviewSelection.selected(in: urls, current: model.currentURL)
        let limit = FolderThumbnailWorker.pixelLimit(points: tileSize, scale: displayScale)
        let columns = Array(repeating: GridItem(.fixed(tileSize), spacing: gap), count: columnCount)
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Text(model.overviewSelection.explicit != nil ? "\(selected.count)/\(urls.count)" : overviewCount(urls.count, model: model))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .help(selectionCount(urls, model: model, selected: selected))
                Spacer(minLength: 0)
                OverviewSelectionHelp()
                OverviewSortMenu(model: model)
                RatingFilterMenu(model: model)
                OverviewHeaderButton(icon: .detach, label: L10n.text("在独立窗口中打开"), action: onDetach)
                    .disabled(!model.canShowFolderOverview)
                OverviewHeaderButton(icon: .sidebar, label: L10n.text("收起右侧列表"), action: onClose)
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .frame(height: 44)
            if model.hasActiveFilter || !model.overviewSearch.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ActiveRatingFilter(model: model)
                    ActiveOverviewSearch(model: model)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
            Divider()
            GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: columns, spacing: gap) {
                        ForEach(urls, id: \.self) { url in
                            FolderThumbnailCell(url: url, size: tileSize, pixelLimit: limit,
                                                layout: .square, selected: selected.contains(url),
                                                rating: model.ratings[url] ?? 0)
                                .modifier(OverviewThumbnailInteraction(model: model, url: url,
                                    selected: selected.contains(url), focus: { gridFocused = true }))
                                .overviewTileFrame(url)
                                .id(url)
                        }
                    }
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                    .modifier(OverviewMarquee(model: model, focus: { gridFocused = true }))
                }
                .overlay {
                    if urls.isEmpty {
                        Text((model.hasActiveFilter || !model.overviewSearch.isEmpty) ? L10n.text("没有符合条件的项目") : L10n.text("没有可预览的图片")).foregroundStyle(.secondary)
                    }
                }
                .focusable()
                .focusEffectDisabled()
                .focused($gridFocused)
                .onAppear { model.reconcileOverviewSelection() }
                .onChange(of: gridFocused) { _, focused in model.overviewSidebarHasKeyboardFocus = focused }
                .onDisappear { model.overviewSidebarHasKeyboardFocus = false }
                .onChange(of: model.isImageLoading) { _, loading in
                    if !loading { model.finishOverviewSelectionLoad() }
                }
                .onChange(of: model.currentURL, initial: true) { _, url in
                    if overview?.indices[url] != nil { proxy.scrollTo(url) }
                }
                .onChange(of: urls) { _, _ in
                    model.reconcileOverviewSelection()
                    if overview?.indices[model.currentURL] != nil { proxy.scrollTo(model.currentURL) }
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "aA"), phases: .down) { key in
                    guard gridFocused, model.canShowFolderOverview, !model.readingRatings,
                          key.modifiers.intersection([.command, .shift, .control, .option]) == .command else { return .ignored }
                    model.selectAllThumbnails()
                    return .handled
                }
                .onMoveCommand { direction in
                    guard gridFocused, !urls.isEmpty else { return }
                    let lead = model.overviewSelection.lead ?? model.currentURL
                    let index = overview?.indices[lead]
                    let target: Int
                    if let index {
                        switch direction {
                        case .left: target = index - 1
                        case .right: target = index + 1
                        case .up: target = index - columnCount
                        case .down: target = index + columnCount
                        @unknown default: return
                        }
                    } else { target = 0 }
                    guard urls.indices.contains(target) else { return }
                    model.selectThumbnail(urls[target])
                    proxy.scrollTo(urls[target])
                }
                .onKeyPress(characters: .decimalDigits, phases: .down) { key in
                    guard gridFocused, model.ratingsEnabled, !selected.isEmpty,
                          key.modifiers.intersection([.command, .shift, .control, .option]).isEmpty,
                          let n = Int(key.characters), (0...5).contains(n) else { return .ignored }
                    model.rateOverviewFiles(n)
                    return .handled
                }
                .onKeyPress(.delete, phases: .down) { key in
                    guard gridFocused, key.modifiers.contains(.command), !selected.isEmpty else { return .ignored }
                    model.trashOverviewFiles(model.overviewActionURLs())
                    return .handled
                }
            }
            }
        }
        .disabled(model.isScreenshotEditing)
        .modifier(OverviewRenamePresentation(model: model) { gridFocused = true })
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

private struct OverviewRenamePresentation: ViewModifier {
    @ObservedObject var model: ImageViewerViewModel
    let onDismiss: () -> Void

    func body(content: Content) -> some View {
        content.sheet(item: $model.batchRenameRequest, onDismiss: onDismiss) { request in
            OverviewBatchRenameSheet(urls: request.urls, isOperationAvailable:
                !model.isImageLoading && !model.isManagingOverviewFiles && !model.isScreenshotEditing &&
                model.sessionID == request.sessionID) { prefix in
                model.confirmBatchRename(request, prefix: prefix)
            }
        }
    }
}
