import CoreGraphics
import Foundation

/// Portable bitmaps store black as 1 and white as 0. P4 pads each row to a byte.
enum PBMDecoder {
    static func decode(_ data: Data) -> CGImage? {
        data.withUnsafeBytes { raw -> CGImage? in
            let bytes = raw.bindMemory(to: UInt8.self)
            func space(_ c: UInt8) -> Bool { c == 32 || (9...13).contains(c) }
            guard bytes.count > 3, bytes[0] == 80, bytes[1] == 49 || bytes[1] == 52,
                  space(bytes[2]) else { return nil }
            var index = 2
            func skipSeparators() {
                while index < bytes.count {
                    if space(bytes[index]) { index += 1 }
                    else if bytes[index] == 35 {
                        while index < bytes.count, bytes[index] != 10, bytes[index] != 13 { index += 1 }
                    } else { break }
                }
            }
            func dimension() -> Int? {
                skipSeparators()
                var value = 0
                while index < bytes.count, (48...57).contains(bytes[index]) {
                    value = value * 10 + Int(bytes[index] - 48)
                    guard value <= ImageRenderBudget.maximumBitmapBytes / 4 else { return nil }
                    index += 1
                }
                return value > 0 ? value : nil
            }
            guard let width = dimension(), let height = dimension(),
                  (try? ImageRenderBudget.dimensions(for: CGSize(width: width, height: height))) != nil,
                  index < bytes.count, space(bytes[index]) else { return nil }
            // Consume only the delimiter. A binary raster may start with '#' or whitespace.
            index += 1
            let binary = bytes[1] == 52
            let stride = (width + 7) / 8
            let required = binary ? stride * height : width * height
            if binary, bytes[index - 1] == 13, bytes.count - index == required + 1, bytes[index] == 10 {
                index += 1
            }
            guard bytes.count - index >= required, !Task.isCancelled,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
                  let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            for y in 0..<height {
                guard !Task.isCancelled else { return nil }
                for x in 0..<width {
                    let black: Bool
                    if binary {
                        black = bytes[index + y * stride + x / 8] & (128 >> (x % 8)) != 0
                    } else {
                        skipSeparators()
                        guard index < bytes.count, bytes[index] == 48 || bytes[index] == 49 else { return nil }
                        black = bytes[index] == 49
                        index += 1
                    }
                    pixels[y * width + x] = black ? 0 : 255
                }
            }
            return context.makeImage()
        }
    }
}
