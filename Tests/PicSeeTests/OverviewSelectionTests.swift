import AppKit
import Foundation
import Testing
@testable import PicSee

struct OverviewSelectionTests {
    private let urls = (1...6).map { URL(fileURLWithPath: "/photos/\($0).jpg") }

    @Test func selectAllOnlyIncludesVisibleRatedResultsInOrder() {
        let filtered = [urls[0], urls[2], urls[4]]
        var selection = OverviewSelection()
        selection.selectAll(filtered, current: urls[2])
        #expect(selection.selected(in: filtered, current: urls[2]) == Set(filtered))
        #expect(selection.dragURLs(from: urls[4], visible: filtered, current: urls[2]) == filtered)
        #expect(selection.dragURLs(from: urls[1], visible: filtered, current: urls[2]).isEmpty)
    }

    @Test func commandClickTogglesAndNormalClickReturnsToSingleSelection() {
        var selection = OverviewSelection()
        selection.click(urls[2], gesture: .toggle, visible: urls, current: urls[0])
        #expect(selection.selected(in: urls, current: urls[0]) == Set([urls[0], urls[2]]))
        selection.click(urls[0], gesture: .toggle, visible: urls, current: urls[0])
        #expect(selection.selected(in: urls, current: urls[0]) == Set([urls[2]]))
        selection.click(urls[2], gesture: .toggle, visible: urls, current: urls[0])
        #expect(selection.selected(in: urls, current: urls[0]).isEmpty)
        selection.click(urls[3], gesture: .single, visible: urls, current: urls[0])
        #expect(selection.explicit == nil)
        #expect(selection.selected(in: urls, current: urls[0]) == Set([urls[3]]))
    }

    @Test func shiftClickSelectsVisibleRangeInBothDirections() {
        let filtered = [urls[0], urls[2], urls[4], urls[5]]
        var selection = OverviewSelection()
        selection.click(urls[4], gesture: .single, visible: filtered, current: urls[0])
        selection.click(urls[0], gesture: .range, visible: filtered, current: urls[4])
        #expect(selection.selected(in: filtered, current: urls[4]) == Set([urls[0], urls[2], urls[4]]))
        selection.click(urls[5], gesture: .range, visible: filtered, current: urls[4])
        #expect(selection.selected(in: filtered, current: urls[4]) == Set([urls[4], urls[5]]))
    }

    @Test func filterChangePrunesHiddenFilesAndDoesNotReAddThem() {
        var selection = OverviewSelection()
        selection.selectAll(urls, current: urls[0])
        selection.prune([urls[1], urls[2]])
        #expect(selection.selected(in: urls, current: urls[0]) == Set([urls[1], urls[2]]))
        selection.followCurrent(urls[5])
        #expect(selection.dragURLs(from: urls[1], visible: urls, current: urls[5]) == [urls[1], urls[2]])
        #expect(selection.dragURLs(from: urls[4], visible: urls, current: urls[5]) == [urls[4]])
    }

    @Test func implicitSelectionFollowsViewerButMultiSelectionDoesNot() {
        var selection = OverviewSelection()
        selection.followCurrent(urls[1])
        #expect(selection.selected(in: urls, current: urls[1]) == Set([urls[1]]))
        selection.selectAll(urls, current: urls[1])
        selection.followCurrent(urls[4])
        #expect(selection.selected(in: urls, current: urls[4]) == Set(urls))
    }

    @Test @MainActor func dragOperationDefaultsToCopyAndOnlyCommandChangesToMove() {
        #expect(OverviewFileDrag.operation(for: []) == .copy)
        #expect(OverviewFileDrag.operation(for: .option) == .copy)
        #expect(OverviewFileDrag.operation(for: .shift) == .copy)
        #expect(OverviewFileDrag.operation(for: .command) == .move)
        #expect(OverviewFileDrag.operation(for: [.command, .shift]) == .move)
    }

    @Test @MainActor func commandPressThenDragDoesNotTriggerToggleClick() throws {
        let surface = OverviewMouseSurface.MouseView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        var clickCount = 0
        var dragCount = 0
        var dragModifiers = NSEvent.ModifierFlags()
        surface.click = { _ in clickCount += 1 }
        surface.drag = { _, event in
            dragCount += 1
            dragModifiers = event.modifierFlags
        }
        func mouse(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 20),
                                            modifierFlags: .command, timestamp: 0,
                                            windowNumber: 0, context: nil, eventNumber: 0,
                                            clickCount: 1, pressure: 1))
        }
        surface.mouseDown(with: try mouse(.leftMouseDown, x: 20))
        surface.mouseDragged(with: try mouse(.leftMouseDragged, x: 21))
        #expect(dragCount == 0)
        surface.mouseDragged(with: try mouse(.leftMouseDragged, x: 30))
        surface.mouseDragged(with: try mouse(.leftMouseDragged, x: 40))
        surface.mouseUp(with: try mouse(.leftMouseUp, x: 40))
        #expect(dragCount == 1)
        #expect(dragModifiers.contains(.command))
        #expect(clickCount == 0)
    }

    @Test @MainActor func dragRejectsMissingFilesAndDirectoriesWithoutPartialExport() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("a.jpg")
        let second = directory.appendingPathComponent("b.png")
        try Data([1, 2, 3]).write(to: first)
        try Data([4, 5, 6]).write(to: second)
        #expect(OverviewFileDrag.eligible([first, second]))
        #expect(!OverviewFileDrag.eligible([]))
        #expect(!OverviewFileDrag.eligible([first, directory]))
        #expect(!OverviewFileDrag.eligible([first, directory.appendingPathComponent("missing.jpg")]))
    }
}
