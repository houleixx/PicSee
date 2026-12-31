import AppKit
import SwiftUI
import XCTest
@testable import PicSee

@MainActor
final class ImageCanvasAnimationTests: XCTestCase {
    func testLongPNGOpeningAvoidsMainThreadStall() async throws {
        guard let path = ProcessInfo.processInfo.environment["PICSEE_OPEN_BENCHMARK_FILE"] else {
            throw XCTSkip("Set PICSEE_OPEN_BENCHMARK_FILE to reproduce long-image opening")
        }
        _ = NSApplication.shared
        let url = URL(fileURLWithPath: path)
        let view = CanvasNSView(frame: .zero, backend: .vision)
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 1400, height: 850),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil); view.debugCancelTextRecognition() }
        var samples: [[String: Double]] = []
        for _ in 0..<6 {
            let start = CACurrentMediaTime()
            let loaded = await ImageLoadWorker.load(url)
            let snapshot = try XCTUnwrap(loaded)
            let image = snapshot.image
            let decoded = CACurrentMediaTime()
            TransparencyBackground.remember(snapshot.containsTransparency, for: image)
            view.setImage(image, url: url)
            view.debugCancelTextRecognition()
            let assigned = CACurrentMediaTime()
            view.layoutSubtreeIfNeeded()
            let laidOut = CACurrentMediaTime()
            view.displayIfNeeded()
            CATransaction.flush()
            let submitted = CACurrentMediaTime()
            samples.append(["loadMS": (decoded-start)*1000,
                            "assignMS": (assigned-decoded)*1000,
                            "layoutMS": (laidOut-assigned)*1000,
                            "displayMS": (submitted-laidOut)*1000,
                            "mainMS": (submitted-decoded)*1000])
            try await Task.sleep(for: .milliseconds(50))
        }
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/verification/long-png-opening-results.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(samples).write(to: output)
        let sorted = samples.compactMap { $0["mainMS"] }.sorted()
        XCTAssertLessThan(sorted[sorted.count/2], 100,
                          "Opening the long PNG must not block the main thread for over 100ms")
    }

    /// Opt-in benchmark: generated fixtures and results stay under build/verification.
    func testLargeImageNavigationBenchmark() async throws {
        guard let directory = ProcessInfo.processInfo.environment["PICSEE_NAVIGATION_BENCHMARK"] else {
            throw XCTSkip("Set PICSEE_NAVIGATION_BENCHMARK to the fixture directory")
        }
        _ = NSApplication.shared
        let suite = "PicSee.NavigationBenchmark.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ViewerPreferences(defaults: defaults)
        let view = CanvasNSView(frame: .zero, backend: .vision, defaults: defaults)
        view.motionPreference = { false }
        var logicalTime: CFTimeInterval = 0
        view.navigationTime = { logicalTime }
        view.navigationDirection = 1
        let screen = try XCTUnwrap(NSScreen.main)
        let size = NSSize(width: min(1600, screen.visibleFrame.width),
                          height: min(900, screen.visibleFrame.height))
        let window = NSWindow(contentRect: NSRect(origin: screen.visibleFrame.origin, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil); view.debugCancelTextRecognition() }
        struct Sample: Codable {
            let size: String
            let format: String
            let mode: String
            let animation: Bool
            let iteration: Int
            let decodeMS: Double
            let submitMS: Double
            let transactionMS: Double
            let settledMS: Double
        }
        var samples: [Sample] = []
        for label in ["4k", "8k"] {
            for format in ["jpg", "png"] {
                let urls = (0...1).map {
                    URL(fileURLWithPath: directory).appendingPathComponent("\(label)-\($0).\(format)")
                }
                let images = try urls.map { try XCTUnwrap(LoadedImage.read($0)).image }
                for mode in ["decoded", "reload"] {
                    // Alternate A/B ordering to reduce thermal and warm-up bias.
                    for iteration in 0..<14 {
                        for enabled in (iteration.isMultiple(of: 2) ? [true, false] : [false, true]) {
                            preferences.set(\.imageNavigationAnimationEnabled, to: enabled)
                            for _ in 0..<200 {
                                if view.debugNavigationAnimationEnabled == enabled { break }
                                try await Task.sleep(for: .milliseconds(1))
                            }
                            XCTAssertEqual(view.debugNavigationAnimationEnabled, enabled)
                            view.navigationDirection = nil
                            view.image = images[0]
                            view.debugCancelTextRecognition()
                            view.layoutSubtreeIfNeeded()
                            CATransaction.flush()
                            try await Task.sleep(for: .milliseconds(30))
                            logicalTime += 1 // Single page turns, outside the rapid-repeat cutoff.
                            view.navigationDirection = 1
                            let start = CACurrentMediaTime()
                            let nextImage: NSImage
                            if mode == "reload" {
                                let loaded = await ImageLoadWorker.load(urls[1])
                                nextImage = try XCTUnwrap(loaded).image
                            } else {
                                nextImage = images[1]
                            }
                            let decoded = CACurrentMediaTime()
                            var completed = false
                            CATransaction.begin()
                            CATransaction.setDisableActions(true)
                            CATransaction.setCompletionBlock {
                                DispatchQueue.main.async { completed = true }
                            }
                            view.image = nextImage
                            // Isolate navigation rendering from asynchronous OCR.
                            view.debugCancelTextRecognition()
                            view.layoutSubtreeIfNeeded()
                            let animationKey = "PicSee.NavigationAnimation"
                            XCTAssertEqual(view.debugMotionLayer?.animation(forKey: animationKey) != nil, enabled)
                            CATransaction.commit()
                            CATransaction.flush()
                            let submitted = CACurrentMediaTime()
                            while !completed, CACurrentMediaTime() - start < 5 {
                                try await Task.sleep(for: .milliseconds(1))
                            }
                            XCTAssertTrue(completed)
                            let end = CACurrentMediaTime()
                            while view.debugMotionLayer?.animation(forKey: animationKey) != nil,
                                  CACurrentMediaTime() - start < 5 {
                                try await Task.sleep(for: .milliseconds(1))
                            }
                            XCTAssertNil(view.debugMotionLayer?.animation(forKey: animationKey))
                            let settled = CACurrentMediaTime()
                            if iteration >= 2 { // Discard two warm-up pairs per case.
                                samples.append(Sample(size: label, format: format, mode: mode,
                                    animation: enabled, iteration: iteration,
                                    decodeMS: (decoded - start) * 1000,
                                    submitMS: (submitted - decoded) * 1000,
                                    transactionMS: (end - start) * 1000,
                                    settledMS: (settled - start) * 1000))
                            }
                        }
                    }
                }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(samples).write(to: URL(fileURLWithPath: directory).appendingPathComponent("results.json"))
        let metadata = "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
            + "memoryBytes \(ProcessInfo.processInfo.physicalMemory)\n"
            + "windowPoints \(size.width)x\(size.height), backingScale \(window.backingScaleFactor)\n"
            + "screenPixels \(screen.frame.width * screen.backingScaleFactor)x\(screen.frame.height * screen.backingScaleFactor)\n"
        try metadata.write(to: URL(fileURLWithPath: directory).appendingPathComponent("environment.txt"),
                           atomically: true, encoding: .utf8)
    }

    private func canvas() -> CanvasNSView {
        let view = CanvasNSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), backend: .vision)
        view.motionPreference = { false }
        view.image = NSImage(size: NSSize(width: 1000, height: 500))
        view.zoomScale = 2
        view.panOffset = CGSize(width: -100, height: 0)
        view.layoutSubtreeIfNeeded()
        return view
    }

    func testRepeatedToolbarZoomAccumulatesTargetsWithoutQueuing() {
        let view = canvas()
        for id in 1...4 {
            view.applyToolbarZoom(request: ImageZoomRequest(id: id, multiplier: 1.25))
        }
        XCTAssertEqual(view.zoomScale, 2 * pow(1.25, 4), accuracy: 0.001)
        XCTAssertEqual(view.panOffset.width, -100 * pow(1.25, 4), accuracy: 0.001)
        XCTAssertEqual(view.debugMotionLayer?.animationKeys(), ["PicSee.ZoomAnimation"])
        let animation = view.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation")
        XCTAssertEqual(animation?.duration, 0.18)
        // Re-delivery by SwiftUI must not apply the same request twice.
        view.applyToolbarZoom(request: ImageZoomRequest(id: 4, multiplier: 1.25))
        XCTAssertEqual(view.zoomScale, 2 * pow(1.25, 4), accuracy: 0.001)
    }

    func testFitAndActualSizeCommitExactTargetsAndAnimateTogether() {
        let view = canvas()
        view.updateTransform(zoom: 1, pan: .zero, rotation: 0, animationID: 1, imageChanged: false)
        XCTAssertEqual(view.zoomScale, 1)
        XCTAssertEqual(view.panOffset, .zero)
        XCTAssertEqual(view.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation")?.duration, 0.20)
        view.updateTransform(zoom: 2.5, pan: .zero, rotation: 0, animationID: 2, imageChanged: false)
        XCTAssertEqual(view.zoomScale, 2.5)
        XCTAssertEqual(view.panOffset, .zero)
        XCTAssertEqual(view.debugMotionLayer?.animationKeys()?.count, 1)
    }

    func testInterruptCommitsPresentationAndRemovesTween() {
        let view = canvas()
        view.applyToolbarZoom(request: ImageZoomRequest(id: 1, multiplier: 1.25))
        let visual = view.debugVisualTransform
        var reportedZoom: CGFloat?
        var reportedPan: CGSize?
        view.onZoomChanged = { reportedZoom = $0 }
        view.onPanChanged = { reportedPan = $0 }
        view.debugInterruptMotion()
        XCTAssertEqual(view.zoomScale, visual.zoomScale, accuracy: 0.001)
        XCTAssertEqual(view.panOffset.width, visual.panOffset.width, accuracy: 0.001)
        XCTAssertEqual(reportedZoom, view.zoomScale)
        XCTAssertEqual(reportedPan, view.panOffset)
        XCTAssertNil(view.debugMotionLayer?.animationKeys())
    }

    func testZoomedImageUsesArrowOnlyOverVisibleToolbar() throws {
        _ = NSApplication.shared
        let preferences = ViewerPreferences.shared
        let original = ViewerOverlayPreference.toolbarMode()
        preferences.setToolbarMode(.always)
        defer {
            preferences.setToolbarMode(original)
            NSCursor.arrow.set()
        }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Images/picsee_icon.png")
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: url)
        let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
            onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        func findCanvas(_ view: NSView) -> CanvasNSView? {
            if let canvas = view as? CanvasNSView { return canvas }
            return view.subviews.lazy.compactMap { findCanvas($0) }.first
        }
        let canvas = try XCTUnwrap(findCanvas(host))
        canvas.motionPreference = { false }

        func cursor(_ point: CGPoint, update: Bool = false) throws -> NSCursor {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
            if update { canvas.cursorUpdate(with: event) } else { canvas.mouseMoved(with: event) }
            return NSCursor.current
        }

        let button = CGPoint(x: host.bounds.midX - ViewerToolbarMetrics.viewerWidth / 2
            + ViewerToolbarMetrics.viewerHorizontalPadding + ViewerToolbarMetrics.viewerButtonSize / 2
            + 4 * (ViewerToolbarMetrics.viewerButtonSize + ViewerToolbarMetrics.viewerSpacing), y: 34)
        for scale in [1.0, 1.25, 1.0, 1.25] {
            model.zoomScale = scale
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            XCTAssertEqual(try cursor(button), .arrow)
        }
        XCTAssertEqual(try cursor(button, update: true), .arrow)
        XCTAssertEqual(try cursor(CGPoint(x: button.x + (ViewerToolbarMetrics.viewerButtonSize + ViewerToolbarMetrics.viewerSpacing) / 2, y: button.y)), .arrow)
        XCTAssertEqual(try cursor(CGPoint(x: button.x, y: 72)), .openHand)
        XCTAssertEqual(try cursor(CGPoint(x: button.x, y: 5)), .openHand)
        let margin = host.bounds.midX - ViewerToolbarMetrics.viewerWidth / 2 - 6
        XCTAssertEqual(try cursor(CGPoint(x: margin, y: button.y)), .openHand)
        window.setContentSize(CGSize(width: 360, height: 400))
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let narrowButton = CGPoint(x: 320, y: 34)
        XCTAssertEqual(try cursor(narrowButton), .arrow)
        preferences.setToolbarMode(.hidden)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(try cursor(narrowButton), .openHand)
    }

    func testToolbarZoomRemainsVisibleThroughSwiftUIUpdates() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Tests/Fixtures/ocr-test.png")
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: url)
        let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
            onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        func findCanvas(_ view: NSView) -> CanvasNSView? {
            if let canvas = view as? CanvasNSView { return canvas }
            return view.subviews.lazy.compactMap { findCanvas($0) }.first
        }
        let canvas = try XCTUnwrap(findCanvas(host))
        canvas.motionPreference = { false }
        let motionLayer = try XCTUnwrap(canvas.debugMotionLayer)
        let imageLayer = try XCTUnwrap(canvas.debugRotationLayer)
        let animationKey = "PicSee.ZoomAnimation"

        func waitFor(_ description: String, file: StaticString = #filePath, line: UInt = #line,
                     condition: () -> Bool) throws {
            let deadline = CACurrentMediaTime() + 2
            while !condition() {
                guard CACurrentMediaTime() < deadline else {
                    XCTFail("Timed out waiting for \(description)", file: file, line: line)
                    throw NSError(domain: "ImageCanvasAnimationTests.Timeout", code: 1)
                }
                // SwiftUI dispatches the command after its representable update, and
                // CA commits the displayed frame separately. Elapsed click time is
                // not animation time; explicitly submit changes and await state.
                CATransaction.flush()
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
        }

        func isCurrentImagePresented() -> Bool {
            guard let presentedImage = imageLayer.presentation() else { return false }
            return abs(presentedImage.bounds.width - imageLayer.bounds.width) < 0.01
        }

        try waitFor("the initial image presentation") { isCurrentImagePresented() }

        func clickZoomButton(zoomIn: Bool = true) throws -> (start: CGFloat, target: CGFloat) {
            let target = model.zoomScale * (zoomIn ? 1.25 : 0.8)
            // Share toolbar metrics so spacing changes do not silently turn this
            // mouse-event regression into clicks on empty space.
            let buttonIndex: CGFloat = zoomIn ? 4 : 3
            let x = host.bounds.midX - ViewerToolbarMetrics.viewerWidth / 2
                + ViewerToolbarMetrics.viewerHorizontalPadding + ViewerToolbarMetrics.viewerButtonSize / 2
                + buttonIndex * (ViewerToolbarMetrics.viewerButtonSize + ViewerToolbarMetrics.viewerSpacing)
            let point = CGPoint(x: x, y: 40)
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                NSApp.postEvent(event, atStart: true)
                let queued = try XCTUnwrap(NSApp.nextEvent(matching: NSEvent.EventTypeMask(rawValue: 1 << type.rawValue),
                    until: Date().addingTimeInterval(0.1), inMode: .default, dequeue: true))
                NSApp.sendEvent(queued)
            }
            try waitFor("the toolbar command to be applied") {
                model.zoomRequest == nil && abs(model.zoomScale - target) < 0.001
            }
            let animation = try XCTUnwrap(motionLayer.animation(forKey: animationKey) as? CABasicAnimation)
            let from = try XCTUnwrap(animation.fromValue as? CATransform3D)
            XCTAssertEqual(canvas.zoomScale, target, accuracy: 0.001,
                           "A toolbar mouse-down must not cancel the accumulated target")
            // The old animation keeps moving while SwiftUI delivers this command.
            // Its actual takeover point is recorded in the new animation, not in
            // a presentation sample captured before the mouse events were sent.
            return (start: from.m11 * target, target: target)
        }

        func observeIntermediateFrames(_ segment: (start: CGFloat, target: CGFloat)) throws {
            let distance = segment.target - segment.start
            XCTAssertGreaterThan(abs(distance), 0.001)
            var previous = segment.start
            try waitFor("a rendered intermediate zoom frame") {
                // A queued replacement may still have the previous frame's image
                // geometry. Only inspect frames that contain the new target size.
                guard isCurrentImagePresented() else { return false }
                let visual = canvas.debugVisualTransform.zoomScale
                XCTAssertGreaterThanOrEqual(visual, min(segment.start, segment.target) - 0.01)
                XCTAssertLessThanOrEqual(visual, max(segment.start, segment.target) + 0.01)
                if distance > 0 {
                    XCTAssertGreaterThanOrEqual(visual + 0.002, previous,
                        "Repeated zoom-in clicks must never briefly shrink the image")
                } else {
                    XCTAssertLessThanOrEqual(visual - 0.002, previous,
                        "Repeated zoom-out clicks must never briefly enlarge the image")
                }
                previous = visual
                let progress = (visual - segment.start) / distance
                return motionLayer.animation(forKey: animationKey) != nil && progress >= 0.25 && progress < 0.99
            }
        }

        func finishMotion(at target: CGFloat) throws {
            try waitFor("zoom to finish at its target") {
                motionLayer.animation(forKey: animationKey) == nil && isCurrentImagePresented()
            }
            XCTAssertEqual(canvas.debugVisualTransform.zoomScale, target, accuracy: 0.001)
            XCTAssertEqual(model.zoomScale, target, accuracy: 0.001)
        }

        for click in 1...4 {
            let segment = try clickZoomButton()
            XCTAssertEqual(segment.target, pow(1.25, CGFloat(click)), accuracy: 0.001)
            try observeIntermediateFrames(segment)
        }
        try finishMotion(at: pow(1.25, 4))
        for click in 1...4 {
            let segment = try clickZoomButton(zoomIn: false)
            XCTAssertEqual(segment.target, pow(1.25, CGFloat(4 - click)), accuracy: 0.001)
            try observeIntermediateFrames(segment)
        }
        try finishMotion(at: 1)
        for zoomIn in [true, false, true, false] {
            try observeIntermediateFrames(clickZoomButton(zoomIn: zoomIn))
        }
        try finishMotion(at: 1)
    }

    func testRepeatedZoomPreservesSpeedAtTakeover() throws {
        for multiplier: CGFloat in [1.25, 0.8] {
            let view = canvas()
            let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            CATransaction.flush()
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
            view.applyToolbarZoom(request: ImageZoomRequest(id: 1, multiplier: multiplier))
            CATransaction.flush()
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
            let visual = view.debugVisualTransform.zoomScale
            let delta = 2 * (multiplier - 1)
            let progress = (visual - 2) / delta
            XCTAssertGreaterThan(progress, 0.01)
            XCTAssertLessThan(progress, 0.99)
            // Initial easeInEaseOut: invert y(t) = 3t² - 2t³ at the displayed position.
            var low: CGFloat = 0
            var high: CGFloat = 1
            for _ in 0..<24 {
                let t = (low + high) / 2
                if t * t * (3 - 2 * t) < progress { low = t } else { high = t }
            }
            let t = (low + high) / 2
            let dx = 3 * (0.42 * (1 - t) * (1 - t) + 0.32 * (1 - t) * t + 0.42 * t * t)
            let expectedSpeed = delta / 0.18 * (6 * t * (1 - t)) / dx
            view.applyToolbarZoom(request: ImageZoomRequest(id: 2, multiplier: multiplier))
            let animation = try XCTUnwrap(view.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation") as? CABasicAnimation)
            let timing = try XCTUnwrap(animation.timingFunction)
            var control: [Float] = [0, 0]
            timing.getControlPoint(at: 1, values: &control)
            let incomingSpeed = (view.zoomScale - visual) / animation.duration * CGFloat(control[1] / control[0])
            XCTAssertEqual(incomingSpeed, expectedSpeed, accuracy: 0.03,
                "A repeated click must inherit the visible zoom speed instead of braking to zero")
            // Another request before the next frame must preserve that inherited speed too.
            view.applyToolbarZoom(request: ImageZoomRequest(id: 3, multiplier: multiplier))
            let replacement = try XCTUnwrap(view.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation") as? CABasicAnimation)
            replacement.timingFunction?.getControlPoint(at: 1, values: &control)
            let replacementSpeed = (view.zoomScale - visual) / replacement.duration * CGFloat(control[1] / control[0])
            XCTAssertEqual(replacementSpeed, expectedSpeed, accuracy: 0.03)
            XCTAssertTrue((0...1).contains(control[1]), "The continuation must not overshoot its new target")
            XCTAssertEqual(view.debugMotionLayer?.animationKeys(), ["PicSee.ZoomAnimation"])

            // A target in the opposite direction must not carry momentum away from it.
            view.applyToolbarZoom(request: ImageZoomRequest(id: 4, multiplier: multiplier > 1 ? 0.1 : 10))
            let reversed = try XCTUnwrap(view.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation") as? CABasicAnimation)
            reversed.timingFunction?.getControlPoint(at: 1, values: &control)
            XCTAssertEqual(control[1], 0)
        }
    }

    func testRapidZoomInNeverReversesPresentedImageSize() throws {
        try checkRapidZoom(multiplier: 1.25)
    }

    func testRapidZoomOutNeverReversesPresentedImageSize() throws {
        try checkRapidZoom(multiplier: 0.8)
    }

    private func checkRapidZoom(multiplier: CGFloat) throws {
        let view = CanvasNSView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), backend: .vision)
        view.motionPreference = { false }
        view.image = NSImage(size: NSSize(width: 1254, height: 1254), flipped: false) { rect in
            NSColor.systemGreen.setFill()
            rect.fill()
            return true
        }
        view.zoomScale = multiplier < 1 ? pow(1.25, 12) : 1
        let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        var previous = view.debugVisualTransform.zoomScale
        for id in 1...12 {
            view.applyToolbarZoom(request: ImageZoomRequest(id: id, multiplier: multiplier))
            CATransaction.flush()
            for _ in 0..<8 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.004))
                let visual = view.debugVisualTransform.zoomScale
                if multiplier > 1 {
                    XCTAssertGreaterThanOrEqual(visual + 0.003, previous,
                        "The image must not shrink during rapid zoom-in, request \(id)")
                } else {
                    XCTAssertLessThanOrEqual(visual - 0.003, previous,
                        "The image must not grow during rapid zoom-out, request \(id)")
                }
                XCTAssertEqual(view.debugVisualTransform.panOffset.width, 0, accuracy: 0.5)
                XCTAssertEqual(view.debugVisualTransform.panOffset.height, 0, accuracy: 0.5)
                previous = visual
            }
        }
    }

    func testTransparencyMaskTracksImageWithoutScalingCheckerboard() throws {
        let view = canvas()
        let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let background = try XCTUnwrap(view.subviews.compactMap { $0 as? TransparencyBackgroundView }.last)
        func checkPresentedGeometry(_ stage: String) throws {
            CATransaction.flush()
            RunLoop.current.run(until: Date().addingTimeInterval(0.04))
            let motion = try XCTUnwrap(view.debugMotionLayer?.presentation())
            let image = try XCTUnwrap(view.debugRotationLayer?.presentation())
            let maskMotion = try XCTUnwrap(background.motionMask.presentation())
            let maskImage = try XCTUnwrap(background.imageMask.presentation())
            XCTAssertEqual(maskMotion.transform.m11, motion.transform.m11, accuracy: 0.002)
            XCTAssertEqual(maskMotion.transform.m41, motion.transform.m41, accuracy: 0.1)
            XCTAssertEqual(maskImage.bounds.width, image.bounds.width, accuracy: 0.1)
            // AppKit may normalize a newly attached image layer to a zero anchor
            // on its first commit. Compare rendered corners, not raw positions.
            for corner in [CGPoint.zero, CGPoint(x: image.bounds.width, y: image.bounds.height)] {
                let imagePoint = image.convert(corner, to: motion)
                let maskPoint = maskImage.convert(corner, to: maskMotion)
                XCTAssertEqual(maskPoint.x, imagePoint.x, accuracy: 0.1, stage)
                XCTAssertEqual(maskPoint.y, imagePoint.y, accuracy: 0.1, stage)
            }
            XCTAssertEqual(maskImage.transform.m11, image.transform.m11, accuracy: 0.002)
            XCTAssertEqual(maskImage.transform.m12, image.transform.m12, accuracy: 0.002)
            XCTAssertEqual(background.bounds.size, view.bounds.size)
            XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(background.layer?.presentation()).transform))
        }
        view.applyToolbarZoom(request: ImageZoomRequest(id: 1, multiplier: 1.25))
        try checkPresentedGeometry("zoom1")
        view.applyToolbarZoom(request: ImageZoomRequest(id: 2, multiplier: 1.25))
        try checkPresentedGeometry("zoom2")
        view.applyToolbarZoom(request: ImageZoomRequest(id: 3, multiplier: 0.8))
        try checkPresentedGeometry("shrink")
        view.rotationDegrees = 90
        view.layoutSubtreeIfNeeded()
        try checkPresentedGeometry("rotate")
        view.debugInterruptMotion()
        XCTAssertNil(background.motionMask.animation(forKey: "PicSee.ZoomAnimation"))
        view.motionPreference = { true }
        view.debugMotionPreferenceChanged()
        XCTAssertNil(background.imageMask.animation(forKey: "PicSee.RotationAnimation"))
    }

    func testRapidZoomRetargetBeforeNextFramePreservesVisualScale() throws {
        let view = canvas()
        let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        view.applyToolbarZoom(request: ImageZoomRequest(id: 1, multiplier: 1.25))
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.045))
        let before = view.debugVisualTransform
        // Both requests arrive before Core Animation has presented the replacement.
        view.applyToolbarZoom(request: ImageZoomRequest(id: 2, multiplier: 1.25))
        view.applyToolbarZoom(request: ImageZoomRequest(id: 3, multiplier: 0.8))
        let animation = try XCTUnwrap(view.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation") as? CABasicAnimation)
        let from = try XCTUnwrap(animation.fromValue as? CATransform3D)
        XCTAssertEqual(from.m11 * view.zoomScale, before.zoomScale, accuracy: 0.03,
                       "Retargeting within one frame must not jump by a zoom step")
        XCTAssertEqual(view.panOffset.width * from.m11 + from.m41, before.panOffset.width, accuracy: 1.5)
    }

    func testRenderedZoomAndRotationAreTakenOverFromPresentation() throws {
        let view = canvas()
        let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.03))

        view.applyToolbarZoom(request: ImageZoomRequest(id: 1, multiplier: 2))
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let visual = view.debugVisualTransform
        XCTAssertGreaterThan(visual.zoomScale, 2)
        XCTAssertLessThan(visual.zoomScale, 4)
        view.applyToolbarZoom(request: ImageZoomRequest(id: 2, multiplier: 1.25))
        let animation = try XCTUnwrap(view.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation") as? CABasicAnimation)
        let start = try XCTUnwrap(animation.fromValue as? CATransform3D)
        XCTAssertEqual(start.m11 * view.zoomScale, visual.zoomScale, accuracy: 0.05)
        view.debugInterruptMotion()

        view.rotationDegrees = 90
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let visibleAngle = try XCTUnwrap(view.debugRotationLayer?.presentation()?.value(forKeyPath: "transform.rotation.z") as? CGFloat)
        view.rotationDegrees = 180
        view.layoutSubtreeIfNeeded()
        let rotation = try XCTUnwrap(view.debugRotationLayer?.animation(forKey: "PicSee.RotationAnimation") as? CABasicAnimation)
        let fromAngle = try XCTUnwrap(rotation.fromValue as? CGFloat)
        XCTAssertEqual(sin(fromAngle), sin(visibleAngle), accuracy: 0.1)
        XCTAssertEqual(cos(fromAngle), cos(visibleAngle), accuracy: 0.1)
    }

    func testWheelAndPinchInterruptAnimationAndApplyImmediately() {
        for isPinch in [false, true] {
            let view = canvas()
            view.applyToolbarZoom(request: ImageZoomRequest(id: 1, multiplier: 1.25))
            let before = view.debugVisualTransform.zoomScale
            let event = ContinuousZoomEvent()
            if isPinch {
                view.magnify(with: event)
            } else {
                view.scrollWheel(with: event)
            }
            let multiplier: CGFloat = isPinch ? 1.1 : exp(0.018)
            XCTAssertEqual(view.zoomScale, before * multiplier, accuracy: 0.001)
            XCTAssertNil(view.debugMotionLayer?.animationKeys())
        }
    }

    func testMouseDownAndDragInterruptFitWithoutStartingAnotherAnimation() throws {
        let view = canvas()
        view.updateTransform(zoom: 1, pan: .zero, rotation: 0, animationID: 1, imageChanged: false)
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
            location: CGPoint(x: 180, y: 150), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        view.mouseDown(with: down)
        let before = view.panOffset
        let drag = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDragged,
            location: CGPoint(x: 200, y: 150), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 2, clickCount: 1, pressure: 1))
        view.mouseDragged(with: drag)
        XCTAssertEqual(view.panOffset.width, before.width + 20, accuracy: 0.001)
        XCTAssertNil(view.debugMotionLayer?.animationKeys())
    }

    func testDoubleClickResetsZoomAndPanWithShortAnimation() throws {
        let view = canvas()
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
            location: CGPoint(x: 180, y: 150), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 2, pressure: 1))
        view.mouseDown(with: event)
        XCTAssertEqual(view.zoomScale, 1)
        XCTAssertEqual(view.panOffset, .zero)
        XCTAssertEqual(view.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation")?.duration, 0.20)
        view.mouseDown(with: event)
        XCTAssertEqual(view.zoomScale, 1)
        XCTAssertEqual(view.debugMotionLayer?.animationKeys()?.count, 1)
    }

    func testNavigationDirectionAndFastRepeatDoNotRetainOutgoingImages() throws {
        for direction in [-1, 1] {
            let view = canvas()
            view.navigationDirection = direction
            view.image = NSImage(size: NSSize(width: 800, height: 600))
            view.layoutSubtreeIfNeeded()
            let group = try XCTUnwrap(view.debugMotionLayer?.animation(forKey: "PicSee.NavigationAnimation") as? CAAnimationGroup)
            let movement = try XCTUnwrap(group.animations?.first as? CABasicAnimation)
            XCTAssertEqual(movement.fromValue as? CGFloat, CGFloat(direction * 24))
            XCTAssertEqual(group.duration, 0.16)
            XCTAssertNotNil(view.debugOutgoingImage)
            view.image = NSImage(size: NSSize(width: 600, height: 800))
            view.layoutSubtreeIfNeeded()
            XCTAssertNil(view.debugMotionLayer?.animationKeys())
            XCTAssertNil(view.debugOutgoingImage)
            XCTAssertEqual(view.zoomScale, 1)
            XCTAssertEqual(view.panOffset, .zero)
        }
    }

    func testNewImageDefaultDisplayRequestPreservesNavigationAnimation() {
        for mode in ImageDisplayMode.allCases {
            let view = canvas()
            view.displayMode = mode
            view.navigationDirection = 1
            view.setImage(NSImage(size: NSSize(width: 800, height: 1200)),
                          url: URL(fileURLWithPath: "/tmp/navigation-default-display.png"))
            // Match updateNSView: assigning the new image is followed by its
            // default-display request before layout starts the transition.
            view.updateTransform(zoom: 1, pan: .zero, rotation: 0, animationID: 0,
                                 imageChanged: true, displayMode: mode, defaultDisplayRequestID: 1)
            view.layoutSubtreeIfNeeded()
            XCTAssertNotNil(view.debugMotionLayer?.animation(forKey: "PicSee.NavigationAnimation"), "\(mode)")
            XCTAssertNotNil(view.debugOutgoingImage, "\(mode)")
        }
    }

    func testNavigationBurstStaysImmediateIncludingDirectionChanges() {
        let view = canvas()
        var time: CFTimeInterval = 10
        view.navigationTime = { time }
        view.navigationDirection = 1
        view.image = NSImage(size: NSSize(width: 800, height: 600))
        view.layoutSubtreeIfNeeded()
        XCTAssertNotNil(view.debugMotionLayer?.animation(forKey: "PicSee.NavigationAnimation"))
        for direction in [1, 1, 1, -1, -1, 1, -1] {
            time += 0.05
            view.navigationDirection = direction
            let nextImage = NSImage(size: NSSize(width: direction > 0 ? 800 : 600, height: 500))
            view.image = nextImage
            view.layoutSubtreeIfNeeded()
            XCTAssertTrue(view.image === nextImage)
            XCTAssertNil(view.debugMotionLayer?.animationKeys(),
                         "Every repeat in a burst must remain immediate, not alternate with animations")
            XCTAssertNil(view.debugOutgoingImage)
        }
    }

    func testNavigationResumesAfterPauseAndKeepsOldImageHiddenAfterFade() throws {
        let view = canvas()
        var time: CFTimeInterval = 10
        view.navigationTime = { time }
        view.navigationDirection = 1
        view.image = NSImage(size: NSSize(width: 800, height: 600))
        view.layoutSubtreeIfNeeded()
        time += 0.05
        view.image = NSImage(size: NSSize(width: 600, height: 800))
        view.layoutSubtreeIfNeeded()
        XCTAssertNil(view.debugMotionLayer?.animationKeys())
        time += 0.23
        view.navigationDirection = -1
        let oldImage = view.image
        view.image = NSImage(size: NSSize(width: 1000, height: 300))
        view.layoutSubtreeIfNeeded()
        let incoming = try XCTUnwrap(view.debugMotionLayer?.animation(forKey: "PicSee.NavigationAnimation") as? CAAnimationGroup)
        XCTAssertEqual((incoming.animations?.first as? CABasicAnimation)?.fromValue as? CGFloat, -24)
        XCTAssertTrue(view.debugOutgoingImage === oldImage)
        let outgoing = try XCTUnwrap(view.debugOutgoingLayer)
        XCTAssertEqual(outgoing.animation(forKey: "PicSee.NavigationAnimation")?.duration, 0.10)
        outgoing.removeAllAnimations()
        XCTAssertEqual(outgoing.opacity, 0, "The old image must not reappear while awaiting cleanup")
        XCTAssertEqual(view.zoomScale, 1)
        XCTAssertEqual(view.panOffset, .zero)
        XCTAssertEqual(view.rotationDegrees, 0)
    }

    func testImageReplacementClearsOldRotationAndZoom() {
        let view = canvas()
        view.rotationDegrees = 90
        view.layoutSubtreeIfNeeded()
        view.applyToolbarZoom(request: ImageZoomRequest(id: 1, multiplier: 1.25))
        view.image = NSImage(size: NSSize(width: 500, height: 400))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.rotationDegrees, 0)
        XCTAssertEqual(view.zoomScale, 1)
        XCTAssertEqual(view.panOffset, .zero)
        XCTAssertFalse(view.debugHasRotationAnimation)
        XCTAssertNil(view.debugMotionLayer?.animationKeys())
    }

    func testReduceMotionDisablesZoomRotationAndNavigationTranslation() throws {
        let view = canvas()
        view.motionPreference = { true }
        view.applyToolbarZoom(request: ImageZoomRequest(id: 1, multiplier: 1.25))
        view.rotationDegrees = 90
        view.layoutSubtreeIfNeeded()
        XCTAssertNil(view.debugMotionLayer?.animationKeys())
        XCTAssertFalse(view.debugHasRotationAnimation)
        XCTAssertEqual(view.zoomScale, 2.5)
        view.navigationDirection = 1
        view.image = NSImage(size: NSSize(width: 800, height: 600))
        view.layoutSubtreeIfNeeded()
        let group = try XCTUnwrap(view.debugMotionLayer?.animation(forKey: "PicSee.NavigationAnimation") as? CAAnimationGroup)
        XCTAssertEqual((group.animations?.first as? CABasicAnimation)?.fromValue as? CGFloat, 0)
        XCTAssertEqual(group.duration, 0.12)
    }

    func testChangingReduceMotionStopsExistingAnimations() {
        let view = canvas()
        view.applyToolbarZoom(request: ImageZoomRequest(id: 1, multiplier: 1.25))
        view.rotationDegrees = 90
        view.layoutSubtreeIfNeeded()
        view.motionPreference = { true }
        view.debugMotionPreferenceChanged()
        XCTAssertNil(view.debugMotionLayer?.animationKeys())
        XCTAssertFalse(view.debugHasRotationAnimation)
        XCTAssertEqual(view.zoomScale, 2.5)
        XCTAssertEqual(view.rotationDegrees, 90)
    }

    func testRotationWrapsViaShortestPath() throws {
        let view = canvas()
        for target in [270, 0, 90, 180, 270, 0] {
            view.rotationDegrees = target
            view.layoutSubtreeIfNeeded()
            let animation = try XCTUnwrap(view.debugRotationLayer?.animation(forKey: "PicSee.RotationAnimation") as? CABasicAnimation)
            let start = try XCTUnwrap(animation.fromValue as? CGFloat)
            let end = try XCTUnwrap(animation.toValue as? CGFloat)
            XCTAssertLessThanOrEqual(abs(end - start), .pi + 0.001)
            XCTAssertEqual(animation.duration, 0.22)
        }
    }
}

private final class ContinuousZoomEvent: NSEvent {
    override var magnification: CGFloat { 0.1 }
    override var scrollingDeltaY: CGFloat { 1 }
    override var scrollingDeltaX: CGFloat { 0 }
    override var hasPreciseScrollingDeltas: Bool { false }
}
