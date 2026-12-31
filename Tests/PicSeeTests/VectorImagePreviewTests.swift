import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import PicSee

struct VectorImagePreviewTests {
    @Test func pdfCompatibleAIUsesFirstArtboardAndBoundedThumbnail() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".AI")
        defer { try? FileManager.default.removeItem(at: url) }
        var box = CGRect(x: 0, y: 0, width: 240, height: 120)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(box)
        context.endPDFPage()
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(box)
        context.endPDFPage()
        context.closePDF()
        let before = try Data(contentsOf: url)
        #expect(FolderImageNavigator.isSupportedImage(url))
        let loaded = try #require(LoadedImage.read(url))
        #expect(loaded.pixelSize == CGSize(width: 480, height: 240))
        let thumbnail = try #require(await FolderThumbnailWorker.worker(for: url).thumbnail(for: url, pixelLimit: 128))
        #expect(thumbnail.image.width == 128)
        #expect(thumbnail.image.height == 64)
        let color = try #require(NSBitmapImageRep(cgImage: thumbnail.image).colorAt(x: 64, y: 32)?.usingColorSpace(.deviceRGB))
        #expect(color.redComponent > 0.8)
        #expect(color.blueComponent < 0.2)
        #expect(try Data(contentsOf: url) == before)
        #expect(AnnotationOriginal(url) == nil)
    }

    @Test func svgPreviewAndThumbnailKeepAspectRatio() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".svg")
        defer { try? FileManager.default.removeItem(at: url) }
        let data = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="160" height="80" viewBox="0 0 160 80">
          <defs><linearGradient id="g"><stop stop-color="red"/><stop offset="1" stop-color="blue"/></linearGradient></defs>
          <rect x="10" y="10" width="140" height="60" fill="url(#g)"/>
        </svg>
        """.utf8)
        try data.write(to: url)
        #expect(FolderImageNavigator.isSupportedImage(url))
        let loaded = try #require(LoadedImage.read(url))
        let size = try #require(loaded.pixelSize)
        #expect(abs(size.width / size.height - 2) < 0.01)
        let thumbnail = try #require(await FolderThumbnailWorker.worker(for: url).thumbnail(for: url, pixelLimit: 128))
        #expect(thumbnail.image.width == 128)
        #expect(thumbnail.image.height == 64)
        #expect(try Data(contentsOf: url) == data)
        #expect(AnnotationOriginal(url) == nil)
    }

    @Test func unsupportedAIAndPDFDoNotBecomeSupportedBitmaps() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ai")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("non-PDF Illustrator content".utf8).write(to: url)
        #expect(LoadedImage.read(url) == nil)
        #expect(await FolderThumbnailWorker.worker(for: url).thumbnail(for: url) == nil)
        #expect(!FolderImageNavigator.isSupportedImage(url.deletingPathExtension().appendingPathExtension("pdf")))
    }
}
