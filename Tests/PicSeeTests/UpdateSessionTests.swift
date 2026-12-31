import AppKit
import SwiftUI
import XCTest
@testable import PicSee

@MainActor
final class UpdateSessionTests: XCTestCase {
    func testDesktopFullScreenRestoresNormalFrameAcrossUpdate() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate)
        defer { manager.currentWindow?.close() }
        let frame = CGRect(x: 150, y: 125, width: 730, height: 430)
        let state = UpdateSession.Viewer(url: fixture, frame: frame, zoom: 1, pan: .zero, rotation: 0,
                                         fullScreen: false, desktopFullScreen: true, minimized: false)
        let ready = expectation(description: "Desktop restored")
        manager.restoreUpdateViewer(state) { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 4)
        let window = try XCTUnwrap(manager.currentWindow as? ViewerWindow)
        XCTAssertTrue(window.isTemporaryDesktopFullScreenActive)
        XCTAssertEqual(manager.captureUpdateViewer()?.frame, frame)
    }

    func testUpdateRestoresMixedOverviewLayoutsWithoutOpeningDetachedWindow() async throws {
        _ = NSApplication.shared
        let suite = "PicSee.MixedOverview.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = SidebarWindowPreference(defaults: defaults)
        preference.registerDefaults()
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        func makeViewer() -> WindowManager {
            WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                          loadingMode: .immediate, sidebarDefaults: defaults)
        }
        let original = [makeViewer(), makeViewer(), makeViewer()]
        for manager in original { manager.openViewer(for: fixture, presentsWindow: false) }
        original[0].toggleFolderOverview()
        original[2].showFolderOverview(.window)
        let session = UpdateSession(viewer: original[0].captureUpdateViewer(),
            additionalViewers: original.dropFirst().compactMap { $0.captureUpdateViewer() })
        original.forEach { $0.currentWindow?.close() }
        let saved = try JSONDecoder().decode(UpdateSession.self, from: JSONEncoder().encode(session))
        let states = [try XCTUnwrap(saved.viewer)] + (saved.additionalViewers ?? [])
        XCTAssertEqual(states.map(\.overviewLayout), [.sidebarExpanded, .sidebarCollapsed, .window])
        preference.prefersSidebar = true
        preference.isSidebarVisible = true
        let viewers = states.map { _ in makeViewer() }
        defer { viewers.forEach { $0.currentWindow?.close() } }
        let ready = expectation(description: "All viewers restored")
        ready.expectedFulfillmentCount = states.count
        for (manager, state) in zip(viewers, states) {
            manager.restoreUpdateViewer(state) { ready.fulfill() }
        }
        await fulfillment(of: [ready], timeout: 4)
        XCTAssertEqual(viewers.map { $0.currentViewModel?.overviewMode }, [.sidebar, .sidebar, .window])
        XCTAssertEqual(viewers.map { $0.currentViewModel?.visibleOverviewMode }, [.sidebar, nil, nil])
        XCTAssertTrue(viewers.allSatisfy { $0.folderOverview == nil })
        XCTAssertTrue(preference.isSidebarVisible)
        XCTAssertTrue(preference.prefersSidebar)
    }

    func testFirstOverviewToggleAfterUpdateCollapsesRestoredSidebar() async throws {
        _ = NSApplication.shared
        let suite = "PicSee.RestoredSidebar.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = SidebarWindowPreference(defaults: defaults)
        preference.prefersSidebar = true
        preference.isSidebarVisible = true
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
            loadingMode: .background, screenGeometryOverride: (CGRect(x: 0, y: 0, width: 1440, height: 900), 2),
            sidebarDefaults: defaults)
        let original = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
            loadingMode: .immediate, sidebarDefaults: defaults)
        let beforeUpdate = AppDelegate(windowManager: original)
        original.openViewer(for: fixture)
        let originalWindow = try XCTUnwrap(original.currentWindow)
        originalWindow.setFrame(CGRect(x: 352, y: 257, width: 964, height: 435), display: true)
        let file = try beforeUpdate.captureUpdateSession().write()
        originalWindow.close()
        let session = try XCTUnwrap(UpdateSession.consume(arguments: [
            "PicSee", "--picsee-update-session", file.path, "--picsee-update-success"
        ]))
        let state = try XCTUnwrap(session.viewer)
        XCTAssertEqual(state.overviewLayout, .sidebarExpanded)
        preference.prefersSidebar = false
        preference.isSidebarVisible = false
        let restored = expectation(description: "Restored viewer ready")
        let delegate = AppDelegate(windowManager: manager)
        delegate.restoreUpdateSession(session) { restored.fulfill() }
        defer { manager.currentWindow?.close() }
        await fulfillment(of: [restored], timeout: 4)
        let model = try XCTUnwrap(manager.currentViewModel)
        let window = try XCTUnwrap(manager.currentWindow)
        XCTAssertEqual(model.visibleOverviewMode, .sidebar)
        XCTAssertFalse(preference.prefersSidebar)
        XCTAssertFalse(preference.isSidebarVisible)
        let host = try XCTUnwrap(window.contentViewController as? NSHostingController<ImageViewerView>)
        host.rootView.onShowFolderOverview()
        XCTAssertNil(model.visibleOverviewMode)
        XCTAssertFalse(preference.isSidebarVisible)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertNil(model.visibleOverviewMode)
        XCTAssertNil(manager.folderOverview)
        XCTAssertEqual(window.frame.width, state.frame.width - 215, accuracy: 1)
    }

    func testToolbarFadesInPlace() throws {
        func pixels(visible: Bool) throws -> NSBitmapImageRep {
            let view = Color.white.frame(width: 100, height: 40)
                .modifier(ViewerToolbarVisibility(mode: .autoHide, isVisible: visible))
                .padding(.bottom, 12)
                .frame(width: 100, height: 120, alignment: .top)
            return NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: view).cgImage))
        }
        let shown = try pixels(visible: true)
        let hidden = try pixels(visible: false)
        XCTAssertEqual(ViewerHover.fadeDuration, 0.18)
        XCTAssertEqual(shown.colorAt(x: 50, y: 20)?.alphaComponent, 1)
        // Inspect beyond the viewer clip to distinguish a slide from a fade.
        for y in 0..<hidden.pixelsHigh {
            XCTAssertEqual(hidden.colorAt(x: 50, y: y)?.alphaComponent, 0)
        }
    }

    func testToolbarExitBufferDoesNotExpandRevealZone() {
        for (fullScreen, depth) in [(false, CGFloat(80)), (true, CGFloat(120))] {
            func visible(_ distance: CGFloat, revealed: Bool) -> Bool {
                ToolbarMode.autoHide.isVisible(isFullScreen: fullScreen, pointerY: 600 - distance,
                                               viewerHeight: 600, alreadyRevealed: revealed)
            }
            XCTAssertTrue(visible(depth, revealed: false))
            XCTAssertFalse(visible(depth + 1, revealed: false))
            XCTAssertTrue(visible(depth + 10, revealed: true))
            XCTAssertFalse(visible(depth + 11, revealed: true))
            XCTAssertFalse(visible(-1, revealed: true))
        }
    }

    func testToolbarDwellCancelsOnExitAndReversesWithoutWaiting() async throws {
        let hover = ViewerHover()
        let size = CGSize(width: 600, height: 480)
        hover.resize(size, fullScreen: false)
        hover.update(CGPoint(x: 20, y: 400))
        XCTAssertTrue(hover.edges.previous)
        XCTAssertFalse(hover.toolbarRevealed)
        hover.update(nil)
        try await Task.sleep(for: ViewerHover.dwell + .milliseconds(100))
        XCTAssertFalse(hover.toolbarRevealed)

        hover.update(CGPoint(x: 300, y: 410))
        XCTAssertEqual(ViewerHover.dwell, .milliseconds(50))
        try await Task.sleep(for: ViewerHover.dwell + .milliseconds(100))
        XCTAssertTrue(hover.toolbarRevealed)
        XCTAssertFalse(hover.reversingToolbarFade)
        hover.update(CGPoint(x: 590, y: 395))
        XCTAssertTrue(hover.edges.next)
        XCTAssertTrue(hover.toolbarRevealed)
        hover.update(CGPoint(x: 300, y: 380))
        XCTAssertTrue(hover.toolbarRevealed)
        try await Task.sleep(for: .milliseconds(270))
        XCTAssertFalse(hover.toolbarRevealed)
        hover.update(CGPoint(x: 300, y: 410))
        XCTAssertTrue(hover.toolbarRevealed)
        XCTAssertTrue(hover.reversingToolbarFade)
        hover.reset()
        XCTAssertFalse(hover.reversingToolbarFade)
        XCTAssertFalse(hover.toolbarRevealed)
        hover.update(CGPoint(x: 300, y: 410))
        XCTAssertFalse(hover.toolbarRevealed)
        hover.reset()
    }

    func testToolbarIgnoresHorizontalSweepUntilPointerSettles() async throws {
        let hover = ViewerHover()
        hover.resize(CGSize(width: 600, height: 480), fullScreen: false)
        for x in stride(from: 500, through: 100, by: -40) {
            hover.update(CGPoint(x: x, y: 450))
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertFalse(hover.toolbarRevealed)
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(hover.toolbarRevealed)
        hover.reset()
    }

    func testToolbarReturningDuringMinimumVisibilityCancelsHide() async throws {
        let hover = ViewerHover()
        hover.resize(CGSize(width: 600, height: 480), fullScreen: false)
        hover.update(CGPoint(x: 300, y: 400))
        try await Task.sleep(for: .milliseconds(65))
        hover.update(CGPoint(x: 335, y: 460))
        try await Task.sleep(for: .milliseconds(75))
        XCTAssertTrue(hover.toolbarRevealed)
        hover.update(nil)
        XCTAssertTrue(hover.toolbarRevealed)
        hover.update(CGPoint(x: 300, y: 420))
        try await Task.sleep(for: .milliseconds(320))
        XCTAssertTrue(hover.toolbarRevealed)
        hover.update(nil)
        XCTAssertFalse(hover.toolbarRevealed)
    }

    func testAutoHiddenToolbarReservesItsFullSizeForUpdateCard() {
        _ = NSApplication.shared
        let size = CGSize(width: 320, height: 40)
        func measuredSize(_ mode: ToolbarMode, pointerY: CGFloat) -> CGSize {
            let visible = mode.isVisible(isFullScreen: false, pointerY: pointerY, viewerHeight: 220)
            return NSHostingView(rootView: ZStack {
                Color.clear.frame(width: size.width, height: size.height)
                    .modifier(ViewerToolbarVisibility(mode: mode, isVisible: visible))
            }).fittingSize
        }

        XCTAssertEqual(measuredSize(.autoHide, pointerY: 139), size)
        XCTAssertEqual(measuredSize(.autoHide, pointerY: 140), size)
        XCTAssertEqual(measuredSize(.hidden, pointerY: 140), .zero)
    }

    func testFailedUpdateCardStaysAboveOverlappingToolbar() async throws {
        _ = NSApplication.shared
        let suite = "PicSee.FailedUpdateLayout.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let version = try XCTUnwrap(AppVersion("0.2.105"))
        let release = GitHubRelease(tagName: "v0.2.105", version: version,
            dmgURL: GitHubReleaseClient.dmgDownloadURL(for: version))
        let checker = UpdateChecker(currentVersion: try XCTUnwrap(AppVersion("0.2.104")), defaults: defaults,
            fetchLatestRelease: { release },
            downloadAndOpen: { _, _ in throw UpdateInstaller.Failure.unsupportedInstalledSignature })
        await checker.checkForUpdates()
        await checker.downloadAvailableUpdate()
        XCTAssertEqual(checker.status, .failed)

        let height: CGFloat = 220
        let width: CGFloat = 320
        let measured = expectation(description: "Failure card above toolbar")
        let host = NSHostingView(rootView: ViewerBottomControlsLayout(inset: 12) {
            ZStack {
                UpdatePromptView(updateChecker: checker, isCheckingFromMenu: false)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named("viewer"))
                    } action: { frame in
                        XCTAssertEqual(frame.maxY, height - 40 - 24, accuracy: 1)
                        XCTAssertGreaterThanOrEqual(frame.minY, 0)
                        measured.fulfill()
                    }
            }
            Color.clear.frame(width: width, height: 40)
        }
        .frame(width: width, height: height)
        .coordinateSpace(name: "viewer"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        await fulfillment(of: [measured], timeout: 2)
    }

    func testViewerCanvasFitsManuallyResizedWindow() throws {
        _ = NSApplication.shared
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: fixture)
        let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
            onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 220),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        window.setContentSize(NSSize(width: 320, height: 220))
        host.layoutSubtreeIfNeeded()

        func canvas(in view: NSView) -> CanvasNSView? {
            (view as? CanvasNSView) ?? view.subviews.lazy.compactMap { canvas(in: $0) }.first
        }

        let canvasView = try XCTUnwrap(canvas(in: host))
        XCTAssertEqual(canvasView.bounds.width, 320, accuracy: 1)
        XCTAssertEqual(canvasView.bounds.height, 220, accuracy: 1)
    }

    func testTallUpdateCardStaysAboveWindowBottomWhenBesideToolbar() async throws {
        _ = NSApplication.shared
        let measured = expectation(description: "Update card layout")
        let width: CGFloat = 900
        let height: CGFloat = 360
        let inset: CGFloat = 12
        let host = NSHostingView(rootView: ViewerBottomControlsLayout(inset: inset) {
            Color.clear.frame(width: 240, height: 140)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named("viewer"))
                } action: { frame in
                    guard frame.height == 140 else { return }
                    XCTAssertEqual(frame.maxY, height - inset, accuracy: 1)
                    measured.fulfill()
                }
            Color.clear.frame(width: 250, height: 32)
        }
        .frame(width: width, height: height)
        .coordinateSpace(name: "viewer"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        await fulfillment(of: [measured], timeout: 2)
    }

    func testUpdateErrorDetailsScrollAtViewerAndSettingsWidths() async throws {
        _ = NSApplication.shared
        let longMessage = (1...36).map { "第 \($0) 行，更新校验失败。Update verification failed." }
            .joined(separator: "\n")

        for width: CGFloat in [216, 420] {
            let host = NSHostingView(rootView: UpdateErrorDetails(message: longMessage)
                .font(.system(size: 12))
                .frame(width: width))
            let size = host.fittingSize
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            let deadline = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < deadline {
                if let scrollView = findScrollView(in: host),
                   let document = scrollView.documentView,
                   document.bounds.height > scrollView.contentView.bounds.height {
                    break
                }
                try await Task.sleep(for: .milliseconds(20))
                host.layoutSubtreeIfNeeded()
            }

            XCTAssertEqual(host.frame.height, 96, accuracy: 1)
            let scrollView = try XCTUnwrap(findScrollView(in: host))
            let document = try XCTUnwrap(scrollView.documentView)
            XCTAssertGreaterThan(document.bounds.height, scrollView.contentView.bounds.height)

            let clip = scrollView.contentView
            let bottom = document.isFlipped ? document.bounds.maxY - clip.bounds.height : document.bounds.minY
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: bottom))
            scrollView.reflectScrolledClipView(clip)
            let visible = scrollView.documentVisibleRect
            let distanceFromEnd = document.isFlipped
                ? document.bounds.maxY - visible.maxY
                : visible.minY - document.bounds.minY
            XCTAssertEqual(distanceFromEnd, 0, accuracy: 1)
        }
    }

    func testCompactUpdateCardMovesAboveToolbarAsViewerNarrows() async {
        _ = NSApplication.shared
        let besideToolbar = expectation(description: "Card beside toolbar")
        let aboveToolbar = expectation(description: "Card above toolbar")
        let height: CGFloat = 360
        let inset: CGFloat = 12
        let toolbarHeight = ViewerToolbarMetrics.viewerButtonSize + 2 * ViewerToolbarMetrics.viewerVerticalPadding
        let cardWidth: CGFloat = 192
        // The centered toolbar needs room for the card and both margins on either side.
        let sideBySideWidth = ViewerToolbarMetrics.viewerWidth + 2 * (cardWidth + 2 * inset)
        let wide = NSSize(width: sideBySideWidth + 20, height: height)
        let narrow = NSSize(width: sideBySideWidth - 20, height: height)
        let host = NSHostingView(rootView: ViewerBottomControlsLayout(inset: inset) {
            Color.clear.frame(width: cardWidth, height: 72)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named("viewer"))
                } action: { frame in
                    guard frame.width == cardWidth else { return }
                    if abs(frame.maxY - (height - inset)) < 1 {
                        besideToolbar.fulfill()
                    } else if abs(frame.maxY - (height - toolbarHeight - 2 * inset)) < 1 {
                        aboveToolbar.fulfill()
                    }
                }
            Color.clear.frame(width: ViewerToolbarMetrics.viewerWidth, height: toolbarHeight)
        }
        .coordinateSpace(name: "viewer"))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: wide),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

        await fulfillment(of: [besideToolbar], timeout: 2)
        window.setContentSize(narrow)
        await fulfillment(of: [aboveToolbar], timeout: 2)
    }

    private func findScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        for subview in view.subviews {
            if let scrollView = findScrollView(in: subview) { return scrollView }
        }
        return nil
    }

    func testSessionIsOneShotAndNormalLaunchDoesNotRestore() throws {
        let state = UpdateSession(viewer: .init(url: URL(fileURLWithPath: "/tmp/image with spaces.png"),
            frame: CGRect(x: 100, y: 80, width: 640, height: 480), zoom: 2.5,
            pan: CGSize(width: 30, height: -12), rotation: 90,
            fullScreen: true, desktopFullScreen: false, minimized: false),
            settingsPage: "about", settingsFrame: CGRect(x: 20, y: 30, width: 724, height: 580),
            settingsInFront: true)
        let url = try state.write()
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(UpdateSession.consume(arguments: ["PicSee"]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let arguments = ["PicSee", "--picsee-update-session", url.path]
        XCTAssertEqual(UpdateSession.consume(arguments: arguments), state)
        XCTAssertNil(UpdateSession.consume(arguments: arguments))
    }

    func testClosingLastWindowDuringDownloadKeepsProcessUntilInstall() async throws {
        _ = NSApplication.shared
        let suite = "PicSee.UpdateSessionTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let version = try XCTUnwrap(AppVersion("0.2.13"))
        let release = GitHubRelease(tagName: "v0.2.13", version: version, dmgURL: GitHubReleaseClient.dmgDownloadURL(for: version))
        let started = expectation(description: "Download started")
        var continuation: CheckedContinuation<Void, any Error>?
        var installed = false
        let checker = UpdateChecker(currentVersion: try XCTUnwrap(AppVersion("0.2.11")), defaults: defaults,
            fetchLatestRelease: { release }, downloadAndOpen: { _, progress in
                progress(1) // 100% still needs validation and preparation.
                try await withCheckedThrowingContinuation {
                    continuation = $0
                    started.fulfill()
                }
            }, prepareInstall: { installed = true })
        let manager = WindowManager(updateChecker: checker, loadingMode: .immediate)
        let delegate = AppDelegate(windowManager: manager)
        XCTAssertTrue(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))
        await checker.checkForUpdates()
        let download = Task { await checker.downloadAvailableUpdate() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))
        manager.openViewer(for: URL(fileURLWithPath: "/tmp/picsee-update-missing.png"))
        let hosting = try XCTUnwrap(manager.currentWindow?.contentViewController as? NSHostingController<ImageViewerView>)
        hosting.rootView.onCloseViewer()
        XCTAssertNil(manager.currentWindow)
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))
        XCTAssertEqual(delegate.captureUpdateSession(), UpdateSession())
        XCTAssertFalse(installed)
        continuation?.resume()
        await download.value
        XCTAssertTrue(installed)
        XCTAssertTrue(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))
    }

    func testViewerRestoresImageAndTransformsAndClosedViewerIsNotCaptured() async throws {
        try await verifyViewerRestoration(loadingMode: .immediate)
    }

    func testViewerRestoresAfterBackgroundImageLoading() async throws {
        try await verifyViewerRestoration(loadingMode: .background)
    }

    private func verifyViewerRestoration(loadingMode: ImageLoadingMode) async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let preferences: [String: Any] = [
            AutomaticWindowSizePreference.defaultsKey: true,
            AutomaticWindowResizeAnimationPreference.defaultsKey: false,
            "PicSee.FixedWindowFrameEnabled": false,
            ImageDisplayPreference.defaultsKey: ImageDisplayMode.fitWindow.rawValue
        ]
        let savedPreferences = (Array(preferences.keys) + [WindowFramePreference.defaultsKey])
            .map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in savedPreferences { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        for (key, value) in preferences { defaults.set(value, forKey: key) }
        ViewerPreferences.shared.reload()

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("picsee-restore-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func writePNG(_ name: String, width: Int, height: Int) throws -> URL {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let url = folder.appendingPathComponent(name).standardizedFileURL
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
            return url
        }
        let first = try writePNG("01.png", width: 100, height: 100)
        let second = try writePNG("02.png", width: 1600, height: 1000)
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
            loadingMode: loadingMode, screenGeometryOverride: (CGRect(x: 0, y: 0, width: 1440, height: 900), 2))
        let state = UpdateSession.Viewer(url: first,
            frame: CGRect(x: 100, y: 100, width: 640, height: 480), zoom: 2,
            pan: CGSize(width: 10, height: 20), rotation: 90,
            fullScreen: false, desktopFullScreen: false, minimized: false)
        let restored = expectation(description: "Viewer restored")
        manager.restoreUpdateViewer(state) { DispatchQueue.main.async { restored.fulfill() } }
        defer { manager.currentWindow?.close() }
        await fulfillment(of: [restored], timeout: 3)
        var recaptured = try XCTUnwrap(manager.captureUpdateViewer())
        XCTAssertNotNil(recaptured.overviewLayout)
        recaptured.overviewLayout = nil // The original session predates per-window layouts.
        XCTAssertEqual(recaptured, state)
        let window = try XCTUnwrap(manager.currentWindow)
        let model = try XCTUnwrap(manager.currentViewModel)
        model.navigate(to: second)
        for _ in 0..<100 where window.frame.width != 800 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.currentURL, second)
        XCTAssertEqual(window.frame.width, 800, accuracy: 0.5)
        manager.currentWindow?.close()
        XCTAssertNil(manager.captureUpdateViewer())
    }

    func testMixedSessionCompletesAfterImageLoadAndKeepsSettingsInFront() async throws {
        _ = NSApplication.shared
        let previousPolicy = NSApp.activationPolicy()
        if previousPolicy == .accessory {
            NSApp.setActivationPolicy(.regular)
        }
        defer { NSApp.setActivationPolicy(previousPolicy) }
        NSApp.activate(ignoringOtherApps: true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("picsee-mixed-\(UUID()).png")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 100,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let manager = WindowManager(updateChecker: nil, loadingMode: .background)
        let settings = SettingsWindowController(updateChecker: nil,
            defaultAppHandler: ReadOnlyDefaultAppHandler(), captureFixedWindowFrame: {})
        let delegate = AppDelegate(settingsWindowController: settings, windowManager: manager)
        defer { manager.currentWindow?.close(); settings.window?.close() }
        let viewer = UpdateSession.Viewer(url: url.standardizedFileURL,
            frame: CGRect(x: 100, y: 100, width: 640, height: 480), zoom: 2,
            pan: .zero, rotation: 90, fullScreen: false, desktopFullScreen: false, minimized: false)
        let restored = expectation(description: "Both windows and image ready for tip")
        delegate.restoreUpdateSession(UpdateSession(viewer: viewer, settingsPage: "about", settingsInFront: true)) {
            XCTAssertNotNil(manager.currentViewModel?.image)
            XCTAssertEqual(manager.currentViewModel?.isImageLoading, false)
            XCTAssertEqual(settings.navigation.page, .about)
            XCTAssertTrue(settings.window?.isVisible == true)
            // Settings window should be ordered to the front. In test environments the app may
            // not activate, so check window ordering rather than key-window status.
            let orderedVisible = NSApp.orderedWindows.filter { $0.isVisible }
            XCTAssertTrue(orderedVisible.first === settings.window,
                "active=\(NSApp.isActive) key=\(NSApp.keyWindow?.title ?? "nil") canKey=\(settings.window?.canBecomeKey == true) order=\(NSApp.orderedWindows.map(\.title))")
            restored.fulfill()
        }
        await fulfillment(of: [restored], timeout: 3)
        let settled = expectation(description: "Queued activation cannot steal focus")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { settled.fulfill() }
        await fulfillment(of: [settled], timeout: 2)
        let orderedVisible = NSApp.orderedWindows.filter { $0.isVisible }
        XCTAssertTrue(orderedVisible.first === settings.window,
            "active=\(NSApp.isActive) key=\(NSApp.keyWindow?.title ?? "nil") canKey=\(settings.window?.canBecomeKey == true) order=\(NSApp.orderedWindows.map(\.title))")
    }

    private struct ReadOnlyDefaultAppHandler: DefaultImageAppHandling {
        func defaultApp(for contentType: String) -> DefaultImageApp { .other }
        func setDefaultApp(for contentType: String, to app: DefaultImageApp) throws { XCTFail("Must not change associations") }
    }

    func testEmptySessionDoesNotOpenSettingsAndSettingsSessionRestoresPage() throws {
        _ = NSApplication.shared
        let delegate = AppDelegate(windowManager: WindowManager(updateChecker: nil))
        delegate.restoreUpdateSession(UpdateSession())
        XCTAssertEqual(delegate.captureUpdateSession(), UpdateSession())
        let existingWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        delegate.restoreUpdateSession(UpdateSession(settingsPage: "about"))
        XCTAssertEqual(delegate.captureUpdateSession().settingsPage, "about")
        for window in NSApp.windows where !existingWindows.contains(ObjectIdentifier(window)) { window.close() }
        XCTAssertNil(delegate.captureUpdateSession().settingsPage)
    }
}
