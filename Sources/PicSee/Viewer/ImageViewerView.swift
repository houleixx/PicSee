import AppKit
import SwiftUI

struct ImageViewerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var backingScaleFactor
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject private var preferences = ViewerPreferences.shared
    @ObservedObject var viewModel: ImageViewerViewModel
    var pinningController = WindowPinningController()
    let updateChecker: UpdateChecker?
    let onTitleBarVisibilityChanged: (Bool) -> Void
    let onFixedWindowChanged: (Bool) -> Void
    let onRequestDeletion: () -> Void
    var onToggleFullScreen: () -> Void = {}
    var onCloseViewer: () -> Void = {}
    var onShowFolderOverview: () -> Void = {}
    var onChooseOverviewMode: (ImageViewerViewModel.OverviewMode) -> Void = { _ in }
    @State private var titleBarVisible = ViewerTitleBarPreference.isVisible()
    @State private var closeButtonOnLeft = ViewerCloseButtonPreference.isOnLeft()
    @State private var fileInfoVisible = ViewerOverlayPreference.isFileInfoVisible()
    @State private var toolbarMode = ViewerOverlayPreference.toolbarMode()
    @State private var imageParametersVisible = ViewerOverlayPreference.isImageParametersVisible()
    @State private var fixedWindowEnabled = WindowFramePreference.isFixedEnabled()
    @State private var hover = ViewerHover()
    @State private var toolbarFrame: CGRect = .zero
    @State private var viewerHeight: CGFloat = 1
    @State private var revealsAvailableNavigationDirections = true
    @State private var hasPresentedNavigationDiscovery = false
    @State private var isFullScreen = false
    @State private var automaticAnnotationSession: UUID?
    @State private var screenshotDocument: ScreenshotDocument?
    @State private var screenshotFailure: (() -> String)?
    private var screenshotError: String? {
        get { screenshotFailure?() }
        nonmutating set { screenshotFailure = newValue.map { value in { value } } }
    }
    @State private var isCheckingForUpdatesFromMenu = false
    @State private var clipboardFailure: (() -> String)?
    private var clipboardError: String? {
        get { clipboardFailure?() }
        nonmutating set { clipboardFailure = newValue.map { value in { value } } }
    }
    @State private var deletionNoticeVisible = false
    @State private var slideshowControlsVisible = true
    @State private var slideshowControlsHovered = false
    @State private var slideshowActivityID = 0

    private var slideshowChromeVisible: Bool {
        !viewModel.slideshow.isActive || viewModel.slideshow.state == .paused || slideshowControlsVisible
    }
    private let hudPadding: CGFloat = 12
    private let navigationFadeDuration = 0.18
    private let navigationDiscoveryDuration = 1.2

    private var toolbarEffectivelyVisible: Bool {
        toolbarMode != .hidden && ((!isFullScreen && toolbarMode == .always) || hover.toolbarRevealed)
    }

    private var showsBrowsingControls: Bool {
        screenshotDocument == nil && !viewModel.isPreparingAutomaticAnnotation
    }

    private var visibleToolbarFrame: CGRect {
        let visible = viewModel.slideshow.isActive ? slideshowChromeVisible : toolbarEffectivelyVisible
        return visible && showsBrowsingControls ? toolbarFrame : .zero
    }

    private var sourceFileURL: URL? {
        viewModel.currentURL.isFileURL ? viewModel.currentURL : nil
    }

    private var startSlideshowAction: (() -> Void)? {
        guard sourceFileURL != nil else { return nil }
        return { viewModel.startSlideshow() }
    }

    var body: some View {
        HStack(spacing: 0) {
            viewerPane
            if viewModel.isOverviewSidebarVisible {
                Divider()
                FolderOverviewSidebar(model: viewModel, onDetach: { onChooseOverviewMode(.window) },
                                      onClose: onShowFolderOverview)
                    .disabled(viewModel.isScreenshotEditing)
            }
        }
    }

    private func displayGeometry(for image: NSImage, in viewportSize: CGSize) -> ImageDisplayGeometry {
        ImageDisplayGeometry(
            imageSize: viewModel.imagePixelSize ?? image.size, viewportSize: viewportSize,
            zoomScale: viewModel.zoomScale, panOffset: viewModel.panOffset,
            rotationDegrees: viewModel.rotationDegrees,
            backingScaleFactor: backingScaleFactor,
            maximumAutomaticPixelScale: preferences.snapshot.fullScreenSmallImageMode.maximumPixelScale(
                isFullScreen: isFullScreen, smartLimit: preferences.snapshot.maximumSmallImageScale),
            displayMode: viewModel.displayMode
        )
    }

    private func imageBadges(scale: CGFloat) -> some View {
        HStack(spacing: 8) {
            ZStack {
                // Reserve three digits without clipping larger percentages.
                Text("100%").hidden().accessibilityHidden(true)
                Text(ImageViewerViewModel.zoomPercentageText(for: scale))
            }
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            .fixedSize()
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .frame(height: ViewerToolbarMetrics.badgeHeight)
            .background(ViewerSurface(.badge))

            if fileInfoVisible, let imageMetadataText = viewModel.imageMetadataText {
                Text(imageMetadataText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 11)
                    .frame(height: ViewerToolbarMetrics.badgeHeight)
                    .background(ViewerSurface(.badge))
            }
        }
        .padding(.top, hudPadding)
        .padding(.leading, closeButtonOnLeft ? 56 : hudPadding)
        .padding(.trailing, (closeButtonOnLeft ? hudPadding : 56) + (viewModel.canRate ? 148 : 0))
    }

    @ViewBuilder private var viewerPane: some View {
        // NSHostingView propagates its minimum content size to the window during layout.
        let minimum = NSWindow.contentRect(
            forFrameRect: NSRect(origin: .zero, size: WindowPlacement.minimumWindowSize),
            styleMask: ViewerTitleBarPreference.styleMask(titleBarVisible: titleBarVisible)
        ).size
        ZStack {
            Color(nsColor: .windowBackgroundColor).ignoresSafeArea()

            if let image = viewModel.image {
                ImageCanvasView(
                    image: image,
                    imageURL: sourceFileURL,
                    displayMode: viewModel.displayMode,
                    defaultDisplayRequestID: viewModel.defaultDisplayRequestID,
                    zoomScale: $viewModel.zoomScale,
                    panOffset: $viewModel.panOffset,
                    rotationDegrees: $viewModel.rotationDegrees,
                    zoomRequest: $viewModel.zoomRequest,
                    transformAnimationID: viewModel.transformAnimationID,
                    navigationDirection: viewModel.navigationDirection,
                    onPrevious: viewModel.navigateToPrevious,
                    onNext: viewModel.navigateToNext,
                    onRotateLeft: viewModel.rotateLeft,
                    onRotateRight: viewModel.rotateRight,
                    onZoomIn: viewModel.zoomIn,
                    onZoomOut: viewModel.zoomOut,
                    onReset: viewModel.resetViewTransform,
                    onDefaultDisplayModeRequested: viewModel.applyDefaultDisplayMode,
                    onClose: onCloseViewer,
                    onZoomRequestHandled: viewModel.clearZoomRequest,
                    onDisplayScaleChanged: {
                        if abs(viewModel.displayScale - $0) > 0.0001 {
                            viewModel.displayScale = $0
                        }
                    },
                    titleBarVisible: titleBarVisible,
                    fileInfoVisible: fileInfoVisible,
                    toolbarMode: toolbarMode,
                    visibleToolbarFrame: visibleToolbarFrame,
                    imageParametersVisible: imageParametersVisible,
                    onTitleBarVisibilityChanged: { visible in
                        titleBarVisible = visible
                        onTitleBarVisibilityChanged(visible)
                    },
                    onFileInfoVisibilityChanged: { visible in
                        fileInfoVisible = visible
                    },
                    onToolbarModeChanged: { mode in
                        toolbarMode = mode
                    },
                    onImageParametersVisibilityChanged: { visible in
                        imageParametersVisible = visible
                    },
                    fixedWindowEnabled: fixedWindowEnabled,
                    onFixedWindowChanged: { fixed in
                        fixedWindowEnabled = fixed
                        onFixedWindowChanged(fixed)
                    },
                    onCheckForUpdates: {
                        guard let updateChecker,
                              !isCheckingForUpdatesFromMenu,
                              updateChecker.status != .downloading else { return }
                        isCheckingForUpdatesFromMenu = true
                        Task {
                            defer { isCheckingForUpdatesFromMenu = false }
                            if await updateChecker.checkForUpdatesManually() {
                                viewModel.toast = .init(kind: .upToDate)
                            }
                        }
                    },
                    annotating: screenshotDocument != nil,
                    windowLongPressEnabled: showsBrowsingControls,
                    canTrashImage: viewModel.canTrashCurrentImage,
                    canUndoDeletion: viewModel.canUndoDeletion,
                    photoRating: viewModel.canRate ? viewModel.ratings[viewModel.currentURL] ?? 0 : nil,
                    onRatePhoto: { viewModel.rate($0, url: viewModel.currentURL) },
                    onTrashImage: onRequestDeletion,
                    onUndoDeletion: viewModel.undoDeletion,
                    slideshow: viewModel.slideshow,
                    onStartSlideshow: startSlideshowAction
                )
                .id(viewModel.sessionID)
                .overlay {
                    if !titleBarVisible && showsBrowsingControls && slideshowChromeVisible {
                        GeometryReader { geometry in
                            // The canvas reports its scale asynchronously, after the first frame.
                            let display = displayGeometry(for: image, in: geometry.size)
                            imageBadges(scale: display.pixelDisplayScale)
                                .frame(maxWidth: .infinity, maxHeight: .infinity,
                                       alignment: closeButtonOnLeft ? .topTrailing : .topLeading)
                        }
                        .allowsHitTesting(false)
                    }
                }
                .overlay {
                    ViewerBottomControlsLayout(inset: hudPadding) {
                        ZStack {
                            if let updateChecker, !viewModel.slideshow.isActive {
                                UpdatePromptView(
                                    updateChecker: updateChecker,
                                    isCheckingFromMenu: isCheckingForUpdatesFromMenu
                                )
                            }
                        }

                        ZStack {
                            if showsBrowsingControls {
                                viewerControls
                                    .onGeometryChange(for: CGRect.self) { proxy in
                                        proxy.frame(in: .named("viewerCanvas"))
                                    } action: { frame in
                                        toolbarFrame = frame
                                    }
                                    .padding(.horizontal, 12)
                                    .transition(.opacity)
                            }
                        }
                    }
                    .clipped()
                }
                .overlay(alignment: .trailing) {
                    if showsBrowsingControls, slideshowChromeVisible, imageParametersVisible {
                        imageInfoPanel
                            .frame(maxHeight: max(0, viewerHeight / 2 - hudPadding))
                            .padding(.trailing, ImageParametersPanelLayout.trailingPadding)
                            .offset(y: ImageParametersPanelLayout.verticalOffset(viewerHeight: viewerHeight))
                    }
                }
                .coordinateSpace(name: "viewerCanvas")
            } else if let video = viewModel.video {
                VideoPlayerView(playback: video)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
                    .contextMenu {
                        if viewModel.canRate {
                            Menu(L10n.text("视频评分")) { MediaRatingOptions(model: viewModel, url: viewModel.currentURL) }
                        }
                        Button(L10n.text("图片总览"), action: onShowFolderOverview)
                            .disabled(!viewModel.canShowFolderOverview)
                        Button(isFullScreen ? L10n.text("退出全屏") : L10n.text("全屏播放"), action: onToggleFullScreen)
                        Button(L10n.text("移到废纸篓"), action: onRequestDeletion)
                            .disabled(!viewModel.canTrashCurrentImage)
                        Button(L10n.text("撤销移到废纸篓"), action: viewModel.undoDeletion)
                            .disabled(!viewModel.canUndoDeletion)
                    }
            } else if viewModel.isImageLoading {
                ProgressView().controlSize(.small)
            } else if viewModel.isFolderEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(L10n.text("此文件夹中没有可浏览的图片"))
                        .font(.system(size: 18, weight: .semibold))
                    Text(viewModel.currentURL.deletingLastPathComponent().lastPathComponent)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 16) {
                        if viewModel.canUndoDeletion {
                            Button(L10n.text("撤销删除"), action: viewModel.undoDeletion)
                                .help(L10n.text("恢复上一张删除的图片（⌘Z）"))
                        }
                        Button(L10n.text("退出 PicSee")) { NSApp.terminate(nil) }
                    }
                }
                .padding(32)
            } else {
                VStack(spacing: 12) {
                    Text(viewModel.isVideo ? L10n.text("无法打开视频") : L10n.text("无法打开图片"))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(viewModel.errorMessage ?? L10n.text("PicSee 无法打开此文件。"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text(viewModel.currentFilename)
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .padding(32)
            }
        }
        .overlay {
            if viewModel.image != nil || viewModel.isVideo {
                GeometryReader { geometry in
                    imageNavigationControls
                        .opacity(showsBrowsingControls && slideshowChromeVisible ? 1 : 0)
                        .allowsHitTesting(showsBrowsingControls && slideshowChromeVisible)
                        .onChange(of: geometry.size, initial: true) { _, size in
                            viewerHeight = size.height
                            hover.resize(size, fullScreen: isFullScreen)
                        }
                        .onChange(of: isFullScreen) { _, fullScreen in
                            hover.resize(geometry.size, fullScreen: fullScreen)
                        }
                }
                .task { await presentNavigationDiscoveryIfNeeded() }
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                revealSlideshowControls()
                hover.update(location)
            case .ended:
                hover.update(nil)
            }
        }
        .overlay(alignment: .topTrailing) {
            if (viewModel.canRate || viewModel.video != nil) && showsBrowsingControls {
                VStack(alignment: .trailing, spacing: 6) {
                    HStack(spacing: 8) {
                        if viewModel.isVideo {
                            Button(action: onShowFolderOverview) {
                                ViewerToolbarIcon(symbol: .overview)
                                    .frame(width: 30, height: ViewerToolbarMetrics.badgeHeight)
                                    .background(ViewerSurface(.badge))
                            }
                            .buttonStyle(.plain)
                            .disabled(!viewModel.canShowFolderOverview)
                            .help(L10n.text("图片总览"))
                            .accessibilityLabel(L10n.text("图片总览"))
                        }
                        if viewModel.canRate {
                            PhotoStarBar(value: viewModel.ratings[viewModel.currentURL] ?? 0) {
                                viewModel.rate($0, url: viewModel.currentURL)
                            }
                        }
                    }
                    if viewModel.visibleOverviewMode == nil {
                        ActiveRatingFilter(model: viewModel, trailing: true)
                    }
                }
                .padding(.top, hudPadding)
                .padding(.trailing, hudPadding + (titleBarVisible || closeButtonOnLeft ? 0 : 56))
            }
        }
        .overlay(alignment: closeButtonOnLeft ? .topLeading : .topTrailing) {
            if !titleBarVisible && showsBrowsingControls && slideshowChromeVisible {
                Button(action: onCloseViewer) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(ViewerToolbarButtonStyle(cornerRadius: 16))
                .background(ViewerSurface(.badge))
                .accessibilityLabel(viewModel.isVideo ? L10n.text("关闭视频") : L10n.text("关闭图片"))
                .padding(.top, hudPadding)
                .padding(closeButtonOnLeft ? .leading : .trailing, hudPadding)
            }
        }
        .overlay {
            if let screenshotDocument, let image = viewModel.image {
                GeometryReader { geometry in
                    let display = displayGeometry(for: image, in: geometry.size)
                    ScreenshotEditorView(
                        document: screenshotDocument,
                        imageRect: display.imageRect,
                        onViewport: { viewModel.adjustAnnotationViewport($0, using: display) },
                        onClose: closeScreenshot,
                        onCopy: { viewModel.toast = .init(kind: .copied) },
                        onNavigate: annotationNavigation(for: screenshotDocument),
                        onOverwrite: {
                            guard self.screenshotDocument === screenshotDocument else { throw AnnotationOriginal.Failure.changed }
                            try viewModel.overwriteAnnotation(screenshotDocument)
                        }
                    )
                    .id(ObjectIdentifier(screenshotDocument))
                    .disabled(viewModel.isImageLoading)
                    .allowsHitTesting(!viewModel.isImageLoading)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: screenshotDocument != nil)
        .overlay(alignment: .center) {
            if let toast = viewModel.toast {
                viewerToast(toast.kind)
                    .shadow(color: .black.opacity(titleBarVisible ? 0.12 : 0), radius: 12, y: 4)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            // Leave room for the centered toast without dismissing the save notice.
            if viewModel.showsClipboardSaveNotice && screenshotDocument == nil,
               viewModel.toast == nil || viewerHeight >= (titleBarVisible ? 250 : 340) {
                ClipboardSaveNotice(onSave: viewModel.saveClipboardImage, onClose: viewModel.dismissClipboardSaveNotice)
                    .padding(.horizontal, hudPadding)
                    .padding(.top, titleBarVisible ? hudPadding : 56)
            } else if deletionNoticeVisible && !viewModel.isFolderEmpty && screenshotDocument == nil {
                DeletionNoticeView(
                    canUndo: viewModel.canUndoDeletion,
                    onUndo: viewModel.undoDeletion,
                    onClose: { deletionNoticeVisible = false }
                )
                .padding(.top, 56)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: viewModel.toast != nil)
        .frame(minWidth: minimum.width, minHeight: minimum.height)
        .task(id: viewModel.deletionNoticeID) {
            deletionNoticeVisible = viewModel.deletionNoticeID != nil
            guard deletionNoticeVisible else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            deletionNoticeVisible = false
        }
        .alert(L10n.text("文件操作失败"), isPresented: Binding(
            get: { viewModel.fileOperationError != nil && !viewModel.isOverviewWindowVisible },
            set: { if !$0 { viewModel.fileOperationError = nil } }
        )) {
            Button(L10n.text("好")) { viewModel.fileOperationError = nil }
        } message: { Text(viewModel.fileOperationError ?? "") }
        .task(id: viewModel.toast?.id) {
            guard let id = viewModel.toast?.id else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if viewModel.toast?.id == id { viewModel.toast = nil }
        }
        .alert(L10n.text("无法复制图片"), isPresented: Binding(
            get: { clipboardError != nil }, set: { if !$0 { clipboardError = nil } }
        )) {
            Button(L10n.text("好")) { clipboardError = nil }
        } message: { Text(clipboardError ?? "") }
        .environment(\.locale, L10n.locale)
        .onChange(of: viewModel.sessionID) { _, _ in
            closeScreenshot()
            screenshotError = nil
            clipboardError = nil
            deletionNoticeVisible = false
            hover.reset()
            slideshowControlsHovered = false
            slideshowControlsVisible = true
        }
        .onChange(of: viewModel.currentURL) { _, _ in
            let resume = automaticAnnotationSession == viewModel.sessionID
            closeScreenshot()
            if resume { beginEditing(.rectangle, automatic: true) }
        }
        .task(id: viewModel.isImageLoading ? nil : viewModel.sessionID) {
            if !Task.isCancelled, viewModel.consumeAnnotationOnOpen() { beginEditing(.rectangle, automatic: true) }
        }
        // AppKit temporarily detaches this view during native full-screen changes.
        // WindowDelegate owns stopping playback when the window actually closes.
        .onDisappear { closeScreenshot() }
        .onChange(of: viewModel.slideshow.state) { _, _ in revealSlideshowControls() }
        .task(id: slideshowActivityID) {
            guard viewModel.slideshow.state == .playing else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled, !slideshowControlsHovered else { return }
            withAnimation(.easeInOut(duration: navigationFadeDuration)) {
                slideshowControlsVisible = false
            }
        }
        .alert(L10n.text("无法开始编辑"), isPresented: Binding(
            get: { screenshotError != nil }, set: { if !$0 { screenshotError = nil } }
        )) {
            Button(L10n.text("好")) { screenshotError = nil }
        } message: { Text(screenshotError ?? "") }
        .task {
            if let updateChecker {
                await updateChecker.checkForUpdatesIfNeeded()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ViewerOverlayPreference.toggleImageParametersNotification)) { _ in
            setImageParametersVisible(!imageParametersVisible)
        }
        // Initial @State values are read directly from defaults. A cached shared
        // snapshot must not overwrite newer values when a viewer first opens.
        .onReceive(preferences.$snapshot.dropFirst()) { snapshot in
            if titleBarVisible != snapshot.titleBarVisible {
                titleBarVisible = snapshot.titleBarVisible
                onTitleBarVisibilityChanged(snapshot.titleBarVisible)
            }
            if fixedWindowEnabled != snapshot.fixedWindowEnabled {
                fixedWindowEnabled = snapshot.fixedWindowEnabled
                onFixedWindowChanged(snapshot.fixedWindowEnabled)
            }
            fileInfoVisible = snapshot.fileInfoVisible
            closeButtonOnLeft = snapshot.closeButtonOnLeft
            toolbarMode = snapshot.toolbarMode
            imageParametersVisible = snapshot.imageParametersVisible
        }
        .onReceive(NotificationCenter.default.publisher(for: ViewerOverlayPreference.didEnterFullScreenNotification)) { _ in
            isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: ViewerOverlayPreference.beginScreenshotNotification)) { note in
            if let target = (note.object as? ViewerWindow)?.viewerModel, target !== viewModel { return }
            beginEditing(.crop)
        }
        .onReceive(NotificationCenter.default.publisher(for: ViewerOverlayPreference.beginAnnotationNotification)) { note in
            if let target = (note.object as? ViewerWindow)?.viewerModel, target !== viewModel { return }
            beginEditing(.rectangle)
        }
        .onReceive(NotificationCenter.default.publisher(for: ViewerOverlayPreference.didExitFullScreenNotification)) { _ in
            isFullScreen = false
        }
    }

    private func revealSlideshowControls() {
        guard viewModel.slideshow.isActive else { return }
        slideshowControlsVisible = true
        slideshowActivityID += 1
    }

    private func setImageParametersVisible(_ visible: Bool) {
        imageParametersVisible = visible
        ViewerOverlayPreference.setImageParametersVisible(visible)
    }

    private var imageInfoPanel: some View {
        let fileSizeLabel = L10n.text("文件大小")
        let fileSize = viewModel.fileSizeText.map { "\(fileSizeLabel): \($0)" }
        let pixelSizeLabel = L10n.text("像素尺寸")
        let details = viewModel.imageParametersText ?? viewModel.imagePixelSizeText.map { "\(pixelSizeLabel): \($0)" }
        return ImageParametersPanel(
            usesFlatStyle: !titleBarVisible,
            filename: viewModel.currentFilename,
            text: [fileSize, details].compactMap { $0 }.joined(separator: "\n"),
            onClose: { setImageParametersVisible(false) }
        )
    }

    @ViewBuilder
    private var viewerControls: some View {
        if viewModel.slideshow.isActive {
            if slideshowChromeVisible {
                SlideshowControls(
                    slideshow: viewModel.slideshow,
                    isReady: viewModel.isNavigationOrderReady,
                    onPrevious: viewModel.navigateToPrevious,
                    onNext: viewModel.navigateToNext,
                    isFullScreen: isFullScreen,
                    onToggleFullScreen: onToggleFullScreen
                )
                .onHover { hovering in
                    slideshowControlsHovered = hovering
                    revealSlideshowControls()
                }
            }
        } else {
            ImageToolBar(
                onFitToWindow: viewModel.fitToWindow,
                onShowHundredPercent: viewModel.showActualSize,
                onZoomOut: viewModel.zoomOut,
                onZoomIn: viewModel.zoomIn,
                onRotateLeft: viewModel.rotateLeft,
                onRotateRight: viewModel.rotateRight,
                onCopy: copyCurrentImage,
                onScreenshot: { beginEditing(.crop) },
                onSlideshow: startSlideshowAction,
                imageParametersVisible: imageParametersVisible,
                onToggleImageParameters: { setImageParametersVisible(!imageParametersVisible) },
                pinning: pinningController,
                canShowFolderOverview: viewModel.canShowFolderOverview,
                visibleOverviewMode: viewModel.visibleOverviewMode,
                onShowFolderOverview: onShowFolderOverview,
                onChooseOverviewMode: onChooseOverviewMode
            )
            .modifier(ViewerToolbarVisibility(mode: toolbarMode, isVisible: toolbarEffectivelyVisible,
                                              bottomInset: hudPadding, reduceMotion: reduceMotion))
        }
    }

    private func viewerToast(_ kind: ImageViewerViewModel.Toast.Kind) -> ToastTip {
        switch kind {
        case .emptyClipboard:
            ToastTip(message: L10n.text("剪贴板中没有图片。"), icon: .emptyClipboard)
        case .copied:
            ToastTip(message: L10n.text("已复制到剪贴板"))
        case .upToDate:
            ToastTip(message: L10n.text("已经是最新版本了"))
        }
    }

    private func copyCurrentImage() {
        viewModel.slideshow.pause()
        guard let image = viewModel.image else { return }
        viewModel.toast = nil
        do {
            let copiedImage: NSImage
            if viewModel.rotationDegrees != 0 {
                copiedImage = try ScreenshotDocument(image: image, rotationDegrees: viewModel.rotationDegrees).image
            } else if let source = image.largeImageSource {
                guard let pixels = source.fullResolutionImage() else { throw ImageExporterError.missingCGImage }
                copiedImage = NSImage(cgImage: pixels, size: source.pixelSize)
            } else {
                copiedImage = image
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.writeObjects([copiedImage]) else {
                clipboardFailure = { L10n.text("无法写入剪贴板，请重试。") }
                return
            }
            viewModel.toast = .init(kind: .copied)
        } catch {
            clipboardFailure = { L10n.text("无法准备要复制的图片。\n%1$@", String(describing: L10n.errorDescription(error))) }
        }
    }

    private func annotationNavigation(for document: ScreenshotDocument) -> ((ImageViewerViewModel.NavigationDirection) -> Void)? {
        guard automaticAnnotationSession == viewModel.sessionID, !viewModel.isImageLoading,
              viewModel.nextURL != nil else { return nil }
        return { direction in
            guard screenshotDocument === document else { return }
            viewModel.navigateAfterAnnotation(direction)
        }
    }

    private func closeScreenshot() {
        automaticAnnotationSession = nil
        screenshotDocument = nil
        viewModel.isScreenshotEditing = false
    }

    private func beginEditing(_ tool: ScreenshotTool, automatic: Bool = false) {
        guard screenshotDocument == nil, !viewModel.isImageLoading, let image = viewModel.image else { return }
        viewModel.slideshow.pause()
        do {
            screenshotDocument = try ScreenshotDocument(image: image, rotationDegrees: viewModel.rotationDegrees,
                                                        initialTool: tool, sourceURL: sourceFileURL)
            automaticAnnotationSession = automatic ? viewModel.sessionID : nil
            viewModel.isScreenshotEditing = true
        } catch { screenshotFailure = { L10n.errorDescription(error) } }
    }

    @ViewBuilder
    private var imageNavigationControls: some View {
        let visibility = ImageNavigationVisibility(
            previous: (revealsAvailableNavigationDirections || hover.edges.previous) && viewModel.previousURL != nil,
            next: (revealsAvailableNavigationDirections || hover.edges.next) && viewModel.nextURL != nil
        )

        // A removed button fades at its old coordinates while wheel zoom resizes the window.
        // Keep both edge anchors in layout and animate only their opacity.
        HStack(spacing: 0) {
            imageNavigationButton(
                visible: visibility.previous,
                systemName: "chevron.left",
                accessibilityLabel: L10n.text("上一张图片"),
                help: L10n.text("上一张图片（← / ↑）"),
                action: viewModel.navigateToPrevious
            )

            Spacer(minLength: 0)

            imageNavigationButton(
                visible: visibility.next,
                systemName: "chevron.right",
                accessibilityLabel: L10n.text("下一张图片"),
                help: L10n.text("下一张图片（→ / ↓）"),
                action: viewModel.navigateToNext
            )
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func imageNavigationButton(
        visible: Bool,
        systemName: String,
        accessibilityLabel: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.96))
                .frame(width: 40, height: 40)
                .background(.black.opacity(0.46), in: Circle())
                .overlay(Circle().stroke(.white.opacity(titleBarVisible ? 0.24 : 0), lineWidth: 1))
                .shadow(color: .black.opacity(titleBarVisible ? 0.32 : 0), radius: 10, x: 0, y: 3)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .help(help)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
        .animation(.easeInOut(duration: navigationFadeDuration)) { button in
            button.opacity(visible ? 1 : 0)
        }
    }

    @MainActor
    private func presentNavigationDiscoveryIfNeeded() async {
        guard !hasPresentedNavigationDiscovery else { return }
        hasPresentedNavigationDiscovery = true
        revealsAvailableNavigationDirections = true

        try? await Task.sleep(for: .seconds(navigationDiscoveryDuration))
        guard !Task.isCancelled else { return }

        revealsAvailableNavigationDirections = false
    }

}

enum ImageParametersPanelLayout {
    static let trailingPadding: CGFloat = 12
    static let verticalCenterFraction: CGFloat = 0.25

    static func verticalOffset(viewerHeight: CGFloat) -> CGFloat {
        guard viewerHeight > 0 else { return 0 }
        return -viewerHeight * (0.5 - verticalCenterFraction)
    }
}

struct ImageToolBar: View {
    @ObservedObject private var language = LanguageSettings.shared
    let onFitToWindow: () -> Void
    let onShowHundredPercent: () -> Void
    let onZoomOut: () -> Void
    let onZoomIn: () -> Void
    let onRotateLeft: () -> Void
    let onRotateRight: () -> Void
    let onCopy: () -> Void
    let onScreenshot: () -> Void
    let onSlideshow: (() -> Void)?
    let imageParametersVisible: Bool
    let onToggleImageParameters: () -> Void
    @ObservedObject var pinning: WindowPinningController
    var canShowFolderOverview = false
    var visibleOverviewMode: ImageViewerViewModel.OverviewMode?
    private var overviewHelp: String {
        switch visibleOverviewMode {
        case .sidebar: return L10n.text("收起右侧列表")
        case .window: return L10n.text("关闭图片总览")
        case nil: return L10n.text("图片总览（右键切换显示方式）")
        }
    }
    var onShowFolderOverview: () -> Void = {}
    var onChooseOverviewMode: (ImageViewerViewModel.OverviewMode) -> Void = { _ in }

    var body: some View {
        HStack(spacing: ViewerToolbarMetrics.viewerSpacing) {
            // Keep the edit entry visible when a small image opens in a narrow window.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ViewerToolbarMetrics.viewerSpacing) {
                    toolbarButton(.fit, label: L10n.text("适合窗口显示图片"), action: onFitToWindow)
                        .help(L10n.text("适合窗口显示图片"))
                    toolbarButton(.actualSize, label: L10n.text("100% 显示图片"), action: onShowHundredPercent)
                        .help(L10n.text("100% 显示图片（1:1）"))
                    toolbarButton(.zoomOut, label: L10n.text("缩小图片"), action: onZoomOut)
                        .help(L10n.text("缩小图片（⌘− / ⌘↓）"))
                    toolbarButton(.zoomIn, label: L10n.text("放大图片"), action: onZoomIn)
                        .help(L10n.text("放大图片（⌘+ / ⌘= / ⌘↑）"))
                    toolbarButton(.rotateLeft, label: L10n.text("向左旋转 90 度"), action: onRotateLeft)
                        .help(L10n.text("向左旋转 90 度（⌘←）"))
                    toolbarButton(.rotateRight, label: L10n.text("向右旋转 90 度"), action: onRotateRight)
                        .help(L10n.text("向右旋转 90 度（⌘→）"))
                    toolbarButton(.copy, label: L10n.text("复制图片"), action: onCopy)
                        .help(L10n.text("复制图片到剪贴板"))
                }
            }
            .frame(height: ViewerToolbarMetrics.viewerButtonSize)
            Button(action: pinning.toggleLocalPin) {
                ViewerToolbarIcon(symbol: .pin)
                    .frame(width: ViewerToolbarMetrics.viewerButtonSize, height: ViewerToolbarMetrics.viewerButtonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ViewerToolbarButtonStyle(selected: pinning.isPinned))
            .accessibilityLabel(L10n.text("当前窗口置顶"))
            .accessibilityValue(pinning.isPinned ? L10n.text("已开启") : L10n.text("已关闭"))
            .help(pinning.isPinned ? L10n.text("取消当前窗口置顶（⌃⌘T）") : L10n.text("当前窗口置顶（⌃⌘T）"))
            if let onSlideshow {
                toolbarButton(.play, label: L10n.text("播放幻灯片"), action: onSlideshow)
                    .help(L10n.text("播放当前文件夹中的图片"))
            }
            Button(action: onShowFolderOverview) {
                ViewerToolbarIcon(symbol: .overview)
                    .frame(width: ViewerToolbarMetrics.viewerButtonSize, height: ViewerToolbarMetrics.viewerButtonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ViewerToolbarButtonStyle(selected: visibleOverviewMode != nil))
            .accessibilityLabel(L10n.text("图片总览"))
            .accessibilityAddTraits(visibleOverviewMode != nil ? .isSelected : [])
            .help(overviewHelp)
            .disabled(!canShowFolderOverview && visibleOverviewMode == nil)
            .contextMenu {
                Button { onChooseOverviewMode(.window) } label: {
                    Label(L10n.text("独立窗口"), systemImage: "macwindow")
                }
                Button { onChooseOverviewMode(.sidebar) } label: {
                    Label(L10n.text("右侧列表"), systemImage: "sidebar.right")
                }
            }
            Button(action: onToggleImageParameters) {
                Image(nsImage: PhosphorImages.image(named: "info"))
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: ViewerToolbarMetrics.imageInfoIconSize, height: ViewerToolbarMetrics.imageInfoIconSize)
                    .frame(width: ViewerToolbarMetrics.viewerButtonSize, height: ViewerToolbarMetrics.viewerButtonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ViewerToolbarButtonStyle(selected: imageParametersVisible))
            .accessibilityLabel(L10n.text("图片信息"))
            .accessibilityValue(imageParametersVisible ? L10n.text("已开启") : L10n.text("已关闭"))
            .help(imageParametersVisible ? L10n.text("关闭图片参数") : L10n.text("显示图片参数"))
            ViewerToolbarDivider()
                .padding(.horizontal, ViewerToolbarMetrics.viewerDividerPadding)
            toolbarButton(.crop, label: L10n.text("裁剪与标注"), action: onScreenshot)
                .help(L10n.text("裁剪与标注（⌘⇧A）"))
        }
        .padding(.horizontal, ViewerToolbarMetrics.viewerHorizontalPadding)
        .padding(.vertical, ViewerToolbarMetrics.viewerVerticalPadding)
        .frame(maxWidth: ViewerToolbarMetrics.viewerWidth)
        .background(ViewerSurface(.toolbar))
    }

    private func toolbarButton(_ symbol: ViewerToolbarIcon.Symbol, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ViewerToolbarIcon(symbol: symbol)
                .frame(width: ViewerToolbarMetrics.viewerButtonSize, height: ViewerToolbarMetrics.viewerButtonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(ViewerToolbarButtonStyle())
        .accessibilityLabel(label)
    }
}

private struct ImageParametersPanel: View {
    @ObservedObject private var language = LanguageSettings.shared
    let usesFlatStyle: Bool
    let filename: String
    let text: String
    let onClose: () -> Void

    private var details: some View {
        let filenameLabel = L10n.text("文件名")
        return VStack(alignment: .leading, spacing: 3) {
            Text("\(filenameLabel): \(filename)")
                .lineLimit(1)
                .truncationMode(.middle)
                .help(filename)
            if !text.isEmpty {
                Text(text)
            }
        }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.9))
            .lineSpacing(3)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
            .padding(.leading, 10)
            .padding(.trailing, 26)
            .padding(.bottom, 10)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            details.fixedSize(horizontal: false, vertical: true)
            ScrollView { details }
        }
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.95))
                    .frame(width: 18, height: 18)
                    .background(.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            .padding(.trailing, 4)
            .accessibilityLabel(L10n.text("关闭图片参数"))
        }
        .background(.black.opacity(0.46), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(usesFlatStyle ? 0 : 0.22), lineWidth: 1))
        .shadow(color: .black.opacity(usesFlatStyle ? 0 : 0.3), radius: 14, x: 0, y: 6)
        .frame(maxWidth: 260, alignment: .leading)
    }
}

enum PicSeeResourceBundle {
    static func url(forResource name: String, withExtension fileExtension: String, subdirectory: String) -> URL? {
        candidateBundles.compactMap {
            $0.url(forResource: name, withExtension: fileExtension, subdirectory: subdirectory)
        }
        .first
    }

    private static var candidateBundles: [Bundle] {
        var bundles: [Bundle] = []
        if let appResourcesURL = Bundle.main.resourceURL?
            .appendingPathComponent("PicSee_PicSee.bundle"),
           let bundle = Bundle(url: appResourcesURL) {
            bundles.append(bundle)
        }
        if !bundles.isEmpty { return bundles }
        bundles.append(.module)
        bundles.append(.main)
        return bundles
    }
}

// Retarget the same slide when the pointer returns during dismissal.
private struct ToolbarSlide: AnimatableModifier {
    nonisolated var distance: CGFloat
    nonisolated var animatableData: CGFloat {
        get { distance }
        set { distance = newValue }
    }

    func body(content: Content) -> some View {
        content.offset(y: distance)
    }
}

struct ViewerToolbarVisibility: ViewModifier {
    let mode: ToolbarMode
    let isVisible: Bool
    let bottomInset: CGFloat
    let reduceMotion: Bool

    private var travel: CGFloat {
        let height = ViewerToolbarMetrics.viewerButtonSize + 2 * ViewerToolbarMetrics.viewerVerticalPadding
        return height + bottomInset + 4
    }

    func body(content: Content) -> some View {
        // Keep the layout slot fixed. Only the rendered toolbar slides past the bottom edge.
        if mode != .hidden {
            // Fit the visible edge, including the four points of shadow travel.
            let motion: Animation = if reduceMotion {
                .linear(duration: 0.1)
            } else if isVisible {
                .timingCurve(0.33, 0.05, 0.63, 1, duration: 0.24)
            } else {
                .timingCurve(0.23, 0.07, 0.63, 0.99, duration: ViewerHover.retractDuration)
            }
            content
                .compositingGroup()
                .animation(motion) { toolbar in
                    toolbar
                        .modifier(ToolbarSlide(distance: isVisible || reduceMotion ? 0 : travel))
                        .opacity(reduceMotion && !isVisible ? 0 : 1)
                }
                .allowsHitTesting(isVisible)
                .accessibilityHidden(!isVisible)
        }
    }
}

struct ViewerBottomControlsLayout: Layout {
    let inset: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let prompt = subviews[0]
        let toolbar = subviews[1]
        let toolbarProposal = ProposedViewSize(width: bounds.width, height: nil)
        let toolbarSize = toolbar.sizeThatFits(toolbarProposal)
        let toolbarLeading = bounds.midX - toolbarSize.width / 2
        let bottom = bounds.maxY - inset
        toolbar.place(at: CGPoint(x: bounds.midX, y: bottom), anchor: .bottom, proposal: toolbarProposal)

        let promptProposal = ProposedViewSize(width: max(0, bounds.width - 2 * inset), height: nil)
        let promptSize = prompt.sizeThatFits(promptProposal)
        let promptLeading = bounds.minX + inset
        let promptBottom: CGFloat
        if toolbarSize.height == 0 {
            promptBottom = bottom
        } else if promptLeading + promptSize.width + inset > toolbarLeading {
            promptBottom = bottom - toolbarSize.height - inset
        } else {
            promptBottom = bottom - max(0, toolbarSize.height - promptSize.height) / 2
        }
        prompt.place(at: CGPoint(x: promptLeading, y: promptBottom), anchor: .bottomLeading, proposal: promptProposal)
    }
}

struct UpdatePromptView: View {
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var updateChecker: UpdateChecker
    let isCheckingFromMenu: Bool
    private var detailWidth: CGFloat {
        if updateChecker.status == .failed { return 272 }
        return L10n.languageCode == "zh-Hans" ? 192 : 216
    }

    @ViewBuilder
    var body: some View {
        if isCheckingFromMenu {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.text("正在检查更新…"))
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, ViewerToolbarMetrics.viewerVerticalPadding)
            .background(ViewerSurface(.notice))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text("正在检查更新…"))
        } else if let update = updateChecker.availableUpdate {
            if updateChecker.status == .failed {
                details(for: update)
                    .fixedSize()
            } else {
                details(for: update)
            }
        }
    }

    private func details(for update: GitHubRelease) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if updateChecker.status == .downloading {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(L10n.text("正在下载更新…"))
                    Spacer(minLength: 0)
                    Text(downloadPercentage)
                        .monospacedDigit()
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                ProgressView(value: updateChecker.downloadProgress ?? 0)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .accessibilityLabel(L10n.text("正在下载更新…"))
            } else {
                Text(L10n.text("发现新版本 %1$@", update.version.displayString))
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)

                if updateChecker.status == .failed {
                    Text(L10n.text("更新失败")).fontWeight(.medium)
                    UpdateErrorDetails(message: updateChecker.downloadError ?? L10n.text("下载失败，请重试。"))
                }

                HStack(spacing: 8) {
                    Button(L10n.text("忽略"), action: updateChecker.ignoreAvailableUpdate)
                        .buttonStyle(.link)

                    Spacer(minLength: 0)

                    Button {
                        Task { await updateChecker.downloadAvailableUpdate() }
                    } label: {
                        Text(updateChecker.status == .failed ? L10n.text("重试") : L10n.text("下载并安装"))
                    }
                    .buttonStyle(.borderedProminent)
                }
                .controlSize(.regular)
            }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .padding(.horizontal, updateChecker.status == .failed ? 12 : 10)
        .frame(width: detailWidth)
        .background(ViewerSurface(.notice))
    }

    private var downloadPercentage: String {
        (updateChecker.downloadProgress ?? 0).formatted(
            .percent.precision(.fractionLength(0)).rounded(rule: .down).locale(L10n.locale)
        )
    }
}

struct ClipboardSaveNotice: View {
    @Environment(\.colorScheme) private var colorScheme
    private var isDark: Bool { colorScheme == .dark }

    let onSave: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(L10n.text("临时图片，关闭后将丢失"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isDark ? Color.white : Color(white: 0.1))
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.text("另存为"), action: onSave)
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .help(L10n.text("另存为（⌘S）"))
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.72))
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.text("关闭提示"))
            .accessibilityLabel(L10n.text("关闭提示"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .background(ViewerSurface(.notice))
    }
}
