import AppKit
import Combine
import XCTest
@testable import PicSee

@MainActor
final class MouseWheelBehaviorTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        _ = NSApplication.shared
        suiteName = "PicSee.MouseWheelTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testAnnotationWheelMatchesViewerAndLimitsBurstsWithoutChangingScreenshot() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 40,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let image = NSImage(size: CGSize(width: 80, height: 40))
        image.addRepresentation(bitmap)
        let editor = ScreenshotCanvasNSView(document: try ScreenshotDocument(
            image: image, rotationDegrees: 0, initialTool: .rectangle))
        var factors: [CGFloat] = []
        var pans: [CGSize] = []
        editor.onViewport = { action in
            switch action {
            case .zoom(let factor, _): factors.append(factor)
            case .pan(let delta): pans.append(delta)
            default: XCTFail("Unexpected viewport change")
            }
        }
        for precise in [false, true] {
            let viewer = makeCanvas()
            let event = WheelEvent(y: 1, precise: precise)
            viewer.scrollWheel(with: event)
            editor.scrollWheel(with: event)
            let factor = try XCTUnwrap(factors.last)
            XCTAssertEqual(factor, viewer.zoomScale / 3, accuracy: 0.000001)
            XCTAssertEqual(factor, exp(precise ? 0.0018 : 0.018), accuracy: 0.000001)
            editor.scrollWheel(with: WheelEvent(y: -1, precise: precise))
            XCTAssertEqual(factor * (try XCTUnwrap(factors.last)), 1, accuracy: 0.000001)
        }
        editor.scrollWheel(with: WheelEvent(y: 100))
        XCTAssertEqual(try XCTUnwrap(factors.last), exp(0.054), accuracy: 0.000001)
        editor.scrollWheel(with: WheelEvent(y: 0))
        editor.scrollWheel(with: WheelEvent(y: 3, x: 2, precise: true, phase: .changed))
        XCTAssertEqual(pans, [CGSize(width: 2, height: -3)])
        let screenshot = ScreenshotCanvasNSView(document: try ScreenshotDocument(image: image, rotationDegrees: 0))
        screenshot.onViewport = editor.onViewport
        screenshot.scrollWheel(with: WheelEvent(y: 1))
        XCTAssertEqual(factors.count, 6)
        XCTAssertEqual(try XCTUnwrap(factors.last), exp(0.018), accuracy: 0.000001)
    }

    func testDefaultAndUnknownPreferenceKeepWheelZoom() {
        XCTAssertEqual(MouseWheelPreference.behavior(in: defaults), .zoom)
        defaults.set("unknown", forKey: MouseWheelPreference.defaultsKey)
        let canvas = makeCanvas()
        XCTAssertEqual(ViewerPreferences(defaults: defaults).snapshot.mouseWheelBehavior, .zoom)
        canvas.scrollWheel(with: WheelEvent(y: 1))
        XCTAssertGreaterThan(canvas.zoomScale, 3)
    }

    func testVerticalScrollKeepsScaleAndHorizontalPositionAndStopsAtEdges() {
        MouseWheelPreference.setBehavior(.scroll, in: defaults)
        let canvas = makeCanvas()
        canvas.panOffset.width = 20
        for rotation in [0, 90, 180, 270] {
            canvas.rotationDegrees = rotation
            canvas.panOffset.height = 0
            let geometry = canvas.debugGeometry
            let limit = (geometry.displaySize.height - geometry.viewportSize.height) / 2
            canvas.scrollWheel(with: WheelEvent(y: 3, x: 8))
            XCTAssertEqual(canvas.zoomScale, 3)
            XCTAssertEqual(canvas.panOffset, CGSize(width: 20, height: -48))
            canvas.scrollWheel(with: WheelEvent(y: 10_000))
            XCTAssertEqual(canvas.panOffset.height, -limit, accuracy: 0.001)
            canvas.scrollWheel(with: WheelEvent(y: -10_000))
            XCTAssertEqual(canvas.panOffset.height, limit, accuracy: 0.001)
        }
    }

    func testFittedOrOnlyHorizontallyOverflowingImagesDoNotScrollOrZoom() {
        MouseWheelPreference.setBehavior(.scroll, in: defaults)
        let canvas = makeCanvas()
        for zoom: CGFloat in [1, 0.5] {
            canvas.zoomScale = zoom
            canvas.scrollWheel(with: WheelEvent(y: 3))
            XCTAssertEqual(canvas.panOffset, .zero)
            XCTAssertEqual(canvas.zoomScale, zoom)
        }
        canvas.image = NSImage(size: CGSize(width: 1000, height: 100))
        canvas.zoomScale = 2
        XCTAssertGreaterThan(canvas.debugGeometry.displaySize.width, canvas.bounds.width)
        canvas.scrollWheel(with: WheelEvent(y: 3))
        XCTAssertEqual(canvas.panOffset, .zero)
        XCTAssertEqual(canvas.zoomScale, 2)
    }

    func testPreciseMouseAndTrackpadRemainDistinct() {
        MouseWheelPreference.setBehavior(.scroll, in: defaults)
        let canvas = makeCanvas()
        canvas.scrollWheel(with: WheelEvent(y: 3, precise: true))
        XCTAssertEqual(canvas.panOffset.height, -3)
        canvas.scrollWheel(with: WheelEvent(y: 3, x: 2, precise: true, phase: .changed))
        XCTAssertEqual(canvas.panOffset, CGSize(width: 2, height: -6))
        canvas.scrollWheel(with: WheelEvent(y: 3, x: 2, precise: true, momentum: .changed))
        XCTAssertEqual(canvas.panOffset, CGSize(width: 4, height: -9))
        XCTAssertEqual(canvas.zoomScale, 3)
        canvas.magnify(with: WheelEvent(y: 0))
        XCTAssertGreaterThan(canvas.zoomScale, 3)
    }

    func testTrackpadScrollingLeavesFullyVisibleImagesInPlace() {
        let canvas = makeCanvas()
        for zoom: CGFloat in [1, 0.5] {
            canvas.zoomScale = zoom
            canvas.panOffset = .zero
            canvas.scrollWheel(with: WheelEvent(y: 3, precise: true, phase: .changed))
            canvas.scrollWheel(with: WheelEvent(y: 0, x: 8, precise: true, momentum: .changed))
            XCTAssertEqual(canvas.zoomScale, zoom)
            XCTAssertEqual(canvas.panOffset, .zero)
        }
    }

    func testTrackpadScrollingMovesOnlyOverflowingAxisAndStopsAtEdges() {
        let canvas = makeCanvas()
        canvas.image = NSImage(size: CGSize(width: 1000, height: 100))
        canvas.zoomScale = 2
        canvas.panOffset.height = 20
        let geometry = canvas.debugGeometry
        let limit = (geometry.displaySize.width - geometry.viewportSize.width) / 2

        canvas.scrollWheel(with: WheelEvent(y: 7, x: 8, precise: true, phase: .changed))
        XCTAssertEqual(canvas.panOffset, CGSize(width: 8, height: 20))
        canvas.scrollWheel(with: WheelEvent(y: 7, x: 10_000, precise: true, phase: .changed))
        XCTAssertEqual(canvas.panOffset, CGSize(width: limit, height: 20))
        canvas.scrollWheel(with: WheelEvent(y: 7, x: -10_000, precise: true, momentum: .changed))
        XCTAssertEqual(canvas.panOffset, CGSize(width: -limit, height: 20))
        XCTAssertEqual(canvas.zoomScale, 2)
    }

    private func smoothScroll(pid: Int64, x: Int32 = 0, y: Int32 = 15,
                              momentum: Bool = false, marker: Int64 = 0) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                          wheel1: y, wheel2: x, wheel3: 0))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        event.setIntegerValueField(momentum ? .scrollWheelEventMomentumPhase : .scrollWheelEventScrollPhase, value: 1)
        let scroll = try XCTUnwrap(NSEvent(cgEvent: event))
        XCTAssertTrue(scroll.hasPreciseScrollingDeltas)
        XCTAssertFalse(scroll.phase.isEmpty && scroll.momentumPhase.isEmpty)
        return scroll
    }

    func testSmoothWheelSourcesDoNotChangeInterleavedTrackpadGestures() throws {
        let canvas = makeCanvas()
        canvas.scrollSourcePath = { pid in
            pid == 12345 ? "/Apps/Mac Mouse Fix Helper.app/Contents/MacOS/Mac Mouse Fix Helper"
                         : "/Apps/Other.app/Contents/MacOS/Other"
        }
        let mosMarker: Int64 = 0x4D4F53534D4F4F54
        for wheel in [
            try smoothScroll(pid: 0, marker: mosMarker),
            try smoothScroll(pid: 12345, momentum: true)
        ] {
            canvas.zoomScale = 1
            canvas.scrollWheel(with: wheel)
            XCTAssertGreaterThan(canvas.zoomScale, 1)

            canvas.zoomScale = 3
            canvas.panOffset = .zero
            canvas.scrollWheel(with: try smoothScroll(pid: 0))
            canvas.scrollWheel(with: try smoothScroll(pid: 12346, momentum: true, marker: 42))
            canvas.scrollWheel(with: try smoothScroll(pid: 0, x: 10, y: 0, marker: mosMarker))
            XCTAssertEqual(canvas.zoomScale, 3)
            XCTAssertEqual(canvas.panOffset, CGSize(width: 10, height: -30))
            canvas.magnify(with: WheelEvent(y: 0))
            XCTAssertGreaterThan(canvas.zoomScale, 3)
        }
    }

    func testLogitechScrollZoomsWithoutChangingOtherSourcesOrHorizontalGestures() throws {
        let canvas = makeCanvas()
        canvas.scrollSourcePath = { pid in
            pid == 12345 ? "/LogiOptionsPlus/logioptionsplus_agent.app/Contents/MacOS/logioptionsplus_agent" : nil
        }
        canvas.zoomScale = 1
        canvas.scrollWheel(with: try smoothScroll(pid: 12345))
        let zoom = canvas.zoomScale
        XCTAssertGreaterThan(zoom, 1)
        canvas.scrollWheel(with: try smoothScroll(pid: 0))
        canvas.scrollWheel(with: try smoothScroll(pid: 12346))
        canvas.scrollWheel(with: try smoothScroll(pid: 12345, x: 15, y: 0))
        XCTAssertEqual(canvas.zoomScale, zoom)
    }

    func testLogitechMomentumUsesVerticalScrollPreference() throws {
        MouseWheelPreference.setBehavior(.scroll, in: defaults)
        let canvas = makeCanvas()
        canvas.scrollSourcePath = { _ in "/LogiOptionsPlus/logioptionsplus_agent.app/Contents/MacOS/logioptionsplus_agent" }
        canvas.scrollWheel(with: try smoothScroll(pid: 12345, x: 2, momentum: true))
        XCTAssertEqual(canvas.panOffset, CGSize(width: 0, height: -15))
        XCTAssertEqual(canvas.zoomScale, 3)
    }

    func testLegacyWheelOverrideDoesNotChangeTrackpadPanning() {
        defaults.set(true, forKey: "PicSee.MouseWheelCompatibilityEnabled")
        let canvas = makeCanvas()
        canvas.scrollWheel(with: WheelEvent(y: 3, x: 2, precise: true, phase: .changed))
        XCTAssertEqual(canvas.panOffset, CGSize(width: 2, height: -3))
        XCTAssertEqual(canvas.zoomScale, 3)
    }

    func testSettingsUpdateExistingCanvasAndPersist() async {
        let canvas = makeCanvas()
        let preferences = ViewerPreferences(defaults: defaults)
        let mirror = ViewerPreferences(defaults: defaults)
        let received = expectation(description: "Existing preferences receive wheel behavior")
        let observation = mirror.$snapshot.dropFirst().filter { $0.mouseWheelBehavior == .scroll }.first()
            .sink { _ in received.fulfill() }
        defer { observation.cancel() }
        preferences.setMouseWheelBehavior(.scroll)
        await fulfillment(of: [received], timeout: 2)
        canvas.scrollWheel(with: WheelEvent(y: 3))
        XCTAssertEqual(canvas.zoomScale, 3)
        XCTAssertEqual(canvas.panOffset.height, -48)
        XCTAssertEqual(ViewerPreferences(defaults: defaults).snapshot.mouseWheelBehavior, .scroll)

        preferences.setMouseWheelBehavior(.zoom)
        let reset = expectation(description: "Existing preferences return to zoom")
        let resetObservation = mirror.$snapshot.dropFirst().filter { $0.mouseWheelBehavior == .zoom }.first()
            .sink { _ in reset.fulfill() }
        defer { resetObservation.cancel() }
        await fulfillment(of: [reset], timeout: 2)
        canvas.scrollWheel(with: WheelEvent(y: 1))
        XCTAssertGreaterThan(canvas.zoomScale, 3)
    }

    private func makeCanvas() -> CanvasNSView {
        let canvas = CanvasNSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300),
                                  backend: .vision, defaults: defaults)
        canvas.motionPreference = { true }
        canvas.image = NSImage(size: CGSize(width: 1000, height: 800))
        canvas.zoomScale = 3
        return canvas
    }
}

private final class WheelEvent: NSEvent {
    private let y: CGFloat
    private let x: CGFloat
    private let precise: Bool
    private let scrollPhase: NSEvent.Phase
    private let momentum: NSEvent.Phase
    init(y: CGFloat, x: CGFloat = 0, precise: Bool = false,
         phase: NSEvent.Phase = [], momentum: NSEvent.Phase = []) {
        self.y = y
        self.x = x
        self.precise = precise
        self.scrollPhase = phase
        self.momentum = momentum
        super.init()
    }
    required init?(coder: NSCoder) { fatalError("Not used") }
    override var locationInWindow: CGPoint { .zero }
    override var scrollingDeltaY: CGFloat { y }
    override var scrollingDeltaX: CGFloat { x }
    override var hasPreciseScrollingDeltas: Bool { precise }
    override var phase: NSEvent.Phase { scrollPhase }
    override var momentumPhase: NSEvent.Phase { momentum }
    override var magnification: CGFloat { 0.2 }
}
