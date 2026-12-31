import AppKit
import ImageIO

/// Retry unsupported headers in memory only after native loading fails.
enum StandaloneImageData {
    static func read(_ url: URL) -> LoadedImage? {
        let suffix = url.pathExtension.lowercased()
        let netpbm = ImageFormatCatalog.netpbm.suffixes.contains(suffix)
        guard suffix == "dib" || suffix == "j2c" || netpbm, !Task.isCancelled,
              let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              bytes > 0, bytes <= ImageRenderBudget.maximumBitmapBytes,
              !netpbm || suffix == "pbm" || bytes < 32,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count == bytes else { return nil }
        if suffix == "pbm", let bitmap = PBMDecoder.decode(data) {
            let size = CGSize(width: bitmap.width, height: bitmap.height)
            return LoadedImage(image: NSImage(cgImage: bitmap, size: size),
                               metadata: ImageParameterMetadata(url: url, properties: [
                                   kCGImagePropertyPixelWidth: bitmap.width, kCGImagePropertyPixelHeight: bitmap.height
                               ]), pixelSize: size, byteCount: Int64(bytes), containsTransparency: false)
        }
        guard !netpbm || bytes < 32 else { return nil }
        let wrapped: Data?
        switch suffix {
        case "dib": wrapped = bmp(data)
        case "j2c": wrapped = jp2(data)
        default:
            // ImageIO may not recognize a very short Netpbm header. A legal
            // comment extends the header without changing any raster bytes.
            guard bytes > 3, data[0] == 0x50, "123456Ff".utf8.contains(data[1]),
                  [9, 10, 13, 32].contains(data[2]) else { return nil }
            var padded = data
            padded.insert(contentsOf: "\n# Netpbm image data for ImageIO\n".utf8, at: 2)
            wrapped = padded
        }
        guard let wrapped, !Task.isCancelled,
              let source = CGImageSourceCreateWithData(wrapped as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (try? ImageRenderBudget.dimensions(for: CGSize(width: width, height: height))) != nil,
              let bitmap = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              !Task.isCancelled else { return nil }
        let size = CGSize(width: bitmap.width, height: bitmap.height)
        let image = NSImage(cgImage: bitmap, size: size)
        return LoadedImage(image: image, metadata: ImageParameterMetadata(url: url, properties: properties),
                           pixelSize: size, byteCount: Int64(bytes), containsTransparency: TransparencyBackground.containsTransparency(image))
    }

    static func bmp(_ data: Data) -> Data? {
        guard data.count >= 40, data.count <= ImageRenderBudget.maximumBitmapBytes else { return nil }
        func field(_ offset: Int) -> Int {
            data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
        }
        let header = field(0)
        let width = field(4)
        let height = abs(Int(Int32(truncatingIfNeeded: field(8))))
        let planes = field(12) & 0xffff
        let bits = field(12) >> 16
        let compression = field(16)
        guard [40, 52, 56, 108, 124].contains(header), planes == 1,
              [1, 4, 8, 16, 24, 32].contains(bits),
              compression == 0 || (compression == 3 && (bits == 16 || bits == 32)),
              width <= Int32.max,
              (try? ImageRenderBudget.dimensions(for: CGSize(width: width, height: height))) != nil else { return nil }
        let colors = field(32)
        let palette = colors == 0 && bits <= 8 ? 1 << bits : colors
        let masks = header == 40 && compression == 3 ? 12 : 0
        let offset = header + masks + palette * 4
        let stride = ((width * bits + 31) / 32) * 4
        guard offset <= data.count, height <= (data.count - offset) / stride else { return nil }
        var result = Data([0x42, 0x4d])
        for value in [data.count + 14, 0, offset + 14] {
            withUnsafeBytes(of: UInt32(value).littleEndian) { result.append(contentsOf: $0) }
        }
        result.append(data)
        return result
    }

    static func jp2(_ data: Data) -> Data? {
        // SOC and SIZ markers, followed by one unsigned grayscale or three
        // full-resolution RGB components. Raw codestreams carry no ICC profile.
        guard data.startIndex == 0, data.count >= 45, data.count <= ImageRenderBudget.maximumBitmapBytes,
              data.starts(with: [0xff, 0x4f, 0xff, 0x51]), data.suffix(2) == Data([0xff, 0xd9]) else { return nil }
        func dimension(_ offset: Int) -> Int {
            data.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
        }
        let width = dimension(8) - dimension(16)
        let height = dimension(12) - dimension(20)
        let count = Int(data[41])
        let depth = data[42]
        guard data[40] == 0, count == 1 || count == 3,
              data[4] == 0, data[5] == 38 + count * 3, data.count > 42 + count * 3,
              depth <= 15, (0..<count).allSatisfy({ i in
                  data[42 + i * 3] == depth && data[43 + i * 3] == 1 && data[44 + i * 3] == 1
              }),
              (try? ImageRenderBudget.dimensions(for: CGSize(width: width, height: height),
                  maximumBytes: ImageRenderBudget.maximumBitmapBytes / (depth > 7 ? 2 : 1))) != nil else { return nil }
        var result = Data()
        func append32(_ value: Int) {
            withUnsafeBytes(of: UInt32(value).bigEndian) { result.append(contentsOf: $0) }
        }
        func box(_ type: String, _ size: Int) {
            append32(size)
            result.append(contentsOf: type.utf8)
        }
        box("jP  ", 12)
        append32(0x0d0a870a)
        box("ftyp", 20)
        result.append(contentsOf: "jp2 ".utf8)
        append32(0)
        result.append(contentsOf: "jp2 ".utf8)
        box("jp2h", 45)
        box("ihdr", 22)
        append32(height)
        append32(width)
        result.append(contentsOf: [0, UInt8(count), depth, 7, 0, 0])
        box("colr", 15)
        result.append(contentsOf: [1, 0, 0])
        append32(count == 1 ? 17 : 16)
        box("jp2c", 8 + data.count)
        result.append(data)
        return result
    }
}
