import AppKit
import SwiftUI
import XCTest
@testable import PicSee

@MainActor
final class ScreenshotNavigationInteractionTests: XCTestCase {
    func testRatingToggleKeepsThumbnailMounted() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ViewerPreferences(defaults: defaults)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: fixture,
            ratingStore: PhotoRatings(directory: directory), defaults: defaults)
        defer { model.closeViewer() }
        var appearances = 0
        var disappearances = 0
        let probe = Color.clear
            .onAppear { appearances += 1 }
            .onDisappear { disappearances += 1 }
            .modifier(ThumbnailRating(model: model, url: fixture))
            .id(fixture)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: probe)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        for enabled in [false, true, false, true, false] {
            prefs.set(\.ratingsEnabled, to: enabled)
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            XCTAssertEqual(model.ratingsEnabled, enabled)
        }
        XCTAssertEqual(appearances, 1)
        XCTAssertEqual(disappearances, 0)
    }

    func testPhotoRatingRemainsClickableWithHiddenToolbarAndEitherClosePosition() throws {
        let prefs = ViewerPreferences.shared
        let saved = prefs.snapshot
        defer {
            prefs.set(\.closeButtonOnLeft, to: saved.closeButtonOnLeft)
            prefs.set(\.fileInfoVisible, to: saved.fileInfoVisible)
            prefs.set(\.titleBarVisible, to: saved.titleBarVisible)
            prefs.setToolbarMode(saved.toolbarMode)
        }
        prefs.set(\.titleBarVisible, to: false)
        prefs.setToolbarMode(.hidden)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ViewerPreferencesSnapshot.ratingsKey)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: fixture,
            ratingStore: PhotoRatings(directory: directory), defaults: defaults)
        let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
            onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 260),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        for (left, info, stars) in [(false, true, 3), (true, false, 4), (true, true, 5), (false, false, 2)] {
            prefs.set(\.closeButtonOnLeft, to: left)
            prefs.set(\.fileInfoVisible, to: info)
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            let center = host.bounds.width - (left ? 12 : 68) - 64.5
            let point = CGPoint(x: center + CGFloat(stars - 3) * 23, y: host.bounds.height - 27)
            try send([(.leftMouseDown, point), (.leftMouseUp, point)], to: window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            XCTAssertEqual(model.ratings[model.currentURL], stars)
        }
    }

    func testToolbarPinOnlyTogglesTheCurrentViewer() throws {
        let originalToolbar = ViewerOverlayPreference.toolbarMode()
        let originalGlobal = WindowPinningPreference.isEnabled()
        let preferences = ViewerPreferences.shared
        defer {
            preferences.setToolbarMode(originalToolbar)
            preferences.set(\.alwaysOnTopEnabled, to: originalGlobal)
        }
        preferences.setToolbarMode(.always)
        preferences.set(\.alwaysOnTopEnabled, to: false)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate)
        manager.openViewer(for: fixture, presentsWindow: false)
        let window = try XCTUnwrap(manager.currentWindow as? ViewerWindow)
        defer { window.close() }
        window.setContentSize(NSSize(width: 800, height: 600))
        window.orderFront(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        let host = try XCTUnwrap(window.contentView)
        let x = host.bounds.midX - ViewerToolbarMetrics.viewerWidth / 2
            + ViewerToolbarMetrics.viewerHorizontalPadding + ViewerToolbarMetrics.viewerButtonSize / 2
            + 7 * (ViewerToolbarMetrics.viewerButtonSize + ViewerToolbarMetrics.viewerSpacing)
        let button = CGPoint(x: x, y: 31)
        func clickPin() throws {
            try send([(.leftMouseDown, button), (.leftMouseUp, button)], to: window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        try clickPin()
        XCTAssertEqual(window.level.rawValue, 50)
        XCTAssertFalse(WindowPinningPreference.isEnabled())
        preferences.set(\.alwaysOnTopEnabled, to: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        try clickPin()
        XCTAssertTrue(WindowPinningPreference.isEnabled())
        XCTAssertEqual(window.level, .normal)
        try clickPin()
        XCTAssertEqual(window.level.rawValue, 50)
        XCTAssertTrue(WindowPinningPreference.isEnabled())
        preferences.set(\.alwaysOnTopEnabled, to: false)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(window.level, .normal)
    }

    func testToolbarImageInfoButtonTogglesExistingPreference() throws {
        let originalDetails = ViewerOverlayPreference.isImageParametersVisible()
        let originalToolbar = ViewerOverlayPreference.toolbarMode()
        defer {
            ViewerOverlayPreference.setImageParametersVisible(originalDetails)
            ViewerOverlayPreference.setToolbarMode(originalToolbar)
        }
        ViewerOverlayPreference.setImageParametersVisible(false)
        ViewerOverlayPreference.setToolbarMode(.always)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: fixture)
        let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
            onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))

        let cropX = host.bounds.midX + ViewerToolbarMetrics.viewerWidth / 2
            - ViewerToolbarMetrics.viewerHorizontalPadding - ViewerToolbarMetrics.viewerButtonSize / 2
        let infoX = cropX - ViewerToolbarMetrics.viewerButtonSize - 2 * ViewerToolbarMetrics.viewerSpacing
            - 2 * ViewerToolbarMetrics.viewerDividerPadding - 1
        let button = CGPoint(x: infoX, y: 31)
        for visible in [true, false] {
            try send([(.leftMouseDown, button), (.leftMouseUp, button)], to: window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(ViewerOverlayPreference.isImageParametersVisible(), visible)
        }
    }

    func testScreenshotOverlayMatchesWidthAndActualSizeViews() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 2400,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let url = directory.appendingPathComponent("long.png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        for mode in [ImageDisplayMode.fitWidth, .actualSize] {
            let suite = "PicSee.ScreenshotDisplayMode.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            ImageDisplayPreference.setMode(mode, in: defaults)
            let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: url, defaults: defaults)
            let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
                onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(150))
            let viewer: CanvasNSView = try XCTUnwrap(find(in: host))
            viewer.debugCancelTextRecognition()
            NotificationCenter.default.post(name: ViewerOverlayPreference.beginScreenshotNotification, object: window)
            try await Task.sleep(for: .milliseconds(150))
            let editor: ScreenshotCanvasNSView = try XCTUnwrap(find(in: host))
            let visibleImage = viewer.debugGeometry.imageRect
            let overlayImage = try XCTUnwrap(editor.displayImageRect)
            XCTAssertEqual(overlayImage.minX, visibleImage.minX, accuracy: 0.001, "\(mode)")
            XCTAssertEqual(overlayImage.minY, visibleImage.minY, accuracy: 0.001, "\(mode)")
            XCTAssertEqual(overlayImage.width, visibleImage.width, accuracy: 0.001, "\(mode)")
            XCTAssertEqual(overlayImage.height, visibleImage.height, accuracy: 0.001, "\(mode)")
            let exportScale = ScreenshotExportSizeMode.displayPixelScale(
                imageDisplayScale: overlayImage.width / editor.document.pixelSize.width,
                screenScale: window.backingScaleFactor)
            XCTAssertEqual(exportScale, viewer.debugGeometry.pixelDisplayScale, accuracy: 0.001, "\(mode)")

            let visible = visibleImage.intersection(editor.bounds)
            let start = CGPoint(x: visible.minX + visible.width * 0.25, y: visible.minY + visible.height * 0.75)
            let end = CGPoint(x: visible.minX + visible.width * 0.6, y: visible.minY + visible.height * 0.4)
            try send([(.leftMouseDown, editor.convert(start, to: nil)),
                      (.leftMouseDragged, editor.convert(end, to: nil)),
                      (.leftMouseUp, editor.convert(end, to: nil))], to: window)
            let crop = try XCTUnwrap(editor.document.state.selection)
            let scale = viewer.debugGeometry.displayScale
            XCTAssertEqual(crop.minX, (start.x - visibleImage.minX) / scale, accuracy: 0.01)
            XCTAssertEqual(crop.minY, (end.y - visibleImage.minY) / scale, accuracy: 0.01)
            XCTAssertEqual(crop.width, (end.x - start.x) / scale, accuracy: 0.01)
            XCTAssertEqual(crop.height, (start.y - end.y) / scale, accuracy: 0.01)
            editor.onCancel?()
        }
    }

    func testSelectionReceivesMouseDragImmediatelyAfterNavigation() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = (0..<3).map { directory.appendingPathComponent("\($0).png") }
        for (index, url) in urls.enumerated() {
            let source = index == 1 ? "xiaohongshu-picsee-crop-annotate.png" : "Tests/Fixtures/ocr-test.png"
            try FileManager.default.copyItem(at: root.appendingPathComponent(source), to: url)
        }
        for repeatCount in [0, 1, 3] {
            for delay in [0.0, 0.01, 0.05, 0.18, 0.3] {
                let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: urls[0], finderOrderProvider: ScreenshotTestOrder(urls: urls))
                let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
                    onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFront(nil)
                defer { window.orderOut(nil) }
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                let canvas: CanvasNSView = try XCTUnwrap(find(in: host))
                canvas.motionPreference = { false }
                for index in 0..<repeatCount {
                    if index == 2 { model.navigateToPrevious() } else { model.navigateToNext() }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
                }
                if delay > 0 { RunLoop.current.run(until: Date().addingTimeInterval(delay)) }
                let button = CGPoint(x: host.bounds.midX + ViewerToolbarMetrics.viewerWidth / 2
                    - ViewerToolbarMetrics.viewerHorizontalPadding - ViewerToolbarMetrics.viewerButtonSize / 2, y: 40)
                try send([(.leftMouseDown, button), (.leftMouseUp, button)], to: window)
                let deadline = Date().addingTimeInterval(0.5)
                while (find(in: host) as ScreenshotCanvasNSView?) == nil && Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.001))
                }
                let editor: ScreenshotCanvasNSView = try XCTUnwrap(find(in: host), "repeat=\(repeatCount), delay=\(delay)")
                XCTAssertTrue(model.isScreenshotEditing)
                let rect = try XCTUnwrap(editor.displayImageRect)
                let start = editor.convert(CGPoint(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.65), to: nil)
                let end = editor.convert(CGPoint(x: rect.minX + rect.width * 0.65, y: rect.minY + rect.height * 0.4), to: nil)
                try send([(.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)], to: window)
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                XCTAssertTrue(editor.document.canExport,
                    "Screenshot must receive the first selection drag: repeat=\(repeatCount), delay=\(delay)")
                // Finish closing the previous session, then switch and reopen immediately.
                let previousDocument = editor.document
                editor.onCancel?()
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                model.navigate(to: model.currentURL == urls[0] ? urls[1] : urls[0])
                model.zoomScale = 0.25
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
                try send([(.leftMouseDown, button), (.leftMouseUp, button)], to: window)
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                let reopened: ScreenshotCanvasNSView = try XCTUnwrap(find(in: host))
                XCTAssertTrue(model.isScreenshotEditing)
                XCTAssertFalse(reopened.document === previousDocument, "Reopening must bind the new image document")
                let reopenedRect = try XCTUnwrap(reopened.displayImageRect)
                // Reproduce the small-image case: start in the surrounding blank
                // space and drag into the image through the real window event path.
                let reopenedStart = reopened.convert(CGPoint(x: reopenedRect.minX - 24, y: reopenedRect.maxY + 24), to: nil)
                let reopenedEnd = reopened.convert(CGPoint(x: reopenedRect.midX, y: reopenedRect.midY), to: nil)
                try send([(.leftMouseDown, reopenedStart), (.leftMouseDragged, reopenedEnd), (.leftMouseUp, reopenedEnd)], to: window)
                XCTAssertTrue(reopened.document.canExport)
                let crop = try XCTUnwrap(reopened.document.state.selection)
                XCTAssertEqual(crop.minX, 0, accuracy: 0.01)
                XCTAssertEqual(crop.maxY, reopened.document.pixelSize.height, accuracy: 0.01)
            }
        }
    }

    private func find<T: NSView>(in view: NSView) -> T? {
        if let result = view as? T { return result }
        return view.subviews.lazy.compactMap { self.find(in: $0) as T? }.first
    }

    private func send(_ samples: [(NSEvent.EventType, CGPoint)], to window: NSWindow) throws {
        // Queue the release before dispatching mouseDown: native controls can run
        // their own tracking loop and consume the remaining gesture synchronously.
        for (type, point) in samples.reversed() {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            NSApp.postEvent(event, atStart: true)
        }
        while let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
            until: Date(), inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
    }

}

private struct ScreenshotTestOrder: FinderFolderOrderProviding {
    let urls: [URL]
    func orderedURLs(for folderURL: URL) async -> [URL]? { urls }
}
