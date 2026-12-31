// Older SDKs do not annotate NSImage as Sendable. This immutable snapshot is
// decoded on one worker and never mutated there after handing it to the viewer.
@preconcurrency import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

private enum UprightPixels {
    nonisolated(unsafe) static var key: UInt8 = 0
}

extension NSImage {
    var hasUprightPixels: Bool {
        largeImageSource != nil || objc_getAssociatedObject(self, &UprightPixels.key) != nil
    }

    func markPixelsUpright() {
        objc_setAssociatedObject(self, &UprightPixels.key, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

/// The image is built and validated on one worker, then handed to the main
/// actor. Neither the worker nor this immutable snapshot mutates it afterward.
struct LoadedImage: Sendable {
    let image: NSImage
    let metadata: ImageParameterMetadata?
    let pixelSize: CGSize?
    let byteCount: Int64?
    let containsTransparency: Bool

    static func read(_ url: URL) -> LoadedImage? {
        autoreleasepool {
            guard !Task.isCancelled else { return nil }
            // AI is a PDF-compatible vector document, not a regular bitmap.
            if url.pathExtension.lowercased() == "ai" { return VectorImagePreview.load(url) }
            // Read headers before asking AppKit for pixels. Oversized static JPEG,
            // PNG, TIFF, HEIC, etc. must never decode in full just to fit a window.
            var nativePNG = false
            if let source = CGImageSourceCreateWithURL(url as CFURL,
                [kCGImageSourceShouldCache: false] as CFDictionary),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                guard !Task.isCancelled else { return nil }
                nativePNG = CGImageSourceGetType(source) as String? == UTType.png.identifier
                if url.pathExtension.lowercased() == "cr3",
                   let preview = embeddedRAWPreview(source, url: url, properties: properties) {
                    return preview
                }
                if LargeImageSource.needsPreview(source: source, properties: properties) {
                    // A failed preview must not fall back to the unsafe giant texture.
                    guard let large = LargeImageSource(url: url, source: source, properties: properties) else { return nil }
                    let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    return LoadedImage(image: NSImage.largeImage(source: large),
                        metadata: ImageParameterMetadata(url: url, properties: properties),
                        pixelSize: large.pixelSize, byteCount: bytes.map(Int64.init),
                        containsTransparency: large.hasAlpha)
                }
            }
            guard !Task.isCancelled else { return nil }
            let native = NSImage(contentsOf: url)
            let image = native?.isValid == true ? native : nil
            // Some RAW representations report isValid with zero size and no pixels.
            let decoded = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            if decoded == nil, !Task.isCancelled, url.pathExtension.lowercased() == "srw",
               let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               CGImageSourceGetType(source) as String? == "com.samsung.raw-image" {
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
                return embeddedRAWPreview(source, url: url, properties: properties, requiresFullSize: false)
            }
            guard !Task.isCancelled else { return nil }
            if decoded == nil, url.pathExtension.lowercased() == "svg" { return VectorImagePreview.load(url) }
            if decoded == nil, let standalone = StandaloneImageData.read(url) { return standalone }
            guard let image, let decoded, decoded.width > 0, decoded.height > 0 else { return nil }
            let pixels = CGSize(width: decoded.width, height: decoded.height)
            let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            let transparent = TransparencyBackground.containsTransparency(image)
            guard !Task.isCancelled else { return nil }
            let displayImage = preparedPNG(image, bitmap: decoded, url: url) ?? image
            // AppKit has already applied PNG orientation, including to prepared bitmaps.
            if nativePNG { displayImage.markPixelsUpright() }
            return LoadedImage(image: displayImage, metadata: ImageParameterMetadata(url: url), pixelSize: pixels, byteCount: size.map(Int64.init),
                               containsTransparency: transparent)
        }
    }

    private static func embeddedRAWPreview(
        _ source: CGImageSource, url: URL, properties: [CFString: Any], requiresFullSize: Bool = true
    ) -> LoadedImage? {
        // Keep the camera-rendered colors, and let the normal RAW loader handle
        // files for which Image I/O exposes no embedded preview.
        guard !Task.isCancelled, let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 8000,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) else { return nil }
        // CR3 prefers a full-size preview. When native SRW decoding failed,
        // report the actual preview size even if the RAW header lacks dimensions.
        if requiresFullSize {
            let transposed = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
            guard let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  bitmap.width == (transposed ? height : width),
                  bitmap.height == (transposed ? width : height) else { return nil }
        }
        let size = CGSize(width: bitmap.width, height: bitmap.height)
        let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let preview = NSImage(cgImage: bitmap, size: size)
        preview.markPixelsUpright()
        return LoadedImage(image: preview,
            metadata: ImageParameterMetadata(url: url, properties: properties),
            pixelSize: size, byteCount: bytes.map(Int64.init), containsTransparency: false)
    }

    /// A large PNG's file-backed representation can decode again on the main
    /// thread when AppKit draws it. Keep source pixels for zoom/export, and add
    /// a smaller representation that AppKit can select for fitted viewing.
    private static func preparedPNG(_ image: NSImage, bitmap: CGImage, url: URL) -> NSImage? {
        let previewEdge = 2048
        guard max(bitmap.width, bitmap.height) > previewEdge,
              bitmap.bitsPerComponent == 8, !bitmap.isMask,
              let colorSpace = bitmap.colorSpace, colorSpace.model == .rgb,
              (try? ImageRenderBudget.dimensions(for: CGSize(width: bitmap.width, height: bitmap.height))) != nil,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1,
              !Task.isCancelled, let data = bitmap.dataProvider?.data, !Task.isCancelled,
              let provider = CGDataProvider(data: data),
              let fullResolution = CGImage(width: bitmap.width, height: bitmap.height,
                bitsPerComponent: bitmap.bitsPerComponent, bitsPerPixel: bitmap.bitsPerPixel,
                bytesPerRow: bitmap.bytesPerRow, space: colorSpace, bitmapInfo: bitmap.bitmapInfo,
                provider: provider, decode: bitmap.decode, shouldInterpolate: bitmap.shouldInterpolate,
                intent: bitmap.renderingIntent) else { return nil }
        let ratio = CGFloat(previewEdge) / CGFloat(max(bitmap.width, bitmap.height))
        let width = max(1, Int((CGFloat(bitmap.width) * ratio).rounded()))
        let height = max(1, Int((CGFloat(bitmap.height) * ratio).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.setBlendMode(.copy)
        context.draw(fullResolution, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard !Task.isCancelled, let preview = context.makeImage() else { return nil }
        let prepared = NSImage(size: image.size)
        // Keep original pixels authoritative for export sizing, including high-DPI files.
        let originalRepresentation = NSBitmapImageRep(cgImage: fullResolution)
        originalRepresentation.size = image.size
        prepared.addRepresentation(originalRepresentation)
        let representation = NSBitmapImageRep(cgImage: preview)
        representation.size = image.size
        prepared.addRepresentation(representation)
        return prepared
    }
}

/// Injectable execution policy keeps deterministic model tests synchronous;
/// the application uses background file reads and image validation.
enum ImageLoadingMode: Sendable {
    case immediate, background
}

/// Serialize decoding so rapidly cancelled requests cannot fan out large image
/// allocations. Cancellation is checked again when a queued request gets a turn.
actor ImageLoadWorker {
    static let shared = ImageLoadWorker()
    private static let prefetchWorker = ImageLoadWorker()

    /// One speculative decoder, separate from foreground reads. Never decode
    /// animations or images larger than the cache can retain speculatively.
    nonisolated static func prefetch(_ url: URL, byteLimit: Int) async -> LoadedImage? {
        await prefetchWorker.readPrefetch(url, byteLimit: byteLimit)
    }

    private func readPrefetch(_ url: URL, byteLimit: Int) -> LoadedImage? {
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        let (bytes, byteOverflow) = pixels.multipliedReportingOverflow(by: 8)
        let fileBytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let (total, totalOverflow) = bytes.addingReportingOverflow(fileBytes)
        guard !pixelOverflow, !byteOverflow, !totalOverflow, total <= byteLimit, !Task.isCancelled else { return nil }
        return LoadedImage.read(url)
    }

    nonisolated static func load(_ url: URL) async -> LoadedImage? {
        await shared.read(url)
    }

    func read(_ url: URL) -> LoadedImage? {
        guard !Task.isCancelled else { return nil }
        return LoadedImage.read(url)
    }
}
