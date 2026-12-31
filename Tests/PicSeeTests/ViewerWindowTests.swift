import AppKit
import SwiftUI
import XCTest
@testable import PicSee

@MainActor
final class ViewerWindowTests: XCTestCase {
    func testBackgroundLoadRepositionsFromPlaceholderUsingFinalSize() async throws {
        let defaults = UserDefaults.standard
        let settings: [String: Any] = [
            AutomaticWindowSizePreference.defaultsKey: true,
            WindowFollowsZoomPreference.defaultsKey: true,
            ViewerTitleBarPreference.defaultsKey: false,
            ImageDisplayPreference.defaultsKey: ImageDisplayMode.fitWidth.rawValue,
            "PicSee.FixedWindowFrameEnabled": false
        ]
        let saved = (Array(settings.keys) + [WindowFramePreference.defaultsKey]).map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in saved { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        for (key, value) in settings { defaults.set(value, forKey: key) }
        ViewerPreferences.shared.reload()
        let suite = "PicSee.Cascade.\(UUID())"
        let sidebar = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { sidebar.removePersistentDomain(forName: suite) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let screen = NSRect(x: 0, y: 100, width: 1440, height: 900)
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
            loadingMode: .background, screenGeometryOverride: (screen, 2), sidebarDefaults: sidebar)
        // Only the temporary 4:3 window matches this existing window near the left edge.
        let front = NSRect(x: 10, y: 200, width: 960, height: 720)
        manager.openViewer(for: fixture, presentsWindow: false, cascadingAfter: [front])
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        let deadline = ContinuousClock.now + .seconds(4)
        while window.frame.width != 1200 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(window.frame.size, NSSize(width: 1200, height: 800))
        XCTAssertEqual(window.frame.midX, screen.midX + 28, accuracy: 1)
        XCTAssertEqual(window.frame.midY, screen.midY - 28, accuracy: 1)
        XCTAssertTrue(screen.contains(window.frame))
    }

    func testTemporaryCascadeDoesNotReplaceFixedFrameOnClose() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let defaults = UserDefaults.standard
        let keys = ["PicSee.FixedWindowFrameEnabled", "PicSee.FixedWindowFrame", WindowFramePreference.defaultsKey]
        let original = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        let base = NSRect(x: screen.minX + 60, y: screen.minY, width: 480, height: 320)
        WindowFramePreference.saveFixedFrame(base)
        WindowFramePreference.setFixedEnabled(true)
        let suite = "PicSee.Cascade.\(UUID())"
        let sidebar = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { sidebar.removePersistentDomain(forName: suite) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate, sidebarDefaults: sidebar)
        manager.openViewer(for: fixture, presentsWindow: false, cascadingAfter: [base])
        let copy = try XCTUnwrap(manager.currentWindow)
        XCTAssertEqual(copy.frame, base.offsetBy(dx: 28, dy: -28))
        XCTAssertEqual(copy.minSize, base.size)
        XCTAssertEqual(copy.maxSize, base.size)
        copy.close()
        XCTAssertEqual(WindowFramePreference.fixedFrame(fitting: screen, minimumSize: .zero), base)
        manager.openViewer(for: fixture, presentsWindow: false)
        defer { manager.currentWindow?.close() }
        XCTAssertEqual(manager.currentWindow?.frame, base)
    }

    func testFixedSidebarReopensWithoutAccumulatingWidth() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let keys = ["PicSee.FixedWindowFrameEnabled", "PicSee.FixedWindowFrame", WindowFramePreference.defaultsKey]
        let original = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let base = NSRect(x: screen.minX + 10, y: screen.minY + 50, width: 480, height: 320)
        WindowFramePreference.saveFixedFrame(base)
        WindowFramePreference.setFixedEnabled(true)
        let suite = "PicSee.FixedSidebar.\(UUID())"
        let sidebar = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { sidebar.removePersistentDomain(forName: suite) }
        let preference = SidebarWindowPreference(defaults: sidebar)
        preference.prefersSidebar = true
        preference.isSidebarVisible = true
        sidebar.set(NSStringFromRect(screen), forKey: "PicSee.FolderOverview.SidebarFrame")
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate, sidebarDefaults: sidebar)
        for _ in 0..<2 {
            manager.openViewer(for: fixture, presentsWindow: false)
            let window = try XCTUnwrap(manager.currentWindow)
            let expanded = SidebarWindowPreference.toggledFrame(from: base, visible: true, in: screen)
            XCTAssertEqual(window.frame, expanded)
            XCTAssertEqual(window.maxSize, expanded.size)
            manager.toggleFolderOverview()
            XCTAssertEqual(window.frame, base)
            manager.toggleFolderOverview()
            XCTAssertEqual(window.frame, expanded)
            manager.captureFixedWindowFrame()
            window.close()
            XCTAssertEqual(WindowFramePreference.fixedFrame(fitting: screen, minimumSize: .zero), base)
        }
    }

    func testOverviewButtonRestoresMinimizedWindowThenClosesIt() async throws {
        _ = NSApplication.shared
        let suite = "PicSee.OverviewToggle.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = SidebarWindowPreference(defaults: defaults)
        preference.prefersSidebar = false
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate, sidebarDefaults: defaults)
        manager.openViewer(for: fixture)
        let viewer = try XCTUnwrap(manager.currentWindow)
        defer { viewer.close() }
        let model = try XCTUnwrap(manager.currentViewModel)
        XCTAssertNil(model.visibleOverviewMode)
        manager.toggleFolderOverview()
        let window = try XCTUnwrap(manager.folderOverview?.window)
        XCTAssertEqual(model.visibleOverviewMode, .window)
        for restoreWithButton in [false, true] {
            let minimized = expectation(forNotification: NSWindow.didMiniaturizeNotification, object: window)
            window.miniaturize(nil)
            await fulfillment(of: [minimized], timeout: 4)
            XCTAssertNil(model.visibleOverviewMode)
            let restored = expectation(forNotification: NSWindow.didDeminiaturizeNotification, object: window)
            if restoreWithButton { manager.toggleFolderOverview() } else { window.deminiaturize(nil) }
            await fulfillment(of: [restored], timeout: 4)
            XCTAssertTrue(manager.folderOverview?.window === window)
            XCTAssertTrue(window.isVisible)
            XCTAssertEqual(model.visibleOverviewMode, .window)
        }
        viewer.makeKeyAndOrderFront(nil)
        manager.toggleFolderOverview()
        XCTAssertNil(manager.folderOverview)
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(model.visibleOverviewMode)
        XCTAssertFalse(preference.prefersSidebar)
        manager.toggleFolderOverview()
        let reopened = try XCTUnwrap(manager.folderOverview?.window)
        XCTAssertEqual(model.visibleOverviewMode, .window)
        reopened.performClose(nil)
        XCTAssertNil(model.visibleOverviewMode)
        XCTAssertNil(manager.folderOverview)
    }

    func testFolderOverviewHasIndependentWindowAndClosesWithViewer() throws {
        _ = NSApplication.shared
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate)
        manager.openViewer(for: fixture, presentsWindow: false)
        let viewer = try XCTUnwrap(manager.currentWindow)
        defer { if manager.hasOpenViewer { viewer.close() } }
        manager.showFolderOverview()
        let overview = try XCTUnwrap(manager.folderOverview)
        XCTAssertFalse(overview.window === viewer)
        XCTAssertTrue(manager.ownsWindow(overview.window))
        overview.window.setFrame(NSRect(origin: viewer.frame.origin, size: NSSize(width: 580, height: 400)), display: true)
        // The zoom controls float over the grid and must not shorten its viewport.
        let host = try XCTUnwrap(overview.window.contentView)
        host.layoutSubtreeIfNeeded()
        func findScrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = findScrollView(in: child) { return scroll }
            }
            return nil
        }
        let scroll = try XCTUnwrap(findScrollView(in: host))
        let viewport = scroll.convert(scroll.bounds, to: host)
        XCTAssertEqual(host.isFlipped ? viewport.maxY : viewport.minY,
                       host.isFlipped ? host.bounds.maxY : host.bounds.minY, accuracy: 1)
        let manualFrame = overview.window.frame
        manager.showFolderOverview()
        XCTAssertEqual(overview.window.frame, manualFrame)
        XCTAssertTrue(manager.folderOverview === overview)
        overview.dismiss(restoreViewerFocus: false)
        XCTAssertNil(manager.folderOverview)
        XCTAssertTrue(manager.hasOpenViewer)
        manager.showFolderOverview()
        let reopened = try XCTUnwrap(manager.folderOverview)
        XCTAssertEqual(reopened.window.frame.size, manualFrame.size)
        viewer.close()
        XCTAssertNil(manager.folderOverview)
        XCTAssertFalse(reopened.window.isVisible)
        XCTAssertFalse(manager.hasOpenViewer)
    }

    func testTitleBarTogglesKeepViewerOpenInBothOverviewModes() throws {
        _ = NSApplication.shared
        let preferences = ViewerPreferences.shared
        let previousTitle = preferences.snapshot.titleBarVisible
        defer { preferences.set(\.titleBarVisible, to: previousTitle) }
        let suite = "PicSee.TitleBarOverview.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        SidebarWindowPreference(defaults: defaults).registerDefaults()
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate, sidebarDefaults: defaults)
        manager.openViewer(for: fixture)
        let window = try XCTUnwrap(manager.currentWindow as? ViewerWindow)
        let model = try XCTUnwrap(manager.currentViewModel)
        defer { window.close() }
        func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.08)) }
        settle()
        XCTAssertFalse(model.isOverviewSidebarVisible)
        for sidebar in [true, false] {
            manager.showFolderOverview(sidebar ? .sidebar : .window)
            settle()
            if !sidebar { manager.folderOverview?.dismiss() }
            for i in 0..<4 {
                let visible = !window.styleMask.contains(.titled)
                if i % 4 < 2 {
                    let canvas = try XCTUnwrap(window.resizeCanvas)
                    canvas.toggleTitleBarForMenu(nil)
                } else {
                    preferences.set(\.titleBarVisible, to: visible)
                }
                settle()
                let canvas = try XCTUnwrap(window.resizeCanvas)
                let layer = try XCTUnwrap(canvas.layer)
                // AppKit must never allocate a backing surface with unbounded pixel dimensions.
                for child in layer.sublayers ?? [] {
                    XCTAssertTrue((child.bounds.width * window.backingScaleFactor).isFinite)
                    XCTAssertTrue((child.bounds.height * window.backingScaleFactor).isFinite)
                }
                XCTAssertTrue(manager.currentWindow === window)
                XCTAssertTrue(window.isVisible)
                XCTAssertTrue(manager.currentViewModel === model)
                XCTAssertTrue(model.isOverviewSidebarVisible == sidebar)
                XCTAssertEqual(window.styleMask.contains(.titled), visible)
                XCTAssertTrue(window.resizeCanvas?.window === window)
                XCTAssertTrue(NSScreen.screens.contains { $0.visibleFrame.intersects(window.frame) })
            }
        }
    }

    func testOverviewSidebarKeepsOneWindowDuringNavigationRotationAndZoom() throws {
        _ = NSApplication.shared
        let preferences = ViewerPreferences.shared
        let original = preferences.snapshot
        defer {
            preferences.set(\.windowFollowsZoomEnabled, to: original.windowFollowsZoomEnabled)
            preferences.set(\.automaticWindowSizeEnabled, to: original.automaticWindowSizeEnabled)
            preferences.set(\.automaticWindowResizeAnimationEnabled, to: original.automaticWindowResizeAnimationEnabled)
            preferences.set(\.fixedWindowEnabled, to: original.fixedWindowEnabled)
        }
        preferences.set(\.fixedWindowEnabled, to: false)
        preferences.set(\.automaticWindowResizeAnimationEnabled, to: false)
        preferences.set(\.automaticWindowSizeEnabled, to: true)
        preferences.set(\.windowFollowsZoomEnabled, to: true)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func sample(_ name: String, _ width: Int, _ height: Int) throws -> URL {
            let url = directory.appendingPathComponent(name)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
            return url.standardizedFileURL
        }
        func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        let landscape = try sample("01.png", 1200, 400)
        let portrait = try sample("02.png", 400, 1600)
        let suite = "PicSee.Sidebar.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        SidebarWindowPreference(defaults: defaults).prefersSidebar = false
        let screen = NSRect(x: 0, y: 0, width: 1200, height: 800)
        func makeManager(_ mode: ImageLoadingMode = .immediate) -> WindowManager {
            WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                          loadingMode: mode, screenGeometryOverride: (screen, 2), sidebarDefaults: defaults)
        }
        let manager = makeManager()
        manager.openViewer(for: landscape)
        let window = try XCTUnwrap(manager.currentWindow as? ViewerWindow)
        let model = try XCTUnwrap(manager.currentViewModel)
        defer { window.close() }
        settle()
        window.setFrame(NSRect(x: 250, y: 250, width: 480, height: 320), display: true)
        let originalFrame = window.frame
        manager.toggleFolderOverview()
        let detached = try XCTUnwrap(manager.folderOverview)
        manager.showFolderOverview(.sidebar)
        settle()
        XCTAssertFalse(detached.window.isVisible)
        XCTAssertNil(manager.folderOverview)
        XCTAssertTrue(model.isOverviewSidebarVisible)
        let frame = window.frame
        XCTAssertEqual(frame, NSRect(x: originalFrame.minX, y: originalFrame.minY,
                                      width: originalFrame.width + 215, height: originalFrame.height))
        let canvas = try XCTUnwrap(window.resizeCanvas)
        XCTAssertLessThan(canvas.bounds.width, window.contentView!.bounds.width)
        model.selectOverviewImage(portrait)
        settle()
        XCTAssertEqual(model.currentURL, portrait)
        let portraitFrame = window.frame
        XCTAssertGreaterThan(portraitFrame.height, frame.height)
        XCTAssertEqual(canvas.bounds.width, window.contentView!.bounds.width - 215, accuracy: 1)
        model.rotateLeft()
        settle()
        XCTAssertGreaterThan(window.frame.width, portraitFrame.width)
        XCTAssertLessThan(window.frame.height, portraitFrame.height)
        model.zoomIn()
        settle()
        XCTAssertTrue(model.isOverviewSidebarVisible)
        XCTAssertEqual(canvas.bounds.width, window.contentView!.bounds.width - 215, accuracy: 1)
        model.navigateToPrevious()
        settle()
        XCTAssertEqual(model.currentURL, landscape)
        XCTAssertNotEqual(window.frame.size, portraitFrame.size)
        // Toggle from the live frame without saving a separate sidebar frame.
        window.setFrame(NSRect(x: 160, y: 160, width: 790, height: 460), display: true)
        let manualFrame = window.frame
        let canvasWidth = canvas.bounds.width
        // A surrounding SwiftUI animation must not slide the sidebar or resize the canvas.
        withAnimation(.linear(duration: 1)) { manager.toggleFolderOverview() }
        XCTAssertFalse(model.isOverviewSidebarVisible)
        XCTAssertEqual(window.frame.minX, manualFrame.minX)
        XCTAssertEqual(window.frame.width, manualFrame.width - 215)
        XCTAssertEqual(canvas.bounds.width, canvasWidth, accuracy: 1)
        settle()
        XCTAssertEqual(window.frame, NSRect(x: manualFrame.minX, y: manualFrame.minY,
                                             width: manualFrame.width - 215, height: manualFrame.height))
        let collapsed = makeManager()
        collapsed.openViewer(for: portrait, presentsWindow: false)
        XCTAssertFalse(try XCTUnwrap(collapsed.currentViewModel).isOverviewSidebarVisible)
        XCTAssertEqual(try XCTUnwrap(collapsed.currentViewModel).overviewMode, .sidebar)
        collapsed.currentWindow?.close()

        withAnimation(.linear(duration: 1)) { manager.toggleFolderOverview() }
        XCTAssertEqual(window.frame, manualFrame)
        XCTAssertEqual(canvas.bounds.width, canvasWidth, accuracy: 1)
        settle()
        XCTAssertEqual(window.frame, manualFrame)
        XCTAssertEqual(canvas.bounds.width, canvasWidth, accuracy: 1)
        let reopened = makeManager(.background)
        reopened.openViewer(for: portrait)
        let deadline = Date().addingTimeInterval(4)
        while reopened.currentViewModel?.image == nil && Date() < deadline { settle() }
        settle()
        XCTAssertNotNil(reopened.currentViewModel?.image)
        XCTAssertTrue(reopened.currentViewModel?.isOverviewSidebarVisible == true)
        XCTAssertEqual(reopened.currentWindow?.frame.size, portraitFrame.size)
        XCTAssertNotEqual(reopened.currentWindow?.frame, manualFrame)
        XCTAssertNil(defaults.object(forKey: "PicSee.FolderOverview.SidebarFrame"))
        reopened.currentWindow?.close()
        XCTAssertTrue(model.isOverviewSidebarVisible)
        manager.showFolderOverview(.window)
        settle()
        XCTAssertFalse(model.isOverviewSidebarVisible)
        XCTAssertTrue(manager.folderOverview?.window.isVisible == true)
        XCTAssertTrue(preferences.snapshot.windowFollowsZoomEnabled)
        XCTAssertTrue(preferences.snapshot.automaticWindowSizeEnabled)
        model.navigateToNext()
        settle()
        XCTAssertNotEqual(window.frame.size, manualFrame.size)
        SidebarWindowPreference(defaults: defaults).registerDefaults()
        let normal = makeManager()
        normal.openViewer(for: landscape, presentsWindow: false)
        XCTAssertFalse(try XCTUnwrap(normal.currentViewModel).isOverviewSidebarVisible)
        normal.currentWindow?.close()
    }

    func testClosedViewerReleasesWindowAndImageModel() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("sample.png")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)

        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate)
        for _ in 0..<2 {
            weak var window: NSWindow?
            weak var model: ImageViewerViewModel?
            try autoreleasepool {
                manager.openViewer(for: url)
                let viewer = try XCTUnwrap(manager.currentWindow as? ViewerWindow)
                window = viewer
                model = manager.currentViewModel
                viewer.contentView?.layoutSubtreeIfNeeded()
                XCTAssertNotNil(viewer.resizeCanvas)
                XCTAssertNotNil(model?.image)
                viewer.close()
                XCTAssertNil(manager.currentWindow)
            }
            for _ in 0..<100 {
                if window == nil && model == nil { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertNil(window)
            XCTAssertNil(model)
        }
    }

    func testTitledWindowNonContentTopAreaIsTitleBar() {
        let contentLayoutRect = NSRect(x: 0, y: 0, width: 640, height: 420)

        XCTAssertTrue(ViewerWindow.isTitleBarPoint(
            NSPoint(x: 320, y: 432),
            contentLayoutRect: contentLayoutRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable]
        ))
    }

    func testTitledWindowContentAreaIsNotTitleBar() {
        let contentLayoutRect = NSRect(x: 0, y: 0, width: 640, height: 420)

        XCTAssertFalse(ViewerWindow.isTitleBarPoint(
            NSPoint(x: 320, y: 210),
            contentLayoutRect: contentLayoutRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable]
        ))
    }

    func testBorderlessWindowHasNoSystemTitleBarHitArea() {
        let contentLayoutRect = NSRect(x: 0, y: 0, width: 640, height: 420)

        XCTAssertFalse(ViewerWindow.isTitleBarPoint(
            NSPoint(x: 320, y: 432),
            contentLayoutRect: contentLayoutRect,
            styleMask: [.borderless, .resizable, .fullSizeContentView]
        ))
    }

    func testTemporaryDesktopFullScreenUsesVisibleFrameAndStoresCurrentFrame() {
        let currentFrame = NSRect(x: 100, y: 90, width: 640, height: 420)
        let visibleFrame = NSRect(x: 0, y: 25, width: 1440, height: 875)

        let transition = ViewerWindow.temporaryDesktopFullScreenTransition(
            currentFrame: currentFrame,
            visibleFrame: visibleFrame,
            restoreFrame: nil,
            fallbackFrame: nil
        )

        XCTAssertEqual(transition.nextFrame, visibleFrame)
        XCTAssertEqual(transition.nextRestoreFrame, currentFrame)
    }

    func testTemporaryDesktopFullScreenRestoresSavedFrame() {
        let currentFrame = NSRect(x: 0, y: 25, width: 1440, height: 875)
        let restoreFrame = NSRect(x: 100, y: 90, width: 640, height: 420)
        let visibleFrame = NSRect(x: 0, y: 25, width: 1440, height: 875)

        let transition = ViewerWindow.temporaryDesktopFullScreenTransition(
            currentFrame: currentFrame,
            visibleFrame: visibleFrame,
            restoreFrame: restoreFrame,
            fallbackFrame: nil
        )

        XCTAssertEqual(transition.nextFrame, restoreFrame)
        XCTAssertNil(transition.nextRestoreFrame)
    }

    func testAlreadyDesktopFullScreenUsesFallbackFrameWhenNoSavedRestoreFrame() {
        let visibleFrame = NSRect(x: 0, y: 25, width: 1440, height: 875)
        let fallbackFrame = NSRect(x: 320, y: 190, width: 800, height: 520)

        let transition = ViewerWindow.temporaryDesktopFullScreenTransition(
            currentFrame: visibleFrame,
            visibleFrame: visibleFrame,
            restoreFrame: nil,
            fallbackFrame: fallbackFrame
        )

        XCTAssertEqual(transition.nextFrame, fallbackFrame)
        XCTAssertNil(transition.nextRestoreFrame)
    }

    func testTemporaryDesktopFullScreenFallbackPrefersFixedRestoreFrame() {
        let suitableFrame = NSRect(x: 320, y: 190, width: 800, height: 520)
        let fixedRestoreFrame = NSRect(x: 120, y: 80, width: 640, height: 420)

        XCTAssertEqual(
            ViewerWindow.temporaryDesktopFullScreenFallbackFrame(
                suitableFrame: suitableFrame,
                fixedRestoreFrame: fixedRestoreFrame
            ),
            fixedRestoreFrame
        )
    }

    func testTemporaryDesktopFullScreenFallbackUsesSuitableFrameWithoutFixedRestoreFrame() {
        let suitableFrame = NSRect(x: 320, y: 190, width: 800, height: 520)

        XCTAssertEqual(
            ViewerWindow.temporaryDesktopFullScreenFallbackFrame(
                suitableFrame: suitableFrame,
                fixedRestoreFrame: nil
            ),
            suitableFrame
        )
    }

    func testHiddenTitleBarTopDragRegionDoubleClickRequestsDesktopFillToggle() {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 640, height: 420), backend: .vision)
        view.titleBarVisible = false

        XCTAssertTrue(view.debugShouldToggleDesktopFillOnMouseDown(clickCount: 2, at: CGPoint(x: 320, y: 410)))
    }

    func testHiddenTitleBarTopDragRegionSingleClickDoesNotRequestDesktopFillToggle() {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 640, height: 420), backend: .vision)
        view.titleBarVisible = false

        XCTAssertFalse(view.debugShouldToggleDesktopFillOnMouseDown(clickCount: 1, at: CGPoint(x: 320, y: 410)))
    }

    func testParameterToggleOnlyChangesTargetViewer() async throws {
        let key = ViewerOverlayPreference.imageParametersVisibleDefaultsKey
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: key)
        let managers = (0..<2).map { _ in
            WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(), loadingMode: .immediate)
        }
        defer {
            managers.forEach { $0.currentWindow?.close() }
            defaults.set(original, forKey: key)
            ViewerPreferences.shared.reload()
        }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        func canvas(in view: NSView) -> CanvasNSView? {
            (view as? CanvasNSView) ?? view.subviews.lazy.compactMap { canvas(in: $0) }.first
        }
        let canvases = try managers.map { manager in
            manager.openViewer(for: fixture)
            let host = try XCTUnwrap(manager.currentWindow?.contentView)
            host.layoutSubtreeIfNeeded()
            return try XCTUnwrap(canvas(in: host))
        }
        let initial = canvases[0].imageParametersVisible
        NotificationCenter.default.post(name: ViewerOverlayPreference.toggleImageParametersNotification,
                                        object: managers[0].currentWindow)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(canvases.map(\.imageParametersVisible), [!initial, initial])
        ViewerPreferences.shared.set(\.imageParametersVisible, to: initial)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(canvases.map(\.imageParametersVisible), [initial, initial])
    }

    func testNativeFullScreenBlocksDesktopFillAndCornerResize() {
        let window = ViewerWindow(contentRect: NSRect(x: 100, y: 80, width: 640, height: 420),
                                  styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 640, height: 420), backend: .vision)
        window.contentView = view
        window.prepareStyleMaskForNativeFullScreen()
        view.titleBarVisible = false
        let point = CGPoint(x: 1, y: view.bounds.maxY - 1)
        XCTAssertNil(view.debugResizeAnchor(at: point))
        XCTAssertFalse(view.debugShouldToggleDesktopFillOnMouseDown(clickCount: 2, at: point))
        window.toggleTemporaryDesktopFullScreen()
        XCTAssertFalse(window.isTemporaryDesktopFullScreenActive)
        window.restoreStyleMaskAfterFailedFullScreenEntry()
    }

    func testNormalWindowUsesCurrentFrameForPersistence() {
        let window = ViewerWindow(
            contentRect: NSRect(x: 100, y: 80, width: 800, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        XCTAssertEqual(window.persistableFrame, window.frame)
    }

    func testNativeFullScreenTransitionUsesCapturedFrameForPersistence() {
        let window = ViewerWindow(
            contentRect: NSRect(x: 100, y: 80, width: 800, height: 600),
            styleMask: [.borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let originalFrame = window.frame

        window.prepareStyleMaskForNativeFullScreen()
        window.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 900), display: false)

        XCTAssertEqual(window.persistableFrame, originalFrame)
    }

    func testFullScreenWithoutSnapshotHasNoPersistableFrame() {
        XCTAssertNil(ViewerWindow.persistableFrame(
            currentFrame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            capturedFrame: nil,
            isFullScreen: true
        ))
    }

    func testHiddenTitleBarExitRestoresOriginalFrame() {
        assertNativeFullScreenExit(
            entryMask: [.borderless, .resizable, .fullSizeContentView],
            exitMask: [.borderless, .resizable, .fullSizeContentView]
        )
    }

    func testChangingFromHiddenToVisibleTitleBarInFullScreenRestoresOriginalFrame() {
        assertNativeFullScreenExit(
            entryMask: [.borderless, .resizable, .fullSizeContentView],
            exitMask: [.titled, .closable, .miniaturizable, .resizable]
        )
    }

    func testChangingFromVisibleToHiddenTitleBarInFullScreenRestoresOriginalFrame() {
        assertNativeFullScreenExit(
            entryMask: [.titled, .closable, .miniaturizable, .resizable],
            exitMask: [.borderless, .resizable, .fullSizeContentView]
        )
    }

    func testFailedNativeFullScreenEntryRestoresOriginalStyleMaskOnce() {
        let originalMask: NSWindow.StyleMask = [.borderless, .resizable, .fullSizeContentView]
        let window = ViewerWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: originalMask,
            backing: .buffered,
            defer: false
        )
        let originalFrame = window.frame

        window.prepareStyleMaskForNativeFullScreen()
        XCTAssertTrue(window.styleMask.contains(.titled))
        window.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 900), display: false)

        window.restoreStyleMaskAfterFailedFullScreenEntry()
        XCTAssertEqual(window.styleMask, originalMask)
        XCTAssertEqual(window.frame, originalFrame)

        let normalFrameAfterCleanup = NSRect(x: 180, y: 140, width: 720, height: 480)
        window.setFrame(normalFrameAfterCleanup, display: false)
        XCTAssertEqual(window.persistableFrame, normalFrameAfterCleanup)

        window.styleMask = [.titled, .resizable]
        window.restoreStyleMaskAfterFailedFullScreenEntry()
        XCTAssertEqual(window.styleMask, [.titled, .resizable])
    }

    func testSuccessfulNativeFullScreenExitClearsSavedStyleMask() {
        let originalMask: NSWindow.StyleMask = [.borderless, .resizable, .fullSizeContentView]
        let window = ViewerWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: originalMask,
            backing: .buffered,
            defer: false
        )

        window.prepareStyleMaskForNativeFullScreen()
        XCTAssertTrue(window.completeNativeFullScreenExit(restoring: originalMask))

        let normalFrameAfterCleanup = NSRect(x: 180, y: 140, width: 720, height: 480)
        window.setFrame(normalFrameAfterCleanup, display: false)
        XCTAssertEqual(window.persistableFrame, normalFrameAfterCleanup)

        window.styleMask = [.titled, .resizable]
        window.restoreStyleMaskAfterFailedFullScreenEntry()

        XCTAssertEqual(window.styleMask, [.titled, .resizable])
    }

    func testRepeatedNativeFullScreenPreparationPreservesOriginalStyleMask() {
        let originalMask: NSWindow.StyleMask = [.borderless, .resizable, .fullSizeContentView]
        let window = ViewerWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: originalMask,
            backing: .buffered,
            defer: false
        )
        let originalFrame = window.frame

        window.prepareStyleMaskForNativeFullScreen()
        window.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 900), display: false)
        window.prepareStyleMaskForNativeFullScreen()
        window.restoreStyleMaskAfterFailedFullScreenEntry()

        XCTAssertEqual(window.styleMask, originalMask)
        XCTAssertEqual(window.frame, originalFrame)
    }

    private func assertNativeFullScreenExit(
        entryMask: NSWindow.StyleMask,
        exitMask: NSWindow.StyleMask,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let window = ViewerWindow(
            contentRect: NSRect(x: 100, y: 80, width: 800, height: 600),
            styleMask: entryMask,
            backing: .buffered,
            defer: false
        )
        let originalFrame = window.frame

        window.prepareStyleMaskForNativeFullScreen()
        window.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 900), display: false)

        XCTAssertTrue(
            window.completeNativeFullScreenExit(restoring: exitMask),
            file: file,
            line: line
        )
        XCTAssertEqual(window.frame, originalFrame, file: file, line: line)
        XCTAssertEqual(window.styleMask, exitMask, file: file, line: line)

        let frameAfterExit = window.frame
        XCTAssertFalse(
            window.completeNativeFullScreenExit(restoring: entryMask),
            file: file,
            line: line
        )
        XCTAssertEqual(window.frame, frameAfterExit, file: file, line: line)
    }
}
