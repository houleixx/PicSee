import AppKit
import XCTest
@testable import PicSee

final class ImageSortOrderTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, date: Double = 100, size: Int = 1) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(repeating: 0, count: size).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: date)], ofItemAtPath: url.path)
        return url
    }

    func testLocalDateSortAndDeterministicNaturalNameTies() throws {
        let ten = try file("10.png", date: 200)
        let two = try file("2.png", date: 200)
        let old = try file("1.png", date: 100)
        let order = ImageSortOrder(field: .modificationDate, ascending: false)
        XCTAssertEqual(order.sorted([old, ten, two]), [two, ten, old])
        XCTAssertEqual(ImageSortOrder.filename.sorted([ten, two, old]), [old, two, ten])
        XCTAssertEqual(ImageSortOrder(field: .modificationDate, ascending: true).sorted([ten, old, two]), [old, two, ten])
    }

    func testMissingMetadataDoesNotInventAnOrder() {
        let missing = folder.appendingPathComponent("missing.png")
        XCTAssertNil(ImageSortOrder(field: .modificationDate, ascending: false).sorted([missing]))
    }

    func testProviderAppliesLiveRuleInsteadOfFilenameFallback() async throws {
        let old = try file("1.png", date: 100)
        let new = try file("2.png", date: 200)
        let provider = FinderFolderOrderProvider(
            { _ in "RULE\tmodificationDate\tDESC" }, directoryReader: { _ in [old, new] },
            permissionRequester: { true },
            settingsReader: { _ in FinderStoredViewSettings(records: [:], columnOptions: [:]) }
        )
        let result = await provider.ordering(for: folder)
        XCTAssertEqual(result.urls, [new, old])
        XCTAssertEqual(result.status, L10n.text("跟随 Finder：") + ImageSortOrder(field: .modificationDate, ascending: false).title)
        XCTAssertFalse(provider.isOrderingAvailableImmediately)
    }

    func testColumnOrderingUsesItsOwnRuleRatherThanOldListColumn() async throws {
        let small = try file("1.png", size: 1)
        let large = try file("2.png", size: 20)
        let provider = FinderFolderOrderProvider(
            { _ in "COLUMN" }, directoryReader: { _ in [small, large] }, permissionRequester: { true },
            settingsReader: { _ in FinderStoredViewSettings(records: [:], columnOptions: ["ArrangeBy": "logs"]) }
        )
        let result = await provider.ordering(for: folder)
        XCTAssertEqual(result.urls, [large, small])
    }

    func testUnsupportedGroupingAndMalformedRuleProduceExplicitFallback() async throws {
        let image = try file("1.png")
        for output in ["RULE\tmodificationDate\tDESC", "RULE\tunknown\tDESC", "RULE\tname\tINVALID"] {
            let provider = FinderFolderOrderProvider(
                { _ in output }, directoryReader: { _ in [image] }, permissionRequester: { true },
                settingsReader: { _ in FinderStoredViewSettings(records: ["GRP0": Data("Unknown Group".utf16BigEndianBytes)], columnOptions: [:]) }
            )
            let result = await provider.ordering(for: folder)
            XCTAssertNil(result.urls)
            XCTAssertTrue(result.status == L10n.text("暂不支持此分组组合，当前按名称升序") || result.status == FolderOrderingResult.unavailable.status)
        }
    }

    private func readGroup(_ group: String, _ files: [URL], output: String,
                           arrangeBy: String = "name") async throws -> FolderOrderingResult {
        let options = try PropertyListSerialization.data(fromPropertyList: ["arrangeBy": arrangeBy],
                                                         format: .binary, options: 0)
        let provider = FinderFolderOrderProvider({ _ in output }, directoryReader: { _ in files },
            permissionRequester: { true }, settingsReader: { _ in
                FinderStoredViewSettings(records: ["GRP0": Data(group.utf16BigEndianBytes), "icvp": options],
                                         columnOptions: ["ArrangeBy": arrangeBy])
            })
        return await provider.ordering(for: folder)
    }

    func testSizeBandsAndIndependentNameOrderAcrossViews() async throws {
        let small = try file("a.png", size: 99)
        let edge = try file("b.png", size: 100)
        let top = try file("z.png", size: 999)
        let large = try file("x.png", size: 1000)
        let files = [small, top, edge, large]
        for output in ["ICON", "COLUMN", "RULE\tname\tASC"] {
            let result = try await readGroup("Size", files, output: output)
            XCTAssertEqual(result.urls, [large, edge, top, small])
            XCTAssertEqual(result.navigationSnapshot, result.urls)
        }
        let reverse = try await readGroup("Size", files, output: "RULE\tname\tDESC")
        XCTAssertEqual(reverse.urls, [large, top, edge, small])
        let byDate = try await readGroup("Size", files, output: "COLUMN", arrangeBy: "pAdd")
        let middle = try XCTUnwrap(ImageSortOrder(field: .addedDate, ascending: false).sorted([top, edge]))
        XCTAssertEqual(byDate.urls, [large] + middle + [small])
    }

    func testKindGroupsPhotosTogetherAndPreservesMovieOrder() async throws {
        let a = try file("a.mov"), b = try file("b.jpg"), c = try file("c.mp4"), d = try file("d.png")
        for output in ["ICON", "COLUMN", "RULE\tname\tASC"] {
            let result = try await readGroup("Kind", [c, d, b, a], output: output)
            XCTAssertEqual(result.urls, [b, d, a, c])
        }
        let exact = "ORDERED\n" + [c, b, a, d].map(\.absoluteString).joined(separator: "\n")
        let result = try await readGroup("Kind", [a, b, c, d], output: exact)
        XCTAssertEqual(result.urls, [b, d, c, a])
    }

    func testTagsGroupByFirstNaturalTagWithoutRepeatingFiles() async throws {
        let untagged = try file("a.png"), multi = try file("z.png")
        let later = try file("b.png"), first = try file("c.png")
        try (multi as NSURL).setResourceValue(["Project 10", "Project 2"], forKey: .tagNamesKey)
        try (first as NSURL).setResourceValue(["Project 2"], forKey: .tagNamesKey)
        try (later as NSURL).setResourceValue(["Project 10"], forKey: .tagNamesKey)
        for group in ["Finder Tags", "Tags"] {
            for output in ["ICON", "COLUMN", "RULE\tname\tASC"] {
                let result = try await readGroup(group, [multi, untagged, later, first], output: output)
                XCTAssertEqual(result.urls, [first, multi, later, untagged])
            }
        }
    }

    func testMissingLiveListColumnAndInvalidIconPositionsCanRecover() async throws {
        let a = try file("a.png"), z = try file("z.png", size: 10)
        let data = try PropertyListSerialization.data(fromPropertyList: [
            "sortColumn": "size", "columns": [["identifier": "size", "visible": true, "ascending": false]]
        ], format: .binary, options: 0)
        for output in ["STORED_LIST", "ICON\tsize"] {
            let provider = FinderFolderOrderProvider({ source in
                source.contains("return my encodePositions") ? "POSITION\n\(a.absoluteString)\t-1\t-1" : output
            }, directoryReader: { _ in [a, z] }, permissionRequester: { true }, settingsReader: { _ in
                FinderStoredViewSettings(records: ["lsvC": data], columnOptions: [:])
            })
            let result = await provider.ordering(for: folder)
            XCTAssertEqual(result.urls, [z, a])
        }
    }

    func testGalleryUsesItsOwnArrangementAndIgnoresInactiveViewGrouping() async throws {
        let a = try file("a.png", size: 1)
        let z = try file("z.png", size: 1000)
        let mappings: [(Int, ImageSortOrder.Field)] = [
            (0, .name), (1, .modificationDate), (2, .creationDate), (4, .addedDate),
            (5, .size), (6, .kind), (7, .tags)
        ]
        for (code, field) in mappings {
            let data = try PropertyListSerialization.data(fromPropertyList: ["arrangeBy": code],
                                                          format: .binary, options: 0)
            let records = ["glvp": data, "GRP0": Data("Size".utf16BigEndianBytes)]
            let settings = FinderStoredViewSettings(records: records, columnOptions: ["ArrangeBy": "logs"])
            XCTAssertEqual(settings.galleryOrder?.field, field)
            let provider = FinderFolderOrderProvider({ _ in "GALLERY" },
                directoryReader: { _ in [a, z] }, permissionRequester: { true }, settingsReader: { _ in
                    FinderStoredViewSettings(records: records, columnOptions: ["ArrangeBy": "logs"])
                })
            let result = await provider.ordering(for: folder)
            XCTAssertEqual(result.urls, ImageSortOrder(field: field, ascending: !field.isDate && field != .size).sorted([a, z]))
        }
        let data = try PropertyListSerialization.data(fromPropertyList: ["arrangeBy": 3], format: .binary, options: 0)
        XCTAssertNil(FinderStoredViewSettings(records: ["glvp": data], columnOptions: [:]).galleryOrder)
    }

    func testLivePositionOutranksBothIconRules() async throws {
        let a = try file("a.png"), z = try file("z.png", size: 100)
        let options = try PropertyListSerialization.data(fromPropertyList: ["arrangeBy": "size"], format: .binary, options: 0)
        let provider = FinderFolderOrderProvider({ source in
            source.contains("return my encodePositions") ?
                "POSITION\n\(z.absoluteString)\t120\t30\n\(a.absoluteString)\t20\t30" : "ICON\tsize"
        }, directoryReader: { _ in [z, a] }, permissionRequester: { true }, settingsReader: { _ in
            FinderStoredViewSettings(records: ["icvp": options], columnOptions: [:])
        })
        let result = await provider.ordering(for: folder)
        XCTAssertEqual(result.urls, [a, z])
    }

    func testDateGroupIsIndependentOfSortColumn() {
        let settings = FinderStoredViewSettings(records: ["GRP0": Data("Date Added".utf16BigEndianBytes)], columnOptions: ["ArrangeBy": "pAdd"])
        XCTAssertEqual(settings.columnOrder, ImageSortOrder(field: .addedDate, ascending: false))
        XCTAssertEqual(settings.dateGroup, .addedDate)
        XCTAssertTrue(settings.supportsGrouping)
    }

    func testDateSectionsKeepTheirOwnOrderAndSortNamesWithinEachSection() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 12, hour: 12)))
        func item(_ name: String, daysAgo: Int) throws -> URL {
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo, to: now))
            return try file(name + ".png", date: date.timeIntervalSince1970)
        }
        let expected = try [
            item("z", daysAgo: 0), item("y", daysAgo: 1),
            item("b2", daysAgo: 8), item("b10", daysAgo: 2),
            item("a", daysAgo: 38), item("c", daysAgo: 9),
            item("aa", daysAgo: 39), item("ab", daysAgo: 41),
            item("ac", daysAgo: 60), item("0", daysAgo: 150)
        ]
        XCTAssertEqual(ImageSortOrder.filename.sorted(expected.reversed(), groupedBy: .modificationDate,
                                                      now: now, calendar: calendar), expected)
        let ascending = ImageSortOrder(field: .modificationDate, ascending: true)
        XCTAssertEqual(ascending.sorted(Array(expected.prefix(6)), groupedBy: .modificationDate,
                                       now: now, calendar: calendar), Array(expected.prefix(6)))
    }

    func testAddedDateColumnResolvesAmbiguousNameWithoutOverridingOtherLiveColumns() async throws {
        let z = try file("z.png", date: 10)
        let a = try file("a.png", date: 20)
        let column: [String: Any] = ["identifier": "dateAdded", "visible": true, "ascending": false]
        for columns: Any in [[column] as Any, ["dateAdded": column] as Any] {
            let data = try PropertyListSerialization.data(fromPropertyList: [
                "columns": columns, "sortColumn": "dateAdded"
            ], format: .binary, options: 0)
            let settings = FinderStoredViewSettings(records: [
                "GRP0": Data("Date Added".utf16BigEndianBytes), "lsvC": data
            ], columnOptions: [:])
            XCTAssertEqual(settings.savedAddedDateOrder, ImageSortOrder(field: .addedDate, ascending: false))
            func read(_ output: String) async -> FolderOrderingResult {
                let provider = FinderFolderOrderProvider({ _ in output }, directoryReader: { _ in [a, z] },
                    permissionRequester: { true }, settingsReader: { _ in
                        FinderStoredViewSettings(records: ["lsvC": data], columnOptions: [:])
                    })
                return await provider.ordering(for: folder)
            }
            let ambiguous = await read("RULE\tname\tASC")
            XCTAssertEqual(ambiguous.status, L10n.text("按 Finder 保存的排列：") + ImageSortOrder(field: .addedDate, ascending: false).title)
            let modified = await read("RULE\tmodificationDate\tASC")
            XCTAssertEqual(modified.urls, [z, a])
        }
    }

    func testUngroupedIconsUseSavedDateAddedWhenLivePositionsAreInvalid() async throws {
        let a = try file("a.jpg")
        let z = try file("z.jpg")
        let options = try PropertyListSerialization.data(fromPropertyList: ["arrangeBy": "dateAdded"],
                                                         format: .binary, options: 0)
        let rule = ImageSortOrder(field: .addedDate, ascending: false)
        let expected = try XCTUnwrap(rule.sorted([a, z]))
        let first = "\(a.absoluteString)\t20\t40"
        func read(_ rows: String) async -> FolderOrderingResult {
            let provider = FinderFolderOrderProvider({ source in
                !rows.isEmpty && source.contains("return my encodePositions") ? "POSITION\n" + rows : "ICON"
            }, directoryReader: { _ in [a, z] }, permissionRequester: { true }, settingsReader: { _ in
                FinderStoredViewSettings(records: ["icvp": options], columnOptions: [:])
            })
            return await provider.ordering(for: folder)
        }
        for rows in ["", first, "\(first)\n\(z.absoluteString)\t-1\t-1", "\(first)\n\(z.absoluteString)\t20\t40"] {
            let result = await read(rows)
            XCTAssertEqual(result.status, L10n.text("按 Finder 保存的排列：") + rule.title)
            XCTAssertEqual(result.urls, expected)
            XCTAssertEqual(result.navigationSnapshot, expected)
        }
        let live = await read("\(expected[1].absoluteString)\t20\t40\n\(expected[0].absoluteString)\t80\t40")
        XCTAssertEqual(live.urls, Array(expected.reversed()))
        XCTAssertEqual(live.navigationSnapshot, live.urls)
    }

    func testGroupedIconsUseSavedItemRuleWhenPositionsAreUnavailable() async throws {
        let z = try file("z.png", date: 10)
        let a = try file("a.png", date: 20)
        let data = try PropertyListSerialization.data(fromPropertyList: ["arrangeBy": "name"],
                                                      format: .binary, options: 0)
        let provider = FinderFolderOrderProvider(
            { _ in "POSITION\n\(z.absoluteString)\t-1\t-1\n\(a.absoluteString)\t-1\t-1" },
            directoryReader: { _ in [z, a] }, permissionRequester: { true },
            settingsReader: { _ in FinderStoredViewSettings(records: [
                "GRP0": Data("Date Added".utf16BigEndianBytes), "icvp": data
            ], columnOptions: [:]) }
        )
        let result = await provider.ordering(for: folder)
        XCTAssertEqual(result.urls, [a, z])
    }

    func testHiddenAddedDateColumnDoesNotOverrideLiveName() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: [
            "sortColumn": "dateAdded", "columns": [["identifier": "dateAdded", "visible": false, "ascending": true]]
        ], format: .binary, options: 0)
        XCTAssertNil(FinderStoredViewSettings(records: ["lsvC": data], columnOptions: [:]).savedAddedDateOrder)
    }

    func testSavedListRuleUsesLiveDirectionAndRecognizesAddedDate() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["sortColumn": "dateAdded"], format: .binary, options: 0)
        let settings = FinderStoredViewSettings(records: ["lsvC": data], columnOptions: [:])
        XCTAssertEqual(settings.listOrder(ascending: false), ImageSortOrder(field: .addedDate, ascending: false))
        XCTAssertEqual(settings.listOrder(ascending: true), ImageSortOrder(field: .addedDate, ascending: true))
        let unknown = FinderStoredViewSettings(records: [:], columnOptions: ["ArrangeBy": "unrecognized"])
        XCTAssertNil(unknown.columnOrder)
    }

    func testViewRecordReaderAndCorruptionHandling() throws {
        var data = Data(repeating: 0, count: 4100)
        func integer(_ value: UInt32, _ offset: Int) {
            data.replaceSubrange(offset..<(offset + 4), with: [UInt8(value >> 24), UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255)])
        }
        integer(1, 0)
        data.replaceSubrange(4..<8, with: Data("Bud1".utf8))
        integer(2048, 8); integer(2048, 12); integer(2048, 16)
        integer(2, 2052) // allocator: two block addresses, padded to 256
        integer(32 | 5, 2060); integer(256 | 10, 2064)
        integer(1, 3084)
        data[3088] = 4
        data.replaceSubrange(3089..<3093, with: Data("DSDB".utf8))
        integer(0, 3093)
        integer(1, 36) // superblock -> node 1
        integer(0, 260); integer(1, 264)
        let filename = Data("photos".utf16BigEndianBytes)
        integer(6, 268)
        data.replaceSubrange(272..<284, with: filename)
        data.replaceSubrange(284..<292, with: Data("GRP0ustr".utf8))
        integer(10, 292)
        data.replaceSubrange(296..<316, with: Data("Date Added".utf16BigEndianBytes))
        let records = try FinderViewRecordReader.read(in: data, filename: "photos")
        XCTAssertEqual(String(data: try XCTUnwrap(records.fields["GRP0"]), encoding: .utf16BigEndian), "Date Added")
        XCTAssertTrue(try FinderViewRecordReader.read(in: data, filename: "other").fields.isEmpty)
        for length in [0, 8, 100, 300, 2100, 3100] {
            XCTAssertThrowsError(try FinderViewRecordReader.read(in: Data(data.prefix(length)), filename: "photos"))
        }
        data.replaceSubrange(284..<292, with: Data("Ilocblob".utf8))
        integer(16, 292)
        integer(390, 296)
        integer(183310, 300)
        let icons = try FinderViewRecordReader.read(in: data, filename: ".").icons
        let settings = FinderStoredViewSettings(records: [:], columnOptions: [:], iconLocations: icons)
        XCTAssertEqual(settings.iconPosition(for: "photos")?.y, 183310)
        integer(1, 40) // An internal node was declared but the root is a leaf.
        XCTAssertThrowsError(try FinderViewRecordReader.read(in: data, filename: "."))
        integer(0, 40)
        integer(UInt32.max, 264)
        XCTAssertThrowsError(try FinderViewRecordReader.read(in: data, filename: "photos"))
    }
}

private extension String {
    var utf16BigEndianBytes: [UInt8] { utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] } }
}
