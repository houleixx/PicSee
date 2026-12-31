import AppKit
import AVFoundation
import Combine
import ObjectiveC
import SwiftUI

final class ViewerWindow: NSWindow {
    static let didFailToExitFullScreenNotification = Notification.Name("PicSee.WindowDidFailToExitFullScreen")
    var pinningController: WindowPinningController?
    weak var viewerModel: ImageViewerViewModel?
    weak var resizeCanvas: CanvasNSView?
    weak var annotationCanvas: ScreenshotCanvasNSView?

    override func sendEvent(_ event: NSEvent) {
        if (event.type == .keyDown || event.type == .keyUp), event.keyCode == 49,
           viewerModel?.isScreenshotEditing == true, attachedSheet == nil,
           !(firstResponder is NSTextView), let canvas = annotationCanvas,
           canvas.handleSpace(event) { return }
        super.sendEvent(event)
    }

    override func resignKey() {
        annotationCanvas?.endSpacePan()
        super.resignKey()
    }

    var awaitingPresentation = false
    // Closing or resizing a temporary copy must never redefine the shared fixed frame.
    var hasTemporaryFixedPosition = false

    static func visibleFrames(excluding current: ViewerWindow? = nil) -> [NSRect] {
        NSApp.orderedWindows.compactMap { window in
            guard let viewer = window as? ViewerWindow, viewer !== current,
                  viewer.isVisible, viewer.isOnActiveSpace, !viewer.isMiniaturized,
                  !viewer.isTemporaryDesktopFullScreenActive, !viewer.isNativeFullScreenTransitionActive,
                  !viewer.styleMask.contains(.fullScreen) else { return nil }
            return viewer.frame
        }
    }

    // Other files in a batch may have finished loading and changed size since opening.
    func updatedCascadeFrames(_ frames: [NSRect]) -> [NSRect] {
        guard !frames.isEmpty else { return frames }
        return frames + Self.visibleFrames(excluding: self)
    }

    var automaticImageResizeTarget: NSRect?
    private struct NativeFullScreenSnapshot {
        let styleMask: NSWindow.StyleMask
        var frame: NSRect
    }

    private var restoreFrameAfterTemporaryDesktopFullScreen: NSRect?
    var isTemporaryDesktopFullScreenActive: Bool { restoreFrameAfterTemporaryDesktopFullScreen != nil }
    var fallbackFrameForTemporaryDesktopFullScreen: NSRect?
    var onWillEnterTemporaryDesktopFullScreen: ((NSRect) -> Void)?
    private var nativeFullScreenSnapshot: NativeFullScreenSnapshot?
    var isNativeFullScreenTransitionActive: Bool { nativeFullScreenSnapshot != nil }

    var persistableFrame: NSRect? {
        Self.persistableFrame(
            currentFrame: frame,
            capturedFrame: restoreFrameAfterTemporaryDesktopFullScreen ?? nativeFullScreenSnapshot?.frame,
            isFullScreen: styleMask.contains(.fullScreen)
        )
    }

    static func persistableFrame(
        currentFrame: NSRect,
        capturedFrame: NSRect?,
        isFullScreen: Bool
    ) -> NSRect? {
        if let capturedFrame {
            return capturedFrame
        }
        return isFullScreen ? nil : currentFrame
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if attachedSheet == nil, !(firstResponder is NSTextView),
           let viewerModel, viewerModel.canSaveClipboardImage,
           KeyboardNavigation.action(for: event.keyCode, modifiers: event.modifierFlags,
                                     charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                                     isRepeat: event.isARepeat) == .saveClipboard {
            viewerModel.saveClipboardImage()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func updateImageTitle(from viewModel: ImageViewerViewModel, titleBarVisible: Bool) {
        let newTitle = titleBarVisible
            ? viewModel.titleBarText(fitting: frame.width, styleMask: styleMask)
            : viewModel.currentFilename
        if title != newTitle {
            title = newTitle
        }
    }

    override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval {
        if let automaticImageResizeTarget,
           newFrame.isApproximatelyEqual(to: automaticImageResizeTarget) {
            return 0.24
        }
        return super.animationResizeTime(newFrame)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, isTitleBarEvent(event) {
            toggleTemporaryDesktopFullScreen()
            return
        }
        super.mouseDown(with: event)
    }

    override func toggleFullScreen(_ sender: Any?) {
        guard !styleMask.contains(.fullScreen) else {
            super.toggleFullScreen(sender)
            return
        }
        guard nativeFullScreenSnapshot == nil else { return }
        prepareStyleMaskForNativeFullScreen()
        super.toggleFullScreen(sender)
    }

    func prepareStyleMaskForNativeFullScreen() {
        guard nativeFullScreenSnapshot == nil else { return }
        pinningController?.setFullScreenActive(true)
        nativeFullScreenSnapshot = NativeFullScreenSnapshot(styleMask: styleMask, frame: frame)
        styleMask = [.titled, .closable, .miniaturizable, .resizable]
    }

    func restoreStyleMaskAfterFailedFullScreenEntry() {
        guard let snapshot = nativeFullScreenSnapshot else { return }
        styleMask = snapshot.styleMask
        setFrame(snapshot.frame, display: true)
        nativeFullScreenSnapshot = nil
        pinningController?.setFullScreenActive(false)
    }

    @discardableResult
    func completeNativeFullScreenExit(restoring styleMask: NSWindow.StyleMask) -> Bool {
        guard let snapshot = nativeFullScreenSnapshot else { return false }
        self.styleMask = styleMask
        setFrame(snapshot.frame, display: true)
        nativeFullScreenSnapshot = nil
        pinningController?.setFullScreenActive(false)
        return true
    }

    var shouldExitDesktopFullScreen: Bool {
        isTemporaryDesktopFullScreenActive && !isNativeFullScreenTransitionActive && !styleMask.contains(.fullScreen)
    }

    func updateRestoreFrameForSidebar(visible: Bool, in screen: NSRect) {
        if let frame = restoreFrameAfterTemporaryDesktopFullScreen {
            restoreFrameAfterTemporaryDesktopFullScreen = SidebarWindowPreference.toggledFrame(
                from: frame, visible: visible, in: screen)
        } else if let frame = nativeFullScreenSnapshot?.frame {
            nativeFullScreenSnapshot?.frame = SidebarWindowPreference.toggledFrame(from: frame, visible: visible, in: screen)
        }
    }

    func restoreDesktopFullScreen() {
        guard let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        // Older sessions captured visibleFrame itself. Restore a usable exit frame in that case.
        restoreFrameAfterTemporaryDesktopFullScreen = frame.isApproximatelyEqual(to: visible)
            ? (fallbackFrameForTemporaryDesktopFullScreen ?? frame) : frame
        setFrame(visible, display: true)
    }

    func toggleTemporaryDesktopFullScreen() {
        guard !isNativeFullScreenTransitionActive, !styleMask.contains(.fullScreen) else { return }
        guard let visibleFrame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let transition = Self.temporaryDesktopFullScreenTransition(
            currentFrame: frame,
            visibleFrame: visibleFrame,
            restoreFrame: restoreFrameAfterTemporaryDesktopFullScreen,
            fallbackFrame: fallbackFrameForTemporaryDesktopFullScreen
        )
        if transition.nextRestoreFrame != nil {
            onWillEnterTemporaryDesktopFullScreen?(frame)
        }
        restoreFrameAfterTemporaryDesktopFullScreen = transition.nextRestoreFrame
        setFrame(transition.nextFrame, display: true, animate: true)
    }

    static func temporaryDesktopFullScreenTransition(
        currentFrame: NSRect,
        visibleFrame: NSRect,
        restoreFrame: NSRect?,
        fallbackFrame: NSRect?
    ) -> (nextFrame: NSRect, nextRestoreFrame: NSRect?) {
        if let restoreFrame {
            return (restoreFrame, nil)
        }
        if currentFrame.isApproximatelyEqual(to: visibleFrame), let fallbackFrame {
            return (fallbackFrame, nil)
        }
        return (visibleFrame, currentFrame)
    }

    static func temporaryDesktopFullScreenFallbackFrame(
        suitableFrame: NSRect,
        fixedRestoreFrame: NSRect?
    ) -> NSRect {
        fixedRestoreFrame ?? suitableFrame
    }

    func isTitleBarPoint(_ point: NSPoint) -> Bool {
        Self.isTitleBarPoint(
            point,
            contentLayoutRect: contentLayoutRect,
            styleMask: styleMask
        )
    }

    static func isTitleBarPoint(
        _ point: NSPoint,
        contentLayoutRect: NSRect,
        styleMask: NSWindow.StyleMask
    ) -> Bool {
        styleMask.contains(.titled) && !contentLayoutRect.contains(point)
    }

    private func isTitleBarEvent(_ event: NSEvent) -> Bool {
        isTitleBarPoint(event.locationInWindow)
    }
}

@MainActor
final class WindowManager {
    typealias AuthorizationRestorationScheduler = @MainActor (@escaping @MainActor @Sendable () -> Void) -> Void
    typealias ScreenGeometry = (visibleFrame: NSRect, backingScale: CGFloat)

    let updateChecker: UpdateChecker?
    var onViewerClosed: (() -> Void)?
    var pasteTask: Task<Void, Never>?
    private var updateRestoreCompletion: (() -> Void)?
    private var updateRestoreObserver: AnyCancellable?
    private var updateViewerRestoreURL: URL?
    private(set) var currentWindow: NSWindow?
    private(set) var currentViewModel: ImageViewerViewModel?
    private(set) var folderOverview: FolderOverviewWindowController?
    private var pendingOpenURL: URL?
    private var isConfirmingReplacement = false
    private var sheetObserver: AnyCancellable?
    private var initialImageObserver: AnyCancellable?
    private var initialImageFailureObserver: AnyCancellable?
    private var automaticImageObserver: AnyCancellable?
    private var automaticVideoObserver: AnyCancellable?
    private let sidebarPreference: SidebarWindowPreference
    private var frameBeforeVideo: NSRect?
    private var sizingNavigationObserver: AnyCancellable?
    private var automaticSizePreferenceObserver: AnyCancellable?
    private var automaticDisplayModeObserver: AnyCancellable?
    private var fileAccessObserver: AnyCancellable?
    private var applicationActivationObserver: AnyCancellable?
    private let loadingMode: ImageLoadingMode
    private let screenGeometryOverride: ScreenGeometry?
    private var pendingZoomSave: Task<Void, Never>?
    private var titleObserver: AnyCancellable?
    private var appearanceObserver: AnyCancellable?
    private var keyEventMonitor: Any?
    private let finderOrderProvider: (any FinderFolderOrderProviding)?
    private let deletionConfirmation = ImageDeletionConfirmation()
    private var automaticSizingPausedByUser = false
    private var hasPresentedInitialMedia = false
    private var automaticResizeRevision = 0
    private var isApplyingAutomaticFrame = false
    private var authorizationRestoreRevision = 0
    private let authorizationRestorationScheduler: AuthorizationRestorationScheduler
    private lazy var authorizationFocusRecovery = ViewerAuthorizationFocusRecovery { [weak self] window in
        self?.restoreViewerAfterAuthorization(window)
    }

    #if DEBUG
    func debugAuthorizationApplicationActivated(_ bundleIdentifier: String) {
        authorizationFocusRecovery.applicationActivated(bundleIdentifier: bundleIdentifier)
    }

    func debugRestoreViewerAfterFolderConsent(_ window: NSWindow) {
        authorizationFocusRecovery.setFileAccessPending(true, for: window)
        authorizationFocusRecovery.applicationActivated(bundleIdentifier: "com.apple.UserNotificationCenter")
        authorizationFocusRecovery.setFileAccessPending(false, for: window)
    }
    #endif

    init(
        updateChecker: UpdateChecker? = UpdateChecker(bundleInfo: Bundle.main.infoDictionary ?? [:]),
        finderOrderProvider: (any FinderFolderOrderProviding)? = nil,
        loadingMode: ImageLoadingMode = .background,
        screenGeometryOverride: ScreenGeometry? = nil,
        sidebarDefaults: UserDefaults = .standard,
        authorizationRestorationScheduler: @escaping AuthorizationRestorationScheduler = { restore in
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { restore() }
        }
    ) {
        self.updateChecker = updateChecker
        self.loadingMode = loadingMode
        self.screenGeometryOverride = screenGeometryOverride
        self.sidebarPreference = SidebarWindowPreference(defaults: sidebarDefaults)
        self.finderOrderProvider = finderOrderProvider
        self.authorizationRestorationScheduler = authorizationRestorationScheduler
        applicationActivationObserver = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.authorizationFocusRecovery.applicationActivated(bundleIdentifier: application.bundleIdentifier)
            }
    }

    func ownsWindow(_ window: NSWindow) -> Bool {
        currentWindow === window || folderOverview?.window === window
    }

    private func setSidebarVisible(_ visible: Bool) {
        guard let model = currentViewModel, let window = currentWindow as? ViewerWindow else { return }
        sidebarPreference.isSidebarVisible = visible
        guard model.isOverviewSidebarVisible != visible else { return }
        let normal = !window.isNativeFullScreenTransitionActive && !window.styleMask.contains(.fullScreen)
            && !window.isTemporaryDesktopFullScreenActive
        let currentFrame = window.frame
        let screen = screenGeometry(for: window)?.visibleFrame
        if let previous = frameBeforeVideo, let screen {
            frameBeforeVideo = SidebarWindowPreference.toggledFrame(from: previous, visible: visible, in: screen)
        }
        // Keep SwiftUI's sidebar layout in sync with the immediate AppKit resize.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            model.isOverviewSidebarVisible = visible
        }
        guard let screen else { return }
        guard normal else {
            window.updateRestoreFrameForSidebar(visible: visible, in: screen)
            return
        }
        let target = SidebarWindowPreference.toggledFrame(from: currentFrame, visible: visible, in: screen)
        // Release the old layout's size constraints before applying the anchored frame.
        applyFixedWindowState(false, to: window)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            window.contentView?.layoutSubtreeIfNeeded()
            window.setFrame(target, display: false, animate: false)
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        applyFixedWindowState(WindowFramePreference.isFixedEnabled(), to: window)
        saveWindowFrame(window)
    }

    func toggleFolderOverview() {
        guard let model = currentViewModel else { return }
        if model.isOverviewSidebarVisible {
            setSidebarVisible(false)
        } else if let folderOverview, folderOverview.window.isVisible, !folderOverview.window.isMiniaturized {
            folderOverview.dismiss()
        } else {
            showFolderOverview(model.overviewMode)
        }
    }

    func showFolderOverview(_ mode: ImageViewerViewModel.OverviewMode = .window) {
        guard let model = currentViewModel, model.canShowFolderOverview,
              let viewer = currentWindow, viewer.attachedSheet == nil else { return }
        model.overviewMode = mode
        sidebarPreference.prefersSidebar = mode == .sidebar
        if mode == .sidebar {
            folderOverview?.dismiss(restoreViewerFocus: false)
            setSidebarVisible(true)
            viewer.makeKeyAndOrderFront(nil)
            return
        }
        setSidebarVisible(false)
        if let folderOverview {
            folderOverview.show()
            return
        }
        let overview = FolderOverviewWindowController(model: model, viewer: viewer) { [weak self] in
            self?.showFolderOverview(.sidebar)
        }
        overview.onClose = { [weak self] in self?.folderOverview = nil }
        folderOverview = overview
        overview.show()
    }

    var hasOpenViewer: Bool {
        currentWindow != nil
    }

    func captureUpdateViewer() -> UpdateSession.Viewer? {
        guard let window = currentWindow, let model = currentViewModel, model.currentURL.isFileURL else { return nil }
        return UpdateSession.Viewer(url: model.currentURL, frame: (window as? ViewerWindow)?.persistableFrame ?? window.frame,
            zoom: model.zoomScale, pan: model.panOffset, rotation: model.rotationDegrees,
            fullScreen: window.styleMask.contains(.fullScreen),
            desktopFullScreen: (window as? ViewerWindow)?.isTemporaryDesktopFullScreenActive == true,
            minimized: window.isMiniaturized,
            overviewLayout: model.overviewMode == .window ? .window :
                (model.isOverviewSidebarVisible ? .sidebarExpanded : .sidebarCollapsed))
    }

    func restoreUpdateViewer(_ state: UpdateSession.Viewer, completion: @escaping @MainActor () -> Void = {}) {
        let restoreURL = state.url.standardizedFileURL
        updateViewerRestoreURL = restoreURL
        openViewer(url: state.url, initialImage: nil, presentsWindow: false, restoring: state.overviewLayout)
        guard let window = currentWindow, let model = currentViewModel else {
            updateViewerRestoreURL = nil
            completion()
            return
        }
        updateRestoreCompletion = completion
        initialImageObserver = nil
        if let viewer = window as? ViewerWindow, WindowFramePreference.isFixedEnabled() {
            viewer.hasTemporaryFixedPosition = !state.frame.isApproximatelyEqual(to: viewer.frame)
        }
        window.setFrame(state.frame, display: true)
        let restore: @MainActor @Sendable () -> Void = { [weak self, weak window, weak model] in
            guard let self, let window, let model, self.currentWindow === window,
                  self.updateViewerRestoreURL == restoreURL else { return }
            defer {
                self.updateViewerRestoreURL = nil
                self.updateRestoreObserver = nil
                self.finishUpdateRestore()
            }
            guard model.currentURL == restoreURL else { return }
            window.setFrame(state.frame, display: true)
            model.zoomScale = state.zoom
            model.panOffset = state.pan
            model.rotationDegrees = state.rotation
            window.makeKeyAndOrderFront(nil)
            if state.desktopFullScreen { (window as? ViewerWindow)?.restoreDesktopFullScreen() }
            if state.fullScreen { window.toggleFullScreen(nil) }
            if state.minimized { window.miniaturize(nil) }
        }
        if model.image != nil {
            DispatchQueue.main.async(execute: restore)
        } else {
            updateRestoreObserver = model.$isImageLoading.filter { !$0 }.first().sink { _ in
                DispatchQueue.main.async(execute: restore)
            }
        }
    }

    private func finishUpdateRestore() {
        let completion = updateRestoreCompletion
        updateRestoreCompletion = nil
        completion?()
    }

    func openInExistingViewer(for url: URL) {
        pasteTask?.cancel()
        guard let window = currentWindow, let viewModel = currentViewModel else {
            openViewer(for: url)
            return
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        bringViewerToFront(window)
        // Keep only the latest request while an export/deletion/confirmation sheet is open.
        pendingOpenURL = url
        guard window.attachedSheet == nil, !isConfirmingReplacement else { return }
        pendingOpenURL = nil
        if url.standardizedFileURL == viewModel.currentURL, viewModel.image != nil, !viewModel.isFolderEmpty {
            viewModel.openImage(url)
            return
        }
        guard viewModel.isScreenshotEditing else {
            viewModel.openImage(url)
            return
        }
        isConfirmingReplacement = true
        let alert = NSAlert()
        alert.messageText = L10n.text("放弃当前编辑并打开新图片？")
        alert.informativeText = L10n.text("当前截图和标注中尚未保存的内容将丢失。")
        alert.addButton(withTitle: L10n.text("放弃并打开"))
        alert.addButton(withTitle: L10n.text("取消"))
        LanguageSettings.bind(alert) {
            $0.messageText = L10n.text("放弃当前编辑并打开新图片？")
            $0.informativeText = L10n.text("当前截图和标注中尚未保存的内容将丢失。")
            $0.buttons[0].title = L10n.text("放弃并打开")
            $0.buttons[1].title = L10n.text("取消")
        }
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self, weak viewModel] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn { viewModel?.openImage(url) }
            self.isConfirmingReplacement = false
            self.resumePendingOpen()
        }
    }

    private func resumePendingOpen() {
        // Sheets finish detaching after their completion callback.
        DispatchQueue.main.async { [weak self] in
            guard let self, let url = self.pendingOpenURL else { return }
            self.openInExistingViewer(for: url)
        }
    }

    func openViewer(for url: URL, presentsWindow: Bool = true, cascadingAfter frames: [NSRect] = []) {
        openViewer(url: url, initialImage: nil, presentsWindow: presentsWindow, cascadingAfter: frames)
    }

    func openViewer(from clipboard: ClipboardImage, cascadingAfter frames: [NSRect] = []) {
        openViewer(url: clipboard.url, initialImage: clipboard.photo, presentsWindow: true, cascadingAfter: frames)
    }

    private func openViewer(url: URL, initialImage: LoadedImage?, presentsWindow: Bool,
                            restoring layout: UpdateSession.Viewer.OverviewLayout? = nil,
                            cascadingAfter frames: [NSRect] = []) {
        guard currentWindow == nil else { return }

        let viewModel = ImageViewerViewModel(
            loadingMode: loadingMode,
            imageURL: url,
            initialImage: initialImage,
            finderOrderProvider: finderOrderProvider ?? FinderFolderOrderProvider(
                onAuthorizationPromptWillBegin: { [weak self] in
                    guard let self else { return }
                    self.authorizationFocusRecovery.begin(for: self.currentWindow)
                },
                onAuthorizationPromptFinished: { [weak self] in
                    self?.authorizationFocusRecovery.finish()
                }
            )
        )
        let deferInitialPresentation = viewModel.image == nil &&
            AutomaticWindowSizePreference.isEnabled() && !WindowFramePreference.isFixedEnabled()
        let titleBarVisible = ViewerTitleBarPreference.isVisible()
        let styleMask = ViewerTitleBarPreference.styleMask(titleBarVisible: titleBarVisible)
        // Restore each window independently without changing the next normal open.
        let prefersSidebar = layout.map { $0 != .window } ?? sidebarPreference.prefersSidebar
        viewModel.overviewMode = prefersSidebar ? .sidebar : .window
        let expanded = layout.map { $0 == .sidebarExpanded } ??
            (sidebarPreference.isSidebarVisible && url.isFileURL && FolderImageNavigator.isBrowsableMedia(url))
        viewModel.isOverviewSidebarVisible = prefersSidebar && expanded
        let initialContentFrame = initialWindowContentFrame(for: viewModel.image, styleMask: styleMask,
                                                           sidebar: viewModel.isOverviewSidebarVisible)
        let suitableWindowFrame = NSWindow.frameRect(forContentRect: initialContentFrame, styleMask: styleMask)
        let preferredFrame = self.initialWindowFrame(contentFrame: initialContentFrame, styleMask: styleMask,
                                                sidebar: viewModel.isOverviewSidebarVisible)
        let fixed = WindowFramePreference.isFixedEnabled()
        let cascadeScreen = screenGeometryOverride?.visibleFrame ?? NSScreen.screens.first {
            $0.visibleFrame.contains(NSPoint(x: preferredFrame.midX, y: preferredFrame.midY))
        }?.visibleFrame ?? NSScreen.main?.visibleFrame
        let initialWindowFrame = cascadeScreen.map {
            WindowPlacement.cascaded(preferredFrame, after: frames, in: $0, fixed: fixed)
        } ?? preferredFrame
        let fixedRestoreFrame = temporaryDesktopFullScreenRestoreFrame(fitting: initialWindowFrame)
        let initialContentRect = NSWindow.contentRect(forFrameRect: initialWindowFrame, styleMask: styleMask)
        let window = ViewerWindow(
            contentRect: initialContentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        // The manager owns the viewer until windowWillClose. Leave teardown to ARC.
        window.isReleasedWhenClosed = false
        window.viewerModel = viewModel
        let pinningController = WindowPinningController(window: window)
        window.pinningController = pinningController
        let rootView = ImageViewerView(
            viewModel: viewModel,
            pinningController: pinningController,
            updateChecker: updateChecker,
            onTitleBarVisibilityChanged: { [weak self, weak window, weak viewModel] visible in
                guard let self, let window else { return }
                self.applyTitleBarVisibility(visible, to: window)
                if let viewModel {
                    window.updateImageTitle(from: viewModel, titleBarVisible: visible)
                }
            },
            onFixedWindowChanged: { [weak self, weak window] fixed in
                guard let self, let window else { return }
                if fixed { self.frameBeforeVideo = nil }
                self.applyFixedWindowState(fixed, to: window)
                if !fixed {
                    window.hasTemporaryFixedPosition = false
                    self.automaticSizingPausedByUser = false
                    self.resizeWindowToCurrentMedia(window)
                }
            },
            onRequestDeletion: { [weak self, weak window, weak viewModel] in
                guard let self, let window, let viewModel else { return }
                self.deletionConfirmation.requestDeletion(for: viewModel, in: window)
            },
            onToggleFullScreen: { [weak window, weak viewModel] in
                guard let window, let viewModel,
                      !viewModel.slideshow.isFullScreenTransitioning else { return }
                viewModel.slideshow.beginFullScreenTransition()
                window.toggleFullScreen(nil)
            },
            onCloseViewer: { [weak window] in window?.close() },
            onShowFolderOverview: { [weak self] in self?.toggleFolderOverview() },
            onChooseOverviewMode: { [weak self] in self?.showFolderOverview($0) }
        )
        let hostingController = NSHostingController(rootView: rootView)

        currentWindow = window
        currentViewModel = viewModel
        // Navigation and session restoration set their own rotation and frame.
        viewModel.onUserRotation = { [weak window, weak viewModel] rotation in
            guard let window, let canvas = window.resizeCanvas, canvas.window === window,
                  canvas.image === viewModel?.image else { return }
            canvas.resizeWindowForRotation(to: rotation)
        }
        automaticSizingPausedByUser = false
        hasPresentedInitialMedia = false
        sheetObserver = NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification, object: window)
            .sink { [weak self] _ in self?.resumePendingOpen() }
        appearanceObserver = ViewerPreferences.shared.$snapshot.map(\.theme).removeDuplicates()
            .sink { [weak window] theme in window?.appearance = theme.appearance }
        window.collectionBehavior = [.fullScreenPrimary, .fullScreenAllowsTiling]
        let updateTitle = { [weak window, weak viewModel] in
            guard let window, let viewModel else { return }
            window.updateImageTitle(from: viewModel, titleBarVisible: ViewerTitleBarPreference.isVisible())
        }
        titleObserver = viewModel.$currentURL
            .combineLatest(viewModel.$displayScale, viewModel.$image)
            .receive(on: RunLoop.main)
            .sink { _, _, _ in updateTitle() }
        window.isMovableByWindowBackground = false
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        if let appearance = ViewerTheme.current().appearance {
            window.appearance = appearance
        }
        window.fallbackFrameForTemporaryDesktopFullScreen = ViewerWindow.temporaryDesktopFullScreenFallbackFrame(
            suitableFrame: suitableWindowFrame,
            fixedRestoreFrame: fixedRestoreFrame
        )
        window.hasTemporaryFixedPosition = fixed && initialWindowFrame != preferredFrame
        window.onWillEnterTemporaryDesktopFullScreen = { [weak window] frame in
            if let window, WindowFramePreference.isFixedEnabled(), !window.hasTemporaryFixedPosition {
                WindowFramePreference.saveTemporaryDesktopFullScreenRestoreFrame(
                    SidebarWindowPreference.viewerFrame(frame, excluding: window.viewerSidebarExtent))
            }
        }
        window.hasShadow = titleBarVisible
        window.contentViewController = hostingController
        window.setFrame(initialWindowFrame, display: false)
        LanguageSettings.bind(window) { _ in updateTitle() }
        applyFixedWindowState(WindowFramePreference.isFixedEnabled(), to: window)
        automaticSizePreferenceObserver = ViewerPreferences.shared.$snapshot
            .map(\.automaticWindowSizeEnabled).removeDuplicates().dropFirst()
            .sink { [weak self, weak window] enabled in
                guard let self, let window else { return }
                if enabled, self.currentViewModel?.image != nil {
                    self.automaticSizingPausedByUser = false
                    self.resizeWindowToCurrentMedia(window)
                }
            }
        automaticDisplayModeObserver = ViewerPreferences.shared.$snapshot
            .map(\.imageDisplayMode).removeDuplicates().dropFirst()
            .sink { [weak self, weak window] _ in
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, self.currentWindow === window,
                          self.currentViewModel?.image != nil else { return }
                    self.automaticSizingPausedByUser = false
                    self.resizeWindowToCurrentMedia(window)
                }
            }
        // A manual frame belongs to one file. Reloads of that file should keep it.
        sizingNavigationObserver = viewModel.$currentURL.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.automaticSizingPausedByUser = false }
        // The player reports the display orientation after loading the track. Cancel
        // the previous item's observation even when navigation lands on a photo.
        // Ignore the restored item's delayed presentationSize, even after restoration completes.
        automaticVideoObserver = viewModel.$video
            .map { [weak self] playback -> AnyPublisher<CGSize, Never> in
                guard let item = playback?.player.currentItem, self?.updateViewerRestoreURL == nil else { return Empty().eraseToAnyPublisher() }
                return item.publisher(for: \.presentationSize)
                    .filter { $0.width > 0 && $0.height > 0 }
                    .first()
                    .receive(on: DispatchQueue.main)
                    .eraseToAnyPublisher()
            }
            .switchToLatest()
            .sink { [weak self, weak window] _ in
                guard let self, let window, self.currentWindow === window,
                      self.currentViewModel?.video != nil else { return }
                let opening = !self.hasPresentedInitialMedia && window.frame == initialWindowFrame
                self.hasPresentedInitialMedia = true
                self.resizeWindowToCurrentMedia(window, cascadingAfter: opening ? window.updatedCascadeFrames(frames) : [])
            }
        automaticImageObserver = viewModel.$image.compactMap { $0 }
            .sink { [weak self, weak window, weak viewModel] image in
                let shouldAnimate = self?.hasPresentedInitialMedia == true
                self?.hasPresentedInitialMedia = true
                // The queued restore can finish before the background image's resize runs.
                if let restoreURL = self?.updateViewerRestoreURL, viewModel?.currentURL == restoreURL { return }
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, self.currentWindow === window else { return }
                    if self.currentViewModel?.image === image {
                        let opening = !shouldAnimate && window.frame == initialWindowFrame
                        self.resizeWindowToCurrentMedia(window, animate: shouldAnimate,
                                                        cascadingAfter: opening ? window.updatedCascadeFrames(frames) : [])
                    }
                    if deferInitialPresentation && !window.isVisible {
                        if presentsWindow { self.bringViewerToFront(window) }
                    }
                }
            }
        window.awaitingPresentation = deferInitialPresentation && presentsWindow
        if deferInitialPresentation {
            initialImageFailureObserver = viewModel.$image.dropFirst()
                .filter { $0 == nil }.first()
                .sink { [weak self, weak window] _ in
                    DispatchQueue.main.async { [weak self, weak window] in
                        guard let self, let window, self.currentWindow === window,
                              !window.isVisible else { return }
                        if presentsWindow { self.bringViewerToFront(window) }
                    }
                }
        } else {
            if presentsWindow { bringViewerToFront(window) }
        }
        fileAccessObserver = viewModel.$isImageLoading.combineLatest(viewModel.$isNavigationOrderReady)
            .map { loading, ready in loading || !ready }
            .removeDuplicates()
            .sink { [weak self, weak window] pending in
                self?.authorizationFocusRecovery.setFileAccessPending(pending, for: window)
            }
        applyWindowShape(to: window, titleBarVisible: titleBarVisible)
        installKeyboardMonitor(for: viewModel)

        if viewModel.image == nil {
            initialImageObserver = viewModel.$image.compactMap { $0 }.first()
                .sink { [weak self, weak window] image in
                    DispatchQueue.main.async { [weak self, weak window] in
                        guard let self, let window, self.currentWindow === window,
                              self.currentViewModel?.image === image,
                              window.frame == initialWindowFrame,
                              !AutomaticWindowSizePreference.isEnabled(),
                              !WindowFramePreference.isFixedEnabled(),
                              !window.styleMask.contains(.fullScreen) else { return }
                        let frame = self.initialWindowContentFrame(for: image, styleMask: window.styleMask, sidebar: window.viewerSidebarExtent > 0)
                        let preferred = self.initialWindowFrame(contentFrame: frame, styleMask: window.styleMask, sidebar: window.viewerSidebarExtent > 0)
                        let sized = cascadeScreen.map {
                            WindowPlacement.cascaded(preferred, after: window.updatedCascadeFrames(frames), in: $0)
                        } ?? preferred
                        window.setFrame(sized, display: true)
                        window.fallbackFrameForTemporaryDesktopFullScreen = sized
                    }
                }
        }

        let delegate = WindowDelegate(
            onFrameChanged: { [weak self, weak window] in
                guard let self, let window else { return }
                guard window.viewerModel?.isOverviewSidebarVisible != true,
                      window.resizeCanvas?.isApplyingContinuousZoom == true, let frame = window.persistableFrame else {
                    self.saveWindowFrame(window)
                    return
                }
                // A centered resize can send both move and resize notifications.
                self.pendingZoomSave?.cancel()
                self.pendingZoomSave = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                    guard let self, !Task.isCancelled else { return }
                    self.pendingZoomSave = nil
                    WindowFramePreference.save(frame)
                    updateTitle()
                }
            },
            onUserFrameChanged: { [weak self, weak window] in
                guard let self, let window, !self.isApplyingAutomaticFrame,
                      self.updateViewerRestoreURL == nil,
                      !window.isNativeFullScreenTransitionActive,
                      self.currentViewModel?.slideshow.isFullScreenTransitioning != true,
                      !window.styleMask.contains(.fullScreen),
                      !WindowFramePreference.isFixedEnabled(),
                      self.currentViewModel?.video != nil || AutomaticWindowSizePreference.isEnabled() else { return }
                self.automaticSizingPausedByUser = true
            },
            onWindowResized: { [weak self, weak window] in
                // Display scale changes already refresh the title during zoom.
                guard window?.resizeCanvas?.isApplyingContinuousZoom != true else { return }
                updateTitle()
                guard let self, let window, !self.isApplyingAutomaticFrame,
                      self.updateViewerRestoreURL == nil,
                      !window.isNativeFullScreenTransitionActive,
                      self.currentViewModel?.slideshow.isFullScreenTransitioning != true,
                      NSApp.currentEvent?.type == .leftMouseDragged,
                      !window.styleMask.contains(.fullScreen),
                      !WindowFramePreference.isFixedEnabled(),
                      self.currentViewModel?.video != nil || AutomaticWindowSizePreference.isEnabled() else { return }
                self.automaticSizingPausedByUser = true
            },
            onWindowMoved: { [weak self, weak window] in
                guard let self, let window, !self.isApplyingAutomaticFrame,
                      self.updateViewerRestoreURL == nil,
                      !window.isNativeFullScreenTransitionActive,
                      self.currentViewModel?.slideshow.isFullScreenTransitioning != true,
                      !window.styleMask.contains(.fullScreen),
                      !WindowFramePreference.isFixedEnabled(),
                      self.currentViewModel?.video != nil || AutomaticWindowSizePreference.isEnabled() else { return }
                self.automaticSizingPausedByUser = true
            },
            onClose: { [weak self, weak window, weak viewModel] in
                self?.folderOverview?.dismiss(restoreViewerFocus: false)
                self?.folderOverview = nil
                viewModel?.slideshow.stop()
                if let self, let window {
                    self.saveWindowFrame(window)
                }
                self?.updateRestoreObserver = nil
                self?.updateViewerRestoreURL = nil
                self?.initialImageObserver = nil
                self?.initialImageFailureObserver = nil
                self?.automaticImageObserver = nil
                self?.automaticVideoObserver = nil
                self?.frameBeforeVideo = nil
                self?.sizingNavigationObserver = nil
                self?.automaticSizePreferenceObserver = nil
                self?.automaticDisplayModeObserver = nil
                self?.fileAccessObserver = nil
                self?.authorizationFocusRecovery.setFileAccessPending(false, for: nil)
                self?.titleObserver = nil
                self?.appearanceObserver = nil
                if let monitor = self?.keyEventMonitor {
                    NSEvent.removeMonitor(monitor)
                    self?.keyEventMonitor = nil
                }
                self?.currentWindow = nil
                self?.pasteTask?.cancel()
                self?.pasteTask = nil
                self?.currentViewModel?.closeViewer()
                self?.currentViewModel = nil
                self?.sheetObserver = nil
                self?.pendingOpenURL = nil
                self?.isConfirmingReplacement = false
                self?.automaticSizingPausedByUser = false
                self?.hasPresentedInitialMedia = false
                self?.automaticResizeRevision += 1
                self?.isApplyingAutomaticFrame = false
                self?.finishUpdateRestore()
                self?.onViewerClosed?()
            },
            onExitFullScreen: { [weak self, weak window] in
                guard let self, let window else { return }
                self.restoreStyleMaskAfterFullScreen(to: window)
                updateTitle()
                // Navigation in full screen defers sizing until the normal frame is restored.
                self.resizeWindowToCurrentMedia(window)
            },
            onFailToEnterFullScreen: { [weak window] in
                window?.restoreStyleMaskAfterFailedFullScreenEntry()
                updateTitle()
            },
            slideshow: viewModel.slideshow
        )
        window.delegate = delegate
        objc_setAssociatedObject(window, &Self.delegateAssociationKey, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func initialWindowContentFrame(for image: NSImage?, styleMask: NSWindow.StyleMask, sidebar: Bool) -> NSRect {
        let extent = sidebar ? SidebarWindowPreference.sidebarExtent : 0
        var frame = initialMediaFrame(for: image, styleMask: styleMask, reserving: extent)
        frame.size.width += extent
        return frame
    }

    private func initialMediaFrame(for image: NSImage?, styleMask: NSWindow.StyleMask, reserving extent: CGFloat) -> NSRect {
        guard let screen = screenGeometry(for: nil) else {
            return NSRect(x: 0, y: 0, width: 1000, height: 760)
        }

        var availableContentFrame = NSWindow.contentRect(forFrameRect: screen.visibleFrame, styleMask: styleMask)
        availableContentFrame.size.width = max(1, availableContentFrame.width - extent)
        if AutomaticWindowSizePreference.isEnabled(), !WindowFramePreference.isFixedEnabled(),
           let image, let imageSize = ImageExporter.pixelSize(of: image),
           let frame = WindowPlacement.automaticFrame(for: imageSize, in: availableContentFrame,
                                                     backingScale: screen.backingScale,
                                                     displayMode: ImageDisplayPreference.mode(),
                                                     proportionalMinimum: proportionalMinimum(for: styleMask)) {
            return frame
        }
        return WindowPlacement.frame(for: image.flatMap { ImageExporter.pixelSize(of: $0) },
                                     in: availableContentFrame, backingScale: screen.backingScale)
    }

    private func screenGeometry(for window: NSWindow?) -> ScreenGeometry? {
        if let screenGeometryOverride { return screenGeometryOverride }
        guard let screen = window?.screen ?? NSScreen.main else { return nil }
        return (screen.visibleFrame, screen.backingScaleFactor)
    }

    private func resizeWindowToCurrentMedia(_ window: NSWindow, animate: Bool = true,
                                            cascadingAfter frames: [NSRect] = []) {
        guard !WindowFramePreference.isFixedEnabled(), !automaticSizingPausedByUser,
              updateViewerRestoreURL == nil,
              (window as? ViewerWindow)?.isNativeFullScreenTransitionActive != true,
              !window.styleMask.contains(.fullScreen), window.attachedSheet == nil,
              (window as? ViewerWindow)?.isTemporaryDesktopFullScreenActive != true,
              currentViewModel?.isScreenshotEditing != true,
              let screen = screenGeometry(for: window),
              let model = currentViewModel else { return }
        var available = window.contentRect(forFrameRect: screen.visibleFrame)
        available.size.width = max(1, available.width - window.viewerSidebarExtent)
        let targetContent: NSSize
        if let item = model.video?.player.currentItem {
            guard let size = WindowPlacement.videoContentSize(for: item.presentationSize, in: available.size) else { return }
            if frameBeforeVideo == nil { frameBeforeVideo = window.frame }
            targetContent = size
        } else if let image = model.image, let pixels = model.imagePixelSize ?? ImageExporter.pixelSize(of: image) {
            let priorFrame = frameBeforeVideo
            frameBeforeVideo = nil
            guard AutomaticWindowSizePreference.isEnabled() else {
                if let priorFrame {
                    applyAutomaticFrame(priorFrame, to: window, in: screen.visibleFrame, animate: animate)
                }
                return
            }
            let orientedSize = model.rotationDegrees % 180 == 0 ? pixels : NSSize(width: pixels.height, height: pixels.width)
            let minimum = proportionalMinimum(for: window.styleMask)
            let mode = model.displayMode
            guard let contentFrame = WindowPlacement.automaticFrame(for: orientedSize, in: available,
                backingScale: screen.backingScale, displayMode: mode, proportionalMinimum: minimum) else { return }
            targetContent = contentFrame.size
            if minimum != nil, mode != .fitWindow {
                // Equal-sized windows may still need a different scale for the new image.
                let geometry = ImageDisplayGeometry(imageSize: orientedSize, viewportSize: targetContent,
                    zoomScale: 1, panOffset: .zero, backingScaleFactor: window.backingScaleFactor, displayMode: mode)
                let fit = min(targetContent.width / orientedSize.width, targetContent.height / orientedSize.height)
                let zoom = min(1, fit / geometry.fitScale)
                if model.zoomScale != zoom { model.zoomScale = zoom }
                if model.panOffset != .zero { model.panOffset = .zero }
            }
        } else {
            return
        }
        var targetSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: targetContent)).size
        targetSize.width += window.viewerSidebarExtent
        let centered = NSRect(x: window.frame.midX - targetSize.width / 2,
                              y: window.frame.midY - targetSize.height / 2,
                              width: targetSize.width, height: targetSize.height)
        applyAutomaticFrame(centered, to: window, in: screen.visibleFrame, animate: animate, cascadingAfter: frames)
    }

    private func applyAutomaticFrame(_ frame: NSRect, to window: NSWindow, in visibleFrame: NSRect, animate: Bool,
                                     cascadingAfter frames: [NSRect] = []) {
        let fitted = WindowResizeGeometry.clamped(frame, to: visibleFrame, minimumSize: window.viewerMinimumSize)
        let target = WindowPlacement.cascaded(fitted, after: frames, in: visibleFrame)
        guard !window.frame.isApproximatelyEqual(to: target) else { return }
        automaticResizeRevision += 1
        let revision = automaticResizeRevision
        isApplyingAutomaticFrame = true
        let shouldAnimate = animate && AutomaticWindowResizeAnimationPreference.isEnabled() &&
            window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let viewerWindow = window as? ViewerWindow
        viewerWindow?.automaticImageResizeTarget = shouldAnimate ? target : nil
        window.setFrame(target, display: true, animate: shouldAnimate)
        viewerWindow?.fallbackFrameForTemporaryDesktopFullScreen = target
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self, weak viewerWindow] in
            guard let self, self.automaticResizeRevision == revision else { return }
            self.isApplyingAutomaticFrame = false
            viewerWindow?.automaticImageResizeTarget = nil
        }
    }

    private func proportionalMinimum(for styleMask: NSWindow.StyleMask) -> NSSize? {
        guard WindowFollowsZoomPreference.isEnabled() else { return nil }
        return NSWindow.contentRect(forFrameRect: NSRect(origin: .zero,
            size: WindowPlacement.minimumWindowSize), styleMask: styleMask).size
    }

    func captureFixedWindowFrame() {
        guard let window = currentWindow as? ViewerWindow,
              let frame = window.persistableFrame else { return }
        WindowFramePreference.saveFixedFrame(SidebarWindowPreference.viewerFrame(frame, excluding: window.viewerSidebarExtent))
    }

    private func initialWindowFrame(contentFrame: NSRect, styleMask: NSWindow.StyleMask, sidebar: Bool) -> NSRect {
        let defaultFrame = NSWindow.frameRect(forContentRect: contentFrame, styleMask: styleMask)
        guard let screen = screenGeometry(for: nil) else { return defaultFrame }
        if let fixedFrame = WindowFramePreference.fixedFrame(
            fitting: screen.visibleFrame,
            minimumSize: WindowPlacement.minimumWindowSize
        ) {
            return sidebar ? SidebarWindowPreference.toggledFrame(from: fixedFrame, visible: true, in: screen.visibleFrame) : fixedFrame
        }
        return defaultFrame
    }

    private func temporaryDesktopFullScreenRestoreFrame(fitting fallbackScreenFrame: NSRect) -> NSRect? {
        let screenFrame = NSScreen.main?.visibleFrame ?? fallbackScreenFrame
        return WindowFramePreference.temporaryDesktopFullScreenRestoreFrame(
            fitting: screenFrame,
            minimumSize: WindowPlacement.minimumWindowSize
        )
    }

    private func saveWindowFrame(_ window: ViewerWindow) {
        pendingZoomSave?.cancel()
        pendingZoomSave = nil
        guard !window.hasTemporaryFixedPosition, let current = window.persistableFrame else { return }
        if window.viewerSidebarExtent > 0 && (window.isTemporaryDesktopFullScreenActive || window.isNativeFullScreenTransitionActive) { return }
        let frame = SidebarWindowPreference.viewerFrame(current, excluding: window.viewerSidebarExtent)
        WindowFramePreference.save(frame)
        if WindowFramePreference.isFixedEnabled() {
            WindowFramePreference.saveFixedFrame(frame)
        }
    }

    private static var delegateAssociationKey: UInt8 = 0

    private func restoreViewerAfterAuthorization(_ window: NSWindow) {
        authorizationRestoreRevision += 1
        let revision = authorizationRestoreRevision
        let focusRevision = authorizationFocusRecovery.restorationRevision
        // A file read resumes before the permission dismissal animation and
        // initial image/window sizing finish. Give both time to settle, then
        // restore only if the system has not already returned focus itself.
        authorizationRestorationScheduler { [weak self, weak window] in
            guard let self, self.authorizationRestoreRevision == revision,
                  self.authorizationFocusRecovery.restorationRevision == focusRevision,
                  let window, ViewerAuthorizationFocusRecovery.canRestore(window) else { return }
            guard !NSApp.isActive || !window.isKeyWindow else { return }
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func bringViewerToFront(_ window: NSWindow) {
        (window as? ViewerWindow)?.awaitingPresentation = false
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        window.orderFrontRegardless()
        window.makeKey()

        DispatchQueue.main.async { [weak window] in
            guard let window, ViewerAuthorizationFocusRecovery.canRestore(window) else { return }
            NSApp.activate(ignoringOtherApps: true)
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            window.orderFrontRegardless()
            window.makeKey()
        }
    }

    private func applyRoundedCorners(to window: NSWindow) {
        guard let frameView = window.contentView?.superview else { return }
        frameView.wantsLayer = true
        frameView.layer?.cornerRadius = 10
        frameView.layer?.masksToBounds = true
    }

    private func applyTitleBarVisibility(_ visible: Bool, to window: ViewerWindow) {
        let isFull = window.styleMask.contains(.fullScreen)
        let fixed = WindowFramePreference.isFixedEnabled()
        let style = ViewerTitleBarPreference.styleMask(titleBarVisible: visible)
        if !isFull, window.styleMask != style {
            var frame = window.frame
            if !fixed, !window.isTemporaryDesktopFullScreenActive, !window.isNativeFullScreenTransitionActive,
               let model = currentViewModel, model.image != nil, !model.isScreenshotEditing,
               model.displayMode == .fitWindow, model.zoomScale == 1 {
                let contentFrame = window.contentRect(forFrameRect: frame)
                frame = ViewerTitleBarPreference.windowFrame(forContentFrame: contentFrame, titleBarVisible: visible)
                if let screen = screenGeometry(for: window) {
                    frame = WindowResizeGeometry.clamped(frame, to: screen.visibleFrame, minimumSize: .zero)
                }
            }
            window.styleMask = style
            window.setFrame(frame, display: true)
        }
        window.pinningController?.apply()
        applyWindowShape(to: window, titleBarVisible: visible)
        if !isFull {
            applyFixedWindowState(fixed, to: window)
        }
    }

    private func applyFixedWindowState(_ fixed: Bool, to window: NSWindow) {
        if fixed {
            window.minSize = window.frame.size
            window.maxSize = window.frame.size
        } else {
            window.minSize = window.viewerMinimumSize
            window.maxSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
        }
    }

    private func applyWindowShape(to window: NSWindow, titleBarVisible: Bool) {
        window.hasShadow = titleBarVisible
        if titleBarVisible {
            window.titleVisibility = .visible
            window.titlebarAppearsTransparent = false
            if let frameView = window.contentView?.superview {
                frameView.layer?.cornerRadius = 0
                frameView.layer?.masksToBounds = false
            }
        } else {
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            if !window.styleMask.contains(.fullScreen) {
                applyRoundedCorners(to: window)
            }
        }
    }

    private func restoreStyleMaskAfterFullScreen(to window: NSWindow) {
        let titleBarVisible = ViewerTitleBarPreference.isVisible()
        let preferredStyleMask = ViewerTitleBarPreference.styleMask(titleBarVisible: titleBarVisible)
        let fallbackFrame = window.frame
        let restoredCapturedFrame = (window as? ViewerWindow)?
            .completeNativeFullScreenExit(restoring: preferredStyleMask) ?? false

        if !restoredCapturedFrame {
            window.styleMask = preferredStyleMask
            window.setFrame(fallbackFrame, display: true)
        }

        applyWindowShape(to: window, titleBarVisible: titleBarVisible)
        applyFixedWindowState(WindowFramePreference.isFixedEnabled(), to: window)
    }

    private func installKeyboardMonitor(for viewModel: ImageViewerViewModel) {
        if let monitor = keyEventMonitor {
            NSEvent.removeMonitor(monitor)
            keyEventMonitor = nil
        }
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak viewModel] event in
            guard let self, let window = self.currentWindow, NSApp.keyWindow === window, window.attachedSheet == nil, viewModel?.isScreenshotEditing != true else {
                return event
            }
            if window.firstResponder is NSTextView { return event }
            if let viewModel, viewModel.isOverviewSidebarVisible, viewModel.overviewSidebarHasKeyboardFocus {
                let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
                if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "a" {
                    if !event.isARepeat { viewModel.selectAllThumbnails() }
                    return nil
                }
                if modifiers == .command && event.keyCode == 51 {
                    if !event.isARepeat { viewModel.trashOverviewFiles(viewModel.overviewActionURLs()) }
                    return nil
                }
                // Let the focused thumbnail grid handle its navigation and rating
                // shortcuts before the viewer's window-wide keyboard monitor.
                if modifiers.isEmpty {
                    if (123...126).contains(event.keyCode) { return event }
                    if let key = event.charactersIgnoringModifiers, let rating = Int(key), (0...5).contains(rating) {
                        return event
                    }
                }
            }
            if let viewModel, viewModel.canRate,
               event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
               let key = event.charactersIgnoringModifiers, let rating = Int(key), (0...5).contains(rating) {
                if !event.isARepeat { viewModel.rate(rating, url: viewModel.currentURL) }
                return nil
            }
            if event.keyCode == 53, viewModel?.slideshow.isFullScreenTransitioning == true { return nil }
            switch KeyboardNavigation.action(
                for: event.keyCode,
                modifiers: event.modifierFlags,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                isRepeat: event.isARepeat,
                slideshowActive: viewModel?.slideshow.isActive == true,
                videoActive: viewModel?.isVideo == true,
                isFullScreen: window.styleMask.contains(.fullScreen)
                    || (window as? ViewerWindow)?.isTemporaryDesktopFullScreenActive == true
            ) {
            case .trash:
                if let viewModel {
                    self.deletionConfirmation.requestDeletion(for: viewModel, in: window)
                }
                return nil
            case .undoDeletion:
                guard viewModel?.canUndoDeletion == true else { return event }
                viewModel?.undoDeletion()
                return nil
            case .toggleAlwaysOnTop:
                (window as? ViewerWindow)?.pinningController?.toggleLocalPin()
                return nil
            case .previous:
                viewModel?.navigateToPrevious()
                return nil
            case .next:
                viewModel?.navigateToNext()
                return nil
            case .rotateLeft:
                guard viewModel?.image != nil else { return event }
                viewModel?.rotateLeft()
                return nil
            case .rotateRight:
                guard viewModel?.image != nil else { return event }
                viewModel?.rotateRight()
                return nil
            case .zoomIn:
                guard viewModel?.image != nil else { return event }
                viewModel?.zoomIn()
                return nil
            case .zoomOut:
                guard viewModel?.image != nil else { return event }
                viewModel?.zoomOut()
                return nil
            case .toggleVideoPause:
                // Consume repeats as well so AVPlayerView cannot toggle a second time.
                if !event.isARepeat { viewModel?.video?.togglePause() }
                return nil
            case .toggleSlideshowPause:
                viewModel?.slideshow.togglePause()
                return nil
            case .endSlideshow:
                viewModel?.slideshow.stop()
                return nil
            case .exitFullScreen:
                guard viewModel?.slideshow.isFullScreenTransitioning != true else { return nil }
                if let viewerWindow = window as? ViewerWindow, viewerWindow.shouldExitDesktopFullScreen {
                    viewerWindow.toggleTemporaryDesktopFullScreen()
                } else {
                    viewModel?.slideshow.beginFullScreenTransition()
                    window.toggleFullScreen(nil)
                }
                return nil
            case .quit:
                window.close()
                return nil
            case .toggleFullScreen:
                guard let viewModel, !viewModel.slideshow.isFullScreenTransitioning else { return nil }
                viewModel.slideshow.beginFullScreenTransition()
                window.toggleFullScreen(nil)
                return nil
            case .toggleImageParameters:
                guard viewModel?.image != nil else { return nil }
                NotificationCenter.default.post(name: ViewerOverlayPreference.toggleImageParametersNotification, object: window)
                return nil
            case .saveClipboard:
                return event // Handled by the receiving ViewerWindow's key equivalent.
            case .openClipboard:
                (NSApp.delegate as? AppDelegate)?.pasteImage(in: window)
                return nil
            case .printImage:
                guard let viewModel, let image = viewModel.image else { return event }
                viewModel.slideshow.pause()
                ImagePrinter.present(image: image, rotationDegrees: viewModel.rotationDegrees,
                                     title: viewModel.currentFilename, in: window)
                return nil
            case .annotate:
                guard viewModel?.image != nil else { return event }
                NotificationCenter.default.post(name: ViewerOverlayPreference.beginAnnotationNotification, object: window)
                return nil
            case .screenshot:
                guard viewModel?.image != nil else { return nil }
                NotificationCenter.default.post(name: ViewerOverlayPreference.beginScreenshotNotification, object: window)
                return nil
            case .none:
                return event
            }
        }
    }
}

private final class WindowDelegate: NSObject, NSWindowDelegate {
    private let onFrameChanged: () -> Void
    private let onUserFrameChanged: () -> Void
    private let onWindowResized: () -> Void
    private let onWindowMoved: () -> Void
    private let onClose: () -> Void
    private let onExitFullScreen: () -> Void
    private let onFailToEnterFullScreen: () -> Void
    private weak var slideshow: SlideshowController?

    init(
        onFrameChanged: @escaping () -> Void,
        onUserFrameChanged: @escaping () -> Void,
        onWindowResized: @escaping () -> Void,
        onWindowMoved: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onExitFullScreen: @escaping () -> Void,
        onFailToEnterFullScreen: @escaping () -> Void,
        slideshow: SlideshowController
    ) {
        self.onFrameChanged = onFrameChanged
        self.onUserFrameChanged = onUserFrameChanged
        self.onWindowResized = onWindowResized
        self.onWindowMoved = onWindowMoved
        self.onClose = onClose
        self.onExitFullScreen = onExitFullScreen
        self.onFailToEnterFullScreen = onFailToEnterFullScreen
        self.slideshow = slideshow
    }

    func windowDidMove(_ notification: Notification) {
        onFrameChanged()
    }

    func windowWillMove(_ notification: Notification) {
        onWindowMoved()
    }

    private var liveResizeStartSize: NSSize?

    func windowWillStartLiveResize(_ notification: Notification) {
        liveResizeStartSize = (notification.object as? NSWindow)?.frame.size
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard let start = liveResizeStartSize, let canvas = (sender as? ViewerWindow)?.resizeCanvas,
              canvas.window === sender else { return frameSize }
        return canvas.proportionalResizeSize(from: start, to: frameSize) ?? frameSize
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        liveResizeStartSize = nil
        onFrameChanged()
        onUserFrameChanged()
    }

    func windowDidResize(_ notification: Notification) {
        if liveResizeStartSize != nil, let window = notification.object as? ViewerWindow,
           let canvas = window.resizeCanvas, canvas.window === window {
            canvas.fitImageToManualResize()
        }
        onFrameChanged()
        onWindowResized()
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        (notification.object as? ViewerWindow)?.pinningController?.setFullScreenActive(true)
        slideshow?.beginFullScreenTransition()
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        slideshow?.beginFullScreenTransition()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        NotificationCenter.default.post(name: ViewerOverlayPreference.didEnterFullScreenNotification, object: notification.object)
        slideshow?.endFullScreenTransition()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        NotificationCenter.default.post(name: ViewerOverlayPreference.didExitFullScreenNotification, object: notification.object)
        onExitFullScreen()
        (notification.object as? ViewerWindow)?.pinningController?.setFullScreenActive(false)
        slideshow?.endFullScreenTransition()
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        onFailToEnterFullScreen()
        (window as? ViewerWindow)?.pinningController?.setFullScreenActive(false)
        slideshow?.endFullScreenTransition()
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        slideshow?.endFullScreenTransition()
        NotificationCenter.default.post(name: ViewerWindow.didFailToExitFullScreenNotification, object: window)
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}

private extension NSRect {
    func isApproximatelyEqual(to other: NSRect, tolerance: CGFloat = 1) -> Bool {
        abs(minX - other.minX) <= tolerance
            && abs(minY - other.minY) <= tolerance
            && abs(width - other.width) <= tolerance
            && abs(height - other.height) <= tolerance
    }
}
