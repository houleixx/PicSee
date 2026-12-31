import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PicSee

struct AdditionalImageFormatTests {
    private let suffixes = ["heif", "hif", "jfif", "jpe", "apng", "dib", "j2c", "crw", "srw"]

    @Test func navigationIncludesAllNineExtensions() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let urls = try suffixes.enumerated().map { index, suffix in
            let url = folder.appendingPathComponent("\(index).\(suffix.uppercased())").standardizedFileURL
            try Data().write(to: url)
            return url
        }
        let navigator = try FolderImageNavigator(currentImageURL: urls[0])
        #expect(navigator.images == urls)
        #expect(navigator.previousURL() == urls.last)
        #expect(navigator.nextURL() == urls[1])
    }

    @Test func netpbmPixelsAndCircularNavigation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        var floatMap = Data("PF\n2 2\n-1.0\n".utf8)
        for value: Float in [1, 0, 0, 0, 1, 0, 1, 0, 0, 0, 1, 0] {
            withUnsafeBytes(of: value.bitPattern.littleEndian) { floatMap.append(contentsOf: $0) }
        }
        let samples = [
            ("pbm", Data("P4\n2 2\n".utf8) + Data([0x40, 0x80])),
            ("pgm", Data("P5\n2 2\n255\n".utf8) + Data([255, 0, 0, 255])),
            ("ppm", Data("P3\n2 2\n255\n255 0 0  0 255 0\n255 0 0  0 255 0\n".utf8)),
            ("pfm", floatMap)
        ]
        let format = try #require(DefaultImageAppSettings.formats.first { $0.label == "Netpbm" })
        #expect(format.contentTypes == ["public.pbm"])
        let urls = try samples.enumerated().map { index, sample in
            let url = folder.appendingPathComponent("\(index).\(sample.0.uppercased())").standardizedFileURL
            try sample.1.write(to: url)
            let loaded = try #require(LoadedImage.read(url))
            #expect(loaded.pixelSize == CGSize(width: 2, height: 2))
            let rep = NSBitmapImageRep(cgImage: try #require(loaded.image.fullResolutionCGImage))
            let left = try #require(rep.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
            let right = try #require(rep.colorAt(x: 1, y: 0)?.usingColorSpace(.sRGB))
            #expect(left.redComponent > 0.9)
            #expect(right.redComponent < 0.1)
            #expect(try Data(contentsOf: url) == sample.1)
            return url
        }
        let navigator = try FolderImageNavigator(currentImageURL: urls[0])
        #expect(navigator.images == urls)
        for i in urls.indices {
            navigator.move(to: urls[i])
            #expect(navigator.nextURL() == urls[(i + 1) % urls.count])
            #expect(navigator.previousURL() == urls[(i + urls.count - 1) % urls.count])
        }
    }

    @Test func pbmFallbackHandlesPaddingCommentsAndBinaryDelimiters() throws {
        // Each 9-pixel row has seven unused bits. Both '#' and LF are raster bytes.
        let packed = Data("P4\n# a longer header for the fallback path\n9 2\n".utf8)
            + Data([0x23, 0xff, 0x0a, 0x7f])
        let plain = Data("P1\n9 # width\n2\n001000111\n0000 # middle of row\n10100\n".utf8)
        for data in [packed, plain] {
            let bitmap = try #require(PBMDecoder.decode(data))
            #expect(bitmap.width == 9)
            #expect(bitmap.height == 2)
            let rep = NSBitmapImageRep(cgImage: bitmap)
            for (y, row) in ["001000111", "000010100"].enumerated() {
                for (x, bit) in row.enumerated() {
                    let color = try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    #expect(abs(color.redComponent - (bit == "1" ? 0 : 1)) < 0.01)
                }
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".PBM")
        defer { try? FileManager.default.removeItem(at: url) }
        try packed.write(to: url)
        #expect(StandaloneImageData.read(url)?.pixelSize == CGSize(width: 9, height: 2))
        #expect(try Data(contentsOf: url) == packed)
    }

    @Test func pbmFallbackRejectsInvalidDimensionsAndTruncatedPixels() {
        for sample in ["P4\n0 1\nX", "P4\n9 1\nX", "P4\n9999999999999999999999 1\nX",
                       "P1\n2 1\n0 # missing pixel", "P1\n2 1\n02", "P4\n1 1"] {
            #expect(PBMDecoder.decode(Data(sample.utf8)) == nil)
        }
    }

    @Test func jpegAliasesDecodeWithoutChangingTheFile() throws {
        let context = try #require(CGContext(data: nil, width: 32, height: 16, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        let data = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        for suffix in ["jfif", "jpe"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + suffix)
            defer { try? FileManager.default.removeItem(at: url) }
            try data.write(to: url)
            #expect(LoadedImage.read(url)?.pixelSize == CGSize(width: 32, height: 16))
            #expect(try Data(contentsOf: url) == data)
        }
    }

    @Test func heifAliasesDecodeWithTheSystemEncoder() throws {
        let context = try #require(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        for suffix in ["heif", "hif"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + suffix)
            defer { try? FileManager.default.removeItem(at: url) }
            try (data as Data).write(to: url)
            #expect(LoadedImage.read(url)?.pixelSize == CGSize(width: 96, height: 64))
        }
    }

    @Test func standaloneBitmapAndTruncatedInput() throws {
        // A bottom-up 24-bit DIB with one red pixel and row padding.
        var data = Data(repeating: 0, count: 40)
        data[0] = 40
        data[4] = 1
        data[8] = 1
        data[12] = 1
        data[14] = 24
        #expect(StandaloneImageData.bmp(data) == nil)
        data.append(contentsOf: [0, 0, 255, 0])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dib")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        let loaded = try #require(LoadedImage.read(url))
        let bitmap = try #require(loaded.image.fullResolutionCGImage)
        let color = try #require(NSBitmapImageRep(cgImage: bitmap).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        #expect(color.redComponent > 0.95)
        #expect(loaded.byteCount == Int64(data.count))
        #expect(try Data(contentsOf: url) == data)
        data[7] = 127
        #expect(StandaloneImageData.bmp(data) == nil)
    }

    @Test func standaloneCodestreamAndInvalidDimensions() throws {
        let context = try #require(CGContext(data: nil, width: 128, height: 64, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 128, height: 64))
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.jpeg-2000" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        let data = bytes as Data
        let start = try #require(data.range(of: Data([0xff, 0x4f, 0xff, 0x51]))).lowerBound
        var stream = Data(data[start...])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".j2c")
        defer { try? FileManager.default.removeItem(at: url) }
        try stream.write(to: url)
        let loaded = try #require(LoadedImage.read(url))
        #expect(loaded.pixelSize == CGSize(width: 128, height: 64))
        let bitmap = try #require(loaded.image.fullResolutionCGImage)
        let color = try #require(NSBitmapImageRep(cgImage: bitmap).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        #expect(color.greenComponent > 0.95)
        #expect(StandaloneImageData.jp2(stream.dropLast()) == nil)
        stream[8] = 127
        #expect(StandaloneImageData.jp2(stream) == nil)
    }
}
