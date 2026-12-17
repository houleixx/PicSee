import CoreGraphics
import XCTest
@testable import PicSee

final class ImageDisplayGeometryTests: XCTestCase {
    func testAutomaticUpscalingStopsAtScreenOrSmartLimitAndNeverCropsLargeImages() {
        for backing in [CGFloat(1), 2] {
            for limit in [CGFloat(1), 1.5, 2, 3, 4, .infinity] {
                for rotation in [0, 90] {
                    let small = ImageDisplayGeometry(imageSize: CGSize(width: 400, height: 300),
                        viewportSize: CGSize(width: 1200, height: 600), zoomScale: 1, panOffset: .zero,
                        rotationDegrees: rotation, backingScaleFactor: backing, maximumAutomaticPixelScale: limit)
                    XCTAssertLessThanOrEqual(small.displaySize.width, 1200)
                    XCTAssertLessThanOrEqual(small.displaySize.height, 600)
                    XCTAssertLessThanOrEqual(small.pixelDisplayScale, limit)
                    let large = ImageDisplayGeometry(imageSize: CGSize(width: 6000, height: 4000),
                        viewportSize: CGSize(width: 1200, height: 600), zoomScale: 1, panOffset: .zero,
                        rotationDegrees: rotation, backingScaleFactor: backing, maximumAutomaticPixelScale: limit)
                    XCTAssertLessThanOrEqual(large.pixelDisplayScale, 1)
                    XCTAssertLessThanOrEqual(large.displaySize.width, 1200)
                    XCTAssertLessThanOrEqual(large.displaySize.height, 600)
                }
            }
        }
    }

    func testRetinaPixelScaleAndCursorAnchorSurviveZoomAdjustment() {
        let before = ImageDisplayGeometry(imageSize: CGSize(width: 400, height: 300),
            viewportSize: CGSize(width: 800, height: 600), zoomScale: 2, panOffset: .zero,
            backingScaleFactor: 2)
        XCTAssertEqual(before.pixelDisplayScale, 2)
        let anchor = CGPoint(x: 500, y: 350)
        let adjustment = ImageZoomAdjustment.adjustment(from: before, multiplier: 1.25, anchorPoint: anchor)
        let after = ImageDisplayGeometry(imageSize: before.imageSize, viewportSize: before.viewportSize,
            zoomScale: adjustment.zoomScale, panOffset: adjustment.panOffset, backingScaleFactor: 2)
        XCTAssertEqual((anchor.x - before.imageRect.minX) / before.displayScale,
                       (anchor.x - after.imageRect.minX) / after.displayScale, accuracy: 0.001)
        XCTAssertEqual((anchor.y - before.imageRect.minY) / before.displayScale,
                       (anchor.y - after.imageRect.minY) / after.displayScale, accuracy: 0.001)
        XCTAssertEqual(after.pixelDisplayScale, 2.5)
    }

    func testGigapixelZoomCanReachOneSourcePixelPerBackingPixel() {
        let scale: CGFloat = 0.03
        let zoom = ImageZoomAdjustment.clampedZoom(currentZoom: 1, multiplier: 1 / scale,
                                                   automaticPixelScale: scale)
        XCTAssertEqual(zoom * scale, 1, accuracy: 0.0001)
    }

    func testDoesNotUpscaleSmallImagesAtBaseZoom() {
        let geometry = ImageDisplayGeometry(
            imageSize: CGSize(width: 400, height: 300),
            viewportSize: CGSize(width: 1200, height: 600),
            zoomScale: 1,
            panOffset: .zero
        )

        // 小图保持 1:1 显示并居中
        XCTAssertEqual(geometry.displaySize.width, 400, accuracy: 0.001)
        XCTAssertEqual(geometry.displaySize.height, 300, accuracy: 0.001)
        XCTAssertEqual(geometry.imageRect.minX, 400, accuracy: 0.001)
        XCTAssertEqual(geometry.imageRect.minY, 150, accuracy: 0.001)
    }

    func testCentersSmallImageWithoutUpscalingInTallViewport() {
        let geometry = ImageDisplayGeometry(
            imageSize: CGSize(width: 400, height: 300),
            viewportSize: CGSize(width: 500, height: 900),
            zoomScale: 1,
            panOffset: .zero
        )

        // 不放大：保持 400x300，并在 500x900 的视口中居中
        XCTAssertEqual(geometry.displaySize.width, 400, accuracy: 0.001)
        XCTAssertEqual(geometry.displaySize.height, 300, accuracy: 0.001)
        XCTAssertEqual(geometry.imageRect.minX, 50, accuracy: 0.001)
        XCTAssertEqual(geometry.imageRect.minY, 300, accuracy: 0.001)
    }

    func testNinetyDegreeRotationUsesSwappedDisplaySizeForFitting() {
        let geometry = ImageDisplayGeometry(
            imageSize: CGSize(width: 800, height: 400),
            viewportSize: CGSize(width: 500, height: 700),
            zoomScale: 1,
            panOffset: .zero,
            rotationDegrees: 90
        )

        XCTAssertEqual(geometry.rotatedImageSize.width, 400, accuracy: 0.001)
        XCTAssertEqual(geometry.rotatedImageSize.height, 800, accuracy: 0.001)
        XCTAssertEqual(geometry.displaySize.width, 350, accuracy: 0.001)
        XCTAssertEqual(geometry.displaySize.height, 700, accuracy: 0.001)
        XCTAssertEqual(geometry.imageRect.width, 350, accuracy: 0.001)
        XCTAssertEqual(geometry.imageRect.height, 700, accuracy: 0.001)
        XCTAssertEqual(geometry.imageRect.minX, 75, accuracy: 0.001)
        XCTAssertEqual(geometry.imageRect.minY, 0, accuracy: 0.001)
        XCTAssertEqual(geometry.unrotatedImageRect.width, 700, accuracy: 0.001)
        XCTAssertEqual(geometry.unrotatedImageRect.height, 350, accuracy: 0.001)
    }

    func testPanIsDisabledAtBaseZoomWhenImageAlreadyFits() {
        let geometry = ImageDisplayGeometry(
            imageSize: CGSize(width: 400, height: 300),
            viewportSize: CGSize(width: 1200, height: 600),
            zoomScale: 1,
            panOffset: .zero
        )

        let constrained = geometry.constrainedPan(CGSize(width: 0, height: 200))

        XCTAssertEqual(constrained.width, 0, accuracy: 0.001)
        XCTAssertEqual(constrained.height, 0, accuracy: 0.001)
    }

    func testPanIsAllowedWhenImageExceedsViewportAfterZoom() {
        let geometry = ImageDisplayGeometry(
            imageSize: CGSize(width: 400, height: 300),
            viewportSize: CGSize(width: 1200, height: 600),
            // 在“基准不放大小图”的前提下，将缩放提高到 4x，使图像两轴都超过视口
            zoomScale: 4,
            panOffset: .zero
        )

        let constrained = geometry.constrainedPan(CGSize(width: 250, height: 250))

        XCTAssertEqual(constrained.width, 200, accuracy: 0.001)
        XCTAssertEqual(constrained.height, 250, accuracy: 0.001)
    }

    func testConstrainedPanSlackWhenFittedAllowsHorizontalNudge() {
        let geometry = ImageDisplayGeometry(
            imageSize: CGSize(width: 400, height: 300),
            viewportSize: CGSize(width: 1200, height: 600),
            zoomScale: 1,
            panOffset: .zero
        )

        let withoutSlack = geometry.constrainedPan(CGSize(width: 80, height: 40), allowSlackWhenFitted: false)
        XCTAssertEqual(withoutSlack.width, 0, accuracy: 0.001)
        XCTAssertEqual(withoutSlack.height, 0, accuracy: 0.001)

        let withSlack = geometry.constrainedPan(CGSize(width: 80, height: 40), allowSlackWhenFitted: true)
        XCTAssertEqual(withSlack.width, 80, accuracy: 0.001)
        // 小图不放大时，允许在两个维度上各自一半空隙范围内的轻微位移
        XCTAssertEqual(withSlack.height, 40, accuracy: 0.001)
    }

    func testMinimapIsVisibleOnlyWhenDisplayedImageExceedsViewport() {
        let fitted = ImageDisplayGeometry(
            imageSize: CGSize(width: 400, height: 300),
            viewportSize: CGSize(width: 1200, height: 600),
            zoomScale: 1,
            panOffset: .zero
        )
        let zoomed = ImageDisplayGeometry(
            imageSize: CGSize(width: 400, height: 300),
            viewportSize: CGSize(width: 1200, height: 600),
            zoomScale: 4,
            panOffset: .zero
        )

        XCTAssertFalse(fitted.shouldShowMinimap)
        XCTAssertTrue(zoomed.shouldShowMinimap)
    }

    func testMinimapStaysHiddenThroughoutProportionalWindowResize() {
        let image = CGSize(width: 2400, height: 1600)
        for width in 400...1400 {
            let viewport = CGSize(width: CGFloat(width), height: ceil(CGFloat(width) * 2 / 3))
            let fit = min(viewport.width / image.width, viewport.height / image.height)
            let geometry = ImageDisplayGeometry(imageSize: image, viewportSize: viewport,
                zoomScale: fit / min(0.5, fit), panOffset: .zero, backingScaleFactor: 2)
            if geometry.shouldShowMinimap {
                XCTFail("Fitted image triggered minimap at \(viewport), displayed \(geometry.displaySize)")
                return
            }
        }
    }

    func testMinimapStillAppearsForOneBackingPixelOfOverflow() {
        let geometry = ImageDisplayGeometry(imageSize: CGSize(width: 801, height: 600),
            viewportSize: CGSize(width: 400, height: 300), zoomScale: 1,
            panOffset: .zero, backingScaleFactor: 2, displayMode: .actualSize)
        XCTAssertTrue(geometry.shouldShowMinimap)
    }

    func testRotatedMinimapUsesDisplayedAxesForPreviewAndNavigation() {
        let geometry = ImageDisplayGeometry(imageSize: CGSize(width: 800, height: 400),
            viewportSize: CGSize(width: 400, height: 400), zoomScale: 2, panOffset: .zero, rotationDegrees: 90)
        let map = geometry.minimapGeometry(maxSize: CGSize(width: 140, height: 100))
        XCTAssertEqual(map.size, CGSize(width: 50, height: 100))
        XCTAssertEqual(map.visibleRect, CGRect(x: 0, y: 25, width: 50, height: 50))
        XCTAssertEqual(geometry.constrainedPan(centeredAtMinimapPoint: CGPoint(x: 25, y: 25), minimap: map),
                       CGSize(width: 0, height: 200))
    }

    func testMinimapSizePreservesImageAspectRatioWithinMaximumSize() {
        let geometry = ImageDisplayGeometry(
            imageSize: CGSize(width: 1000, height: 500),
            viewportSize: CGSize(width: 400, height: 300),
            zoomScale: 2,
            panOffset: .zero
        )

        let minimap = geometry.minimapGeometry(maxSize: CGSize(width: 140, height: 100))

        XCTAssertEqual(minimap.size.width, 140, accuracy: 0.001)
        XCTAssertEqual(minimap.size.height, 70, accuracy: 0.001)
    }

    func testMinimapVisibleRectMapsViewportIntoImageCoordinates() {
        let geometry = ImageDisplayGeometry(
            imageSize: CGSize(width: 1000, height: 500),
            viewportSize: CGSize(width: 400, height: 300),
            zoomScale: 2,
            panOffset: .zero
        )

        let minimap = geometry.minimapGeometry(maxSize: CGSize(width: 140, height: 100))

        XCTAssertEqual(minimap.visibleRect.minX, 35, accuracy: 0.001)
        XCTAssertEqual(minimap.visibleRect.minY, 8.75, accuracy: 0.001)
        XCTAssertEqual(minimap.visibleRect.width, 70, accuracy: 0.001)
        XCTAssertEqual(minimap.visibleRect.height, 52.5, accuracy: 0.001)
    }

    func testMinimapPointConvertsToConstrainedPanOffset() {
        let geometry = ImageDisplayGeometry(
            imageSize: CGSize(width: 1000, height: 500),
            viewportSize: CGSize(width: 400, height: 300),
            zoomScale: 2,
            panOffset: .zero
        )

        let minimap = geometry.minimapGeometry(maxSize: CGSize(width: 140, height: 100))
        let pan = geometry.constrainedPan(centeredAtMinimapPoint: CGPoint(x: 105, y: 35), minimap: minimap)

        XCTAssertEqual(pan.width, -200, accuracy: 0.001)
        XCTAssertEqual(pan.height, 0, accuracy: 0.001)
    }

    func testZoomingAfterMinimapNavigationPreservesViewportCenter() {
        let initial = ImageDisplayGeometry(
            imageSize: CGSize(width: 1000, height: 500),
            viewportSize: CGSize(width: 400, height: 300),
            zoomScale: 2,
            panOffset: .zero
        )
        let minimap = initial.minimapGeometry(maxSize: CGSize(width: 140, height: 100))
        let navigatedPan = initial.constrainedPan(centeredAtMinimapPoint: CGPoint(x: 105, y: 35), minimap: minimap)
        let navigated = ImageDisplayGeometry(
            imageSize: initial.imageSize,
            viewportSize: initial.viewportSize,
            zoomScale: initial.zoomScale,
            panOffset: navigatedPan
        )

        let nextPan = navigated.constrainedPan(preservingViewportCenterWhenZoomingTo: 3)

        XCTAssertEqual(nextPan.width, -300, accuracy: 0.001)
        XCTAssertEqual(nextPan.height, 0, accuracy: 0.001)
    }

    func testZoomAdjustmentAppliesMagnificationMultiplierAndClampsBounds() {
        let zoomIn = ImageZoomAdjustment.clampedZoom(currentZoom: 2, multiplier: 1.25)
        XCTAssertEqual(zoomIn, 2.5, accuracy: 0.001)

        let tooSmall = ImageZoomAdjustment.clampedZoom(currentZoom: 0.1, multiplier: 0.01)
        XCTAssertEqual(tooSmall, 0.05, accuracy: 0.001)

        let tooLarge = ImageZoomAdjustment.clampedZoom(currentZoom: 10, multiplier: 4)
        XCTAssertEqual(tooLarge, 20, accuracy: 0.001)
    }

    func testZoomAdjustmentPreservesViewportCenterPanWhenZooming() {
        let geometry = ImageDisplayGeometry(
            imageSize: CGSize(width: 1000, height: 500),
            viewportSize: CGSize(width: 400, height: 300),
            zoomScale: 2,
            panOffset: CGSize(width: -100, height: 0)
        )

        let adjustment = ImageZoomAdjustment.adjustment(
            from: geometry,
            multiplier: 1.5
        )

        XCTAssertEqual(adjustment.zoomScale, 3, accuracy: 0.001)
        XCTAssertEqual(adjustment.panOffset.width, -150, accuracy: 0.001)
        XCTAssertEqual(adjustment.panOffset.height, 0, accuracy: 0.001)
    }

    func testZoomAdjustmentResetsPanWhenReturningToFittedBaseZoom() {
        let geometry = ImageDisplayGeometry(
            imageSize: CGSize(width: 400, height: 300),
            viewportSize: CGSize(width: 1200, height: 600),
            zoomScale: 2,
            panOffset: CGSize(width: 120, height: 80)
        )

        let adjustment = ImageZoomAdjustment.adjustment(
            from: geometry,
            multiplier: 0.5
        )

        XCTAssertEqual(adjustment.zoomScale, 1, accuracy: 0.001)
        XCTAssertEqual(adjustment.panOffset, CGSize.zero)
    }
}
