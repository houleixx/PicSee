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

    @Test func swapsNamesAndPreservesAccentsWithoutReplacingOtherFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("cafe.jpg")
        let second = folder.appendingPathComponent("café.jpg")
        try Data([1]).write(to: first)
        try Data([2]).write(to: second)
        let swap: [OverviewFileManagement.Entry] = [.init(source: first, destination: second),
                                                     .init(source: second, destination: first)]
        #expect(OverviewFileManagement.execute(swap, operation: .copy).completed.isEmpty)
        #expect(OverviewFileManagement.execute(swap, operation: .rename).completed == swap)
        #expect(try Data(contentsOf: first) == Data([2]))
        #expect(try Data(contentsOf: second) == Data([1]))
        let changeCase = try OverviewFileManagement.rename([first], base: "Cafe")
        #expect(OverviewFileManagement.execute(changeCase, operation: .rename).completed == changeCase)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Cafe.jpg", "café.jpg"])
    }

    @Test func overlappingRenameRollsBackOnCommitFailure() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("a.jpg")
        let second = folder.appendingPathComponent("b.jpg")
        try Data([1]).write(to: first)
        try Data([2]).write(to: second)
        let plan: [OverviewFileManagement.Entry] = [.init(source: first, destination: second),
            .init(source: second, destination: folder.appendingPathComponent("missing/c.jpg"))]
        let result = OverviewFileManagement.execute(plan, operation: .rename)
        #expect(result.failure != nil)
        #expect(result.completed.isEmpty)
        #expect(try Data(contentsOf: first) == Data([1]))
        #expect(try Data(contentsOf: second) == Data([2]))
    }

    @Test func batchPreviewIncludesEveryFileAndDoesNotChangeDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = (1...100).map { folder.appendingPathComponent("source-\($0).\($0.isMultiple(of: 2) ? "png" : "JPG")") }
        for url in urls { try Data([7]).write(to: url) }
        let first = try OverviewFileManagement.rename(urls, base: "Trip")
        let second = try OverviewFileManagement.rename(urls, base: "Holiday")
        #expect(first.count == 100)
        #expect(first[0].destination.lastPathComponent == "Trip-001.JPG")
        #expect(first[99].destination.lastPathComponent == "Trip-100.png")
        #expect(second[99].destination.lastPathComponent == "Holiday-100.png")
        #expect(OverviewFileManagement.issues(in: first).isEmpty)
        #expect(OverviewFileManagement.issues(in: second).isEmpty)
        #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(first.allSatisfy { !FileManager.default.fileExists(atPath: $0.destination.path) })
        // A conflict off-screen is still found, not just the first seven rows.
        try Data([99]).write(to: second[99].destination)
        #expect(OverviewFileManagement.issues(in: second) == [urls[99]: .conflict])
        #expect(OverviewFileManagement.execute(second, operation: .rename).completed.isEmpty)
        #expect(try Data(contentsOf: second[99].destination) == Data([99]))
        #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(OverviewFileManagement.issues(in: first).isEmpty)
        #expect(OverviewFileManagement.execute(first, operation: .rename).completed == first)
        #expect(first.allSatisfy { FileManager.default.fileExists(atPath: $0.destination.path) })
    }

    @Test func previewReportsAllConflictingRowsAndSkipsUnchangedNames() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let one = folder.appendingPathComponent("Trip-001.jpg")
        let two = folder.appendingPathComponent("two.jpg")
        let three = folder.appendingPathComponent("three.jpg")
        for url in [one, two, three] { try Data([1]).write(to: url) }
        let plan = try OverviewFileManagement.rename([one, two, three], base: "Trip")
        #expect(plan.count == 3)
        let changes = OverviewFileManagement.changedEntries(plan)
        #expect(changes.map(\.source) == [two, three])
        try Data([9]).write(to: changes[0].destination)
        try Data([9]).write(to: changes[1].destination)
        #expect(OverviewFileManagement.issues(in: changes) == [two: .conflict, three: .conflict])
        try FileManager.default.removeItem(at: two)
        #expect(OverviewFileManagement.issues(in: changes)[two] == .invalidSource)
        #expect(OverviewFileManagement.changedEntries(try OverviewFileManagement.rename([one], base: "Trip-001")).isEmpty)
    }

    @Test func sourceRemovedAfterPreviewStopsEntireBatch() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let urls = ["one.jpg", "two.jpg"].map { folder.appendingPathComponent($0) }
        for url in urls { try Data([7]).write(to: url) }
        let plan = try OverviewFileManagement.rename(urls, base: "Trip")
        #expect(OverviewFileManagement.issues(in: plan).isEmpty)
        try files.removeItem(at: urls[1])
        let result = OverviewFileManagement.execute(plan, operation: .rename)
        #expect(result.validationError == .invalidSource)
        #expect(result.completed.isEmpty)
        #expect(try Data(contentsOf: urls[0]) == Data([7]))
        #expect(!files.fileExists(atPath: plan[0].destination.path))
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
