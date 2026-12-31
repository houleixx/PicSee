import AppKit
import XCTest
@testable import PicSee

@MainActor
final class ImageTextRecognizerTests: XCTestCase {
    func testCandidateIndicesStillAddressOriginalString() {
        let raw = "  中文 👋🏽  "
        let text = ImageTextRecognizer.trimmedCandidate(raw)
        XCTAssertEqual(String(text), "中文 👋🏽")
        XCTAssertEqual(raw[text.startIndex..<text.endIndex], text)
    }

    func testRotatedTextBoxesIncludePanAndSwappedAxes() {
        let box = CGRect(x: 0, y: 0, width: 0.5, height: 0.25)
        for (angle, expected) in [(0, CGRect(x: 0, y: 0, width: 100, height: 25)),
                                  (90, CGRect(x: 75, y: 0, width: 25, height: 100)),
                                  (180, CGRect(x: 100, y: 75, width: 100, height: 25)),
                                  (270, CGRect(x: 0, y: 100, width: 25, height: 100))] {
            let geometry = ImageDisplayGeometry(imageSize: CGSize(width: 200, height: 100),
                viewportSize: CGSize(width: 300, height: 300), zoomScale: 1,
                panOffset: CGSize(width: 7, height: -10), rotationDegrees: angle)
            XCTAssertEqual(geometry.textRect(box), expected.offsetBy(dx: geometry.imageRect.minX,
                                                                      dy: geometry.imageRect.minY))
        }
    }

    func testPreparedPNGIsAlreadyUprightForRecognition() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try XCTUnwrap(CGContext(data: nil, width: 2200, height: 100, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let image = try XCTUnwrap(LoadedImage.read(url)?.image)
        XCTAssertEqual(image.fullResolutionCGImage?.height, 2200)
        XCTAssertTrue(image.hasUprightPixels)
    }

    func testFlashUsesFiredBit() {
        for flags in [0, 16, 24] { XCTAssertEqual(ImageParameterMetadata.flash(flags), L10n.text("否")) }
        for flags in [1, 9, 25] { XCTAssertEqual(ImageParameterMetadata.flash(flags), L10n.text("闪光")) }
    }

    func testCancelDuringDebounceDoesNotStartRecognition() async throws {
        let recognizer = ImageTextRecognizer()
        recognizer.schedule(image: try image(), url: nil, backend: .vision,
            liveText: { _ in XCTFail("Cancelled request delivered Live Text") },
            vision: { _ in XCTFail("Cancelled request delivered Vision text") })
        recognizer.cancel()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(recognizer.startedCount, 0)
    }

    func testRapidImageReplacementsStartOnlyTheSettledRequest() async throws {
        let recognizer = ImageTextRecognizer()
        let ready = expectation(description: "Latest recognition finished")
        for _ in 0..<5 {
            recognizer.schedule(image: try image(), url: nil, backend: .vision,
                liveText: { _ in XCTFail("Wrong backend") }, vision: { _ in ready.fulfill() })
        }
        await fulfillment(of: [ready], timeout: 10)
        XCTAssertEqual(recognizer.startedCount, 1)
    }

    private func image() throws -> NSImage {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let image = NSImage(size: CGSize(width: 32, height: 32))
        image.addRepresentation(bitmap)
        return image
    }
}
