import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PicSee

@MainActor
final class AnnotationOriginalTests: XCTestCase {
    private func makeImage(_ url: URL, jpeg: Bool = false) throws -> ScreenshotDocument {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 80,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let type: UTType = jpeg ? .jpeg : .png
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL,
            type.identifier as CFString, 1, nil))
        let metadata = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "PicSee Test"]]
        CGImageDestinationAddImage(destination, try XCTUnwrap(bitmap.cgImage), metadata as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let image = try XCTUnwrap(LoadedImage.read(url)?.image)
        let doc = try ScreenshotDocument(image: image, rotationDegrees: 90, initialTool: .rectangle, sourceURL: url)
        doc.color = .red
        doc.strokeWidth = 8
        doc.state.annotations = [doc.makeAnnotation(tool: .line,
            points: [CGPoint(x: 5, y: 60), CGPoint(x: 75, y: 60)], displayScale: 1)]
        return doc
    }

    func testReplacesOriginalInItsOwnFormatAtOrientedSize() throws {
        for ext in ["png", "jpg", "jpeg"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
            defer { try? FileManager.default.removeItem(at: url) }
            let doc = try makeImage(url, jpeg: ext != "png")
            let saved = try XCTUnwrap(doc.original).replace(with: doc)
            XCTAssertEqual(saved.pixelSize, CGSize(width: 80, height: 120))
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, ext == "png" ? "public.png" : "public.jpeg")
            let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)))
            XCTAssertGreaterThan(try XCTUnwrap(pixels.colorAt(x: 40, y: 60)).redComponent, 0.8)
            if ext == "png" {
                XCTAssertEqual(try XCTUnwrap(pixels.colorAt(x: 1, y: 1)).alphaComponent, 0)
            } else {
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                let tiff = properties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
                XCTAssertEqual(tiff?[kCGImagePropertyTIFFArtist] as? String, "PicSee Test")
            }
        }
    }

    func testChangedAndReadOnlyFilesCannotBeOverwritten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let doc = try makeImage(url)
        let original = try XCTUnwrap(doc.original)
        let replacement = Data("New file".utf8)
        try replacement.write(to: url, options: .atomic)
        XCTAssertThrowsError(try original.replace(with: doc))
        XCTAssertEqual(try Data(contentsOf: url), replacement)
        let updated = try makeImage(url)
        let bytes = try Data(contentsOf: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        XCTAssertNil(AnnotationOriginal(url))
        let target = try XCTUnwrap(updated.original)
        XCTAssertThrowsError(try target.replace(with: updated))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testCropSupportsWritableOriginalAndRejectsIneligibleSources() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        XCTAssertNil(AnnotationOriginal(fixture)) // 16-bit PNG
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let doc = try makeImage(url)
        XCTAssertNotNil(try ScreenshotDocument(image: doc.image, rotationDegrees: 0, sourceURL: url).original)
        XCTAssertNil(try ScreenshotDocument(image: doc.image, rotationDegrees: 0, initialTool: .rectangle).original)
        XCTAssertTrue(AnnotationOriginal.sameFile(url, url.resolvingSymlinksInPath()))
        XCTAssertFalse(AnnotationOriginal.sameFile(url, fixture))
    }
}
