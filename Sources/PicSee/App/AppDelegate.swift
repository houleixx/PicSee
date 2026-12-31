import AppKit
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let windowManager: WindowManager
    private var additionalViewers: [WindowManager] = []
    private let successTip = SuccessTipPresenter()
    private var updateObservation: AnyCancellable?
    private var languageObservation: AnyCancellable?
    private var dockIconObservation: AnyCancellable?
    private var didReceiveOpenRequest = false
    private var settingsWindowController: SettingsWindowController?

    private var viewerManagers: [WindowManager] { [windowManager] + additionalViewers }

    private var activeViewer: WindowManager? {
        let managers = viewerManagers
        for window in [NSApp.keyWindow, NSApp.mainWindow].compactMap({ $0 }) + NSApp.orderedWindows {
            if let manager = managers.first(where: { $0.ownsWindow(window) }) {
                return manager
            }
        }
        return managers.last(where: \.hasOpenViewer)
    }

    private func cascadeFrames() -> [NSRect] {
        // Automatic sizing can delay presentation of earlier files in the same batch.
        let pending = viewerManagers.reversed().compactMap { manager -> NSRect? in
            guard let viewer = manager.currentWindow as? ViewerWindow,
                  viewer.awaitingPresentation else { return nil }
            return viewer.frame
        }
        return pending + ViewerWindow.visibleFrames()
    }

    private func managerForNewViewer() -> WindowManager {
        if !windowManager.hasOpenViewer { return windowManager }
        let manager = WindowManager(updateChecker: windowManager.updateChecker)
        manager.onViewerClosed = { [weak self, weak manager] in
            self?.additionalViewers.removeAll { $0 === manager }
        }
        additionalViewers.append(manager)
        return manager
    }

    init(settingsWindowController: SettingsWindowController? = nil, windowManager: WindowManager? = nil) {
        self.windowManager = windowManager ?? WindowManager()
        self.settingsWindowController = settingsWindowController
        super.init()
        updateObservation = self.windowManager.updateChecker?.$status.sink { [weak self] status in
            guard status == .failed else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.hasOpenWindows else { return }
                self.showSettings(page: .about)
            }
        }
    }

    func configureDockIcon(for application: NSApplication, preferences: ViewerPreferences = .shared) {
        dockIconObservation = preferences.$snapshot.map(\.dockIconVisible).removeDuplicates()
            .sink { [weak application] visible in
                guard let application else { return }
                let policy: NSApplication.ActivationPolicy = visible ? .regular : .accessory
                guard application.activationPolicy() != policy else { return }
                // Removing the Dock icon can deactivate the foreground app.
                let restoreFocus = !visible && application.isActive
                if application.setActivationPolicy(policy), restoreFocus {
                    application.activate()
                }
            }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ImageDragCleanupWorker.schedule()
        do {
            let target = Bundle.main.bundleURL
            let status = target.deletingLastPathComponent().appendingPathComponent(".PicSee-update-status")
            if (try? String(contentsOf: status, encoding: .utf8)) == "failed\n" {
                try? FileManager.default.removeItem(at: status)
                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.messageText = L10n.text("更新安装失败，原版本已保留。")
                    alert.informativeText = L10n.text("可重试更新，或从发布页面手动安装。安装日志：%1$@", target.deletingLastPathComponent().appendingPathComponent(".PicSee-update.log").path)
                    alert.addButton(withTitle: L10n.text("好"))
                    alert.runPicSeeModal()
                }
            }
        }
        let info = Bundle.main.infoDictionary ?? [:]
        NSApp.mainMenu = AppMenu.buildMainMenu(appName: AppMenu.applicationName(from: info))
        languageObservation = LanguageSettings.shared.$revision.sink { _ in
            NSApp.mainMenu = AppMenu.buildMainMenu(appName: AppMenu.applicationName(from: Bundle.main.infoDictionary ?? [:]))
        }
        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let session = UpdateSession.consume(arguments: ProcessInfo.processInfo.arguments) {
                self.restoreUpdateSession(session) { [weak self] in
                    guard let self else { return }
                    guard ProcessInfo.processInfo.arguments.contains("--picsee-update-success") else {
                        if !self.hasOpenWindows { NSApp.terminate(nil) }
                        return
                    }
                    let preferredWindow = session.settingsInFront ? self.settingsWindowController?.window
                        : self.activeViewer?.currentWindow ?? self.settingsWindowController?.window
                    guard let anchor = preferredWindow,
                          SuccessTipPresenter.canPresent(in: anchor) else {
                        if !self.hasOpenWindows { NSApp.terminate(nil) }
                        return
                    }
                    self.successTip.show(message: L10n.text("更新安装成功"), in: anchor) { [weak self] in
                        guard let self else { return }
                        if !self.hasOpenWindows { NSApp.terminate(nil) }
                    }
                }
            } else {
                self.showSettingsWindowAfterDirectLaunchIfNeeded()
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { await windowManager.updateChecker?.checkForUpdatesIfNeeded() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let pid = event?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        let source = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        // Command-line launchers may have a sender PID but no bundle identifier.
        let fromDock = source == "com.apple.dock" || (pid == nil && sender.activationPolicy() == .regular)
        return handleReopen(sender, fromDock: fromDock)
    }

    func handleReopen(_ sender: NSApplication, fromDock: Bool) -> Bool {
        if !fromDock {
            if sender.isHidden { sender.unhide(nil) }
            if let window = settingsWindowController?.window, window.isMiniaturized || window.isVisible {
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
                sender.activate(ignoringOtherApps: true)
            } else {
                showSettings(page: .general)
            }
            return false
        }
        guard sender.activationPolicy() == .regular else { return true }
        if sender.isHidden { sender.unhide(nil) }
        // AppKit counts minimized windows as visible in the delegate argument.
        guard !sender.windows.contains(where: { $0.isVisible && $0.canBecomeKey }) else { return true }
        let windows = viewerManagers.reversed().map(\.currentWindow) + [settingsWindowController?.window]
        guard let window = windows.compactMap({ $0 }).first(where: \.isMiniaturized) else { return true }
        // AppKit orders the window forward as part of deminiaturization.
        window.deminiaturize(nil)
        return false
    }

    @objc func showAboutSettings(_ sender: Any?) {
        showSettings(page: .about)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        didReceiveOpenRequest = true
        open(urls: urls)
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        didReceiveOpenRequest = true
        open(urls: [URL(fileURLWithPath: filename)])
        return true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        didReceiveOpenRequest = true
        open(urls: filenames.map { URL(fileURLWithPath: $0) })
        sender.reply(toOpenOrPrint: .success)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        windowManager.updateChecker?.status != .downloading
    }

    private var hasOpenWindows: Bool {
        activeViewer != nil || settingsWindowController?.window.map { $0.isVisible || $0.isMiniaturized } == true
    }

    func captureUpdateSession() -> UpdateSession {
        let settings = settingsWindowController?.window
        let settingsOpen = settings.map { $0.isVisible || $0.isMiniaturized } == true
        let activeViewer = activeViewer
        let otherViewers = viewerManagers.filter { $0 !== activeViewer }.compactMap { $0.captureUpdateViewer() }
        return UpdateSession(
            viewer: activeViewer?.captureUpdateViewer(),
            additionalViewers: otherViewers.isEmpty ? nil : otherViewers,
            settingsPage: settingsOpen ? settingsWindowController?.navigation.page.rawValue : nil,
            settingsFrame: settingsOpen ? settings?.frame : nil,
            settingsMinimized: settingsOpen && settings?.isMiniaturized == true,
            settingsInFront: settingsOpen && settings?.isKeyWindow == true
        )
    }

    func restoreUpdateSession(_ session: UpdateSession, completion: @escaping @MainActor () -> Void = {}) {
        let viewers = [session.viewer].compactMap { $0 } + (session.additionalViewers ?? [])
        let restores = DispatchGroup()
        var preferredViewer: WindowManager?
        if !didReceiveOpenRequest {
            for viewer in viewers where FileManager.default.isReadableFile(atPath: viewer.url.path) {
                let manager = managerForNewViewer()
                if preferredViewer == nil { preferredViewer = manager }
                restores.enter()
                manager.restoreUpdateViewer(viewer) { restores.leave() }
            }
        }
        if let rawPage = session.settingsPage, let page = SettingsPage(rawValue: rawPage) {
            showSettings(page: page)
            if let frame = session.settingsFrame, let window = settingsWindowController?.window {
                // Older versions saved a smaller settings window.
                window.setFrameTopLeftPoint(NSPoint(x: frame.minX, y: frame.maxY))
            }
            if session.settingsMinimized { settingsWindowController?.window?.miniaturize(nil) }
        }
        // A removed image falls back to settings; an intentionally empty session stays empty.
        if !viewers.isEmpty, !hasOpenWindows { showSettings(page: .about) }
        restores.notify(queue: .main) { [weak self, weak preferredViewer] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            let window = session.settingsInFront
                ? self.settingsWindowController?.window : preferredViewer?.currentWindow
            if let window, !window.isMiniaturized {
                window.orderFrontRegardless()
                window.makeKey()
            }
            completion()
        }
    }

    @discardableResult
    func pasteImage(in window: NSWindow, from pasteboard: NSPasteboard = .general,
                    singleWindow: Bool = SingleWindowPreference.isEnabled()) -> Task<Void, Never>? {
        guard let source = viewerManagers.first(where: { $0.currentWindow === window }),
              let model = source.currentViewModel, !model.isScreenshotEditing,
              window.attachedSheet == nil, !(window.firstResponder is NSTextView) else { return nil }
        source.pasteTask?.cancel()
        model.slideshow.pause()
        guard let type = ClipboardImage.imageType(in: pasteboard) else {
            model.toast = .init(kind: .emptyClipboard)
            return nil
        }
        guard let data = pasteboard.data(forType: type) else {
            model.fileOperationError = L10n.text("无法读取剪贴板中的图片。")
            return nil
        }
        let session = model.sessionID
        let task = Task { [weak self, weak source, weak window, weak model] in
            let image = await ClipboardImage.decode(data)
            guard !Task.isCancelled, let self, let window, let model,
                  source?.currentWindow === window, model.sessionID == session,
                  !model.isScreenshotEditing, window.attachedSheet == nil,
                  !(window.firstResponder is NSTextView) else { return }
            guard let image else {
                model.fileOperationError = L10n.text("无法读取剪贴板中的图片。")
                return
            }
            if singleWindow {
                model.openClipboardImage(image)
            } else {
                self.managerForNewViewer().openViewer(from: image, cascadingAfter: self.cascadeFrames())
            }
        }
        source.pasteTask = task
        return task
    }

    private func finishUnopenedRequest() {
        // Let other launch events and pending viewers register before deciding to exit.
        DispatchQueue.main.async { [weak self] in
            guard let self, !hasOpenWindows, windowManager.updateChecker?.status != .downloading else { return }
            NSApp.terminate(nil)
        }
    }

    private func open(urls: [URL]) {
        let imageURLs = urls.filter(FolderImageNavigator.isSupportedImage)
        guard !imageURLs.isEmpty else {
            finishUnopenedRequest()
            return
        }
        UserDefaults.standard.synchronize()
        let singleWindow = SingleWindowPreference.isEnabled()
        if singleWindow, let url = imageURLs.first {
            let receiver = SingleWindowRouter.receiverPID()
            if receiver != ProcessInfo.processInfo.processIdentifier {
                do {
                    try SingleWindowRouter.forward(url, to: receiver)
                    // A newly launched forwarding instance has no reason to stay alive.
                    if !hasOpenWindows {
                        NSApp.terminate(nil)
                    }
                    return
                } catch {
                    // If the receiver exited between discovery and delivery, take over.
                    if let app = NSRunningApplication(processIdentifier: receiver), !app.isTerminated {
                        let alert = NSAlert()
                        alert.addButton(withTitle: L10n.text("好"))
                        LanguageSettings.bind(alert) {
                            $0.messageText = L10n.text("无法在已有窗口中打开图片")
                            $0.informativeText = L10n.errorDescription(error)
                            $0.buttons.first?.title = L10n.text("好")
                        }
                        alert.runPicSeeModal()
                        finishUnopenedRequest()
                        return
                    }
                }
            }
        }
        for url in ImageOpenRouting.urlsToOpen(imageURLs, singleWindowEnabled: singleWindow) {
            if singleWindow {
                (activeViewer ?? windowManager).openInExistingViewer(for: url)
            } else {
                managerForNewViewer().openViewer(for: url, cascadingAfter: cascadeFrames())
            }
        }
    }

    @objc func showDefaultImageAppSettings(_ sender: Any?) {
        showSettings(page: .defaultApps)
    }

    @objc func showSettings(_ sender: Any?) {
        showSettings(page: .general)
    }

    @discardableResult
    private func showSettings(page: SettingsPage) -> Bool {
        do {
            let controller = try settingsWindowController ?? SettingsWindowController(
                updateChecker: windowManager.updateChecker,
                defaultAppHandler: LaunchServicesDefaultImageAppHandler(),
                captureFixedWindowFrame: { [weak self] in self?.activeViewer?.captureFixedWindowFrame() }
            )
            settingsWindowController = controller
            controller.show(page: page)
            return controller.window?.isVisible == true
        } catch {
            let alert = NSAlert()
            alert.addButton(withTitle: L10n.text("好"))
            LanguageSettings.bind(alert) {
                $0.messageText = L10n.text("无法打开设置")
                $0.informativeText = L10n.errorDescription(error)
                $0.buttons.first?.title = L10n.text("好")
            }
            alert.runPicSeeModal()
            return false
        }
    }

    func showSettingsWindowAfterDirectLaunchIfNeeded(defaults: UserDefaults = .standard) {
        guard DefaultImageAppSettings.shouldShowSettingsWindowAfterLaunch(
            didReceiveOpenRequest: didReceiveOpenRequest,
            hasOpenViewer: activeViewer != nil
        ) else {
            return
        }

        // Keep launch history independent of the app version and preference resets.
        let key = "PicSee.HasShownDirectLaunchSettings"
        let hasLaunched = defaults.bool(forKey: key)
        let page: SettingsPage = hasLaunched ? .general : .defaultApps
        if showSettings(page: page), !hasLaunched {
            defaults.set(true, forKey: key)
        }
    }
}
