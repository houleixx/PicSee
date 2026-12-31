import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PicSee

@MainActor
struct LargeImageLoadingTests {
    @Test(arguments: [CGColorSpace.displayP3 as String, CGColorSpace.sRGB as String, CGColorSpace.adobeRGB1998 as String],
          [UTType.png.identifier, UTType.jpeg.identifier])
    func orientedFullResolutionPreservesRGBProfile(name: String, type: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let space = try #require(CGColorSpace(name: name as CFString))
        let context = try #require(CGContext(data: nil, width: 16, height: 9000, bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(try #require(CGColor(colorSpace: space, components: [1, 0.25, 0, 1])))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 9000))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), [kCGImagePropertyOrientation: 6] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let loaded = try #require(LoadedImage.read(url))
        let full = try #require(loaded.image.fullResolutionCGImage)
        #expect(full.width == 9000)
        // An embedded ICC space may be unnamed even before orientation is applied.
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let input = try #require(decoded.colorSpace)
        let output = try #require(full.colorSpace)
        #expect(output.model == .rgb)
        let profile = try #require(input.copyICCData() as Data?)
        #expect(!profile.isEmpty)
        #expect(output.copyICCData() as Data? == profile)
        if let inputName = input.name as String? {
            #expect(inputName == name)
            #expect(output.name as String? == inputName)
        }
        let sample = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
            bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        sample.draw(full, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgba = try #require(sample.data).assumingMemoryBound(to: UInt8.self)
        #expect(rgba[0] > 248)
        #expect(abs(Int(rgba[1]) - 64) < 8)
        #expect(rgba[2] < 8)
    }

    @Test(arguments: [UTType.jpeg.identifier, UTType.png.identifier])
    func oversizedImagesKeepSourceSizeWithoutOversizedDisplayBitmaps(type: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let pixels = try #require(CGContext(data: nil, width: 64, height: 32768, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        pixels.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        pixels.fill(CGRect(x: 0, y: 0, width: 64, height: 16384))
        pixels.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        pixels.fill(CGRect(x: 0, y: 16384, width: 64, height: 16384))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(pixels.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        let loaded = try #require(LoadedImage.read(url))
        #expect(loaded.pixelSize == CGSize(width: 64, height: 32768))
        #expect(ImageExporter.pixelSize(of: loaded.image) == loaded.pixelSize)
        #expect(loaded.image.representations.allSatisfy { max($0.pixelsWide, $0.pixelsHigh) <= 2048 })
        let original = try #require(loaded.image.fullResolutionCGImage)
        #expect(original.width == 64)
        #expect(original.height == 32768)
    }
    @Test(arguments: Array(1...8), [UTType.png.identifier, UTType.jpeg.identifier])
    func tilesMatchOrientedPreviewAndCropsKeepNativeDetail(orientation: Int, type: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try #require(CGContext(data: nil, width: 64, height: 9000, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (x, y, color) in [(0,0,CGColor(red:1,green:0,blue:0,alpha:1)),
                              (32,0,CGColor(red:0,green:1,blue:0,alpha:1)),
                              (0,4500,CGColor(red:0,green:0,blue:1,alpha:1)),
                              (32,4500,CGColor(red:1,green:1,blue:0,alpha:1))] {
            context.setFillColor(color)
            context.fill(CGRect(x:x,y:y,width:32,height:4500))
        }
        // A native-pixel mark too small to survive the fitted preview.
        context.setFillColor(CGColor(red: 1, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 4, y: 4, width: 4, height: 4))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()),
                                  [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let loaded = try #require(LoadedImage.read(url))
        let source = try #require(loaded.image.largeImageSource)
        let expectedSize = orientation >= 5 ? CGSize(width:9000,height:64) : CGSize(width:64,height:9000)
        #expect(loaded.pixelSize == expectedSize)
        let tileWidth = Int(expectedSize.width) / 4
        let tileHeight = Int(expectedSize.height) / 4
        let tile = try #require(CGContext(data: nil, width: tileWidth, height: tileHeight, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        tile.scaleBy(x: 0.25, y: 0.25)
        source.drawTile(in: tile)
        let actual = try #require(CGContext(data:nil,width:128,height:128,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        actual.scaleBy(x: 128 / expectedSize.width, y: 128 / expectedSize.height)
        source.draw(in: actual)
        let expected = try #require(CGContext(data:nil,width:128,height:128,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        expected.draw(source.preview, in: CGRect(x:0,y:0,width:128,height:128))
        let actualPixels = NSBitmapImageRep(cgImage: try #require(actual.makeImage()))
        let expectedPixels = NSBitmapImageRep(cgImage: try #require(expected.makeImage()))
        let tilePixels = NSBitmapImageRep(cgImage: try #require(tile.makeImage()))
        for (x,y) in [(32,32),(96,32),(32,96),(96,96)] {
            let a = try #require(actualPixels.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB))
            let e = try #require(expectedPixels.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB))
            let t = try #require(tilePixels.colorAt(x: x * tileWidth / 128, y: y * tileHeight / 128)?.usingColorSpace(.deviceRGB))
            for (native, detail, preview) in [(a.redComponent, t.redComponent, e.redComponent),
                                              (a.greenComponent, t.greenComponent, e.greenComponent),
                                              (a.blueComponent, t.blueComponent, e.blueComponent)] {
                #expect(abs(native - preview) < 0.05)
                #expect(abs(detail - preview) < 0.05)
            }
        }
        if orientation == 1 && type == UTType.png.identifier {
            let document = try ScreenshotDocument(image: loaded.image, rotationDegrees: 0)
            document.state.selection = CGRect(x:4,y:4,width:4,height:4)
            let cropped = try document.renderedImage()
            let pixels = NSBitmapImageRep(cgImage: try #require(cropped.fullResolutionCGImage))
            let mark = try #require(pixels.colorAt(x:2,y:2)?.usingColorSpace(.deviceRGB))
            #expect(mark.redComponent > 0.95)
            #expect(mark.blueComponent > 0.95)
            // Compare with the tagged file, not the uncalibrated pre-encoding DeviceRGB buffer.
            let original = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let referencePixels = NSBitmapImageRep(cgImage: try #require(CGImageSourceCreateImageAtIndex(original, 0, nil)))
            let reference = try #require(referencePixels.colorAt(x:6,y:8994)?.usingColorSpace(.deviceRGB))
            #expect(abs(mark.greenComponent - reference.greenComponent) < 0.02)
            let exported = url.appendingPathExtension("resized.png")
            defer { try? FileManager.default.removeItem(at:exported) }
            try ImageExporter.export(loaded.image, to:exported,
                options:ImageExportOptions(format:.png,pixelSize:CGSize(width:32,height:4500)))
            let saved = try #require(NSImage(contentsOf: exported))
            #expect(ImageExporter.pixelSize(of:saved) == CGSize(width:32,height:4500))
        }
    }

    @Test
    func missingSourceFailsCropInsteadOfSavingBlankPixels() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try #require(CGContext(data: nil, width: 16, height: 9000, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.5))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 9000))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        let loaded = try #require(LoadedImage.read(url))
        let document = try ScreenshotDocument(image: loaded.image, rotationDegrees: 0)
        document.state.selection = CGRect(x: 0, y: 0, width: 16, height: 16)
        try FileManager.default.removeItem(at: url)
        #expect(throws: ImageExporterError.self) { try document.renderedImage() }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LARGE_IMAGE_FIXTURE"] != nil))
    func realGigapixelFixture() throws {
        let path = try #require(ProcessInfo.processInfo.environment["LARGE_IMAGE_FIXTURE"])
        let start = ContinuousClock.now
        let loaded = try #require(LoadedImage.read(URL(fileURLWithPath:path)))
        print("Gigapixel preview load: \(start.duration(to:.now)); pixels=\(String(describing:loaded.pixelSize))")
        let source = try #require(loaded.image.largeImageSource)
        if ProcessInfo.processInfo.environment["LARGE_IMAGE_TILE"] == "1" {
            let context = try #require(CGContext(data:nil,width:512,height:512,bitsPerComponent:8,bytesPerRow:0,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x:256-source.pixelSize.width/2,y:256-source.pixelSize.height/2)
            let tileStart = ContinuousClock.now
            source.draw(in:context)
            print("Gigapixel native tile: \(tileStart.duration(to:.now))")
            let pixels = NSBitmapImageRep(cgImage:try #require(context.makeImage()))
            try #require(pixels.representation(using:.png,properties:[:])).write(to:URL(fileURLWithPath:"/tmp/picsee-large-diagnosis/native-tile.png"))
            let red = try #require(pixels.colorAt(x:240,y:128)?.usingColorSpace(.sRGB))
            #expect(red.redComponent > 0.95)
            #expect(red.greenComponent < 0.05)
            #expect(red.blueComponent < 0.05)
        }
        #expect(loaded.image.representations.allSatisfy { max($0.pixelsWide,$0.pixelsHigh) <= 2048 })
    }

}
