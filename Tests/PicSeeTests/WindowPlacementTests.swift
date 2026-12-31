import AppKit
import XCTest
@testable import PicSee

final class WindowPlacementTests: XCTestCase {
    func testCascadeKeepsMixedImageSizesNearScreenCenter() {
        let screen = NSRect(x: 0, y: 100, width: 1920, height: 955)
        let portrait = NSRect(x: 761, y: 147.5, width: 398, height: 860)
        let landscape = NSRect(x: 273.5, y: 215.5, width: 1373, height: 724)
        let previous = NSRect(x: 479, y: 307, width: 960, height: 540)
        for (front, target) in [(landscape, portrait), (portrait, landscape), (previous, portrait)] {
            // A background load may have already cascaded the placeholder window.
            let provisional = target.offsetBy(dx: -150, dy: 0)
            let next = WindowPlacement.cascaded(provisional, after: [front], in: screen)
            XCTAssertEqual(next, target.offsetBy(dx: 28, dy: -28))
            XCTAssertTrue(screen.contains(next))
        }
    }

    func testWideWindowCanStartNewStackWithoutJumpingToTopLeft() {
        let screen = NSRect(x: 0, y: 100, width: 1920, height: 955)
        let portrait = NSRect(x: 761, y: 147.5, width: 398, height: 860)
        let wide = NSRect(x: 0, y: 277.5, width: 1920, height: 600)
        XCTAssertEqual(WindowPlacement.cascaded(wide, after: [portrait], in: screen),
                       wide.offsetBy(dx: 0, dy: -28))
    }

    func testSimilarWindowsKeepDiagonalStepAndManualPosition() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let anchor = NSRect(x: 100, y: 400, width: 800, height: 400)
        let preferred = NSRect(x: 330, y: 240, width: 780, height: 420)
        XCTAssertEqual(WindowPlacement.cascaded(anchor, after: [], in: screen), anchor)
        let next = WindowPlacement.cascaded(preferred, after: [anchor], in: screen)
        XCTAssertEqual(next, NSRect(x: 128, y: 352, width: 780, height: 420))
        XCTAssertEqual(WindowPlacement.cascaded(preferred, after: [anchor, next], in: screen),
                       next.offsetBy(dx: 28, dy: -28))
    }

    func testFixedCascadeReusesVacanciesWithoutDependingOnFrontWindow() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let base = NSRect(x: 100, y: 200, width: 800, height: 600)
        let second = base.offsetBy(dx: 28, dy: -28)
        let third = base.offsetBy(dx: 56, dy: -56)
        func next(_ frames: [NSRect]) -> NSRect {
            WindowPlacement.cascaded(base, after: frames, in: screen, fixed: true)
        }
        XCTAssertEqual(next([]), base)
        XCTAssertEqual(next([base, second]), third)
        XCTAssertEqual(next([third, base]), second)
        XCTAssertEqual(next([third, second]), base)
        XCTAssertEqual(WindowPlacement.cascaded(screen, after: [screen], in: screen, fixed: true), screen)
    }

    func testCascadeAllows35PercentBelowVisibleFrameUpTo300Points() {
        let screen = NSRect(x: 0, y: 50, width: 1920, height: 1200)
        for fixed in [false, true] {
            for (height, allowance) in [(400, 140), (800, 280), (1000, 300)] {
                let base = NSRect(x: 100, y: screen.minY, width: 640, height: CGFloat(height))
                var frames = [base]
                for index in 1...(allowance / 28 + 1) {
                    let next = WindowPlacement.cascaded(base, after: frames, in: screen, fixed: fixed)
                    let offset = CGFloat(index * 28)
                    if offset <= CGFloat(allowance) {
                        XCTAssertEqual(next, base.offsetBy(dx: offset, dy: -offset))
                    } else {
                        XCTAssertEqual(next.maxY, screen.maxY)
                        XCTAssertTrue(screen.contains(next))
                    }
                    frames.insert(next, at: 0)
                }
            }
        }
    }

    func testCascadeWrapsOnSecondaryDisplayAndSkipsOccupiedCorner() {
        let screen = NSRect(x: -1440, y: 50, width: 1440, height: 900)
        let anchor = NSRect(x: -800, y: 50, width: 800, height: 600)
        let corner = NSRect(x: -1440, y: 350, width: 800, height: 600)
        let otherDisplay = anchor.offsetBy(dx: 1440, dy: 0)
        XCTAssertEqual(WindowPlacement.cascaded(anchor, after: [otherDisplay], in: screen), anchor)
        XCTAssertEqual(WindowPlacement.cascaded(anchor, after: [anchor], in: screen), corner)
        XCTAssertEqual(WindowPlacement.cascaded(anchor, after: [anchor, corner], in: screen),
                       corner.offsetBy(dx: 28, dy: 0))
        XCTAssertEqual(WindowPlacement.cascaded(screen, after: [screen], in: screen), screen)
    }

    func testSidebarVisibilityDefaultsToHiddenAndRemembersExplicitChanges() throws {
        let suite = "PicSee.SidebarVisibility.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = SidebarWindowPreference(defaults: defaults)
        // Simulate an installation upgraded from v0.2.127 with sidebar mode selected.
        preference.prefersSidebar = true
        preference.registerDefaults()
        XCTAssertTrue(preference.prefersSidebar)
        XCTAssertFalse(preference.isSidebarVisible)

        preference.isSidebarVisible = true
        XCTAssertTrue(SidebarWindowPreference(defaults: defaults).isSidebarVisible)
        preference.isSidebarVisible = false
        XCTAssertFalse(SidebarWindowPreference(defaults: defaults).isSidebarVisible)
        XCTAssertTrue(preference.prefersSidebar)
        preference.prefersSidebar = false
        XCTAssertFalse(preference.isSidebarVisible)
    }

    func testSidebarToggleUsesCurrentFrameAndPreservesLeftEdge() {
        let screen = NSRect(x: -1200, y: 24, width: 1200, height: 800)
        let original = NSRect(x: -1000, y: 150, width: 480, height: 400)
        let expanded = SidebarWindowPreference.toggledFrame(from: original, visible: true, in: screen)
        XCTAssertEqual(expanded, NSRect(x: -1000, y: 150, width: 695, height: 400))
        XCTAssertEqual(SidebarWindowPreference.toggledFrame(from: expanded, visible: false, in: screen), original)

        let moved = NSRect(x: -800, y: 180, width: 760, height: 420)
        let collapsed = SidebarWindowPreference.toggledFrame(from: moved, visible: false, in: screen)
        XCTAssertEqual(collapsed, NSRect(x: -800, y: 180, width: 545, height: 420))
        XCTAssertEqual(collapsed.maxY, moved.maxY)
    }

    func testSidebarToggleFitsNearScreenRightEdge() {
        let screen = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let nearEdge = NSRect(x: 600, y: 100, width: 550, height: 400)
        let expanded = SidebarWindowPreference.toggledFrame(from: nearEdge, visible: true, in: screen)
        XCTAssertEqual(expanded.minX, nearEdge.minX)
        XCTAssertEqual(expanded.maxX, screen.maxX)
        let collapsed = SidebarWindowPreference.toggledFrame(from: expanded, visible: false, in: screen)
        XCTAssertEqual(collapsed.minX, expanded.minX)
        XCTAssertEqual(collapsed.width, 385)
        let farRight = NSRect(x: 880, y: 100, width: 320, height: 400)
        let minimumExpanded = SidebarWindowPreference.toggledFrame(from: farRight, visible: true, in: screen)
        XCTAssertTrue(screen.contains(minimumExpanded))
        XCTAssertEqual(minimumExpanded.width, 535)
        XCTAssertEqual(SidebarWindowPreference.toggledFrame(from: minimumExpanded, visible: false, in: screen).minX,
                       minimumExpanded.minX)
    }

    func testSidebarWidthIsExcludedFromSharedFixedFrame() {
        let screen = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let base = NSRect(x: 50, y: 100, width: 500, height: 360)
        let expanded = SidebarWindowPreference.toggledFrame(from: base, visible: true, in: screen)
        XCTAssertEqual(SidebarWindowPreference.viewerFrame(expanded, excluding: 215), base)
        XCTAssertEqual(SidebarWindowPreference.viewerFrame(base, excluding: 0), base)
    }

    func testVideoFitsScreenAndKeepsItsPresentationRatio() {
        let available = NSSize(width: 1440, height: 800)
        func fitted(_ width: CGFloat, _ height: CGFloat) -> NSSize? {
            WindowPlacement.videoContentSize(for: NSSize(width: width, height: height),
                                             in: available)
        }
        XCTAssertNil(fitted(0, 0))
        XCTAssertEqual(fitted(640, 360), NSSize(width: 960, height: 540))
        XCTAssertEqual(fitted(1920, 1080), NSSize(width: 960, height: 540))
        XCTAssertEqual(fitted(3840, 2160), NSSize(width: 960, height: 540))
        XCTAssertEqual(fitted(1080, 1920), NSSize(width: 405, height: 720))
    }

    func testReadingModesDoNotLetLongImageHeightShrinkTheWindowWidth() throws {
        let screen = NSRect(x: 0, y: 24, width: 1440, height: 856)
        let image = NSSize(width: 1279, height: 6826)
        let actual = try XCTUnwrap(WindowPlacement.automaticFrame(
            for: image, in: screen, backingScale: 2, displayMode: .actualSize))
        XCTAssertEqual(actual.width, 639.5, accuracy: 0.001)
        XCTAssertEqual(actual.height, screen.height * 0.9, accuracy: 0.001)
        let widthFit = try XCTUnwrap(WindowPlacement.automaticFrame(
            for: image, in: screen, backingScale: 2, displayMode: .fitWidth))
        XCTAssertEqual(widthFit.width, 800, accuracy: 0.001)
        XCTAssertEqual(widthFit.height, screen.height * 0.9, accuracy: 0.001)
        for frame in [actual, widthFit] {
            XCTAssertTrue(screen.contains(frame))
            XCTAssertEqual(frame.midX, screen.midX, accuracy: 0.001)
            XCTAssertEqual(frame.midY, screen.midY, accuracy: 0.001)
        }
    }

    func testReadingModesClampToScreenAndKeepSmallWindowsUsable() throws {
        for mode in [ImageDisplayMode.actualSize, .fitWidth] {
            let screen = NSRect(x: 30, y: 40, width: 600, height: 450)
            let large = try XCTUnwrap(WindowPlacement.automaticFrame(
                for: NSSize(width: 10000, height: 20000), in: screen, backingScale: 2, displayMode: mode))
            XCTAssertTrue(screen.contains(large))
            XCTAssertEqual(large.width, 540, accuracy: 0.001)
            XCTAssertEqual(large.height, 405, accuracy: 0.001)
            let tinyScreen = NSRect(x: 10, y: 20, width: 300, height: 200)
            let tiny = try XCTUnwrap(WindowPlacement.automaticFrame(
                for: NSSize(width: 100, height: 600), in: tinyScreen, backingScale: 2, displayMode: mode))
            XCTAssertEqual(tiny, tinyScreen)
        }
        let small = try XCTUnwrap(WindowPlacement.automaticFrame(for: NSSize(width: 400, height: 240),
            in: NSRect(x: 0, y: 0, width: 1440, height: 900), backingScale: 2, displayMode: .actualSize))
        XCTAssertEqual(small.size, NSSize(width: 480, height: 320))
    }

    func testAutomaticWindowUsesImageSizeWithUsableMinimum() throws {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let small = try XCTUnwrap(WindowPlacement.automaticFrame(
            for: NSSize(width: 400, height: 240), in: screen, backingScale: 2))
        XCTAssertEqual(small.size, NSSize(width: 480, height: 320))
        let medium = try XCTUnwrap(WindowPlacement.automaticFrame(
            for: NSSize(width: 1400, height: 1000), in: screen, backingScale: 2))
        XCTAssertEqual(medium.size, NSSize(width: 700, height: 500))
    }

    func testAutomaticWindowFitsLargeImagesToVisibleScreen() throws {
        let screen = NSRect(x: 40, y: 50, width: 1000, height: 800)
        let frame = try XCTUnwrap(WindowPlacement.automaticFrame(
            for: NSSize(width: 4000, height: 2000), in: screen))
        XCTAssertEqual(frame.width, 900, accuracy: 0.001)
        XCTAssertEqual(frame.height, 450, accuracy: 0.001)
        XCTAssertTrue(screen.contains(frame))
    }

    func testLargeImageFitsAvailableAreaAndCentersWindow() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let imageSize = NSSize(width: 1200, height: 800)

        let frame = WindowPlacement.frame(for: imageSize, in: screen)

        XCTAssertEqual(frame.height, 720, accuracy: 0.001)
        XCTAssertEqual(frame.width, 1080, accuracy: 0.001)
        XCTAssertEqual(frame.midX, screen.midX, accuracy: 0.001)
        XCTAssertEqual(frame.midY, screen.midY, accuracy: 0.001)
    }

    func testClampsWidthToScreenFrameWhenImageIsVeryWide() {
        let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let imageSize = NSSize(width: 4000, height: 500)

        let frame = WindowPlacement.frame(for: imageSize, in: screen)

        XCTAssertEqual(frame.height, 600, accuracy: 0.001)
        XCTAssertEqual(frame.width, 800, accuracy: 0.001)
    }

    func testProvidesCenteredFallbackForMissingImageSize() {
        let screen = NSRect(x: 100, y: 50, width: 1600, height: 1000)

        let frame = WindowPlacement.frame(for: nil, in: screen)

        XCTAssertEqual(frame.height, 800, accuracy: 0.001)
        XCTAssertEqual(frame.midX, screen.midX, accuracy: 0.001)
        XCTAssertEqual(frame.midY, screen.midY, accuracy: 0.001)
    }

    func testSmallRetinaScreenshotUsesMinimumWindowSize() {
        let screen = NSRect(x: 0, y: 40, width: 1440, height: 820)
        let frame = WindowPlacement.frame(for: NSSize(width: 1042, height: 664), in: screen, backingScale: 2)
        XCTAssertEqual(frame.size, NSSize(width: 800, height: 600))
        XCTAssertEqual(frame.midX, screen.midX)
        XCTAssertEqual(frame.midY, screen.midY)
    }

    func testStandardScreenUsesMinimumWindowSizeForSmallImage() {
        let frame = WindowPlacement.frame(for: NSSize(width: 500, height: 300),
            in: NSRect(x: 0, y: 0, width: 1440, height: 900))
        XCTAssertEqual(frame.size, NSSize(width: 800, height: 600))
    }

    func testTinyImageRetainsUsableMinimumWindowAndFitsSmallScreen() {
        let frame = WindowPlacement.frame(for: NSSize(width: 16, height: 16),
            in: NSRect(x: 0, y: 0, width: 1440, height: 900), backingScale: 2)
        XCTAssertEqual(frame.size, NSSize(width: 800, height: 600))
        let screen = NSRect(x: 20, y: 30, width: 300, height: 200)
        XCTAssertEqual(WindowPlacement.frame(for: NSSize(width: 4000, height: 3000), in: screen), screen)
    }

    func testLargePortraitFitsHeightWithoutFillingScreenWidth() {
        let screen = NSRect(x: 1440, y: 40, width: 1440, height: 820)
        let frame = WindowPlacement.frame(for: NSSize(width: 2000, height: 6000), in: screen, backingScale: 2)
        XCTAssertEqual(frame.height, 656, accuracy: 0.001)
        XCTAssertEqual(frame.width, 800, accuracy: 0.001)
        XCTAssertTrue(screen.contains(frame))
    }
}
