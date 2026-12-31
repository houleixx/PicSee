import AppKit
import ImageIO
import UniformTypeIdentifiers

extension CGImage {
    var renderColorSpace: CGColorSpace {
        if let colorSpace, colorSpace.model == .rgb, colorSpace.supportsOutput { return colorSpace }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }
}

extension NSImage {
    /// Display previews are selected by screen scale. Pixel consumers need the
    /// largest bitmap so OCR, crop, wallpaper and export retain original detail.
    var fullResolutionCGImage: CGImage? {
        if let source = largeImageSource { return source.fullResolutionImage() }
        if let bitmap = representations.compactMap({ $0 as? NSBitmapImageRep })
            .max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }) {
            return bitmap.cgImage
        }
        return cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

enum ImageExportFormat: Equatable, Sendable {
    case jpeg(quality: CGFloat)
    case png

    var contentType: UTType {
        switch self {
        case .jpeg:
            return .jpeg
        case .png:
            return .png
        }
    }

    var pathExtension: String {
        switch self {
        case .jpeg:
            return "jpg"
        case .png:
            return "png"
        }
    }

    var destinationProperties: [CFString: Any] {
        switch self {
        case .jpeg(let quality):
            return [kCGImageDestinationLossyCompressionQuality: min(max(quality, 0), 1)]
        case .png:
            return [:]
        }
    }
}

struct ImageExportOptions: Equatable, Sendable {
    let format: ImageExportFormat
    let pixelSize: CGSize?
}

/// Keeps the selected image and its success handler together while the save panel is open.
@MainActor
struct ImageSaveRequest {
    let image: NSImage
    var onSaved: () -> Void = {}

    func save(to url: URL, options: ImageExportOptions, defaults: UserDefaults = .standard) throws {
        try ImageExporter.export(image, to: url, options: options)
        SavePreferences.recordSave(to: url, format: options.format, in: defaults)
        onSaved()
    }
}

enum ImageExporterError: LocalizedError {
    case missingCGImage
    case invalidDestination
    case failedToRender
    case renderTooLarge
    case failedToFinalize

    var errorDescription: String? {
        switch self {
        case .missingCGImage: L10n.text("无法读取图片像素。")
        case .invalidDestination: L10n.text("无法创建导出文件，请检查保存位置。")
        case .failedToRender: L10n.text("无法生成图片，请检查选区和尺寸。")
        case .renderTooLarge: L10n.text("输出尺寸超过当前内存预算，请减小选区或输出尺寸。")
        case .failedToFinalize: L10n.text("无法完成图片保存。")
        }
    }
}

/// Snapshot AppKit's image on the caller before crossing into background encoding.
/// CGImage is immutable; LargeImageSource serializes access to its full-size cache.
enum ImageExportSource: Sendable {
    case bitmap(CGImage)
    case large(LargeImageSource)

    init(image: NSImage) throws {
        if let large = image.largeImageSource {
            self = .large(large)
        } else if let pixels = image.fullResolutionCGImage {
            self = .bitmap(pixels)
        } else {
            throw ImageExporterError.missingCGImage
        }
    }
}

enum ImageExporter {
    static func export(_ image: NSImage, to url: URL, options: ImageExportOptions) throws {
        let outputImage = try outputImage(from: image, options: options)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            options.format.contentType.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageExporterError.invalidDestination
        }

        CGImageDestinationAddImage(destination, outputImage, options.format.destinationProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ImageExporterError.failedToFinalize
        }
    }

    /// Uses the same rendering and encoder settings as the saved file.
    static func encodedSize(of image: NSImage, options: ImageExportOptions) throws -> Int {
        try encodedSize(of: ImageExportSource(image: image), options: options)
    }

    static func encodedSize(of source: ImageExportSource, options: ImageExportOptions) throws -> Int {
        let output = try outputImage(from: source, options: options)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, options.format.contentType.identifier as CFString, 1, nil
        ) else { throw ImageExporterError.invalidDestination }
        CGImageDestinationAddImage(destination, output, options.format.destinationProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ImageExporterError.failedToFinalize }
        return data.length
    }

    private static func outputImage(from image: NSImage, options: ImageExportOptions) throws -> CGImage {
        try outputImage(from: ImageExportSource(image: image), options: options)
    }

    private static func outputImage(from input: ImageExportSource, options: ImageExportOptions) throws -> CGImage {
        let source: CGImage
        switch input {
        case .large(let large):
            let size = options.pixelSize ?? large.pixelSize
            _ = try ImageRenderBudget.dimensions(for: size)
            let ratio = max(size.width / large.pixelSize.width, size.height / large.pixelSize.height)
            let edge = Int(ceil(max(large.pixelSize.width, large.pixelSize.height) * min(1, ratio)))
            guard let pixels = ratio < 1 ? large.thumbnail(edge: edge) : large.fullResolutionImage() else {
                throw ImageExporterError.missingCGImage
            }
            source = pixels
        case .bitmap(let pixels):
            source = pixels
        }

        return try renderedImage(from: source, format: options.format, pixelSize: options.pixelSize)
    }

    static func pixelSize(of image: NSImage) -> CGSize? {
        if let large = image.largeImageSource { return large.pixelSize }
        // CG-backed snapshot representations can report screen-scaled dimensions
        // (for example 160×80 for an 80×40 CGImage on Retina). Only bitmap
        // representations carry authoritative stored-pixel dimensions.
        let sizes = image.representations.compactMap { representation -> CGSize? in
            guard let bitmap = representation as? NSBitmapImageRep,
                  bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else { return nil }
            return CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
        }

        if let largest = sizes.max(by: { lhs, rhs in
            lhs.width * lhs.height < rhs.width * rhs.height
        }) {
            return largest
        }

        if let source = image.fullResolutionCGImage {
            return CGSize(width: source.width, height: source.height)
        }
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        return CGSize(width: image.size.width.rounded(), height: image.size.height.rounded())
    }

    private static func renderedImage(
        from source: CGImage,
        format: ImageExportFormat,
        pixelSize: CGSize?
    ) throws -> CGImage {
        let (targetWidth, targetHeight) = try ImageRenderBudget.dimensions(for: CGSize(
            width: pixelSize?.width ?? CGFloat(source.width), height: pixelSize?.height ?? CGFloat(source.height)))

        if targetWidth == source.width, targetHeight == source.height, case .png = format {
            return source
        }

        let colorSpace = source.renderColorSpace
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw ImageExporterError.failedToRender
        }

        if case .jpeg = format {
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

        guard let output = context.makeImage() else {
            throw ImageExporterError.failedToRender
        }
        return output
    }
}

/// Serializes full-resolution encodes so dragging cannot multiply peak memory use.
actor ImageExportSizeCalculator {
    func byteCount(for source: ImageExportSource, options: ImageExportOptions) throws -> Int {
        try Task.checkCancellation()
        return try autoreleasepool { try ImageExporter.encodedSize(of: source, options: options) }
    }
}
