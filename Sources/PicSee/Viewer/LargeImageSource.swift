@preconcurrency import AppKit
import CoreImage
import ImageIO
import QuartzCore
import UniformTypeIdentifiers

private enum LargeImageAssociation {
    // A stable Objective-C association key, never read or changed as a value.
    nonisolated(unsafe) static var key: UInt8 = 0
}

extension NSImage {
    var largeImageSource: LargeImageSource? {
        objc_getAssociatedObject(self, &LargeImageAssociation.key) as? LargeImageSource
    }

    /// Attach immutable source metadata without advertising an oversized bitmap
    /// representation to AppKit. Ordinary NSImage instances remain unchanged.
    static func largeImage(source: LargeImageSource) -> NSImage {
        let image = NSImage(size: source.pixelSize)
        let rep = NSBitmapImageRep(cgImage: source.preview)
        rep.size = source.pixelSize
        image.addRepresentation(rep)
        objc_setAssociatedObject(image, &LargeImageAssociation.key, source, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return image
    }
}

/// ImageIO decoding and the optional full-size cache are serialized. CATiledLayer
/// may draw on several background threads; none of them touches an NSImage.
final class LargeImageSource: @unchecked Sendable {
    static let previewEdge = 2048
    let url: URL
    let pixelSize: CGSize
    let preview: CGImage
    let hasAlpha: Bool
    private let orientation: Int32
    private let supportsSubsampledDetail: Bool
    private let lock = NSLock()
    private var detailImage: CGImage?
    private var intermediate: (image: CGImage, factor: Int)?

    static func needsPreview(source: CGImageSource, properties: [CFString: Any]) -> Bool {
        guard CGImageSourceGetCount(source) == 1,
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return false }
        return max(width, height) > 8192 || Double(width) * Double(height) > 64_000_000
    }

    init?(url: URL, source: CGImageSource, properties: [CFString: Any]) {
        guard CGImageSourceGetCount(source) == 1,
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              max(width, height) > 8192 || Double(width) * Double(height) > 64_000_000,
              let preview = Self.thumbnail(source, edge: Self.previewEdge) else { return nil }
        self.url = url
        // JPEG can reduce the decode resolution itself. Thumbnail generation
        // for other formats can cost more than drawing from the original.
        supportsSubsampledDetail = (CGImageSourceGetType(source) as String?) == UTType.jpeg.identifier
        orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1
        pixelSize = orientation >= 5 && orientation <= 8
            ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        self.preview = preview
        hasAlpha = properties[kCGImagePropertyHasAlpha] as? Bool ?? false
    }

    private static func thumbnail(_ source: CGImageSource, edge: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    func thumbnail(edge: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return Self.thumbnail(source, edge: max(1, edge))
    }

    private func originalLocked() -> CGImage? {
        if let detailImage { return detailImage }
        guard let source = CGImageSourceCreateWithURL(url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCache: true] as CFDictionary) else { return nil }
        detailImage = image
        return image
    }

    func discardDetailCache(includingIntermediate: Bool = true) {
        // A tile can be decoding. Never make a reset/page turn wait for its lock.
        DispatchQueue.global(qos: .utility).async { [self] in
            lock.withLock {
                detailImage = nil
                if includingIntermediate { intermediate = nil }
            }
        }
    }

    /// Use the smallest decoded image that covers the tile's device pixels.
    func drawTile(in context: CGContext, isCurrent: @Sendable () -> Bool = { true }) {
        let scale = hypot(context.ctm.a, context.ctm.b)
        let requiredEdge = scale * max(pixelSize.width, pixelSize.height)
        let bounds = CGRect(origin: .zero, size: pixelSize)
        if requiredEdge <= CGFloat(max(preview.width, preview.height)) {
            context.draw(preview, in: bounds)
            return
        }
        // Keep deferred full-resolution decoding serialized. Bounded JPEG intermediates
        // finish decoding under the cache lock and can then serve independent tiles.
        let intermediate = lock.withLock { () -> CGImage? in
            guard isCurrent() else { return nil }
            if let cached = subsampledDetailLocked(scale: scale) { return cached }
            if let image = originalLocked() { drawRegion(image, in: context) }
            return nil
        }
        guard let intermediate, isCurrent() else { return }
        let swapped = (5...8).contains(orientation)
        let width = swapped ? intermediate.height : intermediate.width
        let height = swapped ? intermediate.width : intermediate.height
        context.saveGState()
        context.scaleBy(x: pixelSize.width / CGFloat(width), y: pixelSize.height / CGFloat(height))
        drawRegion(intermediate, in: context)
        context.restoreGState()
    }

    private func subsampledDetailLocked(scale: CGFloat) -> CGImage? {
        guard supportsSubsampledDetail,
              let factor = [8, 4, 2].first(where: { scale <= 1 / CGFloat($0) }) else { return nil }
        if let intermediate, intermediate.factor <= factor { return intermediate.image }
        guard detailImage == nil else { return nil }
        let width = ceil(pixelSize.width / CGFloat(factor))
        let height = ceil(pixelSize.height / CGFloat(factor))
        // Bound the single cached intermediate to about 96 MB at four bytes per pixel.
        guard max(width, height) <= 8192, width * height <= 24_000_000,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceSubsampleFactor: factor,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary),
              max(image.width, image.height) <= 8192,
              Double(image.width) * Double(image.height) <= 24_000_000 else { return nil }
        intermediate = (image, factor)
        return image
    }

    /// A lazy CGImage; decoding is deferred until pixels are actually consumed.
    /// Rotated sources need an upright bitmap for consumers without orientation.
    func fullResolutionImage() -> CGImage? {
        lock.withLock {
            guard let image = originalLocked() else { return nil }
            if orientation == 1 { return image }
            guard let dimensions = try? ImageRenderBudget.dimensions(for: pixelSize) else { return nil }
            func bitmap(in space: CGColorSpace) -> CGContext? {
                CGContext(data: nil, width: dimensions.width, height: dimensions.height,
                          bitsPerComponent: 8, bytesPerRow: 0, space: space,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            }
            // Preserve the source RGB profile when normalizing EXIF orientation.
            let rgb = image.colorSpace.flatMap { $0.model == .rgb ? bitmap(in: $0) : nil }
            guard let context = rgb ?? bitmap(in: CGColorSpaceCreateDeviceRGB()) else { return nil }
            drawRegion(image, in: context)
            return context.makeImage()
        }
    }

    /// Render only the visible source rectangle into a small tile/output bitmap.
    /// This avoids uploading the full-size image as a single GPU texture.
    @discardableResult
    func draw(in context: CGContext, isCurrent: @Sendable () -> Bool = { true }) -> Bool {
        lock.withLock {
            guard isCurrent(), let image = originalLocked() else { return false }
            drawRegion(image, in: context)
            return true
        }
    }

    private func drawRegion(_ image: CGImage, in context: CGContext) {
        let transform = CIImage(cgImage: image).orientationTransform(forExifOrientation: orientation)
        let sourceBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        // Neighbor pixels prevent interpolation seams at fractional tile scales.
        let visible = context.boundingBoxOfClipPath.applying(transform.inverted())
            .insetBy(dx: -2, dy: -2).integral.intersection(sourceBounds)
        guard !visible.isEmpty,
              let crop = image.cropping(to: CGRect(x: visible.minX, y: CGFloat(image.height) - visible.maxY,
                width: visible.width, height: visible.height)) else { return }
        context.saveGState()
        context.concatenate(transform)
        context.interpolationQuality = .high
        context.draw(crop, in: visible)
        context.restoreGState()
    }
}

private final class LargeImageTileActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    var isActive: Bool {
        get { lock.withLock { active } }
        set { lock.withLock { active = newValue } }
    }
}

/// Tiles keep native-pixel zoom sharp without a giant layer contents bitmap.
/// A preview stays beneath the tiles while their asynchronous draws complete.
final class LargeImageTileLayer: CATiledLayer {
    let source: LargeImageSource?
    private let activity: LargeImageTileActivity

    init(source: LargeImageSource) {
        self.source = source
        activity = LargeImageTileActivity()
        super.init()
        isHidden = true
        zPosition = 1 // Above NSImageView's private preview sublayer.
        tileSize = CGSize(width: 512, height: 512)
        needsDisplayOnBoundsChange = true
        levelsOfDetail = 8
        levelsOfDetailBias = 0
    }

    override init(layer: Any) {
        source = (layer as? LargeImageTileLayer)?.source
        activity = (layer as? LargeImageTileLayer)?.activity ?? LargeImageTileActivity()
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        source = nil
        activity = LargeImageTileActivity()
        super.init(coder: coder)
    }

    func setActive(_ active: Bool) { activity.isActive = active }

    override class func fadeDuration() -> CFTimeInterval { 0 }

    override func draw(in context: CGContext) {
        guard activity.isActive, let source else { return }
        let activity = activity
        source.drawTile(in: context, isCurrent: { activity.isActive })
    }
}
