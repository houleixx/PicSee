import AppKit
import Foundation
import Testing
@testable import PicSee

struct OverviewManagementTests {
    private let a = URL(fileURLWithPath: "/photos/IMG_10.jpg")
    private let b = URL(fileURLWithPath: "/photos/IMG_2.jpg")
    private let c = URL(fileURLWithPath: "/photos/cafe.png")

    @Test func defaultFinderOrderAndStableRatingTies() {
        let finder = [a, c, b]
        #expect(OverviewOrdering().sorted(finder, ratings: [:]) == finder)
        #expect(OverviewOrdering(key: .name).sorted([a, b], ratings: [:]) == [b, a])
        #expect(OverviewOrdering(key: .rating, descending: true).sorted(finder, ratings: [a: 4, b: 5, c: 4]) == [b, a, c])
        #expect(OverviewOrdering.matches(c, search: "CAFÉ"))
        #expect(!OverviewOrdering.matches(a, search: "CAFÉ"))
    }

    @Test @MainActor func marqueeHitTestsAndCommandToggleFromInitialSelection() {
        let frames = [a: CGRect(x: 0, y: 0, width: 40, height: 40),
                      b: CGRect(x: 50, y: 0, width: 40, height: 40),
                      c: CGRect(x: 0, y: 50, width: 40, height: 40)]
        let rectangle = CGRect(x: 35, y: 5, width: 30, height: 20)
        #expect(OverviewMarquee.selection(in: rectangle, frames: frames, baseline: [a, c], toggling: false) == Set([a, b]))
        #expect(OverviewMarquee.selection(in: rectangle, frames: frames, baseline: [a, c], toggling: true) == Set([b, c]))
        var selection = OverviewSelection()
        selection.replace(with: [a, c], visible: [a, b])
        #expect(selection.explicit == Set([a]))
    }

    @Test func batchRenamePreservesExtensionsAndRejectsInvalidNames() throws {
        let plan = try OverviewFileManagement.rename([a, c, b], base: "Trip")
        #expect(plan.map { $0.destination.lastPathComponent } == ["Trip-001.jpg", "Trip-002.png", "Trip-003.jpg"])
        #expect(throws: OverviewFileManagement.PlanError.self) {
            try OverviewFileManagement.rename([a], base: "../bad")
        }
    }

    @Test func fileOperationsNeverOverwriteAndPreserveOriginalBytes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = folder.appendingPathComponent("source")
        let destination = folder.appendingPathComponent("destination")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let one = source.appendingPathComponent("one.jpg")
        let two = source.appendingPathComponent("two.png")
        try Data([1, 2, 3]).write(to: one)
        try Data([4, 5, 6]).write(to: two)
        let plan = OverviewFileManagement.transfer([one, two], to: destination)
        try Data([99]).write(to: plan[1].destination)
        let conflict = OverviewFileManagement.execute(plan, operation: .copy)
        #expect(conflict.completed.isEmpty)
        #expect(try Data(contentsOf: plan[1].destination) == Data([99]))
        #expect(!FileManager.default.fileExists(atPath: plan[0].destination.path))
        try FileManager.default.removeItem(at: plan[1].destination)
        let copied = OverviewFileManagement.execute(plan, operation: .copy)
        #expect(copied.completed.count == 2)
        #expect(copied.failure == nil)
        #expect(try Data(contentsOf: one) == Data([1, 2, 3]))
        #expect(try Data(contentsOf: plan[1].destination) == Data([4, 5, 6]))
        let renamed = try OverviewFileManagement.rename([one], base: "Renamed")
        #expect(OverviewFileManagement.execute(renamed, operation: .rename).completed == renamed)
        #expect(!FileManager.default.fileExists(atPath: one.path))
        #expect(try Data(contentsOf: renamed[0].destination) == Data([1, 2, 3]))
        // Actual size sorting uses metadata, not image decoding.
        try Data(repeating: 7, count: 32).write(to: two)
        #expect(OverviewOrdering(key: .size, descending: true).sorted([renamed[0].destination, two], ratings: [:]) == [two, renamed[0].destination])
    }
}
