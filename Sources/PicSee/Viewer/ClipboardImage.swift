import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A unique non-file identity lets the viewer replace one paste with another
/// without creating files or exposing a path to Finder or the trash.
struct ClipboardImage: Sendable {
    let url = URL(string: "picsee-clipboard://\(UUID().uuidString)/Clipboard.png")!
    let photo: LoadedImage

    @MainActor
    static func imageType(in pasteboard: NSPasteboard) -> NSPasteboard.PasteboardType? {
        // Inspect declared types only when validating the menu. Never follow URLs.
        let types = pasteboard.types ?? []
        return [.png, .tiff].first(where: types.contains) ?? types.first {
            UTType($0.rawValue)?.conforms(to: .image) == true
        }
    }

    static func decode(_ data: Data) async -> ClipboardImage? {
        guard !Task.isCancelled, data.count <= ImageRenderBudget.maximumBitmapBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (try? ImageRenderBudget.dimensions(for: CGSize(width: width, height: height))) != nil,
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary), !Task.isCancelled else { return nil }
        let size = CGSize(width: bitmap.width, height: bitmap.height)
        let image = NSImage(cgImage: bitmap, size: size)
        return ClipboardImage(photo: LoadedImage(image: image,
            metadata: ImageParameterMetadata(url: nil, properties: properties),
            pixelSize: size, byteCount: Int64(data.count),
            containsTransparency: TransparencyBackground.containsTransparency(image)))
    }
}
