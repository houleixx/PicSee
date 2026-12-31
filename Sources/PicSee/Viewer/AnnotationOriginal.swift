import AppKit
import ImageIO
import UniformTypeIdentifiers

/// The file version that was visible when the user started annotating.
struct AnnotationOriginal {
    static let suppressConfirmationKey = "PicSee.SuppressAnnotationOverwriteConfirmation"
    let url: URL
    private let stamp: ImagePrefetchCache.Stamp
    let format: ImageExportFormat

    enum Failure: LocalizedError {
        case changed, sameDestination
        var errorDescription: String? {
            switch self {
            case .changed: L10n.text("原图已更改或无法写入，请使用“另存为”保留标注。")
            case .sameDestination: L10n.text("另存为时请选择与原图不同的文件名或位置。")
            }
        }
    }

    init?(_ url: URL) {
        guard url.isFileURL, Self.writable(url), let stamp = ImagePrefetchCache.Stamp(url),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source) as String?,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              (props[kCGImagePropertyDepth] as? Int ?? 8) <= 8 else { return nil }
        switch (type, url.pathExtension.lowercased()) {
        case (UTType.png.identifier, "png"): format = .png
        case (UTType.jpeg.identifier, "jpg"), (UTType.jpeg.identifier, "jpeg"):
            guard CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) == nil
            else { return nil }
            format = .jpeg(quality: 0.98)
        default: return nil
        }
        self.url = url
        self.stamp = stamp
    }

    static func sameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        if lhs.resolvingSymlinksInPath() == rhs.resolvingSymlinksInPath() { return true }
        guard let first = ImagePrefetchCache.Stamp(lhs), let second = ImagePrefetchCache.Stamp(rhs) else { return false }
        return first == second
    }

    private static func writable(_ url: URL) -> Bool {
        let files = FileManager.default
        guard let attrs = try? files.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.referenceCount] as? Int ?? 1) == 1,
              (attrs[.posixPermissions] as? Int ?? 0) & 0o222 != 0 else { return false }
        return files.isWritableFile(atPath: url.path) && files.isWritableFile(atPath: url.deletingLastPathComponent().path)
    }

    private func checkVersion() throws {
        guard Self.writable(url), ImagePrefetchCache.Stamp(url) == stamp else { throw Failure.changed }
    }

    @MainActor
    func replace(with document: ScreenshotDocument, ratings: PhotoRatings = .shared,
                 onRatingFailure: () -> Void = {}) throws -> LoadedImage {
        try checkVersion()
        guard document.original?.url == url, document.canExport,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let pixels = try document.renderedImage().fullResolutionCGImage else {
            throw ImageExporterError.failedToRender
        }
        let files = FileManager.default
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".picsee-\(UUID().uuidString).\(format.pathExtension)")
        defer { try? files.removeItem(at: temporary) }
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL,
            format.contentType.identifier as CFString, 1, nil) else { throw ImageExporterError.invalidDestination }

        // Rendered pixels already include EXIF orientation, user rotation and crop.
        let original = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        var properties = format.destinationProperties
        for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary,
                    kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
            properties[key] = original[key]
        }
        if var exif = original[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = pixels.width
            exif[kCGImagePropertyExifPixelYDimension] = pixels.height
            properties[kCGImagePropertyExifDictionary] = exif
        }
        var tiff = original[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        // ImageIO can expose IFD0 Artist only through its mapped Dublin Core tag.
        if case .jpeg = format, tiff[kCGImagePropertyTIFFArtist] == nil,
           let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
           let artist = CGImageMetadataCopyStringValueWithPath(metadata, nil, "dc:creator" as CFString) {
            tiff[kCGImagePropertyTIFFArtist] = artist
        }
        if !tiff.isEmpty {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        properties[kCGImagePropertyOrientation] = 1
        CGImageDestinationAddImage(destination, pixels, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              let verified = LoadedImage.read(temporary),
              verified.pixelSize == CGSize(width: pixels.width, height: pixels.height) else {
            throw ImageExporterError.failedToFinalize
        }
        // Never replace a JPEG if encoding silently discarded its author.
        if case .jpeg = format, let artist = tiff[kCGImagePropertyTIFFArtist] as? String {
            guard let saved = CGImageSourceCreateWithURL(temporary as CFURL, nil),
                  let info = CGImageSourceCopyPropertiesAtIndex(saved, 0, nil) as? [CFString: Any],
                  let savedTIFF = info[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
                  savedTIFF[kCGImagePropertyTIFFArtist] as? String == artist else {
                throw ImageExporterError.failedToFinalize
            }
        }
        var replaced = false
        do {
            try ratings.replacePreservingRating(at: url) {
                try checkVersion()
                _ = try files.replaceItemAt(url, withItemAt: temporary)
                replaced = true
            }
        } catch {
            // SQLite cannot roll back a filesystem replacement. Refresh the canvas
            // with the actual saved pixels even if the rating commit failed.
            guard replaced else { throw error }
            onRatingFailure()
        }
        return LoadedImage.read(url) ?? verified
    }
}
