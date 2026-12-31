import AppKit
import XCTest
@testable import PicSee

@MainActor
final class ImageDefaultDisplayInteractionTests: XCTestCase {
    func testWindowFollowsZoomCoversEdgesAtFractionalScales() throws {
        let suite = "PicSee.Zoom.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WindowFollowsZoomPreference.setEnabled(true, in: defaults)
        let (window, canvas) = fixture(defaults: defaults)
        defer { window.close() }
        window.center()
        window.testScale = 2
        canvas.displayMode = .actualSize
        canvas.image = try bitmapImage(width: 1400, height: 787)
        canvas.debugCancelTextRecognition()
        let layer = try XCTUnwrap(canvas.debugRotationLayer)
        // Include fractional scales displayed as 85% and 121% in the viewer.
        for (id, scale) in [0.846, 1.2102, 0.85, 1.21, 0.9361, 1.0345].enumerated() {
            canvas.applyToolbarZoom(request: .init(id: id, multiplier: scale / canvas.debugGeometry.pixelDisplayScale))
            canvas.layoutSubtreeIfNeeded()
            XCTAssertTrue(layer.frame.insetBy(dx: -0.0001, dy: -0.0001).contains(canvas.bounds))
            XCTAssertEqual(layer.bounds.width / layer.bounds.height, 1400.0 / 787, accuracy: 0.0001)
            XCTAssertEqual(canvas.debugGeometry.pixelDisplayScale, scale, accuracy: 0.0001)
            XCTAssertFalse(canvas.debugGeometry.shouldShowMinimap)
        }
    }

    func testFollowingPinchBatchesBothDirectionsAndCancelsOnNavigation() async throws {
        let suite = "PicSee.Zoom.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WindowFollowsZoomPreference.setEnabled(true, in: defaults)
        let (window, canvas) = fixture(defaults: defaults)
        defer { window.close() }
        window.center()
        canvas.image = try bitmapImage(width: 1600, height: 1200)
        canvas.debugCancelTextRecognition()
        canvas.layoutSubtreeIfNeeded()
        var width: CGFloat = 400
        for delta: CGFloat in [0.005, -0.01] {
            window.resizeCount = 0
            for _ in 0..<24 {
                canvas.magnify(with: DefaultDisplayScrollEvent(delta: delta))
                width *= 1 + delta
            }
            canvas.magnify(with: DefaultDisplayScrollEvent(delta: 0))
            XCTAssertEqual(window.resizeCount, 0)
            try await settle()
            XCTAssertEqual(window.resizeCount, 1)
            XCTAssertEqual(canvas.debugGeometry.displaySize.width, width, accuracy: 0.01)
        }
        canvas.magnify(with: DefaultDisplayScrollEvent(delta: 0.2))
        canvas.image = try bitmapImage(width: 1200, height: 900)
        canvas.debugCancelTextRecognition()
        try await settle()
        XCTAssertEqual(window.resizeCount, 1)
        XCTAssertEqual(canvas.zoomScale, 1)
    }

    func testWindowFollowsZoomBatchesWheelBurst() async throws {
        let suite = "PicSee.Zoom.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WindowFollowsZoomPreference.setEnabled(true, in: defaults)
        let (window, canvas) = fixture(defaults: defaults)
        defer { window.close() }
        window.center()
        canvas.image = try bitmapImage(width: 1600, height: 1200)
        canvas.debugCancelTextRecognition()
        canvas.layoutSubtreeIfNeeded()
        let event = DefaultDisplayScrollEvent()
        window.resizeCount = 0
        for _ in 0..<24 { canvas.scrollWheel(with: event) }
        try await settle()
        XCTAssertEqual(window.resizeCount, 1)
        XCTAssertEqual(canvas.debugGeometry.displaySize.width, 400 * exp(-24 * 0.018), accuracy: 0.01)

        // A wheel event queued just before navigation belongs to the previous image.
        canvas.scrollWheel(with: event)
        canvas.image = try bitmapImage(width: 1200, height: 900)
        canvas.debugCancelTextRecognition()
        try await settle()
        XCTAssertEqual(window.resizeCount, 1)
        XCTAssertEqual(canvas.zoomScale, 1)
    }

    func testWindowFollowsZoomWithoutChangingDefaultDisplayMode() throws {
        let suite = "PicSee.Zoom.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ViewerPreferences(defaults: defaults)
        XCTAssertFalse(preferences.snapshot.windowFollowsZoomEnabled)
        preferences.set(\.windowFollowsZoomEnabled, to: true)
        XCTAssertTrue(ViewerPreferences(defaults: defaults).snapshot.windowFollowsZoomEnabled)
        for mode in ImageDisplayMode.allCases {
            let (window, canvas) = fixture(defaults: defaults)
            defer { window.close() }
            window.center()
            window.testScale = 2
            canvas.displayMode = mode
            canvas.image = try bitmapImage(width: 800, height: 600)
            canvas.debugCancelTextRecognition()
            canvas.layoutSubtreeIfNeeded()
            let start = window.frame
            canvas.applyToolbarZoom(request: .init(id: 1, multiplier: 1.25))
            XCTAssertEqual(window.frame.size, CGSize(width: 500, height: 375))
            XCTAssertEqual(window.frame.midX, start.midX, accuracy: 1)
            XCTAssertEqual(window.frame.midY, start.midY, accuracy: 1)
            XCTAssertEqual(canvas.debugGeometry.displaySize.width, 500, accuracy: 0.01)
            canvas.applyToolbarZoom(request: .init(id: 2, multiplier: 0.8))
            XCTAssertEqual(window.frame.size, start.size)
            XCTAssertEqual(canvas.debugGeometry.displaySize.width, 400, accuracy: 0.01)
            XCTAssertEqual(canvas.displayMode, mode)
        }
    }

    func testWindowFollowsZoomRespectsFixedFullScreenAndSizeLimits() throws {
        let suite = "PicSee.Zoom.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WindowFollowsZoomPreference.setEnabled(true, in: defaults)
        let (window, canvas) = fixture(defaults: defaults)
        defer { window.close() }
        window.center()
        window.minSize = .zero
        canvas.image = try bitmapImage(width: 800, height: 600)
        canvas.debugCancelTextRecognition()
        let start = window.frame
        canvas.fixedWindowEnabled = true
        canvas.applyToolbarZoom(request: .init(id: 1, multiplier: 2))
        XCTAssertEqual(window.frame, start)
        canvas.fixedWindowEnabled = false
        window.testFullScreen = true
        canvas.applyToolbarZoom(request: .init(id: 2, multiplier: 0.5))
        XCTAssertEqual(window.frame, start)
        window.testFullScreen = false
        canvas.applyToolbarZoom(request: .init(id: 3, multiplier: 0.5))
        XCTAssertEqual(window.frame.size, CGSize(width: 320, height: 220))
        XCTAssertEqual(canvas.debugGeometry.displaySize.width, 200, accuracy: 0.01)
        let screen = try XCTUnwrap(window.screen)
        canvas.applyToolbarZoom(request: .init(id: 4, multiplier: 30))
        XCTAssertTrue(screen.visibleFrame.contains(window.frame))
        XCTAssertTrue(canvas.debugGeometry.canPan)
        let scale = canvas.debugGeometry.displayScale
        canvas.applyToolbarZoom(request: .init(id: 5, multiplier: 1.2))
        XCTAssertGreaterThan(canvas.debugGeometry.displayScale, scale)
    }

    func testCornerDragFollowsImageAfterZoomInEveryDisplayMode() throws {
        let suite = "PicSee.Resize.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WindowFollowsZoomPreference.setEnabled(true, in: defaults)
        for mode in ImageDisplayMode.allCases {
            let (window, canvas) = fixture(defaults: defaults)
            defer { window.close() }
            window.center()
            window.testScale = 2
            canvas.titleBarVisible = false
            canvas.displayMode = mode
            canvas.image = try bitmapImage(width: 800, height: 600)
            canvas.debugCancelTextRecognition()
            canvas.applyToolbarZoom(request: .init(id: 1, multiplier: 1.2))
            let start = window.frame
            func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            canvas.mouseDown(with: try event(.leftMouseDown, start.width - 10, 10))
            canvas.mouseDragged(with: try event(.leftMouseDragged, start.width + 70, 10))
            canvas.mouseUp(with: try event(.leftMouseUp, 550, 10))
            XCTAssertEqual(window.frame.size, CGSize(width: 560, height: 420))
            XCTAssertEqual(window.frame.minX, start.minX)
            XCTAssertEqual(window.frame.maxY, start.maxY)
            XCTAssertEqual(canvas.debugGeometry.displaySize.width, 560, accuracy: 0.01)
            XCTAssertEqual(canvas.debugGeometry.displaySize.height, 420, accuracy: 0.01)
            XCTAssertEqual(canvas.displayMode, mode)
            canvas.mouseDown(with: try event(.leftMouseDown, 10, 410))
            canvas.mouseDragged(with: try event(.leftMouseDragged, 10, 320))
            canvas.mouseUp(with: try event(.leftMouseUp, 10, 320))
            XCTAssertEqual(window.frame.size, CGSize(width: 440, height: 330))
            XCTAssertEqual(canvas.debugGeometry.displaySize.width, 440, accuracy: 0.01)
        }
    }

    func testBottomRightDragKeepsFittedImageMinimapHidden() throws {
        let suite = "PicSee.DragResize.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WindowFollowsZoomPreference.setEnabled(true, in: defaults)
        let (window, canvas) = fixture(defaults: defaults)
        defer { window.close() }
        window.center()
        canvas.titleBarVisible = false
        canvas.fixedWindowEnabled = false
        canvas.image = try bitmapImage(width: 2400, height: 1600)
        canvas.debugCancelTextRecognition()
        let start = window.convertPoint(toScreen: CGPoint(x: 395, y: 5))
        func event(_ type: NSEvent.EventType, _ dx: CGFloat) throws -> NSEvent {
            let point = window.convertPoint(fromScreen: CGPoint(x: start.x + dx, y: start.y))
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try event(.leftMouseDown, 0))
        for dx in Array(1...40) + (0..<40).reversed() {
            canvas.mouseDragged(with: try event(.leftMouseDragged, CGFloat(dx)))
            canvas.layoutSubtreeIfNeeded()
            XCTAssertEqual(canvas.bounds.width, CGFloat(400 + dx))
            XCTAssertFalse(canvas.debugGeometry.shouldShowMinimap)
        }
        canvas.mouseUp(with: try event(.leftMouseUp, 0))
    }

    func testManualResizeUsesRotatedImageAndHonorsWindowLimits() throws {
        let suite = "PicSee.Resize.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WindowFollowsZoomPreference.setEnabled(true, in: defaults)
        let (window, canvas) = fixture(defaults: defaults)
        defer { window.close() }
        window.center()
        canvas.image = try bitmapImage(width: 800, height: 600)
        canvas.debugCancelTextRecognition()
        canvas.rotationDegrees = 90
        let start = window.frame.size
        let taller = NSSize(width: start.width, height: 480)
        XCTAssertEqual(canvas.proportionalResizeSize(from: start, to: taller), NSSize(width: 360, height: 480))
        let minimum = try XCTUnwrap(canvas.proportionalResizeSize(from: start, to: .zero))
        XCTAssertEqual(minimum, NSSize(width: 320, height: 427))
        canvas.fixedWindowEnabled = true
        XCTAssertNil(canvas.proportionalResizeSize(from: start, to: taller))
        canvas.fixedWindowEnabled = false
        window.testFullScreen = true
        XCTAssertNil(canvas.proportionalResizeSize(from: start, to: taller))
    }

    func testLongImageFirstBorderStep() async throws {
        let defaults = UserDefaults.standard
        let settings: [String: Any] = [
            ViewerTitleBarPreference.defaultsKey: false,
            ImageDisplayPreference.defaultsKey: ImageDisplayMode.fitWidth.rawValue,
            AutomaticWindowSizePreference.defaultsKey: true,
            WindowFollowsZoomPreference.defaultsKey: true,
            "PicSee.FixedWindowFrameEnabled": false
        ]
        let originals = (Array(settings.keys) + [WindowFramePreference.defaultsKey]).map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in originals { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        for (key, value) in settings { defaults.set(value, forKey: key) }
        ViewerPreferences.shared.reload()

        let image = try bitmapImage(width: 100, height: 4000)
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("long-drag-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate)
        manager.openViewer(for: url, presentsWindow: false)
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        try await settle()
        let canvas = try XCTUnwrap(findCanvas(window.contentView))
        let start = window.frame
        let delegate = try XCTUnwrap(window.delegate)
        delegate.windowWillStartLiveResize?(.init(name: NSWindow.willStartLiveResizeNotification, object: window))
        let proposed = NSSize(width: start.width, height: start.height - 2)
        let next = try XCTUnwrap(delegate.windowWillResize?(window, to: proposed))
        let side = try XCTUnwrap(delegate.windowWillResize?(window, to: NSSize(width: start.width + 1, height: start.height)))
        XCTAssertEqual(start.width, WindowPlacement.minimumWindowSize.width)
        XCTAssertEqual(next, proposed)
        XCTAssertEqual(side.width, start.width + 1)
        XCTAssertEqual(side.height, start.height * side.width / start.width, accuracy: 0.5)
        window.setFrame(NSRect(x: start.minX, y: start.maxY - next.height, width: next.width, height: next.height), display: true)
        delegate.windowDidEndLiveResize?(.init(name: NSWindow.didEndLiveResizeNotification, object: window))
        try await settle()
        XCTAssertEqual(window.frame.maxY, start.maxY, accuracy: 0.5)
        XCTAssertEqual(canvas.debugGeometry.displaySize.height, proposed.height, accuracy: 0.5)
    }

    func testPanoramaFirstBorderStepPreservesMinimumHeight() throws {
        let suite = "PicSee.Panorama.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WindowFollowsZoomPreference.setEnabled(true, in: defaults)
        let (window, canvas) = fixture(defaults: defaults)
        defer { window.close() }
        window.center()
        canvas.image = try bitmapImage(width: 4000, height: 100)
        canvas.debugCancelTextRecognition()
        let start = NSSize(width: 600, height: WindowPlacement.minimumWindowSize.height)
        for delta: CGFloat in [-2, 0, 2] {
            let next = try XCTUnwrap(canvas.proportionalResizeSize(from: start,
                to: NSSize(width: start.width + delta, height: start.height)))
            XCTAssertEqual(next.width, start.width + delta)
            XCTAssertEqual(next.height, start.height, accuracy: 1)
        }
    }

    func testFirstWheelStepOnOverflowingWidthFit() async throws {
        let defaults = UserDefaults.standard
        let settings: [String: Any] = [
            ViewerTitleBarPreference.defaultsKey: false,
            MouseWheelPreference.defaultsKey: MouseWheelBehavior.zoom.rawValue,
            ImageDisplayPreference.defaultsKey: ImageDisplayMode.fitWidth.rawValue,
            AutomaticWindowSizePreference.defaultsKey: true,
            WindowFollowsZoomPreference.defaultsKey: true,
            "PicSee.FixedWindowFrameEnabled": false
        ]
        let originals = (Array(settings.keys) + [WindowFramePreference.defaultsKey]).map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in originals { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        for (key, value) in settings { defaults.set(value, forKey: key) }
        ViewerPreferences.shared.reload()

        let image = try bitmapImage(width: 1600, height: 1200)
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("overflow-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        for delta: CGFloat in [-1, 1] {
            // Enable follow after opening to exercise an already overflowing reading window.
            ViewerPreferences.shared.set(\.windowFollowsZoomEnabled, to: false)
            let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                loadingMode: .immediate, screenGeometryOverride: (NSRect(x: 0, y: 0, width: 1000, height: 600), 2))
            manager.openViewer(for: url, presentsWindow: false)
            let window = try XCTUnwrap(manager.currentWindow)
            defer { window.close() }
            try await settle()
            let canvas = try XCTUnwrap(findCanvas(window.contentView))
            canvas.debugCancelTextRecognition()
            ViewerPreferences.shared.set(\.windowFollowsZoomEnabled, to: true)
            window.center() // Keep the simulated screen frame clear of the real Dock.
            let start = window.frame
            let before = canvas.debugGeometry
            XCTAssertGreaterThan(before.displaySize.height, canvas.bounds.height)
            canvas.scrollWheel(with: DefaultDisplayScrollEvent(delta: delta))
            try await settle()
            let factor = exp(delta * 0.018)
            let after = canvas.debugGeometry
            XCTAssertEqual(after.displayScale, before.displayScale * factor, accuracy: 0.00001)
            XCTAssertEqual(window.frame.height, ceil(start.height * max(1, factor)), accuracy: 1)
            XCTAssertEqual(window.frame.midY, start.midY, accuracy: 1)
            if delta < 0 {
                XCTAssertEqual(after.imageRect.maxY, canvas.bounds.height, accuracy: 1)
            }
        }
    }

    func testRotationRestoresScaleAfterTemporaryScreenLimit() throws {
        let suite = "PicSee.Rotation.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WindowFollowsZoomPreference.setEnabled(true, in: defaults)
        MouseWheelPreference.setBehavior(.zoom, in: defaults)
        let (window, canvas) = fixture(defaults: defaults)
        defer { window.close() }
        window.center()
        window.testScale = 2
        let screen = try XCTUnwrap(window.screen).visibleFrame
        // At 2x, the reported 2746 × 1448 image fits horizontally but not vertically.
        let width = min(screen.width, max(1373, screen.height + 100))
        let height = ceil(width * 1448 / 2746)
        try XCTSkipUnless(width > screen.height && height <= screen.height)
        window.setContentSize(NSSize(width: width, height: height))
        window.center()
        canvas.displayMode = .fitWidth
        canvas.image = try bitmapImage(width: 2746, height: 1448)
        canvas.debugCancelTextRecognition()
        canvas.layoutSubtreeIfNeeded()
        let original = canvas.debugGeometry
        let layer = try XCTUnwrap(canvas.debugRotationLayer)
        for rotation in [270, 0, 90, 180, 270, 0] {
            canvas.resizeWindowForRotation(to: rotation)
            canvas.layoutSubtreeIfNeeded()
            if rotation % 180 == 0 {
                XCTAssertEqual(canvas.bounds.size, original.viewportSize)
                XCTAssertEqual(canvas.debugGeometry.displayScale, original.displayScale, accuracy: 0.00001)
            } else {
                XCTAssertEqual(canvas.bounds.height, screen.height, accuracy: 1)
                XCTAssertLessThan(canvas.debugGeometry.displayScale, original.displayScale)
            }
            XCTAssertTrue(layer.frame.insetBy(dx: -0.0001, dy: -0.0001).contains(canvas.bounds))
        }

        canvas.resizeWindowForRotation(to: 90)
        let limited = canvas.debugGeometry.displayScale
        canvas.scrollWheel(with: DefaultDisplayScrollEvent(delta: -3))
        canvas.resizeWindowForRotation(to: 0)
        XCTAssertEqual(canvas.debugGeometry.displayScale, limited * exp(-3 * 0.018), accuracy: 0.00001)

        canvas.applyToolbarZoom(request: .init(id: 1, multiplier: original.displayScale / canvas.debugGeometry.displayScale))
        canvas.resizeWindowForRotation(to: 270)
        let smaller = try XCTUnwrap(canvas.proportionalResizeSize(from: window.frame.size,
            to: NSSize(width: window.frame.width, height: screen.height * 0.9)))
        window.setContentSize(smaller)
        canvas.fitImageToManualResize()
        let manualScale = canvas.debugGeometry.displayScale
        XCTAssertLessThan(manualScale, original.displayScale)
        canvas.resizeWindowForRotation(to: 0)
        XCTAssertEqual(canvas.debugGeometry.displayScale, manualScale, accuracy: 0.00001)
    }

    func testRotationResolvesPendingWheelZoomInEveryDisplayMode() throws {
        let suite = "PicSee.Rotation.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WindowFollowsZoomPreference.setEnabled(true, in: defaults)
        MouseWheelPreference.setBehavior(.zoom, in: defaults)
        for mode in ImageDisplayMode.allCases {
            let (window, canvas) = fixture(defaults: defaults)
            defer { window.close() }
            window.center()
            window.testScale = 2
            canvas.displayMode = mode
            canvas.image = try bitmapImage(width: 800, height: 600)
            canvas.debugCancelTextRecognition()
            canvas.layoutSubtreeIfNeeded()
            let layer = try XCTUnwrap(canvas.debugRotationLayer)
            canvas.scrollWheel(with: DefaultDisplayScrollEvent(delta: 5))
            for rotation in [90, 180, 270, 0] {
                canvas.resizeWindowForRotation(to: rotation)
                canvas.layoutSubtreeIfNeeded()
                XCTAssertEqual(canvas.debugGeometry.pixelDisplayScale, exp(5 * 0.018), accuracy: 0.00001)
                XCTAssertTrue(layer.frame.insetBy(dx: -0.0001, dy: -0.0001).contains(canvas.bounds))
                XCTAssertEqual(canvas.displayMode, mode)
                XCTAssertEqual(canvas.panOffset, .zero)
            }
            let frame = window.frame
            canvas.fixedWindowEnabled = true
            canvas.resizeWindowForRotation(to: 90)
            XCTAssertEqual(window.frame, frame)
            canvas.fixedWindowEnabled = false
            window.testFullScreen = true
            canvas.resizeWindowForRotation(to: 90)
            XCTAssertEqual(window.frame, frame)
        }
    }

    func testRotationAfterWheelZoomFollowsImageWithoutBorders() async throws {
        let defaults = UserDefaults.standard
        let settings: [String: Any] = [
            ViewerTitleBarPreference.defaultsKey: false,
            MouseWheelPreference.defaultsKey: MouseWheelBehavior.zoom.rawValue,
            ImageDisplayPreference.defaultsKey: ImageDisplayMode.fitWidth.rawValue,
            AutomaticWindowSizePreference.defaultsKey: true,
            WindowFollowsZoomPreference.defaultsKey: true,
            "PicSee.FixedWindowFrameEnabled": false
        ]
        let originals = (Array(settings.keys) + [WindowFramePreference.defaultsKey]).map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in originals { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        for (key, value) in settings { defaults.set(value, forKey: key) }
        ViewerPreferences.shared.reload()
        let image = try bitmapImage(width: 2746, height: 1448)
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rotate-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate)
        manager.openViewer(for: url, presentsWindow: false)
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        let model = try XCTUnwrap(manager.currentViewModel)
        try await settle()
        let canvas = try XCTUnwrap(findCanvas(window.contentView))
        canvas.debugCancelTextRecognition()
        let layer = try XCTUnwrap(canvas.debugRotationLayer)
        let original = canvas.debugGeometry
        model.rotateRight()
        try await settle()
        model.rotateLeft()
        try await settle()
        XCTAssertEqual(canvas.bounds.width, original.viewportSize.width, accuracy: 1)
        XCTAssertEqual(canvas.bounds.height, original.viewportSize.height, accuracy: 1)
        XCTAssertEqual(canvas.debugGeometry.displayScale, original.displayScale, accuracy: 0.00001)

        window.setContentSize(NSSize(width: 680, height: 359))
        window.center()
        try await settle()
        let initialScale = canvas.debugGeometry.displayScale
        model.rotateRight()
        try await settle()
        XCTAssertEqual(canvas.bounds.size, NSSize(width: 359, height: 680))
        XCTAssertEqual(canvas.debugGeometry.displayScale, initialScale, accuracy: 0.00001)
        canvas.scrollWheel(with: DefaultDisplayScrollEvent(delta: 1))
        try await settle()
        canvas.scrollWheel(with: DefaultDisplayScrollEvent(delta: -3))
        try await settle()
        let before = canvas.debugGeometry
        XCTAssertEqual(before.displayScale, initialScale * exp(-2 * 0.018), accuracy: 0.00001)
        model.rotateLeft()
        try await settle()
        XCTAssertEqual(canvas.bounds.width, before.displaySize.height, accuracy: 1)
        XCTAssertEqual(canvas.bounds.height, before.displaySize.width, accuracy: 1)
        XCTAssertEqual(canvas.debugGeometry.displayScale, before.displayScale, accuracy: 0.00001)
        XCTAssertTrue(layer.frame.insetBy(dx: -0.0001, dy: -0.0001).contains(canvas.bounds),
                      "image \(layer.frame) in \(canvas.bounds)")
        ViewerPreferences.shared.set(\.windowFollowsZoomEnabled, to: false)
        let frame = window.frame
        model.rotateRight()
        try await settle()
        XCTAssertEqual(canvas.rotationDegrees, 270)
        XCTAssertEqual(window.frame, frame)
    }

    func testNextArrowStaysAnchoredDuringWheelZoomAndDiscoveryFade() async throws {
        let defaults = UserDefaults.standard
        let settings: [String: Any] = [
            ViewerTitleBarPreference.defaultsKey: false,
            AutomaticWindowSizePreference.defaultsKey: false,
            WindowFollowsZoomPreference.defaultsKey: true,
            ViewerOverlayPreference.imageParametersVisibleDefaultsKey: false,
            "PicSee.FixedWindowFrameEnabled": false,
            ImageDisplayPreference.defaultsKey: ImageDisplayMode.fitWidth.rawValue
        ]
        let originals = (Array(settings.keys) + [WindowFramePreference.defaultsKey]).map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in originals { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        for (key, value) in settings { defaults.set(value, forKey: key) }
        ViewerPreferences.shared.reload()

        // Two white images make the navigation button the only contrast at the right edge.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = try bitmapImage(width: 1600, height: 1200)
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        memset(try XCTUnwrap(bitmap.bitmapData), 255, bitmap.bytesPerRow * bitmap.pixelsHigh)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        for name in ["1.png", "2.png"] { try data.write(to: folder.appendingPathComponent(name)) }
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate)
        manager.openViewer(for: folder.appendingPathComponent("1.png"))
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        window.setContentSize(NSSize(width: 600, height: 450))
        window.setFrameOrigin(NSPoint(x: 70, y: 100))
        let view = try XCTUnwrap(window.contentView)
        try await settle()
        let canvas = try XCTUnwrap(findCanvas(view))
        canvas.debugCancelTextRecognition()

        // Keep resizing through the initial 1.2 s reveal and 0.18 s fade.
        var sawButton = false
        let start = ContinuousClock.now
        var step = 0
        while start.duration(to: .now) < .milliseconds(1300) {
            let delta: CGFloat = (step / 5).isMultiple(of: 2) ? 2 : -2
            canvas.scrollWheel(with: DefaultDisplayScrollEvent(delta: delta))
            step += 1
            try await Task.sleep(for: .milliseconds(23))
            let rect = NSRect(x: view.bounds.maxX - 120, y: floor(view.bounds.midY), width: 120, height: 1)
            let row = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
            view.cacheDisplay(in: rect, to: row)
            let dark = (0..<row.pixelsWide).filter { (row.colorAt(x: $0, y: 0)?.brightnessComponent ?? 1) < 0.95 }
            guard let left = dark.first, let right = dark.last else { continue }
            sawButton = true
            let center = CGFloat(left + right + 1) / 2
            let inset = rect.width * (1 - center / CGFloat(row.pixelsWide))
            XCTAssertEqual(inset, 36, accuracy: 1, "The fading button must follow the window edge")
        }
        XCTAssertTrue(sawButton)
    }

    func testWindowFollowsZoomInHostedViewerWithTitleBar() async throws {
        let defaults = UserDefaults.standard
        let settings: [String: Any] = [
            ViewerTitleBarPreference.defaultsKey: true,
            ImageDisplayPreference.defaultsKey: ImageDisplayMode.fitWidth.rawValue,
            AutomaticWindowSizePreference.defaultsKey: false,
            WindowFollowsZoomPreference.defaultsKey: false,
            "PicSee.FixedWindowFrameEnabled": false
        ]
        let originals = (Array(settings.keys) + [WindowFramePreference.defaultsKey]).map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in originals { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        for (key, value) in settings { defaults.set(value, forKey: key) }
        ViewerPreferences.shared.reload()
        let image = try bitmapImage(width: 1600, height: 1200)
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zoom-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate)
        manager.openViewer(for: url, presentsWindow: false)
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        let model = try XCTUnwrap(manager.currentViewModel)
        window.setContentSize(NSSize(width: 500, height: 375))
        window.center()
        try await settle()
        let canvas = try XCTUnwrap(findCanvas(window.contentView))
        canvas.debugCancelTextRecognition()
        let start = window.frame
        model.zoomIn()
        try await settle()
        XCTAssertEqual(window.frame, start)
        XCTAssertEqual(canvas.debugGeometry.displaySize.width, 625, accuracy: 0.01)
        ViewerPreferences.shared.set(\.windowFollowsZoomEnabled, to: true)
        model.zoomOut()
        try await settle()
        model.zoomOut()
        try await settle()
        XCTAssertEqual(canvas.bounds.size, CGSize(width: 400, height: 300))
        XCTAssertEqual(canvas.debugGeometry.displaySize.width, 400, accuracy: 0.01)
        XCTAssertEqual(model.displayMode, .fitWidth)
        let event = DefaultDisplayScrollEvent()
        for _ in 0..<80 { canvas.scrollWheel(with: event) }
        try await settle()
        XCTAssertEqual(window.frame.size, NSSize(width: 320, height: 220))
        XCTAssertEqual(canvas.debugGeometry.displaySize.width, 400 * exp(-80 * 0.018), accuracy: 0.01)

        XCTAssertEqual(defaults.string(forKey: WindowFramePreference.defaultsKey), NSStringFromRect(window.frame))

        // The system sizes the entire frame, but only the content should match the image.
        let chrome = window.frame.height - canvas.bounds.height
        let delegate = try XCTUnwrap(window.delegate)
        delegate.windowWillStartLiveResize?(.init(name: NSWindow.willStartLiveResizeNotification, object: window))
        let proposed = NSSize(width: 600, height: window.frame.height)
        let next = delegate.windowWillResize?(window, to: proposed) ?? proposed
        XCTAssertEqual(next, NSSize(width: 600, height: 450 + chrome))
        window.setFrame(NSRect(origin: window.frame.origin, size: next), display: true)
        delegate.windowDidEndLiveResize?(.init(name: NSWindow.didEndLiveResizeNotification, object: window))
        try await settle()
        XCTAssertEqual(canvas.debugGeometry.displaySize.width, 600, accuracy: 0.01)
        XCTAssertEqual(canvas.debugGeometry.displaySize.height, 450, accuracy: 0.01)
        XCTAssertEqual(model.displayMode, .fitWidth)
        canvas.scrollWheel(with: event)
        try await settle()
        XCTAssertEqual(canvas.debugGeometry.displaySize.width, 600 * exp(-0.018), accuracy: 0.01)
        XCTAssertEqual(canvas.bounds.width, ceil(600 * exp(-0.018)))
    }

    func testWindowFollowsZoomStopsAtMinimumAndResumesAfterZoomingBackIn() async throws {
        let defaults = UserDefaults.standard
        let settings: [String: Any] = [
            ViewerTitleBarPreference.defaultsKey: false,
            ImageDisplayPreference.defaultsKey: ImageDisplayMode.fitWindow.rawValue,
            AutomaticWindowSizePreference.defaultsKey: true,
            WindowFollowsZoomPreference.defaultsKey: true,
            "PicSee.FixedWindowFrameEnabled": false
        ]
        let originals = (Array(settings.keys) + [WindowFramePreference.defaultsKey]).map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in originals { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        for (key, value) in settings { defaults.set(value, forKey: key) }
        ViewerPreferences.shared.reload()
        let image = try bitmapImage(width: 2600, height: 1400)
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("minimum-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate)
        manager.openViewer(for: url, presentsWindow: false)
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        try await settle()
        let canvas = try XCTUnwrap(findCanvas(window.contentView))
        canvas.debugCancelTextRecognition()
        canvas.motionPreference = { true }
        let minimum = NSSize(width: 320, height: 220)
        XCTAssertEqual(window.minSize, minimum)
        for (id, width) in [160.0, 79, 200, 520].enumerated() {
            let factor = width / canvas.debugGeometry.displaySize.width
            canvas.applyToolbarZoom(request: .init(id: id, multiplier: factor))
            try await settle()
            XCTAssertEqual(canvas.debugGeometry.displaySize.width, width, accuracy: 0.01)
            XCTAssertEqual(window.minSize, minimum)
            if width < 320 {
                XCTAssertEqual(window.frame.size, minimum)
            } else {
                XCTAssertEqual(window.frame.width, width, accuracy: 1)
                XCTAssertEqual(window.frame.height, 280, accuracy: 1)
            }
        }
    }

    func testTitleBarToggleKeepsFittedImageFillingViewer() async throws {
        let defaults = UserDefaults.standard
        let settings: [String: Any] = [
            ViewerTitleBarPreference.defaultsKey: false,
            ImageDisplayPreference.defaultsKey: ImageDisplayMode.fitWindow.rawValue,
            AutomaticWindowSizePreference.defaultsKey: false,
            "PicSee.FixedWindowFrameEnabled": false
        ]
        let keys = Array(settings.keys) + [WindowFramePreference.defaultsKey]
        let originals = keys.map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in originals { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        for (key, value) in settings { defaults.set(value, forKey: key) }
        ViewerPreferences.shared.reload()

        let image = try bitmapImage(width: 1600, height: 1200)
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("title-fit-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)

        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
            loadingMode: .immediate, screenGeometryOverride: (screen, 2))
        manager.openViewer(for: url, presentsWindow: false)
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        try await settle()
        let canvas = try XCTUnwrap(findCanvas(window.contentView))
        canvas.debugCancelTextRecognition()
        let initialFrame = window.frame
        let initialImageSize = canvas.debugGeometry.imageRect.size
        XCTAssertEqual(canvas.bounds.size, NSSize(width: 800, height: 600))
        XCTAssertEqual(initialImageSize, canvas.bounds.size)

        for visible in [true, false] {
            ViewerPreferences.shared.set(\.titleBarVisible, to: visible)
            try await settle()
            XCTAssertEqual(window.styleMask.contains(.titled), visible)
            XCTAssertEqual(canvas.bounds.size, NSSize(width: 800, height: 600))
            XCTAssertEqual(canvas.debugGeometry.imageRect.size, initialImageSize)
            if visible { XCTAssertGreaterThan(window.frame.height, initialFrame.height) }
            else { XCTAssertEqual(window.frame, initialFrame) }
        }

        window.setFrameOrigin(NSPoint(x: initialFrame.minX, y: screen.maxY - initialFrame.height))
        ViewerPreferences.shared.set(\.titleBarVisible, to: true)
        try await settle()
        XCTAssertEqual(window.frame.maxY, screen.maxY)
        XCTAssertEqual(canvas.debugGeometry.imageRect.size, initialImageSize)

        ViewerPreferences.shared.set(\.fixedWindowEnabled, to: true)
        try await settle()
        let fixedFrame = window.frame
        ViewerPreferences.shared.set(\.titleBarVisible, to: false)
        try await settle()
        XCTAssertFalse(window.styleMask.contains(.titled))
        XCTAssertEqual(window.frame, fixedFrame)
    }

    func testToolbarActualSizeAlsoStartsAtTopAndKeepsItsZoomAnimation() throws {
        let (window, canvas) = fixture()
        defer { window.close() }
        canvas.image = try bitmapImage(width: 100, height: 600)
        canvas.debugCancelTextRecognition()
        canvas.motionPreference = { false }
        canvas.layoutSubtreeIfNeeded()
        canvas.updateTransform(zoom: 1, pan: .zero, rotation: 0, animationID: 1, imageChanged: false,
                               displayMode: .actualSize, defaultDisplayRequestID: 1)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.debugGeometry.pixelDisplayScale, 1, accuracy: 0.001)
        XCTAssertEqual(canvas.debugGeometry.imageRect.maxY, canvas.bounds.height, accuracy: 0.001)
        XCTAssertNotNil(canvas.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation"))
    }

    func testLongImageWindowSizingFollowsModeButRespectsFixedAndManualWindows() async throws {
        let defaults = UserDefaults.standard
        let keys = [WindowFollowsZoomPreference.defaultsKey, ImageDisplayPreference.defaultsKey, AutomaticWindowSizePreference.defaultsKey,
                    AutomaticWindowResizeAnimationPreference.defaultsKey, "PicSee.FixedWindowFrameEnabled",
                    "PicSee.FixedWindowFrame", WindowFramePreference.defaultsKey,
                    "PicSee.TemporaryDesktopFullScreenRestoreFrame"]
        let originals = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, originals) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            ViewerPreferences.shared.reload()
        }
        defaults.set(false, forKey: WindowFollowsZoomPreference.defaultsKey)
        let image = try bitmapImage(width: 1279, height: 6826)
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("long-window-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        for loadingMode in [ImageLoadingMode.immediate, .background] {
            defaults.set(ImageDisplayMode.actualSize.rawValue, forKey: ImageDisplayPreference.defaultsKey)
            defaults.set(true, forKey: AutomaticWindowSizePreference.defaultsKey)
            defaults.set(false, forKey: AutomaticWindowResizeAnimationPreference.defaultsKey)
            defaults.set(false, forKey: "PicSee.FixedWindowFrameEnabled")
            ViewerPreferences.shared.reload()
            let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                loadingMode: loadingMode, screenGeometryOverride: (NSRect(x: 0, y: 0, width: 1440, height: 900), 2))
            manager.openViewer(for: url, presentsWindow: false)
            let window = try XCTUnwrap(manager.currentWindow)
            defer { window.close() }
            let deadline = Date().addingTimeInterval(3)
            while (manager.currentViewModel?.image == nil || findCanvas(window.contentView) == nil) && Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try await settle()
            let canvas = try XCTUnwrap(findCanvas(window.contentView))
            canvas.debugCancelTextRecognition()
            // Native windows may round their content dimensions to whole points.
            XCTAssertEqual(window.contentView!.bounds.width, 639.5, accuracy: 1)
            XCTAssertEqual(canvas.debugGeometry.imageRect.maxY, canvas.bounds.height, accuracy: 0.01)
            defaults.set(ImageDisplayMode.fitWidth.rawValue, forKey: ImageDisplayPreference.defaultsKey)
            ViewerPreferences.shared.reload()
            try await settle()
            XCTAssertEqual(window.contentView!.bounds.width, 800, accuracy: 0.01)
            assertWidthAndTop(canvas)
            WindowFramePreference.saveFixedFrame(window.frame)
            defaults.set(true, forKey: "PicSee.FixedWindowFrameEnabled")
            ViewerPreferences.shared.reload()
            let fixedFrame = window.frame
            defaults.set(ImageDisplayMode.actualSize.rawValue, forKey: ImageDisplayPreference.defaultsKey)
            ViewerPreferences.shared.reload()
            try await settle()
            XCTAssertEqual(window.frame, fixedFrame)
            XCTAssertEqual(canvas.debugGeometry.pixelDisplayScale, 1, accuracy: 0.001)
            defaults.set(false, forKey: AutomaticWindowSizePreference.defaultsKey)
            defaults.set(false, forKey: "PicSee.FixedWindowFrameEnabled")
            ViewerPreferences.shared.reload()
            defaults.set(ImageDisplayMode.fitWidth.rawValue, forKey: ImageDisplayPreference.defaultsKey)
            ViewerPreferences.shared.reload()
            try await settle()
            XCTAssertEqual(window.frame, fixedFrame)
            manager.currentViewModel?.rotateRight()
            defaults.set(true, forKey: AutomaticWindowSizePreference.defaultsKey)
            defaults.set(ImageDisplayMode.actualSize.rawValue, forKey: ImageDisplayPreference.defaultsKey)
            ViewerPreferences.shared.reload()
            try await settle()
            XCTAssertEqual(window.contentView!.bounds.width, 1296, accuracy: 0.01)
            XCTAssertEqual(window.contentView!.bounds.height, 639.5, accuracy: 1)
        }
    }

    func testActualSizeStartsTallImagesAtTopButKeepsSmallImagesCentered() throws {
        let suite = "PicSee.ActualSizeTop.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        MouseWheelPreference.setBehavior(.scroll, in: defaults)
        let (window, canvas) = fixture(defaults: defaults)
        defer { window.close() }
        canvas.displayMode = .actualSize
        canvas.setImage(try bitmapImage(width: 100, height: 600), url: URL(fileURLWithPath: "/tmp/tall.png"))
        canvas.debugCancelTextRecognition()
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.debugGeometry.pixelDisplayScale, 1, accuracy: 0.001)
        XCTAssertEqual(canvas.debugGeometry.imageRect.maxY, canvas.bounds.height, accuracy: 0.001)
        XCTAssertEqual(canvas.debugGeometry.imageRect.midX, canvas.bounds.midX, accuracy: 0.001)
        let top = canvas.panOffset.height
        canvas.scrollWheel(with: DefaultDisplayScrollEvent())
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.panOffset.height, top + 16, accuracy: 0.001)
        canvas.setImage(try bitmapImage(width: 100, height: 100), url: URL(fileURLWithPath: "/tmp/small.png"))
        canvas.debugCancelTextRecognition()
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.debugGeometry.imageRect.midX, canvas.bounds.midX, accuracy: 0.001)
        XCTAssertEqual(canvas.debugGeometry.imageRect.midY, canvas.bounds.midY, accuracy: 0.001)
    }

    func testChoosingDefaultDisplayWhileZoomingRemovesTheOldAnimation() throws {
        let (window, canvas) = fixture()
        defer { window.close() }
        canvas.motionPreference = { false }
        canvas.image = try bitmapImage(width: 100, height: 600)
        canvas.debugCancelTextRecognition()
        canvas.layoutSubtreeIfNeeded()
        canvas.applyToolbarZoom(request: ImageZoomRequest(id: 1, multiplier: 1.25))
        XCTAssertNotNil(canvas.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation"))
        canvas.updateTransform(zoom: 1, pan: .zero, rotation: 0, animationID: 0, imageChanged: false,
                               displayMode: .fitWidth, defaultDisplayRequestID: 1)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertNil(canvas.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation"))
        assertWidthAndTop(canvas)
    }

    func testFitWidthStartsAtTopFollowsResizeAndKeepsUserScroll() throws {
        let suite = "PicSee.DefaultDisplayCanvas.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        MouseWheelPreference.setBehavior(.scroll, in: defaults)
        let (window, canvas) = fixture(defaults: defaults)
        defer { window.close() }
        canvas.displayMode = .fitWidth
        let image = try bitmapImage(width: 100, height: 600)
        canvas.setImage(image, url: URL(fileURLWithPath: "/tmp/first.png"))
        canvas.debugCancelTextRecognition()
        canvas.layoutSubtreeIfNeeded()
        assertWidthAndTop(canvas)
        window.setContentSize(CGSize(width: 600, height: 400))
        canvas.layoutSubtreeIfNeeded()
        assertWidthAndTop(canvas)

        let top = canvas.panOffset.height
        canvas.scrollWheel(with: DefaultDisplayScrollEvent())
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.zoomScale, 1)
        XCTAssertEqual(canvas.panOffset.height, top + 16, accuracy: 0.001)
        // A cached image can be reused for a new URL; it must still start at the top.
        canvas.setImage(image, url: URL(fileURLWithPath: "/tmp/second.png"))
        canvas.debugCancelTextRecognition()
        canvas.layoutSubtreeIfNeeded()
        assertWidthAndTop(canvas)
    }

    func testTrackpadPansAtWidthFitEvenWithRelativeZoomOne() throws {
        let (window, canvas) = fixture()
        defer { window.close() }
        canvas.displayMode = .fitWidth
        canvas.image = try bitmapImage(width: 100, height: 600)
        canvas.debugCancelTextRecognition()
        canvas.layoutSubtreeIfNeeded()
        let top = canvas.panOffset.height
        canvas.scrollWheel(with: DefaultDisplayScrollEvent(trackpad: true))
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.zoomScale, 1)
        XCTAssertEqual(canvas.panOffset.height, top + 1, accuracy: 0.001)
    }

    func testLargeImageDefaultsUseDetailTilesAtRelativeZoomOne() throws {
        let image = try bitmapImage(width: 100, height: 10000)
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("default-display-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        let loaded = try XCTUnwrap(LoadedImage.read(url))
        XCTAssertNotNil(loaded.image.largeImageSource)
        let (window, canvas) = fixture()
        defer { window.close() }
        canvas.image = loaded.image
        canvas.debugCancelTextRecognition()
        func tiles(in root: NSView) -> CALayer? {
            root.layer?.sublayers?.first { $0 is LargeImageTileLayer }
                ?? root.subviews.lazy.compactMap { tiles(in: $0) }.first
        }
        for mode in [ImageDisplayMode.fitWidth, .actualSize] {
            canvas.displayMode = mode
            canvas.layoutSubtreeIfNeeded()
            XCTAssertEqual(canvas.zoomScale, 1)
            XCTAssertFalse(try XCTUnwrap(tiles(in: canvas)).isHidden)
        }
    }

    func testTransparentLargeImageRetainsNavigationTransitionInDefaultModes() throws {
        let image = try bitmapImage(width: 100, height: 10000)
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("transparent-navigation-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        let loaded = try XCTUnwrap(LoadedImage.read(url))
        XCTAssertTrue(try XCTUnwrap(loaded.image.largeImageSource).hasAlpha)
        for mode in [ImageDisplayMode.fitWidth, .actualSize] {
            let (window, canvas) = fixture()
            defer { window.close() }
            canvas.motionPreference = { false }
            canvas.displayMode = mode
            canvas.setImage(loaded.image, url: url)
            canvas.debugCancelTextRecognition()
            canvas.layoutSubtreeIfNeeded()
            canvas.navigationDirection = 1
            canvas.setImage(try bitmapImage(width: 100, height: 600),
                            url: URL(fileURLWithPath: "/tmp/after-transparent.png"))
            canvas.debugCancelTextRecognition()
            canvas.updateTransform(zoom: 1, pan: .zero, rotation: 0, animationID: 0, imageChanged: true,
                                   displayMode: mode, defaultDisplayRequestID: 1)
            canvas.layoutSubtreeIfNeeded()
            XCTAssertNotNil(canvas.debugOutgoingImage, "\(mode)")
            XCTAssertNotNil(canvas.debugMotionLayer?.animation(forKey: "PicSee.NavigationAnimation"), "\(mode)")
        }
    }

    func testExplicitModesKeepTheirScaleAcrossFullScreenAndScreenDensityChanges() throws {
        let suite = "PicSee.DefaultDisplayFullScreen.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        FullScreenSmallImagePreference.setMode(.fitScreen, in: defaults)
        let (window, canvas) = fixture(defaults: defaults)
        defer { window.close() }
        canvas.image = try bitmapImage(width: 100, height: 600)
        canvas.debugCancelTextRecognition()
        for mode in [ImageDisplayMode.fitWidth, .actualSize] {
            canvas.displayMode = mode
            for scale: CGFloat in [1, 2] {
                window.testScale = scale
                for fullScreen in [false, true] {
                    window.testFullScreen = fullScreen
                    window.setContentSize(fullScreen ? CGSize(width: 800, height: 600) : CGSize(width: 400, height: 300))
                    canvas.needsLayout = true
                    canvas.layoutSubtreeIfNeeded()
                    if mode == .fitWidth { assertWidthAndTop(canvas) }
                    else {
                        XCTAssertEqual(canvas.debugGeometry.pixelDisplayScale, 1, accuracy: 0.001)
                        if canvas.debugGeometry.displaySize.height > canvas.bounds.height {
                            XCTAssertEqual(canvas.debugGeometry.imageRect.maxY, canvas.bounds.height, accuracy: 0.001)
                        }
                    }
                }
            }
        }
    }

    func testFollowingAutomaticWindowFitsWholeImageOnOpenAndNavigation() async throws {
        let defaults = UserDefaults.standard
        let keys = [WindowFollowsZoomPreference.defaultsKey, ViewerTitleBarPreference.defaultsKey,
                    ImageDisplayPreference.defaultsKey, AutomaticWindowSizePreference.defaultsKey,
                    "PicSee.FixedWindowFrameEnabled", "PicSee.FixedWindowFrame", WindowFramePreference.defaultsKey,
                    "PicSee.TemporaryDesktopFullScreenRestoreFrame"]
        let originals = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, originals) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            ViewerPreferences.shared.reload()
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("01.png")
        let second = directory.appendingPathComponent("02.png")
        let wide = directory.appendingPathComponent("03.png")
        let tall = directory.appendingPathComponent("04.png")
        for (url, size) in [(first, CGSize(width: 2000, height: 1500)), (second, CGSize(width: 1500, height: 2000)),
                            (wide, CGSize(width: 2400, height: 240)), (tall, CGSize(width: 240, height: 2400))] {
            let image = try bitmapImage(width: Int(size.width), height: Int(size.height))
            let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }

        defaults.set(false, forKey: ViewerTitleBarPreference.defaultsKey)
        defaults.set(false, forKey: "PicSee.FixedWindowFrameEnabled")
        defaults.set(true, forKey: AutomaticWindowSizePreference.defaultsKey)
        defaults.set(true, forKey: WindowFollowsZoomPreference.defaultsKey)
        for mode in ImageDisplayMode.allCases {
            defaults.set(mode.rawValue, forKey: ImageDisplayPreference.defaultsKey)
            ViewerPreferences.shared.reload()
            let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                loadingMode: .immediate, screenGeometryOverride: (NSRect(x: 0, y: 0, width: 1200, height: 800), 2))
            manager.openViewer(for: first, presentsWindow: false)
            let window = try XCTUnwrap(manager.currentWindow)
            defer { window.close() }
            let model = try XCTUnwrap(manager.currentViewModel)
            try await settle()
            let canvas = try XCTUnwrap(findCanvas(window.contentView))
            func check(_ expected: NSSize, line: UInt = #line) {
                XCTAssertEqual(window.frame.size, expected, "\(mode)", line: line)
                XCTAssertEqual(model.displayMode, mode, line: line)
                XCTAssertEqual(ImageDisplayPreference.mode(), mode, line: line)
                let rect = canvas.debugGeometry.imageRect
                XCTAssertTrue(canvas.bounds.insetBy(dx: -0.01, dy: -0.01).contains(rect), "\(mode) \(rect)", line: line)
                XCTAssertEqual(rect.midX, canvas.bounds.midX, accuracy: 0.5, line: line)
                XCTAssertEqual(rect.midY, canvas.bounds.midY, accuracy: 0.5, line: line)
            }
            check(NSSize(width: 960, height: 720))
            model.navigateToNext()
            try await settle()
            check(NSSize(width: 540, height: 720))
            model.navigateToNext()
            try await settle()
            check(NSSize(width: 1080, height: 220))
            model.navigateToNext()
            try await settle()
            check(NSSize(width: 320, height: 720))
            model.navigateToPrevious()
            try await settle()
            check(NSSize(width: 1080, height: 220))
        }
    }

    func testAutomaticSizingResumesOnNextAndPreviousAfterManualResize() async throws {
        let defaults = UserDefaults.standard
        let keys = [WindowFollowsZoomPreference.defaultsKey, ViewerTitleBarPreference.defaultsKey,
                    ImageDisplayPreference.defaultsKey, AutomaticWindowSizePreference.defaultsKey,
                    "PicSee.FixedWindowFrameEnabled", "PicSee.FixedWindowFrame", WindowFramePreference.defaultsKey,
                    "PicSee.TemporaryDesktopFullScreenRestoreFrame"]
        let originals = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, originals) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            ViewerPreferences.shared.reload()
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("01.png")
        let second = directory.appendingPathComponent("02.png")
        for (url, size) in [(first, CGSize(width: 1600, height: 800)), (second, CGSize(width: 1200, height: 1600))] {
            let image = try bitmapImage(width: Int(size.width), height: Int(size.height))
            let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }

        defaults.set(false, forKey: ViewerTitleBarPreference.defaultsKey)
        defaults.set(false, forKey: "PicSee.FixedWindowFrameEnabled")
        defaults.set(true, forKey: AutomaticWindowSizePreference.defaultsKey)
        defaults.set(true, forKey: WindowFollowsZoomPreference.defaultsKey)
        defaults.set(ImageDisplayMode.fitWindow.rawValue, forKey: ImageDisplayPreference.defaultsKey)
        ViewerPreferences.shared.reload()
        for drag in [false, true] {
            let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                loadingMode: .immediate, screenGeometryOverride: (NSRect(x: 0, y: 0, width: 1440, height: 900), 2))
            manager.openViewer(for: first, presentsWindow: false)
            let window = try XCTUnwrap(manager.currentWindow)
            defer { window.close() }
            let model = try XCTUnwrap(manager.currentViewModel)
            try await Task.sleep(for: .milliseconds(650))
            if drag {
                let delegate = try XCTUnwrap(window.delegate)
                delegate.windowWillStartLiveResize?(.init(name: NSWindow.willStartLiveResizeNotification, object: window))
                window.setContentSize(NSSize(width: 700, height: 350))
                delegate.windowDidEndLiveResize?(.init(name: NSWindow.didEndLiveResizeNotification, object: window))
                try await settle()
            }
            XCTAssertEqual(window.frame.size, NSSize(width: drag ? 700 : 800, height: drag ? 350 : 400))
            model.navigateToNext()
            try await settle()
            XCTAssertEqual(model.currentURL, second)
            XCTAssertEqual(window.frame.size, NSSize(width: 600, height: 800), "drag=\(drag)")
            model.navigateToPrevious()
            try await settle()
            XCTAssertEqual(model.currentURL, first)
            XCTAssertEqual(window.frame.size, NSSize(width: 800, height: 400), "drag=\(drag)")
        }
    }

    func testDefaultModesWorkWithFixedAndAutomaticWindowsAndTemporaryFit() async throws {
        let defaults = UserDefaults.standard
        let keys = [WindowFollowsZoomPreference.defaultsKey, ImageDisplayPreference.defaultsKey, AutomaticWindowSizePreference.defaultsKey,
                    "PicSee.FixedWindowFrameEnabled", "PicSee.FixedWindowFrame", WindowFramePreference.defaultsKey,
                    "PicSee.TemporaryDesktopFullScreenRestoreFrame"]
        let originals = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, originals) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            ViewerPreferences.shared.reload()
        }
        defaults.set(false, forKey: WindowFollowsZoomPreference.defaultsKey)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("01.png")
        let second = directory.appendingPathComponent("02.png")
        for (url, size) in [(first, CGSize(width: 100, height: 600)), (second, CGSize(width: 4000, height: 1000))] {
            let image = try bitmapImage(width: Int(size.width), height: Int(size.height))
            let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
        for mode in ImageDisplayMode.allCases {
            for fixed in [false, true] {
                for automatic in [false, true] {
                    defaults.set(mode.rawValue, forKey: ImageDisplayPreference.defaultsKey)
                    defaults.set(fixed, forKey: "PicSee.FixedWindowFrameEnabled")
                    defaults.set(automatic, forKey: AutomaticWindowSizePreference.defaultsKey)
                    WindowFramePreference.saveFixedFrame(NSRect(x: 100, y: 100, width: 900, height: 650))
                    ViewerPreferences.shared.reload()
                    let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                        loadingMode: .immediate, screenGeometryOverride: (NSRect(x: 0, y: 0, width: 1440, height: 900), 2))
                    manager.openViewer(for: first, presentsWindow: false)
                    let window = try XCTUnwrap(manager.currentWindow)
                    let model = try XCTUnwrap(manager.currentViewModel)
                    try await settle()
                    let canvas = try XCTUnwrap(findCanvas(window.contentView))
                    XCTAssertEqual(model.displayMode, mode)
                    assertMode(mode, canvas: canvas)
                    let frame = window.frame
                    canvas.applyToolbarZoom(request: ImageZoomRequest(id: 1, multiplier: 1.25))
                    model.startSlideshow()
                    model.slideshow.pause()
                    try await settle()
                    assertMode(mode, canvas: canvas)
                    model.fitToWindow()
                    try await settle()
                    XCTAssertEqual(canvas.displayMode, .fitWindow)
                    XCTAssertEqual(ImageDisplayPreference.mode(), mode)
                    if mode == .fitWidth {
                        let item = NSMenuItem()
                        item.representedObject = mode.rawValue
                        canvas.selectImageDisplayModeForMenu(item)
                        try await settle()
                        assertMode(mode, canvas: canvas)
                    }
                    model.fitToWidth()
                    try await settle()
                    assertMode(.fitWidth, canvas: canvas)
                    XCTAssertEqual(window.frame, frame)
                    XCTAssertEqual(ImageDisplayPreference.mode(), mode)
                    model.navigate(to: second)
                    try await settle()
                    assertMode(mode, canvas: canvas)
                    if fixed || !automatic { XCTAssertEqual(window.frame, frame) }
                    else { XCTAssertNotEqual(window.frame.size, frame.size) }
                    window.close()
                }
            }
        }
    }

    private func assertMode(_ mode: ImageDisplayMode, canvas: CanvasNSView,
                            file: StaticString = #filePath, line: UInt = #line) {
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.displayMode, mode, file: file, line: line)
        switch mode {
        case .fitWidth: assertWidthAndTop(canvas, file: file, line: line)
        case .actualSize: XCTAssertEqual(canvas.debugGeometry.pixelDisplayScale, 1, accuracy: 0.001, file: file, line: line)
        case .fitWindow:
            XCTAssertLessThanOrEqual(canvas.debugGeometry.displaySize.width, canvas.bounds.width + 0.001, file: file, line: line)
            XCTAssertLessThanOrEqual(canvas.debugGeometry.displaySize.height, canvas.bounds.height + 0.001, file: file, line: line)
        }
    }

    private func assertWidthAndTop(_ canvas: CanvasNSView, file: StaticString = #filePath, line: UInt = #line) {
        let geometry = canvas.debugGeometry
        XCTAssertEqual(geometry.imageRect.width, canvas.bounds.width, accuracy: 0.001, file: file, line: line)
        if geometry.canPan {
            XCTAssertEqual(geometry.imageRect.maxY, canvas.bounds.height, accuracy: 0.001, file: file, line: line)
        }
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(350)) }

    private func findCanvas(_ root: NSView?) -> CanvasNSView? {
        guard let root else { return nil }
        return root as? CanvasNSView ?? root.subviews.lazy.compactMap { self.findCanvas($0) }.first
    }

    private func fixture(defaults: UserDefaults = .standard) -> (DefaultDisplayTestWindow, CanvasNSView) {
        _ = NSApplication.shared
        let window = DefaultDisplayTestWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = CanvasNSView(frame: window.contentView!.bounds, backend: .vision, defaults: defaults)
        canvas.motionPreference = { true }
        window.contentView = canvas
        return (window, canvas)
    }

    private func bitmapImage(width: Int, height: Int) throws -> NSImage {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let image = NSImage(size: CGSize(width: width, height: height))
        image.addRepresentation(bitmap)
        return image
    }
}

@MainActor
private final class DefaultDisplayTestWindow: NSWindow {
    var resizeCount = 0
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if frameRect.size != frame.size { resizeCount += 1 }
        super.setFrame(frameRect, display: flag)
    }
    var testScale: CGFloat = 1
    var testFullScreen = false
    override var backingScaleFactor: CGFloat { testScale }
    override var styleMask: NSWindow.StyleMask {
        get { testFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
        set { super.styleMask = newValue }
    }
}

private final class DefaultDisplayScrollEvent: NSEvent {
    let trackpad: Bool
    let delta: CGFloat
    init(trackpad: Bool = false, delta: CGFloat = -1) {
        self.trackpad = trackpad
        self.delta = delta
        super.init()
    }
    required init?(coder: NSCoder) { fatalError("Not used") }
    override var magnification: CGFloat { delta }
    override var scrollingDeltaY: CGFloat { delta }
    override var scrollingDeltaX: CGFloat { 0 }
    override var hasPreciseScrollingDeltas: Bool { trackpad }
    override var phase: NSEvent.Phase { trackpad ? .changed : [] }
    override var momentumPhase: NSEvent.Phase { [] }
}
