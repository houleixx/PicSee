import AppKit
import AVFoundation
import ImageIO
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
        XCTAssertEqual(model.folderOverviewURLs, [third, first, second])
        let session = model.sessionID
        model.selectOverviewImage(third)
        try await waitUntil { model.currentURL == third && !model.isImageLoading }
        XCTAssertEqual(model.sessionID, session)
        XCTAssertEqual(model.nextURL, movie)
        model.selectOverviewImage(first)
        model.selectOverviewImage(second)
        try await waitUntil { model.currentURL == second && !model.isImageLoading }
        XCTAssertEqual(model.folderOverviewURLs, [third, first, second])
        XCTAssertEqual(model.sessionID, session)
        model.selectOverviewImage(movie)
        model.selectOverviewImage(temporaryDirectory.appendingPathComponent("missing.png"))
        XCTAssertEqual(model.currentURL, second)
        model.isScreenshotEditing = true
        XCTAssertFalse(model.canShowFolderOverview)
        model.selectOverviewImage(first)
        XCTAssertEqual(model.currentURL, second)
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
        let navigator = FolderImageNavigator(currentImageURL: first, snapshot: [
            first, folder.appendingPathComponent("clip.mov"), last
        ])
        XCTAssertEqual(navigator.overview(in: folder).indices[last], 1)
        navigator.removeFromSnapshot(first)
        let updated = navigator.overview(in: folder)
        XCTAssertEqual(updated.urls, [last])
        XCTAssertEqual(updated.indices[last], 0)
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
