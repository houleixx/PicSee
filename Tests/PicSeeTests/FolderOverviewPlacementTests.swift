import Foundation
import XCTest
@testable import PicSee

final class FolderOverviewPlacementTests: XCTestCase {
    func testPrefersRightIfBothHorizontalSidesFit() {
        let screen = CGRect(x: 0, y: 24, width: 2800, height: 1000)
        let viewer = CGRect(x: 1100, y: 220, width: 600, height: 500)
        let result = FolderOverviewPlacement.frame(viewer: viewer, visibleFrames: [screen])
        XCTAssertEqual(result.minX, viewer.maxX + FolderOverviewPlacement.separation)
        XCTAssertEqual(result.size, FolderOverviewPlacement.preferredSize)
        assertDisjoint(result, viewer, inside: screen)
    }

    func testUsesLeftWhenRightIsTooNarrow() {
        let screen = CGRect(x: 0, y: 24, width: 1800, height: 1000)
        let viewer = CGRect(x: 1100, y: 220, width: 600, height: 500)
        let result = FolderOverviewPlacement.frame(viewer: viewer, visibleFrames: [screen])
        XCTAssertEqual(result.maxX, viewer.minX - FolderOverviewPlacement.separation)
        XCTAssertEqual(result.size, FolderOverviewPlacement.preferredSize)
        assertDisjoint(result, viewer, inside: screen)
    }

    func testUsesBelowOrAboveWhenHorizontalSpaceIsLimited() {
        let screen = CGRect(x: 0, y: 0, width: 1200, height: 1100)
        let highViewer = CGRect(x: 300, y: 720, width: 600, height: 350)
        let lowViewer = CGRect(x: 300, y: 30, width: 600, height: 350)
        let below = FolderOverviewPlacement.frame(viewer: highViewer, visibleFrames: [screen])
        let above = FolderOverviewPlacement.frame(viewer: lowViewer, visibleFrames: [screen])
        XCTAssertEqual(below.maxY, highViewer.minY - FolderOverviewPlacement.separation)
        XCTAssertEqual(above.minY, lowViewer.maxY + FolderOverviewPlacement.separation)
        XCTAssertEqual(below.size, FolderOverviewPlacement.preferredSize)
        XCTAssertEqual(above.size, FolderOverviewPlacement.preferredSize)
        assertDisjoint(below, highViewer, inside: screen)
        assertDisjoint(above, lowViewer, inside: screen)
    }

    func testShrinksOverviewInsteadOfCoveringViewer() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let viewer = CGRect(x: 470, y: 150, width: 500, height: 600)
        let result = FolderOverviewPlacement.frame(viewer: viewer, visibleFrames: [screen])
        XCTAssertEqual(result.minX, viewer.maxX + FolderOverviewPlacement.separation)
        XCTAssertEqual(result.width, 454)
        XCTAssertEqual(result.height, 650)
        assertDisjoint(result, viewer, inside: screen)
    }

    func testRemovesGapBeforeAllowingOverlap() {
        let screen = CGRect(x: 0, y: 0, width: 720, height: 650)
        let viewer = CGRect(x: 0, y: 0, width: 360, height: 650)
        let result = FolderOverviewPlacement.frame(viewer: viewer, visibleFrames: [screen])
        XCTAssertEqual(result, CGRect(x: 360, y: 0, width: 360, height: 650))
        assertDisjoint(result, viewer, inside: screen)
    }

    func testUsesSecondDisplayWhenPreferredDisplayIsOccupied() {
        let screen = CGRect(x: 0, y: 24, width: 1200, height: 800)
        let second = CGRect(x: -1600, y: -100, width: 1600, height: 1000)
        let viewer = screen
        let result = FolderOverviewPlacement.frame(viewer: viewer, visibleFrames: [screen, second])
        XCTAssertEqual(result.size, FolderOverviewPlacement.preferredSize)
        assertDisjoint(result, viewer, inside: second)
    }

    func testPreservesSavedFrameOnlyWhenVisibleAndUnobstructed() {
        let screen = CGRect(x: 50, y: 24, width: 1800, height: 1000)
        let viewer = CGRect(x: 100, y: 200, width: 550, height: 500)
        let saved = CGRect(x: 1000, y: 60, width: 700, height: 500)
        XCTAssertEqual(FolderOverviewPlacement.frame(viewer: viewer, visibleFrames: [screen], saved: saved), saved)
        let overlap = CGRect(x: 300, y: 100, width: 700, height: 500)
        let disconnected = CGRect(x: -2500, y: 0, width: 700, height: 500)
        for previous in [overlap, disconnected] {
            let result = FolderOverviewPlacement.frame(viewer: viewer, visibleFrames: [screen], saved: previous)
            XCTAssertEqual(result.size, previous.size)
            assertDisjoint(result, viewer, inside: screen)
        }
    }

    func testSavedSizeTakesPriorityOverFittingBesideViewer() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let viewer = CGRect(x: 0, y: 0, width: 950, height: 900)
        let saved = CGRect(x: 600, y: 100, width: 750, height: 650)
        let result = FolderOverviewPlacement.frame(viewer: viewer, visibleFrames: [screen], saved: saved)
        XCTAssertEqual(result.size, saved.size)
        XCTAssertTrue(screen.contains(result))
        XCTAssertEqual(result.maxX, screen.maxX)
    }

    func testUnavoidableOverlapChoosesLeastObstructingCornerWithoutResizingViewer() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let viewer = CGRect(x: 0, y: 0, width: 1300, height: 900)
        let result = FolderOverviewPlacement.frame(viewer: viewer, visibleFrames: [screen])
        XCTAssertTrue(screen.contains(result))
        XCTAssertEqual(result.size, FolderOverviewPlacement.preferredSize)
        XCTAssertEqual(result.maxX, screen.maxX)
        XCTAssertEqual(result.intersection(viewer).width, 760)
        XCTAssertEqual(viewer, CGRect(x: 0, y: 0, width: 1300, height: 900))
    }

    func testVariedVisibleFramesNeverOverlapWhenUsableStripExists() {
        for size in [CGSize(width: 1024, height: 768), CGSize(width: 1440, height: 900),
                     CGSize(width: 1920, height: 1080)] {
            let screen = CGRect(origin: CGPoint(x: -80, y: 24), size: size)
            for width in [CGFloat(320), 480, 800, size.width] where width <= size.width {
                for height in [CGFloat(240), 480, size.height] where height <= size.height {
                    for x in [screen.minX, screen.midX - width / 2, screen.maxX - width] {
                        for y in [screen.minY, screen.midY - height / 2, screen.maxY - height] {
                            let viewer = CGRect(x: x, y: y, width: width, height: height)
                            let result = FolderOverviewPlacement.frame(viewer: viewer, visibleFrames: [screen])
                            XCTAssertTrue(screen.contains(result))
                            let min = FolderOverviewPlacement.minimumSize
                            XCTAssertGreaterThanOrEqual(result.width, min.width)
                            XCTAssertGreaterThanOrEqual(result.height, min.height)
                            if max(viewer.minX - screen.minX, screen.maxX - viewer.maxX) >= min.width ||
                                max(viewer.minY - screen.minY, screen.maxY - viewer.maxY) >= min.height {
                                assertDisjoint(result, viewer, inside: screen)
                            }
                        }
                    }
                }
            }
        }
    }

    private func assertDisjoint(_ result: CGRect, _ viewer: CGRect, inside screen: CGRect,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(screen.contains(result), file: file, line: line)
        let intersection = result.intersection(viewer)
        XCTAssertTrue(intersection.isNull || intersection.isEmpty, file: file, line: line)
    }
}
