import AppKit
import XCTest
@testable import PicSee

@MainActor
final class ViewerWindowTests: XCTestCase {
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
