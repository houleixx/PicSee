import AppKit
import XCTest
@testable import PicSee

final class FinderFolderOrderProviderTests: XCTestCase {
    func testScriptMatchesRequestedFolderAndEscapesAppleScriptText() {
        let folderURL = URL(fileURLWithPath: "/tmp/a \"quoted\" folder", isDirectory: true)

        let source = FinderFolderOrderProvider.scriptSource(folderURL: folderURL)

        XCTAssertTrue(source.contains("URL of target of candidateWindow"))
        XCTAssertTrue(source.contains("set finderWindowCount to count of Finder windows"))
        XCTAssertTrue(source.contains("file:///tmp/a%20%22quoted%22%20folder/"))
        XCTAssertTrue(source.contains("SCRIPT_ERROR"))
        XCTAssertFalse(source.contains("set requestedFolderURL to \"file:///tmp/a%20\"quoted\""))
    }

    func testScriptUsesExactFinderOrderForListView() {
        let source = scriptSource()

        for token in [
            "sort column of list view options",
            "name column",
            "modification date column",
            "creation date column",
            "size column",
            "kind column",
            "sort direction of activeColumn",
            "return my encodeOrdered(orderedItems)"
        ] {
            XCTAssertTrue(source.contains(token), "Missing list-view token: \(token)")
        }
    }

    func testScriptReadsIconPositionsWithoutGuessingDirection() {
        let source = scriptSource()

        XCTAssertFalse(source.contains("is not arranged"))
        XCTAssertTrue(source.contains("position of every item"))
        XCTAssertTrue(source.contains("collapsed of"))
        XCTAssertTrue(source.contains("return \"ICON\""))
        XCTAssertFalse(source.contains("return my encodePositions"))
        XCTAssertTrue(FinderFolderOrderProvider.scriptSource(folderURL: URL(fileURLWithPath: "/tmp/"),
            readPositions: true).contains("return my encodePositions"))
        XCTAssertFalse(source.contains("iconArrangement is arranged by name"))
        XCTAssertFalse(source.contains("iconArrangement is arranged by size"))
    }

    func testIconRowsTolerateJitterWithoutChainingAcrossRows() {
        let output = "POSITION\nfile:///tmp/c.png\t10\t110\nfile:///tmp/b.png\t200\t100\nfile:///tmp/a.png\t20\t105"
        XCTAssertEqual(FinderFolderOrderProvider.parseOutput(output)?.map(\.lastPathComponent),
                       ["a.png", "b.png", "c.png"])
    }

    func testLargeIconFolderUsesOnlyCompleteSavedPositions() async {
        let folder = URL(fileURLWithPath: "/tmp/photos", isDirectory: true)
        let files = (0...FinderFolderOrderProvider.liveIconLimit).map { folder.appendingPathComponent("\($0).jpg") }
        let positions = Dictionary(uniqueKeysWithValues: files.enumerated().map { index, url in
            var x = UInt32(files.count - index).bigEndian
            return (url.lastPathComponent, withUnsafeBytes(of: &x) { Data($0) } + Data(repeating: 0, count: 12))
        })
        for complete in [true, false] {
            let queriedPositions = ThreadSafeFlag()
            let locations = complete ? positions : positions.filter { $0.key != "0.jpg" }
            let provider = FinderFolderOrderProvider({ source in
                if source.contains("return my encodePositions") { queriedPositions.set() }
                return "ICON"
            }, directoryReader: { _ in files }, permissionRequester: { true }, settingsReader: { _ in
                FinderStoredViewSettings(records: [:], columnOptions: [:], iconLocations: locations)
            })
            let result = await provider.ordering(for: folder)
            XCTAssertFalse(queriedPositions.value)
            XCTAssertEqual(result.urls, complete ? Array(files.reversed()) : nil)
            XCTAssertEqual(result.navigationSnapshot, complete ? Array(files.reversed()) : files)
        }
    }

    func testNonMediaItemsAlsoCountTowardLiveIconLimit() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for i in 0..<FinderFolderOrderProvider.liveIconLimit {
            try Data().write(to: folder.appendingPathComponent("\(i).txt"))
        }
        let photo = folder.appendingPathComponent("only.jpg").standardizedFileURL
        try Data().write(to: photo)
        let options = try PropertyListSerialization.data(fromPropertyList: ["arrangeBy": "name"], format: .binary, options: 0)
        let queriedPositions = ThreadSafeFlag()
        let provider = FinderFolderOrderProvider({ source in
            if source.contains("return my encodePositions") { queriedPositions.set() }
            return "ICON"
        }, permissionRequester: { true }, settingsReader: { _ in
            FinderStoredViewSettings(records: ["icvp": options], columnOptions: [:])
        })
        let result = await provider.ordering(for: folder)
        XCTAssertFalse(queriedPositions.value)
        XCTAssertEqual(result.urls, [photo])
    }

    func testSmallIconFolderPrefersLivePositions() async {
        let folder = URL(fileURLWithPath: "/tmp/photos", isDirectory: true)
        let a = folder.appendingPathComponent("a.png")
        let b = folder.appendingPathComponent("b.png")
        let provider = FinderFolderOrderProvider({ source in
            source.contains("return my encodePositions") ?
                "POSITION\n\(a.absoluteString)\t100\t20\n\(b.absoluteString)\t10\t20" : "ICON"
        }, directoryReader: { _ in [a, b] }, permissionRequester: { true }, settingsReader: { _ in
            FinderStoredViewSettings(records: [:], columnOptions: [:])
        })
        let result = await provider.ordering(for: folder)
        XCTAssertEqual(result.navigationSnapshot, [b, a])
    }

    func testArrangedIconsRequireReliableCoordinatesAndCompleteCoverage() async {
        let folder = URL(fileURLWithPath: "/tmp/photos", isDirectory: true)
        let one = folder.appendingPathComponent("1.png")
        let two = folder.appendingPathComponent("2.png")
        func read(_ rows: String) async -> [URL]? {
            let provider = FinderFolderOrderProvider(
                { _ in "POSITION\n" + rows }, directoryReader: { _ in [one, two] },
                permissionRequester: { true },
                settingsReader: { _ in FinderStoredViewSettings(records: [:], columnOptions: [:]) }
            )
            return await provider.orderedURLs(for: folder)
        }
        let first = "\(one.absoluteString)\t200\t40"
        let second = "\(two.absoluteString)\t30\t40"
        let order = await read("\(first)\n\(second)")
        XCTAssertEqual(order, [two, one])
        for invalid in [first, "\(first)\n\(two.absoluteString)\t200\t40",
                        "\(first)\n\(two.absoluteString)\t-1\t-1",
                        "\(first)\n\(two.absoluteString)\tnan\t40"] {
            let result = await read(invalid)
            XCTAssertNil(result)
        }
    }

    func testColumnViewRequestsSavedRuleWithoutChangingFinderSelection() {
        let source = scriptSource()

        XCTAssertTrue(source.contains("else if viewMode is column view then"))
        XCTAssertTrue(source.contains("return \"COLUMN\""))
        XCTAssertTrue(source.contains("return \"\""))
        XCTAssertFalse(source.contains("set savedSelection to selection"))
        XCTAssertFalse(source.contains("set selection to folderItems"))
        XCTAssertFalse(source.contains("\"None\" & tab & \"Name\""))
        XCTAssertFalse(source.contains("defaults read com.apple.finder"))
        XCTAssertFalse(source.contains("FXPreferredGroupBy"))
        XCTAssertFalse(source.contains("FXArrangeGroupViewBy"))
        XCTAssertFalse(source.contains("FK_ArrangeBy"))
        XCTAssertFalse(source.contains("DATE_ADDED_DESCENDING"))
    }

    func testParsesExactURLAndPositionResults() {
        XCTAssertEqual(
            FinderFolderOrderProvider.parseOutput(
                "ORDERED\nfile:///tmp/three.jpg\nfile:///tmp/one.jpg\nfile:///tmp/two.jpg"
            ),
            ["three.jpg", "one.jpg", "two.jpg"].map {
                URL(fileURLWithPath: "/tmp/\($0)").standardizedFileURL
            }
        )

        XCTAssertEqual(
            FinderFolderOrderProvider.parseOutput(
                "POSITION\nfile:///tmp/lower.jpg\t10\t200\nfile:///tmp/right.jpg\t200\t10\nfile:///tmp/left.jpg\t10\t10"
            ),
            ["left.jpg", "right.jpg", "lower.jpg"].map {
                URL(fileURLWithPath: "/tmp/\($0)").standardizedFileURL
            }
        )
    }

    func testMalformedOrUnavailableSystemResultsReturnNil() {
        XCTAssertNil(FinderFolderOrderProvider.parseOutput(""))
        XCTAssertNil(FinderFolderOrderProvider.parseOutput("ORDERED"))
        XCTAssertNil(FinderFolderOrderProvider.parseOutput("POSITION\nnot-a-row"))
        XCTAssertNil(FinderFolderOrderProvider.parseOutput("SCRIPT_ERROR\t-1\tfailure"))
        XCTAssertNil(FinderFolderOrderProvider.parseOutput("NO_MATCHING_WINDOW"))
    }

    func testUnavailableSystemOrderFinishesWithoutReadingDirectory() async {
        let directoryWasRead = ThreadSafeFlag()
        let provider = FinderFolderOrderProvider(
            { _ in nil },
            directoryReader: { _ in
                directoryWasRead.set()
                return []
            },
            permissionRequester: { true }
        )

        XCTAssertFalse(provider.isOrderingAvailableImmediately)
        let result = await provider.orderedURLs(
            for: URL(fileURLWithPath: "/tmp/photos", isDirectory: true)
        )
        XCTAssertNil(result)
        XCTAssertFalse(directoryWasRead.value)
    }

    func testProviderAcceptsOnlyCompleteExactImageOrder() async {
        let folder = URL(fileURLWithPath: "/tmp/photos", isDirectory: true)
        let one = imageURL(folder: folder, name: "1.png")
        let two = imageURL(folder: folder, name: "2.png")

        let complete = FinderFolderOrderProvider(
            { _ in
                "ORDERED\nfile:///tmp/photos/readme.txt\n\(two.absoluteString)\n\(one.absoluteString)"
            },
            directoryReader: { _ in [one, two] },
            permissionRequester: { true }
        )
        let partial = FinderFolderOrderProvider(
            { _ in "ORDERED\n\(one.absoluteString)" },
            directoryReader: { _ in [one, two] },
            permissionRequester: { true }
        )
        let duplicate = FinderFolderOrderProvider(
            { _ in "ORDERED\n\(one.absoluteString)\n\(one.absoluteString)\n\(two.absoluteString)" },
            directoryReader: { _ in [one, two] },
            permissionRequester: { true }
        )

        let completeResult = await complete.orderedURLs(for: folder)
        let partialResult = await partial.orderedURLs(for: folder)
        let duplicateResult = await duplicate.orderedURLs(for: folder)
        XCTAssertEqual(completeResult, [two, one])
        XCTAssertNil(partialResult)
        XCTAssertNil(duplicateResult)
    }

    func testIconOrderMatchesPhysicalFinderWindowThroughFolderSymlink() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let physical = root.appendingPathComponent("physical", isDirectory: true)
        let link = root.appendingPathComponent("link", isDirectory: true)
        try files.createDirectory(at: physical, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createSymbolicLink(at: link, withDestinationURL: physical)
        for name in ["1.png", "2.png"] { try Data().write(to: physical.appendingPathComponent(name)) }
        let source = FinderFolderOrderProvider.scriptSource(folderURL: link)
        XCTAssertTrue(source.contains("/physical/"))
        let provider = FinderFolderOrderProvider(
            { _ in "POSITION\n\(physical.absoluteString)1.png\t200\t80\n\(physical.absoluteString)2.png\t20\t78" },
            permissionRequester: { true }
        )
        let result = await provider.orderedURLs(for: link)
        XCTAssertEqual(result, ["2.png", "1.png"].map { link.appendingPathComponent($0).standardizedFileURL })
    }

    func testProviderReturnsNilForUnavailableSystemResultOrMissingDirectory() async {
        let folder = URL(fileURLWithPath: "/tmp/photos", isDirectory: true)
        let item = imageURL(folder: folder, name: "1.png")
        let noSystemResult = FinderFolderOrderProvider(
            { _ in nil },
            directoryReader: { _ in [item] },
            permissionRequester: { true }
        )
        let noDirectory = FinderFolderOrderProvider(
            { _ in "ORDERED\n\(item.absoluteString)" },
            directoryReader: { _ in nil },
            permissionRequester: { true }
        )

        let noSystemResultValue = await noSystemResult.orderedURLs(for: folder)
        let noDirectoryValue = await noDirectory.orderedURLs(for: folder)
        XCTAssertNil(noSystemResultValue)
        XCTAssertNil(noDirectoryValue)
    }

    func testGeneratedFinderScriptCompiles() throws {
        let script = try XCTUnwrap(NSAppleScript(source: scriptSource()))
        var error: NSDictionary?

        XCTAssertTrue(script.compileAndReturnError(&error), "AppleScript compile error: \(String(describing: error))")
    }

    private func scriptSource() -> String {
        FinderFolderOrderProvider.scriptSource(
            folderURL: URL(fileURLWithPath: "/tmp/photos", isDirectory: true)
        )
    }

    private func imageURL(folder: URL, name: String) -> URL {
        folder.appendingPathComponent(name).standardizedFileURL
    }
}

private final class ThreadSafeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = false

    var value: Bool {
        lock.withLock { storedValue }
    }

    func set() {
        lock.withLock { storedValue = true }
    }
}
