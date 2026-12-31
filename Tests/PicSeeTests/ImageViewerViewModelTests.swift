import AppKit
import CryptoKit
import AVFoundation
import ImageIO
import SQLite3
import XCTest
@testable import PicSee

final class ImageViewerViewModelTests: XCTestCase {
    private var temporaryDirectory: URL!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PicSeeViewModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
    }

    @MainActor
    func testOverviewUsesFinderOrderAndKeepsNavigationSession() async throws {
        let first = try writePNG(named: "01.png", color: .red)
        let second = try writePNG(named: "02.png", color: .blue)
        let third = try writePNG(named: "03.png", color: .green)
        let movie = temporaryDirectory.appendingPathComponent("04.mov").standardizedFileURL
        try Data().write(to: movie)
        let provider = StubFinderOrderProvider(orderedURLs: [third, movie, first, second])
        let model = ImageViewerViewModel(imageURL: first, finderOrderProvider: provider)
        try await waitUntil { model.canShowFolderOverview && model.image != nil }
        XCTAssertEqual(model.folderOverviewURLs, [third, movie, first, second])
        let session = model.sessionID
        model.selectOverviewImage(third)
        try await waitUntil { model.currentURL == third && !model.isImageLoading }
        XCTAssertEqual(model.sessionID, session)
        XCTAssertEqual(model.nextURL, movie)
        model.selectOverviewImage(first)
        model.selectOverviewImage(second)
        try await waitUntil { model.currentURL == second && !model.isImageLoading }
        XCTAssertEqual(model.folderOverviewURLs, [third, movie, first, second])
        XCTAssertEqual(model.sessionID, session)
        model.selectOverviewImage(temporaryDirectory.appendingPathComponent("missing.png"))
        XCTAssertEqual(model.currentURL, second)
        model.isScreenshotEditing = true
        XCTAssertFalse(model.canShowFolderOverview)
        model.selectOverviewImage(first)
        XCTAssertEqual(model.currentURL, second)
    }

    @MainActor
    func testSharedThumbnailSelectionUsesFilterAndSurvivesOverviewModeChange() async throws {
        let first = try writePNG(named: "01.png", color: .red)
        let second = try writePNG(named: "02.png", color: .blue)
        let third = try writePNG(named: "03.png", color: .green)
        let suite = "PicSee.OverviewSelection.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PhotoRatings(directory: temporaryDirectory.appendingPathComponent("db"))
        try await store.save(5, for: first)
        try await store.save(4, for: third)
        let prefs = ViewerPreferences(defaults: defaults)
        prefs.set(\.ratingsEnabled, to: true)
        let model = ImageViewerViewModel(imageURL: first, ratingStore: store, defaults: defaults)
        defer { model.closeViewer() }
        model.isOverviewWindowVisible = true
        try await waitUntil { model.canShowFolderOverview && !model.readingRatings && model.ratings[third] == 4 }
        model.setRatingFilter(.rated)
        model.selectAllThumbnails()
        XCTAssertEqual(model.overviewSelection.explicit, Set([first, third]))
        XCTAssertFalse(model.overviewSelection.explicit?.contains(second) ?? true)
        model.isOverviewWindowVisible = false
        model.isOverviewSidebarVisible = true
        try await waitUntil { !model.readingRatings }
        XCTAssertEqual(model.overviewSelection.explicit, Set([first, third]))
        model.setRatingFilter(.exact(5))
        XCTAssertEqual(model.overviewSelection.explicit, Set([first]))
        model.setRatingFilter(.all)
        XCTAssertEqual(model.overviewSelection.explicit, Set([first]))
    }

    @MainActor
    func testMoveRefreshKeepsUnmovedFilesAndRecoversCurrentImage() async throws {
        let first = try writePNG(named: "01.png", color: .red)
        let second = try writePNG(named: "02.png", color: .blue)
        let third = try writePNG(named: "03.png", color: .green)
        let model = ImageViewerViewModel(imageURL: first)
        defer { model.closeViewer() }
        try await waitUntil { model.canShowFolderOverview && model.image != nil && !model.readingRatings }
        model.selectAllThumbnails()
        let destination = temporaryDirectory.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: second, to: destination.appendingPathComponent(second.lastPathComponent))
        model.removeMovedOverviewFiles([second])
        XCTAssertEqual(model.currentURL, first)
        XCTAssertEqual(model.folderOverviewURLs, [first, third])
        XCTAssertEqual(model.overviewSelection.explicit, Set([first, third]))
        try FileManager.default.moveItem(at: first, to: destination.appendingPathComponent(first.lastPathComponent))
        model.removeMovedOverviewFiles([first, second])
        try await waitUntil { model.currentURL == third && !model.isImageLoading }
        XCTAssertEqual(model.folderOverviewURLs, [third])
        XCTAssertEqual(model.overviewSelection.explicit, Set([third]))
        try FileManager.default.moveItem(at: third, to: destination.appendingPathComponent(third.lastPathComponent))
        model.removeMovedOverviewFiles([third])
        try await waitUntil { model.isFolderEmpty }
        XCTAssertTrue(model.folderOverviewURLs.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent(first.lastPathComponent).path))
    }

    @MainActor
    func testManagedSortSearchAndNavigationShareVisibleOrder() async throws {
        let a = try writePNG(named: "IMG_01.png", color: .red)
        let b = try writePNG(named: "IMG_02.png", color: .blue)
        let c = try writePNG(named: "Photo.png", color: .green)
        let model = ImageViewerViewModel(imageURL: b, finderOrderProvider: StubFinderOrderProvider(orderedURLs: [b, c, a]))
        defer { model.closeViewer() }
        try await waitUntil { model.canShowFolderOverview && !model.isImageLoading }
        XCTAssertEqual(model.folderOverviewURLs, [b, c, a])
        model.setOverviewOrdering(OverviewOrdering(key: .name))
        XCTAssertEqual(model.folderOverviewURLs, [a, b, c])
        XCTAssertEqual(model.nextURL, c)
        XCTAssertEqual(model.previousURL, a)
        model.navigateToNext()
        try await waitUntil { model.currentURL == c && !model.isImageLoading }
        model.setOverviewSearch("IMG")
        XCTAssertEqual(model.folderOverviewURLs, [a, b])
        XCTAssertEqual(model.currentURL, c) // typing a search does not change preview
        XCTAssertEqual(model.nextURL, a)
        model.navigateToNext()
        try await waitUntil { model.currentURL == a && !model.isImageLoading }
        model.selectAllThumbnails()
        XCTAssertEqual(model.overviewSelection.explicit, Set([a, b]))
        model.setOverviewSearch("")
        model.setOverviewOrdering(OverviewOrdering())
        XCTAssertEqual(model.folderOverviewURLs, [b, c, a])
        XCTAssertEqual(model.nextURL, b)
        XCTAssertEqual(model.overviewSelection.explicit, Set([a, b]))
    }

    @MainActor
    func testDateAddedMenuOrderDrivesOverviewAndNavigation() async throws {
        let old = try writePNG(named: "a.png", color: .red)
        try await Task.sleep(for: .milliseconds(1100))
        let recent = try writePNG(named: "z.png", color: .blue)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: recent.path)
        let model = ImageViewerViewModel(imageURL: old, finderOrderProvider: StubFinderOrderProvider(orderedURLs: [old, recent]))
        defer { model.closeViewer() }
        try await waitUntil { model.canShowFolderOverview && !model.isImageLoading }
        let added = model.overviewOrdering.selecting(.added)
        XCTAssertTrue(added.descending)
        XCTAssertTrue(added.needsBackgroundSort(count: 2))
        model.setOverviewOrdering(added)
        try await waitUntil { model.folderOverviewURLs == [recent, old] }
        XCTAssertEqual(model.previousURL, recent)
        model.navigateToPrevious()
        try await waitUntil { model.currentURL == recent && !model.isImageLoading }
        let ascending = OverviewOrdering(key: .added, descending: false)
        XCTAssertEqual(ascending.selecting(.added), ascending)
        model.setOverviewOrdering(ascending)
        try await waitUntil { model.folderOverviewURLs == [old, recent] }
        XCTAssertEqual(model.previousURL, old)
        model.setOverviewOrdering(added)
        try await waitUntil { model.folderOverviewURLs == [recent, old] }
        model.setOverviewOrdering(added.selecting(.finder))
        XCTAssertEqual(model.folderOverviewURLs, [old, recent])
    }

    @MainActor
    func testSidebarRenameUsesSortedSelectionAndRechecksMissingSource() async throws {
        let a = try writePNG(named: "one.png", color: .red)
        let b = try writePNG(named: "two.png", color: .blue)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: b.path)
        let model = ImageViewerViewModel(imageURL: a, finderOrderProvider: StubFinderOrderProvider(orderedURLs: [a, b]))
        defer { model.closeViewer() }
        try await waitUntil { model.canShowFolderOverview && !model.isImageLoading }
        model.isOverviewSidebarVisible = true
        model.setOverviewOrdering(.init(key: .modified))
        try await waitUntil { model.folderOverviewURLs == [b, a] }
        model.selectAllThumbnails()
        model.renameOverviewFiles(model.overviewActionURLs())
        let request = try XCTUnwrap(model.batchRenameRequest)
        XCTAssertEqual(request.urls, [b, a])
        try FileManager.default.removeItem(at: a)
        model.confirmBatchRename(request, prefix: "Trip")
        try await waitUntil { !model.isManagingOverviewFiles }
        XCTAssertNotNil(model.fileOperationError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
        model.setOverviewOrdering(.init(key: .size))
        model.setOverviewOrdering(.init())
        await Task.yield()
        XCTAssertEqual(model.folderOverviewURLs, [a, b])
    }

    @MainActor
    func testRepeatedOverviewClickDoesNotRestartPendingImage() async throws {
        let first = try writePNG(named: "01.png", color: .red)
        let second = try writePNG(named: "02.png", color: .blue)
        let model = ImageViewerViewModel(imageURL: first)
        try await waitUntil { model.canShowFolderOverview && model.image != nil }
        var starts = 0
        let observer = model.$isImageLoading.sink { if $0 { starts += 1 } }
        defer { observer.cancel() }
        model.selectOverviewImage(second)
        XCTAssertTrue(model.isImageLoading)
        model.selectOverviewImage(second)
        try await waitUntil { model.currentURL == second && !model.isImageLoading }
        XCTAssertEqual(starts, 1)
    }

    func testOverviewIndexUpdatesWhenSnapshotChanges() {
        let folder = URL(fileURLWithPath: "/tmp", isDirectory: true).standardizedFileURL
        let first = folder.appendingPathComponent("first.png")
        let last = folder.appendingPathComponent("last.png")
        let movie = folder.appendingPathComponent("clip.mov")
        let navigator = FolderImageNavigator(currentImageURL: first, snapshot: [first, movie, last])
        XCTAssertEqual(navigator.overview(in: folder).indices[last], 2)
        navigator.removeFromSnapshot(first)
        let updated = navigator.overview(in: folder)
        XCTAssertEqual(updated.urls, [movie, last])
        XCTAssertEqual(updated.indices[last], 1)
        XCTAssertNil(updated.indices[first])
    }

    @MainActor
    func testOverviewFailedImageDoesNotReplaceCurrentImage() async throws {
        let first = try writePNG(named: "01.png", color: .red)
        let bad = temporaryDirectory.appendingPathComponent("02.png").standardizedFileURL
        try Data("not an image".utf8).write(to: bad)
        let model = ImageViewerViewModel(imageURL: first)
        try await waitUntil { model.canShowFolderOverview && model.image != nil }
        XCTAssertTrue(model.folderOverviewURLs.contains(bad))
        model.selectOverviewImage(bad)
        try await waitUntil { !model.isImageLoading }
        XCTAssertEqual(model.currentURL, first)
        XCTAssertNotNil(model.image)
        XCTAssertNotNil(model.fileOperationError)
    }

    @MainActor
    func testOverviewThumbnailIsBoundedAndMaintainsAspectRatio() async throws {
        let url = try writePNG(named: "wide.png", color: .green, size: NSSize(width: 1200, height: 300))
        let worker = FolderThumbnailWorker()
        let result = await worker.thumbnail(for: url)
        let thumbnail = try XCTUnwrap(result)
        XCTAssertLessThanOrEqual(thumbnail.image.width, FolderThumbnailWorker.maximumPixelSize)
        XCTAssertEqual(Double(thumbnail.image.width) / Double(thumbnail.image.height), 4, accuracy: 0.1)
        let limit = FolderThumbnailWorker.pixelLimit(points: 144, scale: 2)
        XCTAssertEqual(limit, 320)
        let lane = FolderThumbnailWorker.worker(for: url)
        let small = await lane.thumbnail(for: url, pixelLimit: limit)
        let preview = try XCTUnwrap(small)
        XCTAssertEqual(preview.image.width, limit)
        XCTAssertEqual(preview.details.dimensions, "1200×300")
        let bytes = try Data(contentsOf: url).count
        XCTAssertEqual(preview.details.fileSize, ByteCountFormatStyle(style: .file, spellsOutZero: false).format(Int64(bytes)))
        XCTAssertTrue(preview.details.text(compact: true).hasPrefix("1200×300\n"))
        XCTAssertTrue(preview.details.text(compact: false).hasPrefix("1200×300 · "))
        XCTAssertLessThan(preview.image.bytesPerRow * preview.image.height,
                          thumbnail.image.bytesPerRow * thumbnail.image.height)
        let reused = await lane.thumbnail(for: url, pixelLimit: 192)
        XCTAssertTrue(preview === reused)
        let upgraded = await lane.thumbnail(for: url, pixelLimit: 448)
        XCTAssertEqual(upgraded?.image.width, 448)
        XCTAssertEqual(upgraded?.details.dimensions, preview.details.dimensions)
        let invalid = await worker.thumbnail(for: temporaryDirectory.appendingPathComponent("missing.png"))
        XCTAssertNil(invalid)
    }

    @MainActor
    func testOverviewUsesOriginalOrientedJPEGDimensions() async throws {
        let png = try writePNG(named: "source.png", color: .blue, size: NSSize(width: 640, height: 320))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(png as CFURL, nil))
        let bitmap = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let url = temporaryDirectory.appendingPathComponent("portrait.jpg")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, bitmap, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let result = await FolderThumbnailWorker().thumbnail(for: url, pixelLimit: 128)
        XCTAssertEqual(result?.details.dimensions, "320×640")
        XCTAssertEqual(result?.image.height, 128)
    }

    @MainActor
    func testMixedFolderSkipsVideoOnlyDuringSlideshow() async throws {
        let first = try writePNG(named: "01.png", color: .red)
        let last = try writePNG(named: "03.png", color: .blue)
        let clip = temporaryDirectory.appendingPathComponent("02.MOV")
        try Data().write(to: clip)
        for ext in ["MP4", "mov", "m4v"] {
            let url = clip.deletingPathExtension().appendingPathExtension(ext)
            XCTAssertTrue(FolderImageNavigator.isBrowsableMedia(url))
            XCTAssertFalse(FolderImageNavigator.isSupportedImage(url))
        }
        XCTAssertFalse(FolderImageNavigator.isBrowsableMedia(clip.appendingPathExtension("avi")))
        let model = ImageViewerViewModel(imageURL: first, readImage: { url in
            XCTAssertFalse(FolderImageNavigator.isSupportedVideo(url))
            return await ImageLoadWorker.load(url)
        }, prefetchImage: { url, _ in
            XCTAssertFalse(FolderImageNavigator.isSupportedVideo(url))
            return nil
        })
        try await waitUntil { model.isNavigationOrderReady && model.image != nil }
        model.startSlideshow()
        model.navigateToNext()
        try await waitUntil { model.currentURL == last.standardizedFileURL }
        model.slideshow.stop()
        model.navigateToPrevious()
        try await waitUntil { model.isVideo && model.errorMessage != nil }
        XCTAssertNil(model.image)
        XCTAssertNil(model.video)
        XCTAssertEqual(model.titleBarText, "02.MOV")
        model.navigateToNext()
        try await waitUntil { model.currentURL == last.standardizedFileURL }
        XCTAssertNotNil(model.image)
        XCTAssertNil(model.errorMessage)
    }

    func testRatingTagsCanBeRemovedIndividually() {
        let filter = RatingFilter.selected([3, 0, 1])
        XCTAssertEqual(filter.tags, [.unrated, .exact(1), .exact(3)])
        let pair = filter.removingTag(.unrated)
        XCTAssertEqual(pair.tags, [.exact(1), .exact(3)])
        XCTAssertEqual(pair.removingTag(.exact(1)), .exact(3))
        XCTAssertEqual(pair.removingTag(.exact(3)), .exact(1))
        for single in [RatingFilter.unrated, .exact(3), .rated, .minimum(2)] {
            XCTAssertEqual(single.tags, [single])
            XCTAssertEqual(single.removingTag(single), .all)
        }
        XCTAssertTrue(RatingFilter.all.tags.isEmpty)
    }

    @MainActor
    func testRatingTagWrappingAndAlignment() {
        let sizes = [70, 58, 58].map { CGSize(width: $0, height: 22) }
        let sidebar = RatingTagLayout().frames(sizes, width: 182)
        XCTAssertEqual(sidebar.map(\.minX), [0, 76, 0])
        XCTAssertEqual(sidebar.map(\.minY), [0, 0, 28])
        let overlay = RatingTagLayout(trailing: true).frames(sizes, width: 182)
        XCTAssertEqual(overlay.map(\.maxX), [118, 182, 182])
        XCTAssertEqual(RatingTagLayout().frames(sizes, width: 400).map(\.minY), [0, 0, 0])
    }

    func testRatingFilterSelections() {
        for mask in 0..<64 {
            let values = (0...5).filter { mask & (1 << $0) != 0 }
            let filter = values.reversed().reduce(RatingFilter.all) { $0.setting($1, selected: true) }
            let cleared = values.isEmpty || values.count == 6
            XCTAssertEqual(filter == .all, cleared)
            XCTAssertEqual((0...5).filter(filter.matches), cleared ? Array(0...5) : values)
            XCTAssertEqual((0...5).filter(filter.isSelected), cleared ? [] : values)
            XCTAssertEqual(values.reduce(filter) { $0.setting($1, selected: false) }, .all)
        }
        XCTAssertEqual(RatingFilter.minimum(3).setting(4, selected: false), .selected([3, 5]))
        XCTAssertEqual(RatingFilter.unrated.setting(2, selected: true), .selected([0, 2]))
        XCTAssertEqual(RatingFilter.selected([0, 2]).setting(2, selected: false), .unrated)
        XCTAssertEqual(RatingFilter.selected([0, 2]).setting(0, selected: false), .exact(2))
        let separator = L10n.languageCode == "zh-Hans" ? "、" : ", "
        XCTAssertEqual(RatingFilter.selected([4, 0, 2]).title,
                       [RatingFilter.unrated, .exact(2), .exact(4)].map(\.title).joined(separator: separator))
    }

    @MainActor
    func testRatingFilterMatrixAcrossOverviewModes() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ViewerPreferences(defaults: defaults)
        let store = PhotoRatings(directory: temporaryDirectory.appendingPathComponent("db"))
        var files: [URL] = []
        for n in 0...5 {
            let url = try writePNG(named: "photo-\(n).png", color: .blue)
            if n > 0 { try await store.save(n, for: url) }
            files.append(url)
        }
        let movie = temporaryDirectory.appendingPathComponent("video.mov").standardizedFileURL
        try await Self.writeMovie(to: movie)
        let unratedMovie = temporaryDirectory.appendingPathComponent("unrated.mov").standardizedFileURL
        try FileManager.default.copyItem(at: movie, to: unratedMovie)
        try await store.save(3, for: movie)
        let order = [files[4], movie, files[0], files[1], files[5], unratedMovie, files[3], files[2]]
        let model = ImageViewerViewModel(imageURL: files[4], finderOrderProvider: StubFinderOrderProvider(orderedURLs: order),
                                         ratingStore: store, defaults: defaults)
        defer { model.closeViewer() }
        try await waitUntil { model.canShowFolderOverview && model.image != nil }
        let cases: [(RatingFilter, [Int])] = [
            (.all, Array(0...7)), (.unrated, [2, 5]), (.rated, [0, 1, 3, 4, 6, 7]),
            (.minimum(2), [0, 1, 4, 6, 7]), (.minimum(3), [0, 1, 4, 6]), (.minimum(4), [0, 4]),
            (.selected([0, 2, 4]), [0, 2, 5, 7]), (.selected([3, 5]), [1, 4, 6]),
            (.selected([0, 1]), [2, 3, 5]), (.selected([1, 2]), [3, 7]),
            (.exact(1), [3]), (.exact(2), [7]), (.exact(3), [1, 6]), (.exact(4), [0]), (.exact(5), [4])
        ]
        for sidebar in [true, false] {
            model.isOverviewSidebarVisible = sidebar
            model.isOverviewWindowVisible = !sidebar
            XCTAssertEqual(model.folderOverviewURLs, order)
            prefs.set(\.ratingsEnabled, to: true)
            try await waitUntil { model.ratingsEnabled && !model.readingRatings }
            for (filter, positions) in cases {
                let expected = positions.map { order[$0] }
                model.setRatingFilter(filter)
                try await waitUntil { !model.isImageLoading }
                XCTAssertEqual(model.folderOverviewURLs, expected, "\(filter), sidebar=\(sidebar)")
                XCTAssertEqual(model.unfilteredCount, order.count)
                let index = try XCTUnwrap(expected.firstIndex(of: model.currentURL))
                XCTAssertEqual(model.nextURL, expected.count == 1 ? nil : expected[(index + 1) % expected.count])
                XCTAssertEqual(model.previousURL, expected.count == 1 ? nil : expected[(index + expected.count - 1) % expected.count])
            }
            model.rate(0, url: files[5])
            try await waitUntil { model.folderOverviewURLs.isEmpty }
            XCTAssertNil(model.nextURL)
            XCTAssertNil(model.previousURL)
            model.rate(5, url: files[5])
            try await waitUntil { model.folderOverviewURLs == [files[5]] }
            prefs.set(\.ratingsEnabled, to: false)
            try await waitUntil { !model.ratingsEnabled }
            XCTAssertEqual(model.folderOverviewURLs, order)
            XCTAssertFalse(model.hasActiveFilter)
        }
    }

    @MainActor
    func testRapidRatingFiltersKeepLastSelection() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ViewerPreferencesSnapshot.ratingsKey)
        let store = PhotoRatings(directory: temporaryDirectory.appendingPathComponent("db"))
        let a = try writePNG(named: "a.png", color: .red)
        let b = try writePNG(named: "b.png", color: .blue)
        try await store.save(3, for: a)
        try await store.save(5, for: b)
        let model = ImageViewerViewModel(imageURL: a, ratingStore: store, defaults: defaults)
        defer { model.closeViewer() }
        model.isOverviewSidebarVisible = true
        try await waitUntil { model.canShowFolderOverview && model.image != nil && !model.readingRatings }
        model.setRatingFilter(.exact(5))
        model.setRatingFilter(.exact(3))
        try await waitUntil { !model.isImageLoading }
        XCTAssertEqual(model.folderOverviewURLs, [a])
        XCTAssertEqual(model.currentURL, a)
        model.setRatingFilter(.exact(5))
        model.setRatingFilter(.unrated)
        try await waitUntil { !model.isImageLoading }
        XCTAssertTrue(model.folderOverviewURLs.isEmpty)
        XCTAssertEqual(model.currentURL, a)
    }

    @MainActor
    func testMixedPhotoAndVideoStarFilterPreservesPlayback() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ViewerPreferences(defaults: defaults)
        let photo = try writePNG(named: "01.png", color: .red)
        let clip = temporaryDirectory.appendingPathComponent("02.mov").standardizedFileURL
        try await Self.writeMovie(to: clip, portrait: true)
        let original = try Data(contentsOf: clip)
        let poster = await FolderThumbnailWorker().thumbnail(for: clip, pixelLimit: 64)
        let frame = try XCTUnwrap(poster?.image)
        XCTAssertGreaterThan(frame.height, frame.width)
        XCTAssertLessThanOrEqual(frame.height, 64)

        let store = PhotoRatings(directory: temporaryDirectory.appendingPathComponent("db"))
        let model = ImageViewerViewModel(imageURL: photo, ratingStore: store, defaults: defaults)
        defer { model.closeViewer() }
        model.isOverviewSidebarVisible = true
        try await waitUntil { model.image != nil && model.isNavigationOrderReady }
        XCTAssertEqual(model.folderOverviewURLs, [photo, clip])
        XCTAssertEqual(model.unfilteredCount, 2)
        model.selectOverviewImage(clip)
        try await waitUntil { model.video?.player.timeControlStatus == .playing }
        let originalPlayback = try XCTUnwrap(model.video)
        XCTAssertFalse(model.canRate)
        prefs.set(\.ratingsEnabled, to: true)
        try await waitUntil { model.ratingsEnabled && !model.readingRatings }
        XCTAssertEqual(model.folderOverviewURLs, [photo, clip])
        XCTAssertEqual(model.unfilteredCount, 2)
        XCTAssertTrue(model.video === originalPlayback)
        model.rate(3, url: photo)
        let playback = try XCTUnwrap(model.video)
        XCTAssertTrue(model.canRate)
        model.rate(5, url: clip)
        try await waitUntil { model.ratings[clip] == 5 && model.ratings[photo] == 3 }
        model.selectOverviewImage(clip)
        model.setRatingFilter(.minimum(3))
        XCTAssertEqual(model.folderOverviewURLs, [photo, clip])
        XCTAssertEqual(model.nextURL, photo)
        model.setRatingFilter(.exact(5))
        XCTAssertEqual(model.folderOverviewURLs, [clip])
        XCTAssertNil(model.nextURL)
        XCTAssertTrue(model.video === playback)
        XCTAssertEqual(playback.player.timeControlStatus, .playing)
        XCTAssertEqual(try Data(contentsOf: clip), original)
        model.isOverviewSidebarVisible = false
        model.isOverviewWindowVisible = true
        try await waitUntil { !model.readingRatings }
        XCTAssertEqual(model.folderOverviewURLs, [clip])
        model.setRatingFilter(.exact(3))
        try await waitUntil { model.currentURL == photo }
        XCTAssertNil(playback.player.currentItem)
        XCTAssertEqual(model.folderOverviewURLs, [photo])
        model.setRatingFilter(.minimum(3))
        XCTAssertEqual(model.folderOverviewURLs, [photo, clip])
        model.navigateToNext()
        try await waitUntil { model.video != nil }
        let current = try XCTUnwrap(model.video)
        prefs.set(\.ratingsEnabled, to: false)
        try await waitUntil { !model.ratingsEnabled }
        XCTAssertFalse(model.canRate)
        XCTAssertTrue(model.video === current)
        XCTAssertEqual(model.folderOverviewURLs, [photo, clip])
        XCTAssertEqual(model.unfilteredCount, 2)
        XCTAssertFalse(model.hasActiveFilter)
        let saved = try await store.read([clip])
        XCTAssertEqual(saved[clip], 5)
    }

    @MainActor
    func testMoviePlaybackRespectsFixedWindowAndStopsOnNavigationAndClose() async throws {
        let defaults = UserDefaults.standard
        let keys = ["PicSee.FixedWindowFrameEnabled", "PicSee.FixedWindowFrame", WindowFramePreference.defaultsKey]
        let originals = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, originals) { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        defaults.set(true, forKey: "PicSee.FixedWindowFrameEnabled")
        ViewerPreferences.shared.reload()
        let first = try writePNG(named: "01.png", color: .red)
        let clip = temporaryDirectory.appendingPathComponent("02.mov")
        try await Self.writeMovie(to: clip)
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(), loadingMode: .immediate)
        manager.openViewer(for: first, presentsWindow: false)
        let window = try XCTUnwrap(manager.currentWindow)
        defer { if manager.hasOpenViewer { window.close() } }
        let model = try XCTUnwrap(manager.currentViewModel)
        let frame = window.frame
        model.navigateToNext()
        let playback = try XCTUnwrap(model.video)
        try await waitUntil { playback.player.timeControlStatus == .playing }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(window.frame, frame)
        playback.togglePause()
        XCTAssertEqual(playback.player.timeControlStatus, .paused)
        playback.togglePause()
        try await waitUntil { playback.player.timeControlStatus == .playing }
        model.navigateToPrevious()
        XCTAssertNil(playback.player.currentItem)
        XCTAssertNotNil(model.image)
        model.navigateToNext()
        let second = try XCTUnwrap(model.video)
        window.close()
        XCTAssertNil(second.player.currentItem)
    }

    @MainActor
    func testMovieRestoresManualFrameWhenPresentationSizeArrives() async throws {
        let movie = temporaryDirectory.appendingPathComponent("restore.mov")
        try await Self.writeMovie(to: movie)
        let frame = CGRect(x: 150, y: 110, width: 670, height: 435)
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate)
        defer { manager.currentWindow?.close() }
        let ready = expectation(description: "Video restored")
        manager.restoreUpdateViewer(.init(url: movie, frame: frame, zoom: 1, pan: .zero, rotation: 0,
            fullScreen: false, desktopFullScreen: false, minimized: false)) { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 4)
        let item = try XCTUnwrap(manager.currentViewModel?.video?.player.currentItem)
        try await waitUntil { item.presentationSize.width > 0 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(manager.currentWindow?.frame, frame)
    }

    @MainActor
    func testMovieResizesNarrowViewerAndReturnsToImageSize() async throws {
        let defaults = UserDefaults.standard
        let settings: [String: Any] = [
            AutomaticWindowSizePreference.defaultsKey: true,
            ViewerTitleBarPreference.defaultsKey: false,
            WindowFollowsZoomPreference.defaultsKey: false,
            "PicSee.FixedWindowFrameEnabled": false
        ]
        let originals = (Array(settings.keys) + [WindowFramePreference.defaultsKey]).map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in originals { defaults.set(value, forKey: key) }
            ViewerPreferences.shared.reload()
        }
        for (key, value) in settings { defaults.set(value, forKey: key) }
        ViewerPreferences.shared.reload()
        let first = try writePNG(named: "01.png", color: .red)
        try await Self.writeMovie(to: temporaryDirectory.appendingPathComponent("02.mov"))
        try await Self.writeMovie(to: temporaryDirectory.appendingPathComponent("03.mov"), portrait: true)
        for automatic in [true, false] {
            defaults.set(automatic, forKey: AutomaticWindowSizePreference.defaultsKey)
            ViewerPreferences.shared.reload()
            let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                loadingMode: .immediate, screenGeometryOverride: (NSRect(x: 0, y: 0, width: 1440, height: 900), 2))
            manager.openViewer(for: first, presentsWindow: false)
            let window = try XCTUnwrap(manager.currentWindow)
            defer { window.close() }
            let model = try XCTUnwrap(manager.currentViewModel)
            try await Task.sleep(for: .milliseconds(100))
            let originalSize = window.frame.size
            window.setContentSize(NSSize(width: 320, height: 800))
            window.setFrameOrigin(NSPoint(x: 200, y: 50))
            let narrow = window.frame
            model.navigateToNext()
            try await waitUntil { window.frame.size == NSSize(width: 960, height: 480) }
            model.navigateToNext()
            try await waitUntil { window.frame.size == NSSize(width: 400, height: 800) }
            model.navigateToPrevious()
            model.navigateToPrevious()
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertEqual(model.currentURL, first.standardizedFileURL)
            if automatic { XCTAssertEqual(window.frame.size, originalSize) }
            else { XCTAssertEqual(window.frame, narrow) }
        }
    }

    private static func writeMovie(to url: URL, portrait: Bool = false) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 128, AVVideoHeightKey: 64
        ])
        if portrait { input.transform = CGAffineTransform(rotationAngle: .pi / 2) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 128, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
        XCTAssertTrue(adaptor.append(try XCTUnwrap(buffer), withPresentationTime: .zero))
        writer.endSession(atSourceTime: CMTime(seconds: 10, preferredTimescale: 600))
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }

    @MainActor
    func testLoadsValidImageAndBuildsNavigator() throws {
        let first = try writePNG(named: "001.png", color: .red)
        let second = try writePNG(named: "002.png", color: .blue)

        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: first)

        XCTAssertEqual(viewModel.currentURL, first.standardizedFileURL)
        XCTAssertNotNil(viewModel.image)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.currentFilename, "001.png")
        XCTAssertEqual(viewModel.nextURL, second.standardizedFileURL)
    }

    @MainActor
    func testFinderOrderDeterminesPreviousAndNextImages() async throws {
        let first = try writePNG(named: "001.png", color: .red)
        let second = try writePNG(named: "002.png", color: .blue)
        let third = try writePNG(named: "003.png", color: .green)
        let provider = StubFinderOrderProvider(orderedURLs: [third, first, second])

        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: first, finderOrderProvider: provider)
        try await waitUntil { viewModel.previousURL == third.standardizedFileURL }

        XCTAssertEqual(viewModel.previousURL, third.standardizedFileURL)
        XCTAssertEqual(viewModel.nextURL, second.standardizedFileURL)
        XCTAssertEqual(provider.requestedFolders, [temporaryDirectory.standardizedFileURL])
    }

    @MainActor
    func testInitializationDoesNotWaitForSlowFinderOrderLookup() throws {
        let first = try writePNG(named: "001.png", color: .red)
        let provider = SlowFinderOrderProvider(delay: 0.3)
        let start = ContinuousClock.now

        _ = ImageViewerViewModel(loadingMode: .immediate, imageURL: first, finderOrderProvider: provider)

        XCTAssertLessThan(start.duration(to: .now), .milliseconds(100))
    }

    @MainActor
    func testNavigationRemainsUnavailableUntilFinderOrderLookupFinishes() async throws {
        let first = try writePNG(named: "001.png", color: .red)
        let second = try writePNG(named: "002.png", color: .blue)
        let provider = SlowFinderOrderProvider(delay: 0.2)

        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: first, finderOrderProvider: provider)

        XCTAssertNil(viewModel.nextURL)
        try await waitUntil { viewModel.isNavigationOrderReady }
        XCTAssertEqual(viewModel.nextURL, second.standardizedFileURL)
    }

    @MainActor
    func testNavigationRequestedBeforeFinderOrderLookupIsAppliedWhenReady() async throws {
        let first = try writePNG(named: "001.png", color: .red)
        let second = try writePNG(named: "002.png", color: .blue)
        let provider = SlowFinderOrderProvider(delay: 0.2)
        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: first, finderOrderProvider: provider)

        viewModel.navigateToNext()
        XCTAssertEqual(viewModel.currentURL, first.standardizedFileURL)

        try await waitUntil { viewModel.isNavigationOrderReady }
        XCTAssertEqual(viewModel.currentURL, second.standardizedFileURL)
    }

    @MainActor
    func testLateFinderOrderDoesNotReplaceFallbackAfterUserNavigates() async throws {
        let first = try writePNG(named: "001.png", color: .red)
        let second = try writePNG(named: "002.png", color: .blue)
        let third = try writePNG(named: "003.png", color: .green)
        let provider = DelayedImmediateOrderProvider(
            delay: 0.2,
            orderedURLs: [first, third, second]
        )
        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: first, finderOrderProvider: provider)

        viewModel.navigateToNext()
        XCTAssertEqual(viewModel.currentURL, second.standardizedFileURL)

        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(viewModel.currentURL, second.standardizedFileURL)
        XCTAssertEqual(viewModel.nextURL, third.standardizedFileURL)
    }

    @MainActor
    func testProductionProviderQueuesEarlyNavigationUntilRuleIsReady() async throws {
        let first = try writePNG(named: "001.png", color: .red)
        _ = try writePNG(named: "002.png", color: .blue)
        let third = try writePNG(named: "003.png", color: .green)
        let provider = FinderFolderOrderProvider(
            { _ in
                Thread.sleep(forTimeInterval: 0.1)
                return "RULE\tname\tDESC"
            }, permissionRequester: { true },
            settingsReader: { _ in FinderStoredViewSettings(records: [:], columnOptions: [:]) }
        )
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: first, finderOrderProvider: provider)
        XCTAssertFalse(model.isNavigationOrderReady)
        model.navigateToNext()
        XCTAssertEqual(model.currentURL, first)
        try await waitUntil { model.isNavigationOrderReady }
        XCTAssertEqual(model.currentURL, third)
    }

    @MainActor
    func testMissingFinderWindowUsesNaturalOrderForQueuedNavigation() async throws {
        let first = try writePNG(named: "1.png", color: .red)
        let last = try writePNG(named: "10.png", color: .green)
        let second = try writePNG(named: "2.png", color: .blue)
        let provider = FinderFolderOrderProvider(
            { _ in "NO_MATCHING_WINDOW" }, permissionRequester: { true }
        )
        let model = ImageViewerViewModel(loadingMode: .background, imageURL: first, finderOrderProvider: provider)
        model.navigateToNext()
        try await waitUntil { model.isNavigationOrderReady && !model.isImageLoading }
        XCTAssertEqual(model.currentURL, second)
        XCTAssertEqual(model.previousURL, first)
        XCTAssertEqual(model.nextURL, last)
    }

    @MainActor
    func testReopeningCurrentImageRefreshesOrderAndQueuesNavigation() async throws {
        let first = try writePNG(named: "001.png", color: .red)
        let second = try writePNG(named: "002.png", color: .blue)
        let third = try writePNG(named: "003.png", color: .green)
        let provider = StubFinderOrderProvider(orderedURLs: [first, second, third])
        let model = ImageViewerViewModel(imageURL: first, finderOrderProvider: provider)
        try await waitUntil { model.image != nil && model.nextURL == second }
        let session = model.sessionID
        let original = model.image
        model.zoomScale = 3
        provider.orderedURLs = [first, third, second]
        XCTAssertTrue(model.openImage(first))
        XCTAssertFalse(model.isNavigationOrderReady)
        XCTAssertEqual(model.sessionID, session)
        XCTAssertTrue(model.image === original)
        XCTAssertEqual(model.zoomScale, 3)
        model.navigateToNext()
        try await waitUntil { model.isNavigationOrderReady && !model.isImageLoading }
        XCTAssertEqual(model.currentURL, third)
        XCTAssertEqual(provider.requestedFolders.count, 2)
    }

    @MainActor
    func testReopeningViewerReadsCurrentFinderOrderAgain() async throws {
        let first = try writePNG(named: "001.png", color: .red)
        let second = try writePNG(named: "002.png", color: .blue)
        let third = try writePNG(named: "003.png", color: .green)
        let provider = StubFinderOrderProvider(orderedURLs: [first, third, second])
        let original = ImageViewerViewModel(loadingMode: .immediate, imageURL: first, finderOrderProvider: provider)
        try await waitUntil { original.isNavigationOrderReady }
        XCTAssertEqual(original.nextURL, third)
        provider.orderedURLs = [first, second, third]
        let reopened = ImageViewerViewModel(loadingMode: .immediate, imageURL: first, finderOrderProvider: provider)
        try await waitUntil { reopened.isNavigationOrderReady }
        XCTAssertEqual(reopened.nextURL, second)
        XCTAssertEqual(provider.requestedFolders.count, 2)
    }

    @MainActor
    func testFinderOrderIsReadOnlyOnceAndRemainsStableForSession() async throws {
        let first = try writePNG(named: "001.png", color: .red)
        let second = try writePNG(named: "002.png", color: .blue)
        let third = try writePNG(named: "003.png", color: .green)
        let provider = StubFinderOrderProvider(orderedURLs: [first, third, second])
        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: first, finderOrderProvider: provider)
        try await waitUntil { viewModel.nextURL == third.standardizedFileURL }

        provider.orderedURLs = [first, second, third]
        viewModel.navigateToNext()

        XCTAssertEqual(viewModel.currentURL, third.standardizedFileURL)
        XCTAssertEqual(viewModel.nextURL, second.standardizedFileURL)
        XCTAssertEqual(provider.requestedFolders.count, 1)
    }

    @MainActor
    func testNavigationSkipsImageDeletedAfterSnapshotWasCreated() async throws {
        let first = try writePNG(named: "001.png", color: .red)
        let deleted = try writePNG(named: "002.png", color: .blue)
        let third = try writePNG(named: "003.png", color: .green)
        let provider = StubFinderOrderProvider(orderedURLs: [first, deleted, third])
        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: first, finderOrderProvider: provider)
        try await waitUntil { viewModel.nextURL == deleted.standardizedFileURL }
        try FileManager.default.removeItem(at: deleted)

        viewModel.navigateToNext()

        XCTAssertEqual(viewModel.currentURL, third.standardizedFileURL)
        XCTAssertNotNil(viewModel.image)
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testExistingInvalidImageKeepsItsSnapshotPositionForFurtherNavigation() async throws {
        let first = try writePNG(named: "001.png", color: .red)
        let invalid = temporaryDirectory.appendingPathComponent("002.png")
        try Data("not an image".utf8).write(to: invalid)
        let third = try writePNG(named: "003.png", color: .green)
        let provider = StubFinderOrderProvider(orderedURLs: [first, invalid, third])
        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: first, finderOrderProvider: provider)
        try await waitUntil { viewModel.nextURL == invalid.standardizedFileURL }

        viewModel.navigateToNext()

        XCTAssertEqual(viewModel.currentURL, invalid.standardizedFileURL)
        XCTAssertNil(viewModel.image)
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.nextURL, third.standardizedFileURL)
    }

    @MainActor
    func testInvalidImageShowsErrorState() throws {
        let invalid = temporaryDirectory.appendingPathComponent("broken.jpg")
        try Data("not an image".utf8).write(to: invalid)

        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: invalid)

        XCTAssertNil(viewModel.image)
        XCTAssertEqual(viewModel.currentURL, invalid.standardizedFileURL)
        XCTAssertEqual(viewModel.currentFilename, "broken.jpg")
        XCTAssertNotNil(viewModel.errorMessage)
    }

    @MainActor
    func testNavigateNextResetsZoomAndPan() throws {
        let first = try writePNG(named: "001.png", color: .red)
        let second = try writePNG(named: "002.png", color: .blue)

        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: first)
        viewModel.zoomScale = 3
        viewModel.panOffset = CGSize(width: 40, height: 50)
        viewModel.rotateRight()

        viewModel.navigate(to: second)

        XCTAssertEqual(viewModel.currentURL, second.standardizedFileURL)
        XCTAssertEqual(viewModel.zoomScale, 1)
        XCTAssertEqual(viewModel.panOffset, .zero)
        XCTAssertEqual(viewModel.rotationDegrees, 0)
        XCTAssertNotNil(viewModel.image)
    }

    @MainActor
    func testShowActualSizeSelectsPixelModeWithoutChangingSavedDefault() throws {
        let imageURL = try writePNG(named: "001.png", color: .red)
        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: imageURL)
        viewModel.zoomScale = 1
        viewModel.displayScale = 0.5
        viewModel.panOffset = CGSize(width: 20, height: 30)
        let savedDefault = ImageDisplayPreference.mode()
        let requestID = viewModel.defaultDisplayRequestID

        viewModel.showActualSize()

        XCTAssertEqual(viewModel.displayMode, .actualSize)
        XCTAssertEqual(viewModel.zoomScale, 1, accuracy: 0.001)
        XCTAssertEqual(viewModel.panOffset, .zero)
        XCTAssertEqual(viewModel.defaultDisplayRequestID, requestID + 1)
        XCTAssertEqual(ImageDisplayPreference.mode(), savedDefault)
    }

    @MainActor
    func testFitToWindowResetsZoomAndPan() throws {
        let imageURL = try writePNG(named: "001.png", color: .red)
        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: imageURL)
        viewModel.zoomScale = 2
        viewModel.panOffset = CGSize(width: 20, height: 30)

        viewModel.fitToWindow()

        XCTAssertEqual(viewModel.zoomScale, 1)
        XCTAssertEqual(viewModel.panOffset, .zero)
    }

    @MainActor
    func testZoomButtonsCreateFixedStepZoomRequests() throws {
        let imageURL = try writePNG(named: "001.png", color: .red)
        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: imageURL)

        viewModel.zoomIn()
        let zoomInRequest = try XCTUnwrap(viewModel.zoomRequest)
        XCTAssertEqual(zoomInRequest.multiplier, 1.25, accuracy: 0.001)

        viewModel.zoomOut()
        let zoomOutRequest = try XCTUnwrap(viewModel.zoomRequest)
        XCTAssertEqual(zoomOutRequest.multiplier, 0.8, accuracy: 0.001)
        XCTAssertNotEqual(zoomInRequest.id, zoomOutRequest.id)

        viewModel.clearZoomRequest(id: zoomOutRequest.id)
        XCTAssertNil(viewModel.zoomRequest)
    }

    @MainActor
    func testRotationWrapsInNinetyDegreeStepsAndResetsPan() throws {
        let imageURL = try writePNG(named: "001.png", color: .red)
        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: imageURL)
        viewModel.panOffset = CGSize(width: 20, height: 30)

        viewModel.rotateLeft()
        XCTAssertEqual(viewModel.rotationDegrees, 90)
        XCTAssertEqual(viewModel.panOffset, .zero)

        viewModel.rotateRight()
        XCTAssertEqual(viewModel.rotationDegrees, 0)

        viewModel.rotateRight()
        XCTAssertEqual(viewModel.rotationDegrees, 270)
    }

    @MainActor
    func testImagePixelSizeTextUsesLoadedImageDimensions() throws {
        let imageURL = try writePNG(named: "001.png", color: .red, size: NSSize(width: 12, height: 34))

        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: imageURL)

        XCTAssertEqual(viewModel.imagePixelSizeText, "12 × 34 px")
    }

    @MainActor
    func testImageMetadataTextIncludesFilenameFileSizeAndPixelDimensions() throws {
        let imageURL = try writePNG(named: "sample image.png", color: .red, size: NSSize(width: 12, height: 34))
        let expectedFileSize = ByteCountFormatStyle(style: .file, spellsOutZero: false, locale: L10n.locale)
            .format(Int64(try Data(contentsOf: imageURL).count))

        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: imageURL)

        XCTAssertEqual(viewModel.imageMetadataText, "sample image.png | \(expectedFileSize) | 12 × 34 px")
    }

    @MainActor
    func testTitleBarTextIncludesFileMetadataAndZoomPercentage() throws {
        let imageURL = try writePNG(named: "sample image.png", color: .red, size: NSSize(width: 12, height: 34))
        let expectedFileSize = ByteCountFormatStyle(style: .file, spellsOutZero: false, locale: L10n.locale)
            .format(Int64(try Data(contentsOf: imageURL).count))
        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: imageURL)
        viewModel.displayScale = 1.25

        XCTAssertEqual(viewModel.titleBarText, "sample image.png | \(expectedFileSize) | 12 × 34 px | 125%")
    }

    @MainActor
    func testWindowResizeTruncatesOnlyFilenameAndRestoresFullTitle() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let key = ViewerTitleBarPreference.defaultsKey
        let previousValue = defaults.object(forKey: key)
        let previousFrame = defaults.object(forKey: WindowFramePreference.defaultsKey)
        defaults.set(true, forKey: key)
        ViewerPreferences.shared.reload()
        defer {
            defaults.set(previousValue, forKey: key)
            defaults.set(previousFrame, forKey: WindowFramePreference.defaultsKey)
            ViewerPreferences.shared.reload()
        }

        let filename = "产品图_" + String(repeating: "W产品", count: 15) + "_2222.png"
        let url = try writePNG(named: filename, color: .red, size: NSSize(width: 12, height: 34))
        let manager = WindowManager(finderOrderProvider: FilenameFolderOrderProvider(), loadingMode: .immediate)
        manager.openViewer(for: url, presentsWindow: false)
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        let viewModel = try XCTUnwrap(manager.currentViewModel)
        let fileSize = try XCTUnwrap(viewModel.fileSizeText)
        let details = " | \(fileSize) | 12 × 34 px | \(viewModel.zoomPercentageText)"
        let fullTitle = filename + details
        var frame = window.frame
        frame.size.width = 320
        window.setFrame(frame, display: false)

        XCTAssertTrue(window.title.hasPrefix("产"), window.title)
        XCTAssertTrue(window.title.contains("…"))
        XCTAssertTrue(window.title.hasSuffix(".png" + details))
        XCTAssertLessThanOrEqual(NSWindow.minFrameWidth(withTitle: window.title, styleMask: window.styleMask),
                                 window.frame.width)

        frame.size.width = ceil(NSWindow.minFrameWidth(withTitle: fullTitle, styleMask: window.styleMask))
        window.setFrame(frame, display: false)

        XCTAssertEqual(window.title, fullTitle)
    }

    func testImageParametersTextIncludesCameraExposureApertureAndLensMetadata() throws {
        let metadata = try XCTUnwrap(ImageParameterMetadata(properties: [
            kCGImagePropertyPixelWidth: 2448,
            kCGImagePropertyPixelHeight: 3264,
            kCGImagePropertyDPIWidth: 72,
            kCGImagePropertyDPIHeight: 72,
            kCGImagePropertyProfileName: "sRGB IEC61966-2.1",
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Fujifilm",
                kCGImagePropertyTIFFModel: "X100V"
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2016:07:25 15:27:00",
                kCGImagePropertyExifExposureTime: 0.008,
                kCGImagePropertyExifFNumber: 2.8,
                kCGImagePropertyExifISOSpeedRatings: [400],
                kCGImagePropertyExifFocalLength: 23,
                kCGImagePropertyExifLensModel: "23mm F2",
                kCGImagePropertyExifFlash: 0
            ]
        ]))
        let text = metadata.displayText

        XCTAssertTrue(text.contains(L10n.text("创建时间") + ": " + (L10n.languageCode == "en" ? "2016-07-25 15:27" : "2016年07月25日 15:27")))
        XCTAssertTrue(text.contains(L10n.text("像素尺寸") + ": " + "2448 × 3264 px"))
        XCTAssertTrue(text.contains(L10n.text("像素密度") + ": " + "72 PPI"))
        XCTAssertTrue(text.contains(L10n.text("色彩空间") + ": " + "sRGB IEC61966-2.1"))
        XCTAssertTrue(text.contains(L10n.text("相机") + ": " + "Fujifilm X100V"))
        XCTAssertTrue(text.contains(L10n.text("镜头") + ": " + "23mm F2"))
        XCTAssertTrue(text.contains(L10n.text("快门") + ": " + "1/125 s"))
        XCTAssertTrue(text.contains(L10n.text("光圈") + ": " + "f/2.8"))
        XCTAssertTrue(text.contains("ISO: 400"))
        XCTAssertTrue(text.contains(L10n.text("焦距") + ": " + "23 mm"))
        XCTAssertTrue(text.contains(L10n.text("闪光灯") + ": " + L10n.text("否")))
    }

    @MainActor
    func testImageParameterMetadataReturnsNilWithoutAnyProperties() throws {
        XCTAssertNil(ImageParameterMetadata(properties: [:]))
    }

    func testImageParametersHideMissingDPIAndKeepPixelDimensions() throws {
        let metadata = try XCTUnwrap(ImageParameterMetadata(properties: [
            kCGImagePropertyPixelWidth: 5184,
            kCGImagePropertyPixelHeight: 3888
        ]))
        XCTAssertEqual(metadata.size, "5184 × 3888 px")
        XCTAssertNil(metadata.resolution)
        XCTAssertFalse(metadata.displayRows.contains { $0.label == L10n.text("像素密度") })
    }

    func testImagePixelDensityShowsUnitsAndPreservesUnequalAxes() throws {
        for (width, height, expected) in [(300.0, 300.0, "300 PPI"), (300.0, 200.0, "300 × 200 PPI")] {
            let metadata = try XCTUnwrap(ImageParameterMetadata(properties: [
                kCGImagePropertyDPIWidth: width, kCGImagePropertyDPIHeight: height
            ]))
            XCTAssertEqual(metadata.resolution, expected)
        }
        for value in [Double.zero, -1, .nan, .infinity] {
            let metadata = try XCTUnwrap(ImageParameterMetadata(properties: [
                kCGImagePropertyPixelWidth: 3000, kCGImagePropertyPixelHeight: 2000,
                kCGImagePropertyDPIWidth: value, kCGImagePropertyDPIHeight: 300
            ]))
            XCTAssertNil(metadata.resolution)
        }
    }

    @MainActor
    func testImageParametersTextFallsBackToFileCreationDateWhenMetadataDateIsMissing() throws {
        let imageURL = try writePNG(named: "fallback.png", color: .red)
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone.current
        components.year = 2016
        components.month = 7
        components.day = 25
        components.hour = 15
        components.minute = 30
        components.second = 0
        let creationDate = try XCTUnwrap(components.date)
        try FileManager.default.setAttributes([.creationDate: creationDate], ofItemAtPath: imageURL.path)

        let viewModel = ImageViewerViewModel(loadingMode: .immediate, imageURL: imageURL)

        XCTAssertTrue(viewModel.imageParametersText?.contains(L10n.text("创建时间") + ": " + (L10n.languageCode == "en" ? "2016-07-25 15:30" : "2016年07月25日 15:30")) ?? false)
    }

    @MainActor
    func testPhotoRatingLeavesImageBytesAndOtherAttributesIntact() async throws {
        let url = try writePNG(named: "photo.png", color: .blue)
        let original = try Data(contentsOf: url)
        var before = stat()
        XCTAssertEqual(stat(url.path, &before), 0)
        let store = PhotoRatings(directory: temporaryDirectory)
        for stars in [3, 5, 0] {
            try await store.save(stars, for: url)
            let bytes = try Data(contentsOf: url)
            XCTAssertEqual(bytes, original)
            XCTAssertEqual(Insecure.MD5.hash(data: bytes), Insecure.MD5.hash(data: original))
            var after = stat()
            XCTAssertEqual(stat(url.path, &after), 0)
            XCTAssertEqual(before.st_mtimespec.tv_sec, after.st_mtimespec.tv_sec)
            XCTAssertEqual(before.st_mtimespec.tv_nsec, after.st_mtimespec.tv_nsec)
            XCTAssertEqual(before.st_ctimespec.tv_sec, after.st_ctimespec.tv_sec)
            XCTAssertEqual(before.st_ctimespec.tv_nsec, after.st_ctimespec.tv_nsec)
            XCTAssertEqual(before.st_birthtimespec.tv_sec, after.st_birthtimespec.tv_sec)
            XCTAssertEqual(before.st_birthtimespec.tv_nsec, after.st_birthtimespec.tv_nsec)
            let reopened = PhotoRatings(directory: temporaryDirectory)
            let values = try await reopened.read([url])
            XCTAssertEqual(values[url], stars)
        }
    }

    @MainActor
    func testPhotoRatingFollowsFileAndFolderRenameAndMove() async throws {
        let url = try writePNG(named: "source.png", color: .blue)
        let store = PhotoRatings(directory: temporaryDirectory)
        try await store.save(4, for: url)
        let folder = temporaryDirectory.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let renamed = temporaryDirectory.appendingPathComponent("renamed.png")
        let moved = folder.appendingPathComponent("renamed.png")
        let newFolder = temporaryDirectory.appendingPathComponent("new", isDirectory: true)
        let final = newFolder.appendingPathComponent("renamed.png")
        for (old, new, photo) in [(url, renamed, renamed), (renamed, moved, moved), (folder, newFolder, final)] {
            try FileManager.default.moveItem(at: old, to: new)
            let reopened = PhotoRatings(directory: temporaryDirectory)
            let values = try await reopened.read([photo])
            XCTAssertEqual(values[photo], 4)
        }
        let replaced = try writePNG(named: "source.png", color: .red)
        let replacement = try await store.read([replaced])
        XCTAssertEqual(replacement[replaced], 0)
    }

    @MainActor
    func testGlobalRatedPathsRecoverOnlyWhenBrowsedAndRejectReplacement() async throws {
        let original = try writePNG(named: "source.png", color: .blue)
        let store = PhotoRatings(directory: temporaryDirectory.appendingPathComponent("db"))
        try await store.save(4, for: original)
        var global = try await store.allRated()
        XCTAssertEqual(global, [original: 4])
        let renamed = temporaryDirectory.appendingPathComponent("renamed.png").standardizedFileURL
        try FileManager.default.moveItem(at: original, to: renamed)
        _ = try writePNG(named: "source.png", color: .red)
        global = try await store.allRated()
        XCTAssertTrue(global.isEmpty)
        let repaired = try await store.read([renamed, original])
        XCTAssertEqual(repaired[renamed], 4)
        XCTAssertEqual(repaired[original], 0)
        global = try await store.allRated()
        XCTAssertEqual(global, [renamed: 4])
        try await store.save(0, for: renamed)
        global = try await store.allRated()
        XCTAssertTrue(global.isEmpty)
    }

    @MainActor
    func testLegacyRatingsDatabaseAddsNullablePathWithoutLosingStars() async throws {
        let photo = try writePNG(named: "legacy.png", color: .blue)
        let database = temporaryDirectory.appendingPathComponent("ratings.sqlite")
        var info = stat()
        XCTAssertEqual(stat(photo.path, &info), 0)
        let volume = (try? photo.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) ?? String(info.st_dev)
        let id = "\(volume):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path, &handle), SQLITE_OK)
        do {
            defer { sqlite3_close(handle) }
            let sql = "CREATE TABLE ratings(id TEXT PRIMARY KEY, stars INTEGER NOT NULL CHECK(stars BETWEEN 1 AND 5)); INSERT INTO ratings VALUES('\(id)',5);"
            XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
        }
        let store = PhotoRatings(directory: temporaryDirectory)
        let before = try await store.allRated()
        XCTAssertTrue(before.isEmpty)
        let repaired = try await store.read([photo])
        XCTAssertEqual(repaired[photo], 5)
        let after = try await store.allRated()
        XCTAssertEqual(after, [photo: 5])
    }

    @MainActor
    func testLargeGlobalRatingSortKeepsOrderAcrossSearchAndRefresh() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ViewerPreferencesSnapshot.ratingsKey)
        let first = try writePNG(named: "000.png", color: .red)
        let store = PhotoRatings(directory: temporaryDirectory.appendingPathComponent("db"))
        try await store.save(1, for: first)
        var urls = [first]
        for index in 1...500 {
            let url = temporaryDirectory.appendingPathComponent(String(format: "%03d.png", index)).standardizedFileURL
            try FileManager.default.copyItem(at: first, to: url)
            try await store.save(index == 500 ? 5 : 1, for: url)
            urls.append(url)
        }
        let model = ImageViewerViewModel(imageURL: first, ratingStore: store, defaults: defaults)
        defer { model.closeViewer() }
        try await waitUntil { model.isNavigationOrderReady && !model.isImageLoading && !model.readingRatings }
        model.setRatingScope(.allRated)
        try await waitUntil { !model.readingRatings && model.folderOverviewURLs.count == urls.count }
        model.setOverviewOrdering(.init(key: .rating, descending: true))
        let expected = [urls[500]] + urls.dropLast()
        try await waitUntil { !model.readingRatings && model.folderOverviewURLs == expected }
        model.setOverviewSearch("00.png")
        XCTAssertEqual(model.folderOverviewURLs, [urls[500], first, urls[100], urls[200], urls[300], urls[400]])
        model.setOverviewSearch("")
        XCTAssertEqual(model.folderOverviewURLs, expected)
        try await store.save(5, for: urls[200])
        model.refreshRatings()
        try await waitUntil { !model.readingRatings && model.folderOverviewURLs.prefix(2) == [urls[200], urls[500]] }
    }

    @MainActor
    func testGlobalRatingScopeCrossesFoldersAndRestoresCurrentFolder() async throws {
        let suite = "PicSee.GlobalRatingScope.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ViewerPreferencesSnapshot.ratingsKey)
        let first = try writePNG(named: "01.png", color: .red)
        let second = try writePNG(named: "02.png", color: .blue)
        let directory = temporaryDirectory.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let third = directory.appendingPathComponent("03.png").standardizedFileURL
        let fourth = directory.appendingPathComponent("04.png").standardizedFileURL
        try FileManager.default.copyItem(at: first, to: third)
        try FileManager.default.copyItem(at: second, to: fourth)
        let store = PhotoRatings(directory: temporaryDirectory.appendingPathComponent("db"))
        try await store.save(3, for: first)
        try await store.save(5, for: third)
        let model = ImageViewerViewModel(imageURL: first, ratingStore: store, defaults: defaults)
        defer { model.closeViewer() }
        model.isOverviewWindowVisible = true
        try await waitUntil { model.canShowFolderOverview && !model.isImageLoading && !model.readingRatings && model.ratings[first] == 3 }
        XCTAssertEqual(model.folderOverviewURLs, [first, second])
        model.setRatingScope(.allRated)
        try await waitUntil { !model.readingRatings && model.folderOverviewURLs == [first, third] }
        XCTAssertEqual(model.unfilteredCount, 2)
        let session = model.sessionID
        model.navigateToNext()
        try await waitUntil { model.currentURL == third && !model.isImageLoading }
        XCTAssertEqual(model.ratingScope, .allRated)
        XCTAssertEqual(model.sessionID, session)
        XCTAssertEqual(model.folderOverviewURLs, [first, third])
        model.setRatingFilter(.exact(3))
        try await waitUntil { model.currentURL == first && !model.isImageLoading }
        XCTAssertEqual(model.folderOverviewURLs, [first])
        model.setRatingFilter(.exact(5))
        try await waitUntil { model.currentURL == third && !model.isImageLoading }
        model.setRatingScope(.folder)
        try await waitUntil { model.isNavigationOrderReady && !model.readingRatings && model.folderOverviewURLs == [third, fourth] }
        XCTAssertEqual(model.ratingFilter, .all)
        XCTAssertEqual(model.nextURL, fourth)
        XCTAssertEqual(model.sessionID, session)
    }

    @MainActor
    func testPhotoRatingSwitchFilterAndNavigation() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ViewerPreferences(defaults: defaults)
        let a = try writePNG(named: "01.png", color: .red)
        let b = try writePNG(named: "02.png", color: .green)
        let c = try writePNG(named: "03.png", color: .blue)
        let database = temporaryDirectory.appendingPathComponent("db")
        let store = PhotoRatings(directory: database)
        let model = ImageViewerViewModel(imageURL: a, ratingStore: store, defaults: defaults)
        model.isOverviewSidebarVisible = true
        try await waitUntil { model.image != nil && model.canShowFolderOverview }
        XCTAssertFalse(model.ratingsEnabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: database.path))
        preferences.set(\.ratingsEnabled, to: true)
        try await waitUntil { model.canRate && !model.readingRatings }
        model.rate(3, url: a)
        model.rate(5, url: c)
        try await waitUntil { model.ratings[a] == 3 && model.ratings[c] == 5 }
        model.setRatingFilter(.minimum(3))
        XCTAssertEqual(model.folderOverviewURLs, [a, c])
        XCTAssertEqual(model.nextURL, c)
        model.navigateToNext()
        try await waitUntil { model.currentURL == c }
        model.isOverviewSidebarVisible = false
        model.isOverviewWindowVisible = true
        try await waitUntil { !model.readingRatings }
        XCTAssertEqual(model.folderOverviewURLs, [a, c])
        model.setRatingFilter(.exact(3))
        try await waitUntil { model.currentURL == a }
        XCTAssertNil(model.nextURL)
        model.setRatingFilter(.unrated)
        try await waitUntil { model.currentURL == b }
        model.rate(4, url: b)
        try await waitUntil { model.folderOverviewURLs.isEmpty }
        XCTAssertNil(model.previousURL)
        preferences.set(\.ratingsEnabled, to: false)
        try await waitUntil { !model.ratingsEnabled }
        XCTAssertEqual(model.folderOverviewURLs, [a,b,c])
        XCTAssertTrue(model.ratings.isEmpty)
        preferences.set(\.ratingsEnabled, to: true)
        try await waitUntil { model.ratings[b] == 4 }
        model.setRatingFilter(.rated)
        let folder = temporaryDirectory.appendingPathComponent("new", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("01.png")
        try FileManager.default.copyItem(at: a, to: copy)
        model.navigate(to: copy)
        try await waitUntil { model.currentURL == copy && model.isNavigationOrderReady && !model.readingRatings }
        XCTAssertEqual(model.ratingFilter, .all)
        XCTAssertEqual(model.ratings[copy], 0)
    }

    private func writePNG(named name: String, color: NSColor, size: NSSize = NSSize(width: 8, height: 8)) throws -> URL {
        let url = temporaryDirectory.appendingPathComponent(name)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width),
            pixelsHigh: Int(size.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            XCTFail("Failed to create bitmap fixture")
            return url
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        color.setFill()
        NSRect(origin: .zero, size: size).fill()
        NSGraphicsContext.restoreGraphicsState()

        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to create PNG fixture")
            return url
        }

        try data.write(to: url)
        return url.standardizedFileURL
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition() {
            guard clock.now < deadline else {
                XCTFail("Timed out waiting for asynchronous Finder order")
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private final class StubFinderOrderProvider: FinderFolderOrderProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var storedOrderedURLs: [URL]?
    private var storedRequestedFolders: [URL] = []

    var orderedURLs: [URL]? {
        get { lock.withLock { storedOrderedURLs } }
        set { lock.withLock { storedOrderedURLs = newValue } }
    }

    var requestedFolders: [URL] {
        lock.withLock { storedRequestedFolders }
    }

    init(orderedURLs: [URL]?) {
        self.storedOrderedURLs = orderedURLs
    }

    func orderedURLs(for folderURL: URL) async -> [URL]? {
        lock.withLock {
            storedRequestedFolders.append(folderURL.standardizedFileURL)
            return storedOrderedURLs
        }
    }
}

private struct SlowFinderOrderProvider: FinderFolderOrderProviding {
    let delay: TimeInterval

    func orderedURLs(for folderURL: URL) async -> [URL]? {
        try? await Task.sleep(for: .seconds(delay))
        return nil
    }
}

private struct DelayedImmediateOrderProvider: FinderFolderOrderProviding {
    let delay: TimeInterval
    let orderedURLs: [URL]

    var isOrderingAvailableImmediately: Bool { true }

    func orderedURLs(for folderURL: URL) async -> [URL]? {
        try? await Task.sleep(for: .seconds(delay))
        return orderedURLs
    }
}
