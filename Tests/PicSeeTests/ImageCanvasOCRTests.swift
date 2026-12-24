import AppKit
import VisionKit
import XCTest
@testable import PicSee

@MainActor
final class ImageCanvasOCRTests: XCTestCase {
    func testMinimapShadeAdaptsToImageBrightness() {
        for (level, expected) in [(0.1, 0.30), (0.55, 0.22), (1.0, 0.14)] {
            let image = NSImage(size: NSSize(width: 480, height: 320), flipped: false) { rect in
                NSColor(srgbRed: level, green: level, blue: level, alpha: 1).setFill()
                rect.fill()
                return true
            }
            XCTAssertEqual(MinimapStyle.shadeOpacity(for: image), expected, accuracy: 0.005)
        }
    }

    func testMinimapClearsBottomControlsWhenZoomed() throws {
        let suite = "PicSee.Minimap.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ViewerOverlayPreference.minimapEnabledDefaultsKey)
        let view = CanvasNSView(frame: CGRect(x: 0, y: 0, width: 440, height: 220), backend: .liveText, defaults: defaults)
        view.image = loadFixtureImage()
        view.debugCancelTextRecognition()
        for titled in [false, true] {
            view.titleBarVisible = titled
            view.zoomScale = 2.5
            view.layoutSubtreeIfNeeded()
            let preview = view.debugMinimapView
            XCTAssertFalse(preview.isHidden)
            XCTAssertGreaterThanOrEqual(preview.frame.minY, 60)
            XCTAssertTrue(view.bounds.contains(preview.frame))
        }
    }

    func testLiveTextAnalysisRecognizesFixtureLines() throws {
        try XCTSkipUnless(ImageAnalyzer.isSupported, "ImageAnalyzer not supported on this host")

        let view = CanvasNSView(frame: CGRect(x: 0, y: 0, width: 1152, height: 768), backend: .liveText)
        view.image = loadFixtureImage()
        view.imageURL = fixtureURL
        view.layoutSubtreeIfNeeded()

        XCTAssertTrue(view.debugWaitForAnalysis(timeout: 8), "Live Text analysis did not complete")
        let transcript = view.debugLiveTextAnalysis?.transcript ?? ""
        XCTAssertTrue(transcript.contains("第一行测试文字"), "Missing line 1 in transcript: \(transcript)")
        XCTAssertTrue(transcript.contains("第二行复制验证"), "Missing line 2 in transcript: \(transcript)")
        XCTAssertTrue(transcript.contains("第三行放大后选择"), "Missing line 3 in transcript: \(transcript)")

        view.zoomScale = 2
        view.panOffset = CGSize(width: 60, height: -30)
        view.layoutSubtreeIfNeeded()

        XCTAssertNotNil(view.debugLiveTextAnalysis, "Analysis must persist across zoom and pan changes")
    }

    func testBeginningLiveTextSelectionInterruptsZoomAndPreservesAnalysis() throws {
        try XCTSkipUnless(ImageAnalyzer.isSupported, "ImageAnalyzer not supported on this host")
        let view = CanvasNSView(frame: CGRect(x: 0, y: 0, width: 1152, height: 768), backend: .liveText)
        view.motionPreference = { false }
        view.image = loadFixtureImage()
        view.imageURL = fixtureURL
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.debugWaitForAnalysis(timeout: 8))
        let overlay = view.debugLiveTextOverlay
        let analysis = try XCTUnwrap(overlay.analysis)
        let delegate = try XCTUnwrap(overlay.delegate)
        view.applyToolbarZoom(request: ImageZoomRequest(id: 1, multiplier: 1.25))
        XCTAssertNotNil(view.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation"))
        XCTAssertTrue(delegate.overlayView(overlay, shouldBeginAt: CGPoint(x: 100, y: 100),
                                           forAnalysisType: .textSelection))
        XCTAssertNil(view.debugMotionLayer?.animation(forKey: "PicSee.ZoomAnimation"))
        XCTAssertTrue(overlay.analysis === analysis, "Starting selection must retain OCR results")
    }

    func testVisionFallbackRecognizesAndCopies() {
        let view = CanvasNSView(frame: CGRect(x: 0, y: 0, width: 1152, height: 768), backend: .vision)
        view.image = loadFixtureImage()
        view.imageURL = fixtureURL
        view.layoutSubtreeIfNeeded()

        XCTAssertTrue(view.debugWaitForVisionRecognition(timeout: 8), "Vision OCR did not produce results")

        let texts = view.debugRecognizedTexts()
        XCTAssertGreaterThanOrEqual(texts.count, 3, "Expected at least 3 lines, got: \(texts)")
        guard texts.count >= 3 else { return }
        XCTAssertEqual(texts.prefix(3).map { $0 }, ["第一行测试文字", "第二行复制验证", "第三行放大后选择"])

        let rects = view.debugLineRects()
        guard rects.count >= 3 else {
            XCTFail("Expected three OCR rects, got: \(rects)")
            return
        }
        XCTAssertGreaterThan(rects[0].midY, rects[1].midY)
        XCTAssertGreaterThan(rects[1].midY, rects[2].midY)

        let firstLineFragments = view.debugFragmentRects(forLine: 0)
        XCTAssertFalse(firstLineFragments.isEmpty)
        XCTAssertTrue(
            view.debugSelectText(
                from: CGPoint(x: firstLineFragments[1].midX, y: firstLineFragments[1].midY),
                to: CGPoint(x: firstLineFragments[4].midX, y: firstLineFragments[4].midY)
            )
        )
        XCTAssertEqual(view.debugSelectedText(), "一行测试")

        view.zoomScale = 2
        view.panOffset = CGSize(width: 60, height: -30)
        view.layoutSubtreeIfNeeded()

        let zoomedThirdLineFragments = view.debugFragmentRects(forLine: 2)
        XCTAssertGreaterThanOrEqual(zoomedThirdLineFragments.count, 7)
        NSPasteboard.general.clearContents()
        XCTAssertTrue(
            view.debugSelectText(
                from: CGPoint(x: zoomedThirdLineFragments[3].midX, y: zoomedThirdLineFragments[3].midY),
                to: CGPoint(x: zoomedThirdLineFragments[7].midX, y: zoomedThirdLineFragments[7].midY)
            )
        )
        XCTAssertTrue(view.debugCopySelectedText())
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "放大后选择")
    }

    func testQuickVisionTextDragCancelsWindowLongPressAndSelectsText() throws {
        let view = CanvasNSView(frame: CGRect(x: 0, y: 0, width: 1152, height: 768), backend: .vision)
        view.motionPreference = { false }
        view.image = loadFixtureImage()
        let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.contentView = nil; window.close() }
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.debugWaitForVisionRecognition(timeout: 8))
        let fragments = view.debugFragmentRects(forLine: 0)
        XCTAssertGreaterThanOrEqual(fragments.count, 5)
        guard fragments.count >= 5 else { return }
        let start = CGPoint(x: fragments[1].midX, y: fragments[1].midY)
        let end = CGPoint(x: fragments[4].midX, y: fragments[4].midY)
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, at: start))
        XCTAssertTrue(view.debugHasWindowLongPressCandidate)
        view.mouseDragged(with: try event(.leftMouseDragged, at: end))
        XCTAssertFalse(view.debugHasWindowLongPressCandidate)
        view.debugFireWindowLongPress(at: end)
        XCTAssertFalse(view.debugIsLongPressMovingWindow)
        view.mouseUp(with: try event(.leftMouseUp, at: end))
        XCTAssertEqual(view.debugSelectedText(), "一行测试")
    }

    func testPreferredBackendIsLiveTextOnSupportedHardware() {
        let expected: TextRecognitionBackend = ImageAnalyzer.isSupported ? .liveText : .vision
        let view = CanvasNSView(frame: .zero)
        XCTAssertEqual(view.debugBackend, expected)
    }

    func testPreferredBackendFallsBackToVisionWhenLiveTextSelectionIsUnavailable() {
        XCTAssertEqual(
            TextRecognitionBackend.preferredBackend(
                liveTextSupported: true,
                supportsLiveTextSelection: false
            ),
            .vision
        )
    }

    func testPreferredBackendUsesLiveTextWhenLiveTextSelectionIsAvailable() {
        XCTAssertEqual(
            TextRecognitionBackend.preferredBackend(
                liveTextSupported: true,
                supportsLiveTextSelection: true
            ),
            .liveText
        )
    }

    func testChangingRotationSchedulesLayerAnimation() {
        let view = CanvasNSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), backend: .vision)
        view.motionPreference = { false }
        view.image = NSImage(size: NSSize(width: 100, height: 80))
        view.layoutSubtreeIfNeeded()

        view.rotationDegrees = 90
        view.layoutSubtreeIfNeeded()

        XCTAssertTrue(view.debugHasRotationAnimation)
    }

    func testToolbarZoomPreservesCurrentViewportCenter() {
        let view = CanvasNSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), backend: .vision)
        view.image = NSImage(size: NSSize(width: 1000, height: 500))
        view.zoomScale = 2
        view.panOffset = CGSize(width: -100, height: 0)
        view.layoutSubtreeIfNeeded()

        view.debugApplyToolbarZoom(multiplier: 1.5)

        XCTAssertEqual(view.zoomScale, 3, accuracy: 0.001)
        XCTAssertEqual(view.panOffset.width, -150, accuracy: 0.001)
        XCTAssertEqual(view.panOffset.height, 0, accuracy: 0.001)
    }

    func testLiveTextInterfaceUsesSystemInsetsToAvoidResizeCorner() {
        let view = CanvasNSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), backend: .liveText)
        view.titleBarVisible = false
        view.fixedWindowEnabled = false
        view.image = NSImage(size: NSSize(width: 800, height: 600))
        view.layoutSubtreeIfNeeded()
        let overlay = view.debugLiveTextOverlay
        XCTAssertEqual(overlay.supplementaryInterfaceContentInsets.right, 24)
        XCTAssertEqual(overlay.supplementaryInterfaceContentInsets.bottom, 18)
        overlay.needsLayout = true
        overlay.layoutSubtreeIfNeeded()
        XCTAssertEqual(overlay.supplementaryInterfaceContentInsets.right, 24,
                       "System relayout must retain the avoidance margin")
        view.setFrameSize(NSSize(width: 600, height: 450))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(overlay.supplementaryInterfaceContentInsets.bottom, 18)
        view.titleBarVisible = true
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(overlay.supplementaryInterfaceContentInsets.right, 0)
        XCTAssertEqual(overlay.supplementaryInterfaceContentInsets.bottom, 0)
        view.titleBarVisible = false
        view.fixedWindowEnabled = true
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(overlay.supplementaryInterfaceContentInsets.right, 0)
    }

    func testPhosphorMenuAndNoticeIconsAreBundled() {
        for iconName in [
            "app-window",
            "arrow-u-up-left",
            "arrows-clockwise",
            "check-bold",
            "clipboard-image",
            "circle-half",
            "copy",
            "desktop",
            "download-simple",
            "export",
            "gear",
            "info",
            "link",
            "lock-simple",
            "play-circle",
            "push-pin",
            "sliders-horizontal",
            "stop",
            "trash"
        ] {
            let url = PicSeeResourceBundle.url(
                forResource: iconName,
                withExtension: "svg",
                subdirectory: "Phosphor.xcassets/\(iconName).imageset"
            )
            XCTAssertNotNil(url, "Missing bundled Phosphor icon: \(iconName)")
            XCTAssertNotNil(url.flatMap(NSImage.init(contentsOf:)), "Cannot load Phosphor icon as NSImage: \(iconName)")
        }
    }

    private func loadFixtureImage() -> NSImage {
        guard let image = NSImage(contentsOf: fixtureURL) else {
            XCTFail("Missing OCR fixture at \(fixtureURL.path)")
            return NSImage()
        }
        return image
    }

    private var fixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Tests/Fixtures/ocr-test.png")
    }
}
