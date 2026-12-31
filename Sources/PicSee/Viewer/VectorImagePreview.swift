@preconcurrency import AppKit
import CoreGraphics
import Foundation
import PDFKit

/// Vector previews use only system frameworks. Render the first AI artboard and
/// SVG fallback into a bounded bitmap, never overwrite or convert the source file.
enum VectorImagePreview {
    static func supports(_ url: URL) -> Bool {
        ["ai", "svg"].contains(url.pathExtension.lowercased())
    }

    static func load(_ url: URL) -> LoadedImage? {
        guard let bitmap = render(url, maximumEdge: 4096, previewScale: 2),
              !Task.isCancelled else { return nil }
        let size = CGSize(width: bitmap.width, height: bitmap.height)
        let image = NSImage(cgImage: bitmap, size: size)
        image.markPixelsUpright()
        let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return LoadedImage(image: image, metadata: ImageParameterMetadata(url: url, properties: [:]),
                           pixelSize: size, byteCount: bytes.map(Int64.init),
                           containsTransparency: TransparencyBackground.containsTransparency(image))
    }

    static func thumbnail(_ url: URL, maximumEdge: Int) -> CGImage? {
        render(url, maximumEdge: maximumEdge, previewScale: nil)
    }

    private static func render(_ url: URL, maximumEdge: Int, previewScale: CGFloat?) -> CGImage? {
        guard !Task.isCancelled, maximumEdge > 0 else { return nil }
        switch url.pathExtension.lowercased() {
        case "ai":
            guard let document = CGPDFDocument(url as CFURL),
                  !document.isEncrypted || document.isUnlocked,
                  let page = document.page(at: 1) else { return nil }
            // Illustrator may write a PDF warning page instead of actual artwork.
            if let text = PDFDocument(url: url)?.page(at: 0)?.string {
                let normalized = text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                if normalized.contains("adobe illustrator") &&
                    (normalized.contains("without pdf content") || normalized.contains("without pdf compatible")) {
                    return nil
                }
            }
            let bounds = page.getBoxRect(.cropBox)
            let sideways = abs(page.rotationAngle % 180) == 90
            let size = sideways ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
            guard let context = context(size: size, maximumEdge: maximumEdge, previewScale: previewScale),
                  !Task.isCancelled else { return nil }
            let target = CGRect(x: 0, y: 0, width: context.width, height: context.height)
            context.concatenate(page.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
            return Task.isCancelled ? nil : context.makeImage()
        case "svg":
            guard let image = NSImage(contentsOf: url), image.isValid,
                  let context = context(size: image.size, maximumEdge: maximumEdge, previewScale: previewScale),
                  !Task.isCancelled else { return nil }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: CGRect(x: 0, y: 0, width: context.width, height: context.height),
                       from: .zero, operation: .sourceOver, fraction: 1)
            return Task.isCancelled ? nil : context.makeImage()
        default:
            return nil
        }
    }

    private static func context(size: CGSize, maximumEdge: Int, previewScale: CGFloat?) -> CGContext? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let ratio = min(CGFloat(maximumEdge) / max(size.width, size.height), previewScale ?? .greatestFiniteMagnitude)
        let target = CGSize(width: max(1, (size.width * ratio).rounded()),
                            height: max(1, (size.height * ratio).rounded()))
        guard let dimensions = try? ImageRenderBudget.dimensions(for: target),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: dimensions.width, height: dimensions.height,
                         bitsPerComponent: 8, bytesPerRow: 0, space: space,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}
