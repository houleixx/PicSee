import CoreGraphics

struct MinimapGeometry {
    let size: CGSize
    let visibleRect: CGRect
}

struct ImageZoomAdjustment {
    static let minimumZoomScale: CGFloat = 0.05
    static let maximumZoomScale: CGFloat = 20

    let zoomScale: CGFloat
    let panOffset: CGSize

    static func clampedZoom(currentZoom: CGFloat, multiplier: CGFloat, automaticPixelScale: CGFloat = 1) -> CGFloat {
        let minimum = minimumZoomScale / max(1, automaticPixelScale)
        // Even gigapixel images must be able to reach the 1:1 command.
        let maximum = max(maximumZoomScale, 1 / max(CGFloat.leastNormalMagnitude, automaticPixelScale))
        return min(maximum, max(minimum, currentZoom * max(CGFloat.leastNormalMagnitude, multiplier)))
    }

    static func adjustment(
        from geometry: ImageDisplayGeometry,
        multiplier: CGFloat,
        anchorPoint: CGPoint? = nil,
        annotating: Bool = false
    ) -> ImageZoomAdjustment {
        let nextZoom = clampedZoom(currentZoom: geometry.zoomScale, multiplier: multiplier,
                                  automaticPixelScale: geometry.fitScale * geometry.backingScaleFactor)
        let nextGeometry = ImageDisplayGeometry(
            imageSize: geometry.imageSize,
            viewportSize: geometry.viewportSize,
            zoomScale: nextZoom,
            panOffset: geometry.panOffset,
            rotationDegrees: geometry.rotationDegrees,
            backingScaleFactor: geometry.backingScaleFactor,
            maximumAutomaticPixelScale: geometry.maximumAutomaticPixelScale,
            displayMode: geometry.displayMode
        )
        let allowsPanAfterZoom = abs(nextGeometry.zoomScale - 1) > 0.001 || nextGeometry.canPan

        guard annotating || allowsPanAfterZoom else {
            return ImageZoomAdjustment(zoomScale: nextZoom, panOffset: .zero)
        }

        return ImageZoomAdjustment(
            zoomScale: nextZoom,
            panOffset: geometry.constrainedPan(
                preservingViewportPoint: anchorPoint ?? CGPoint(x: geometry.viewportSize.width / 2, y: geometry.viewportSize.height / 2),
                whenZoomingTo: nextZoom,
                allowSlackWhenFitted: true, annotating: annotating
            )
        )
    }
}

struct ImageDisplayGeometry {
    let imageSize: CGSize
    let viewportSize: CGSize
    let zoomScale: CGFloat
    let panOffset: CGSize
    let rotationDegrees: Int
    let backingScaleFactor: CGFloat
    let maximumAutomaticPixelScale: CGFloat
    let displayMode: ImageDisplayMode

    init(
        imageSize: CGSize,
        viewportSize: CGSize,
        zoomScale: CGFloat,
        panOffset: CGSize,
        rotationDegrees: Int = 0,
        backingScaleFactor: CGFloat = 1,
        maximumAutomaticPixelScale: CGFloat = 1,
        displayMode: ImageDisplayMode = .fitWindow
    ) {
        self.imageSize = imageSize
        self.viewportSize = viewportSize
        self.zoomScale = zoomScale
        self.panOffset = panOffset
        self.rotationDegrees = ((rotationDegrees % 360) + 360) % 360
        self.backingScaleFactor = backingScaleFactor.isFinite && backingScaleFactor > 0 ? backingScaleFactor : 1
        self.maximumAutomaticPixelScale = maximumAutomaticPixelScale.isNaN ? 1 : max(1, maximumAutomaticPixelScale)
        self.displayMode = displayMode
    }

    var rotatedImageSize: CGSize {
        rotationDegrees == 90 || rotationDegrees == 270
            ? CGSize(width: imageSize.height, height: imageSize.width)
            : imageSize
    }

    var fitScale: CGFloat {
        guard rotatedImageSize.width > 0, rotatedImageSize.height > 0, viewportSize.width > 0, viewportSize.height > 0 else {
            return 1
        }
        switch displayMode {
        case .fitWidth: return viewportSize.width / rotatedImageSize.width
        case .actualSize: return 1 / backingScaleFactor
        case .fitWindow: break
        }
        // imageSize is source pixels; viewportSize is AppKit points. The automatic
        // limit is measured in backing pixels and defaults to actual size (100%).
        let scaleToFit = min(viewportSize.width / rotatedImageSize.width, viewportSize.height / rotatedImageSize.height)
        return min(maximumAutomaticPixelScale / backingScaleFactor, scaleToFit)
    }

    var displayScale: CGFloat {
        fitScale * max(CGFloat.leastNormalMagnitude, zoomScale)
    }

    /// Screen backing pixels per source pixel; 1 means actual size (100%).
    var pixelDisplayScale: CGFloat { displayScale * backingScaleFactor }

    var displaySize: CGSize {
        CGSize(width: rotatedImageSize.width * displayScale, height: rotatedImageSize.height * displayScale)
    }

    var unrotatedDisplaySize: CGSize {
        CGSize(width: imageSize.width * displayScale, height: imageSize.height * displayScale)
    }

    var imageRect: CGRect {
        CGRect(
            x: viewportSize.width / 2 - displaySize.width / 2 + panOffset.width,
            y: viewportSize.height / 2 - displaySize.height / 2 + panOffset.height,
            width: displaySize.width,
            height: displaySize.height
        )
    }

    /// Vision and the canvas both use lower-left origins. Rotate in unit coordinates
    /// before scaling to the already rotated image rectangle.
    func textRect(_ box: CGRect) -> CGRect {
        let rect: CGRect
        switch rotationDegrees {
        case 90: rect = CGRect(x: 1 - box.maxY, y: box.minX, width: box.height, height: box.width)
        case 180: rect = CGRect(x: 1 - box.maxX, y: 1 - box.maxY, width: box.width, height: box.height)
        case 270: rect = CGRect(x: box.minY, y: 1 - box.maxX, width: box.height, height: box.width)
        default: rect = box
        }
        let frame = imageRect
        return CGRect(x: frame.minX + rect.minX * frame.width, y: frame.minY + rect.minY * frame.height,
                      width: rect.width * frame.width, height: rect.height * frame.height)
    }

    var unrotatedImageRect: CGRect {
        CGRect(
            x: imageRect.midX - unrotatedDisplaySize.width / 2,
            y: imageRect.midY - unrotatedDisplaySize.height / 2,
            width: unrotatedDisplaySize.width,
            height: unrotatedDisplaySize.height
        )
    }

    /// The hand tool can move even a fitted image out from behind the editing controls.
    func annotationPan(_ proposed: CGSize) -> CGSize {
        func offset(_ value: CGFloat, image: CGFloat, viewport: CGFloat) -> CGFloat {
            let limit = max(0, (viewport + image) / 2 - min(48, image / 2, viewport / 2))
            return min(max(value, -limit), limit)
        }
        return CGSize(width: offset(proposed.width, image: displaySize.width, viewport: viewportSize.width),
                      height: offset(proposed.height, image: displaySize.height, viewport: viewportSize.height))
    }

    /// - Parameter allowSlackWhenFitted: When true and the scaled image is smaller than the viewport in an axis,
    ///   still allow panning up to half the slack so the image can be repositioned (e.g. after zooming out).
    func constrainedPan(_ proposed: CGSize, allowSlackWhenFitted: Bool = false) -> CGSize {
        let maxX: CGFloat
        let maxY: CGFloat
        if allowSlackWhenFitted {
            maxX = abs(displaySize.width - viewportSize.width) / 2
            maxY = abs(displaySize.height - viewportSize.height) / 2
        } else {
            maxX = max(0, (displaySize.width - viewportSize.width) / 2)
            maxY = max(0, (displaySize.height - viewportSize.height) / 2)
        }

        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    var canPan: Bool {
        displaySize.width > viewportSize.width || displaySize.height > viewportSize.height
    }

    var shouldShowMinimap: Bool {
        // Fitting during resize can round a dimension just above the viewport.
        // Only show the minimap for overflow that rounds to a backing pixel.
        let threshold = 0.5 / backingScaleFactor
        return displaySize.width - viewportSize.width >= threshold
            || displaySize.height - viewportSize.height >= threshold
    }

    func minimapGeometry(maxSize: CGSize) -> MinimapGeometry {
        guard rotatedImageSize.width > 0, rotatedImageSize.height > 0, maxSize.width > 0, maxSize.height > 0 else {
            return MinimapGeometry(size: .zero, visibleRect: .zero)
        }

        let scale = min(maxSize.width / rotatedImageSize.width, maxSize.height / rotatedImageSize.height)
        let minimapSize = CGSize(width: rotatedImageSize.width * scale, height: rotatedImageSize.height * scale)
        let imageBounds = CGRect(origin: .zero, size: rotatedImageSize)
        let visibleImageRect = imageBounds.intersection(
            CGRect(
                x: -imageRect.minX / displayScale,
                y: -imageRect.minY / displayScale,
                width: viewportSize.width / displayScale,
                height: viewportSize.height / displayScale
            )
        )

        return MinimapGeometry(
            size: minimapSize,
            visibleRect: CGRect(
                x: visibleImageRect.minX * scale,
                y: visibleImageRect.minY * scale,
                width: visibleImageRect.width * scale,
                height: visibleImageRect.height * scale
            )
        )
    }

    func constrainedPan(centeredAtMinimapPoint point: CGPoint, minimap: MinimapGeometry) -> CGSize {
        guard minimap.size.width > 0, minimap.size.height > 0 else {
            return constrainedPan(panOffset)
        }

        let imagePoint = CGPoint(
            x: min(max(point.x / minimap.size.width, 0), 1) * rotatedImageSize.width,
            y: min(max(point.y / minimap.size.height, 0), 1) * rotatedImageSize.height
        )
        let proposed = CGSize(
            width: displaySize.width / 2 - imagePoint.x * displayScale,
            height: displaySize.height / 2 - imagePoint.y * displayScale
        )

        return constrainedPan(proposed)
    }

    func constrainedPan(
        preservingViewportCenterWhenZoomingTo nextZoomScale: CGFloat,
        allowSlackWhenFitted: Bool = false
    ) -> CGSize {
        constrainedPan(
            preservingViewportPoint: CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2),
            whenZoomingTo: nextZoomScale,
            allowSlackWhenFitted: allowSlackWhenFitted
        )
    }

    /// The anchor uses viewport coordinates, in the same orientation as imageRect.
    /// Uniform scaling preserves the corresponding pixel even on a rotated image.
    func constrainedPan(
        preservingViewportPoint anchor: CGPoint,
        whenZoomingTo nextZoomScale: CGFloat,
        allowSlackWhenFitted: Bool = false,
        annotating: Bool = false
    ) -> CGSize {
        guard displayScale > 0 else {
            return panOffset
        }

        let viewportCenter = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        let imagePoint = CGPoint(
            x: (anchor.x - imageRect.minX) / displayScale,
            y: (anchor.y - imageRect.minY) / displayScale
        )
        let nextGeometry = ImageDisplayGeometry(
            imageSize: imageSize,
            viewportSize: viewportSize,
            zoomScale: nextZoomScale,
            panOffset: panOffset,
            rotationDegrees: rotationDegrees,
            backingScaleFactor: backingScaleFactor,
            maximumAutomaticPixelScale: maximumAutomaticPixelScale,
            displayMode: displayMode
        )
        let proposed = CGSize(
            width: anchor.x - viewportCenter.x + nextGeometry.displaySize.width / 2 - imagePoint.x * nextGeometry.displayScale,
            height: anchor.y - viewportCenter.y + nextGeometry.displaySize.height / 2 - imagePoint.y * nextGeometry.displayScale
        )

        if annotating { return nextGeometry.annotationPan(proposed) }
        return nextGeometry.constrainedPan(proposed, allowSlackWhenFitted: allowSlackWhenFitted)
    }
}
