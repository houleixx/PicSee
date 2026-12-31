import AppKit
import SwiftUI
import XCTest
@testable import PicSee

@MainActor
final class ScreenshotNavigationInteractionTests: XCTestCase {
    func testRatingToggleKeepsThumbnailMounted() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ViewerPreferences(defaults: defaults)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: fixture,
            ratingStore: PhotoRatings(directory: directory), defaults: defaults)
        defer { model.closeViewer() }
        var appearances = 0
        var disappearances = 0
        let probe = Color.clear
            .onAppear { appearances += 1 }
            .onDisappear { disappearances += 1 }
            .modifier(ThumbnailRating(model: model, url: fixture))
            .id(fixture)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: probe)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        for enabled in [false, true, false, true, false] {
            prefs.set(\.ratingsEnabled, to: enabled)
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            XCTAssertEqual(model.ratingsEnabled, enabled)
        }
        XCTAssertEqual(appearances, 1)
        XCTAssertEqual(disappearances, 0)
    }

    func testPhotoRatingRemainsClickableWithHiddenToolbarAndEitherClosePosition() throws {
        let prefs = ViewerPreferences.shared
        let saved = prefs.snapshot
        defer {
            prefs.set(\.closeButtonOnLeft, to: saved.closeButtonOnLeft)
            prefs.set(\.fileInfoVisible, to: saved.fileInfoVisible)
            prefs.set(\.titleBarVisible, to: saved.titleBarVisible)
            prefs.setToolbarMode(saved.toolbarMode)
        }
        prefs.set(\.titleBarVisible, to: false)
        prefs.setToolbarMode(.hidden)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ViewerPreferencesSnapshot.ratingsKey)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: fixture,
            ratingStore: PhotoRatings(directory: directory), defaults: defaults)
        var closeCount = 0
        let viewer = ImageViewerView(viewModel: model, updateChecker: nil,
            onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {},
            onCloseViewer: { closeCount += 1 })
        let host = NSHostingView(rootView: viewer.environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 260),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        for (left, info, stars, theme) in [(false, true, 3, ColorScheme.dark), (true, false, 4, .light),
                                            (true, true, 5, .dark), (false, false, 2, .light)] {
            host.rootView = viewer.environment(\.colorScheme, theme)
            prefs.set(\.closeButtonOnLeft, to: left)
            prefs.set(\.fileInfoVisible, to: info)
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            let center = host.bounds.width - (left ? 12 : 68) - 64.5
            let point = CGPoint(x: center + CGFloat(stars - 3) * 23, y: host.bounds.height - 27)
            try send([(.leftMouseDown, point), (.leftMouseUp, point)], to: window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            XCTAssertEqual(model.ratings[model.currentURL], stars)
            XCTAssertEqual(closeCount, 0)
            let r = CGRect(x: left ? 0 : host.bounds.width - 200, y: 0, width: 200, height: 60)
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: r))
            host.cacheDisplay(in: r, to: rep)
            // Sample the solid fill above the cross, away from its anti-aliased strokes.
            let scale = CGFloat(rep.pixelsWide) / r.width
            let fill = try XCTUnwrap(rep.colorAt(x: Int((left ? 28 : 172) * scale),
                                                 y: Int(18 * scale))?.usingColorSpace(.sRGB))
            XCTAssertEqual(fill.redComponent < 0.5, theme == .dark)
            XCTAssertEqual(fill.redComponent, fill.blueComponent, accuracy: 0.05)
            let close = CGPoint(x: left ? 28 : host.bounds.width - 28, y: host.bounds.height - 28)
            try send([(.leftMouseDown, close), (.leftMouseUp, close)], to: window)
            XCTAssertEqual(closeCount, 1)
            closeCount = 0
        }
    }

    func testNarrowToolbarSwitchesDisplayModesWithoutChangingPreference() throws {
        let originalToolbar = ViewerOverlayPreference.toolbarMode()
        defer { ViewerPreferences.shared.setToolbarMode(originalToolbar) }
        ViewerPreferences.shared.setToolbarMode(.always)
        let savedMode = ImageDisplayPreference.mode()
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: fixture)
        let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
            onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 360, height: 480),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))

        let firstX = 12 + ViewerToolbarMetrics.viewerHorizontalPadding + ViewerToolbarMetrics.viewerButtonSize / 2
        let step = ViewerToolbarMetrics.viewerButtonSize + ViewerToolbarMetrics.viewerSpacing
        for (index, mode) in [(2, ImageDisplayMode.actualSize), (1, .fitWidth), (0, .fitWindow)] {
            let point = CGPoint(x: firstX + CGFloat(index) * step, y: 31)
            try send([(.leftMouseDown, point), (.leftMouseUp, point)], to: window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            XCTAssertEqual(model.displayMode, mode)
            XCTAssertEqual(ImageDisplayPreference.mode(), savedMode)
        }
    }

    func testToolbarPinOnlyTogglesTheCurrentViewer() throws {
        let originalToolbar = ViewerOverlayPreference.toolbarMode()
        let originalGlobal = WindowPinningPreference.isEnabled()
        let preferences = ViewerPreferences.shared
        defer {
            preferences.setToolbarMode(originalToolbar)
            preferences.set(\.alwaysOnTopEnabled, to: originalGlobal)
        }
        preferences.setToolbarMode(.always)
        preferences.set(\.alwaysOnTopEnabled, to: false)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(),
                                    loadingMode: .immediate)
        manager.openViewer(for: fixture, presentsWindow: false)
        let window = try XCTUnwrap(manager.currentWindow as? ViewerWindow)
        defer { window.close() }
        window.setContentSize(NSSize(width: 800, height: 600))
        window.orderFront(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        let host = try XCTUnwrap(window.contentView)
        let x = host.bounds.midX - ViewerToolbarMetrics.viewerWidth / 2
            + ViewerToolbarMetrics.viewerHorizontalPadding + ViewerToolbarMetrics.viewerButtonSize / 2
            + 8 * (ViewerToolbarMetrics.viewerButtonSize + ViewerToolbarMetrics.viewerSpacing)
        let button = CGPoint(x: x, y: 31)
        func clickPin() throws {
            try send([(.leftMouseDown, button), (.leftMouseUp, button)], to: window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        try clickPin()
        XCTAssertEqual(window.level.rawValue, 50)
        XCTAssertFalse(WindowPinningPreference.isEnabled())
        preferences.set(\.alwaysOnTopEnabled, to: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        try clickPin()
        XCTAssertTrue(WindowPinningPreference.isEnabled())
        XCTAssertEqual(window.level, .normal)
        try clickPin()
        XCTAssertEqual(window.level.rawValue, 50)
        XCTAssertTrue(WindowPinningPreference.isEnabled())
        preferences.set(\.alwaysOnTopEnabled, to: false)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(window.level, .normal)
    }

    func testToolbarImageInfoButtonTogglesExistingPreference() throws {
        let originalDetails = ViewerOverlayPreference.isImageParametersVisible()
        let originalToolbar = ViewerOverlayPreference.toolbarMode()
        defer {
            ViewerOverlayPreference.setImageParametersVisible(originalDetails)
            ViewerOverlayPreference.setToolbarMode(originalToolbar)
        }
        ViewerOverlayPreference.setImageParametersVisible(false)
        ViewerOverlayPreference.setToolbarMode(.always)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: fixture)
        let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
            onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))

        let cropX = host.bounds.midX + ViewerToolbarMetrics.viewerWidth / 2
            - ViewerToolbarMetrics.viewerHorizontalPadding - ViewerToolbarMetrics.viewerButtonSize / 2
        let infoX = cropX - ViewerToolbarMetrics.viewerButtonSize - 2 * ViewerToolbarMetrics.viewerSpacing
            - 2 * ViewerToolbarMetrics.viewerDividerPadding - 1
        let button = CGPoint(x: infoX, y: 31)
        for visible in [true, false] {
            try send([(.leftMouseDown, button), (.leftMouseUp, button)], to: window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(ViewerOverlayPreference.isImageParametersVisible(), visible)
        }
    }

    func testScreenshotOverlayMatchesWidthAndActualSizeViews() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 2400,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let url = directory.appendingPathComponent("long.png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        for mode in [ImageDisplayMode.fitWidth, .actualSize] {
            let suite = "PicSee.ScreenshotDisplayMode.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            ImageDisplayPreference.setMode(mode, in: defaults)
            let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: url, defaults: defaults)
            let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
                onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(150))
            let viewer: CanvasNSView = try XCTUnwrap(find(in: host))
            viewer.debugCancelTextRecognition()
            NotificationCenter.default.post(name: ViewerOverlayPreference.beginScreenshotNotification, object: window)
            try await Task.sleep(for: .milliseconds(150))
            let editor: ScreenshotCanvasNSView = try XCTUnwrap(find(in: host))
            let visibleImage = viewer.debugGeometry.imageRect
            let overlayImage = try XCTUnwrap(editor.displayImageRect)
            XCTAssertEqual(overlayImage.minX, visibleImage.minX, accuracy: 0.001, "\(mode)")
            XCTAssertEqual(overlayImage.minY, visibleImage.minY, accuracy: 0.001, "\(mode)")
            XCTAssertEqual(overlayImage.width, visibleImage.width, accuracy: 0.001, "\(mode)")
            XCTAssertEqual(overlayImage.height, visibleImage.height, accuracy: 0.001, "\(mode)")
            let exportScale = ScreenshotExportSizeMode.displayPixelScale(
                imageDisplayScale: overlayImage.width / editor.document.pixelSize.width,
                screenScale: window.backingScaleFactor)
            XCTAssertEqual(exportScale, viewer.debugGeometry.pixelDisplayScale, accuracy: 0.001, "\(mode)")

            let visible = visibleImage.intersection(editor.bounds)
            let start = CGPoint(x: visible.minX + visible.width * 0.25, y: visible.minY + visible.height * 0.75)
            let end = CGPoint(x: visible.minX + visible.width * 0.6, y: visible.minY + visible.height * 0.4)
            try send([(.leftMouseDown, editor.convert(start, to: nil)),
                      (.leftMouseDragged, editor.convert(end, to: nil)),
                      (.leftMouseUp, editor.convert(end, to: nil))], to: window)
            let crop = try XCTUnwrap(editor.document.state.selection)
            let scale = viewer.debugGeometry.displayScale
            XCTAssertEqual(crop.minX, (start.x - visibleImage.minX) / scale, accuracy: 0.01)
            XCTAssertEqual(crop.minY, (end.y - visibleImage.minY) / scale, accuracy: 0.01)
            XCTAssertEqual(crop.width, (end.x - start.x) / scale, accuracy: 0.01)
            XCTAssertEqual(crop.height, (start.y - end.y) / scale, accuracy: 0.01)
            editor.onCancel?()
        }
    }

    func testSelectionReceivesMouseDragImmediatelyAfterNavigation() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = (0..<3).map { directory.appendingPathComponent("\($0).png") }
        for (index, url) in urls.enumerated() {
            let source = index == 1 ? "xiaohongshu-picsee-crop-annotate.png" : "Tests/Fixtures/ocr-test.png"
            try FileManager.default.copyItem(at: root.appendingPathComponent(source), to: url)
        }
        for repeatCount in [0, 1, 3] {
            for delay in [0.0, 0.01, 0.05, 0.18, 0.3] {
                let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: urls[0], finderOrderProvider: ScreenshotTestOrder(urls: urls))
                let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
                    onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFront(nil)
                defer { window.orderOut(nil) }
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                let canvas: CanvasNSView = try XCTUnwrap(find(in: host))
                canvas.motionPreference = { false }
                for index in 0..<repeatCount {
                    if index == 2 { model.navigateToPrevious() } else { model.navigateToNext() }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
                }
                if delay > 0 { RunLoop.current.run(until: Date().addingTimeInterval(delay)) }
                let button = CGPoint(x: host.bounds.midX + ViewerToolbarMetrics.viewerWidth / 2
                    - ViewerToolbarMetrics.viewerHorizontalPadding - ViewerToolbarMetrics.viewerButtonSize / 2, y: 40)
                try send([(.leftMouseDown, button), (.leftMouseUp, button)], to: window)
                let deadline = Date().addingTimeInterval(0.5)
                while (find(in: host) as ScreenshotCanvasNSView?) == nil && Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.001))
                }
                let editor: ScreenshotCanvasNSView = try XCTUnwrap(find(in: host), "repeat=\(repeatCount), delay=\(delay)")
                XCTAssertTrue(model.isScreenshotEditing)
                let rect = try XCTUnwrap(editor.displayImageRect)
                let start = editor.convert(CGPoint(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.65), to: nil)
                let end = editor.convert(CGPoint(x: rect.minX + rect.width * 0.65, y: rect.minY + rect.height * 0.4), to: nil)
                try send([(.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)], to: window)
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                XCTAssertNotEqual(editor.document.state.selection, editor.document.bounds,
                    "Screenshot must receive the first selection drag: repeat=\(repeatCount), delay=\(delay)")
                // Finish closing the previous session, then switch and reopen immediately.
                let previousDocument = editor.document
                editor.onCancel?()
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                model.navigate(to: model.currentURL == urls[0] ? urls[1] : urls[0])
                model.zoomScale = 0.25
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
                try send([(.leftMouseDown, button), (.leftMouseUp, button)], to: window)
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                let reopened: ScreenshotCanvasNSView = try XCTUnwrap(find(in: host))
                XCTAssertTrue(model.isScreenshotEditing)
                XCTAssertFalse(reopened.document === previousDocument, "Reopening must bind the new image document")
                let reopenedRect = try XCTUnwrap(reopened.displayImageRect)
                // Reproduce the small-image case: start in the surrounding blank
                // space and drag into the image through the real window event path.
                let reopenedStart = reopened.convert(CGPoint(x: reopenedRect.minX - 24, y: reopenedRect.maxY + 24), to: nil)
                let reopenedEnd = reopened.convert(CGPoint(x: reopenedRect.midX, y: reopenedRect.midY), to: nil)
                try send([(.leftMouseDown, reopenedStart), (.leftMouseDragged, reopenedEnd), (.leftMouseUp, reopenedEnd)], to: window)
                XCTAssertTrue(reopened.document.canExport)
                let crop = try XCTUnwrap(reopened.document.state.selection)
                XCTAssertEqual(crop.minX, 0, accuracy: 0.01)
                XCTAssertEqual(crop.maxY, reopened.document.pixelSize.height, accuracy: 0.01)
            }
        }
    }

    private func editablePNG() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2400, pixelsHigh: 1600,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testAnnotationToolbarZoomAndScreenshotIsolation() throws {
        let fixture = try editablePNG()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try fixture.write(to: url)
        let suppression = AnnotationOriginal.suppressConfirmationKey
        let previous = UserDefaults.standard.object(forKey: suppression)
        UserDefaults.standard.removeObject(forKey: suppression)
        defer {
            UserDefaults.standard.set(previous, forKey: suppression)
            try? FileManager.default.removeItem(at: url)
        }
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: url)
        let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
            onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
        let window = ViewerWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        window.viewerModel = model
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        settle()
        NotificationCenter.default.post(name: ViewerOverlayPreference.beginAnnotationNotification, object: window)
        settle()
        let editor: ScreenshotCanvasNSView = try XCTUnwrap(find(in: host))
        let doc = editor.document
        XCTAssertEqual(doc.state.selection, doc.bounds)
        XCTAssertEqual(doc.tool, .rectangle)
        XCTAssertEqual(doc.defaultExportMode, .imageScale)
        NotificationCenter.default.post(name: ViewerOverlayPreference.beginScreenshotNotification, object: window)
        settle()
        XCTAssertTrue(editor.document === doc)
        let rect = try XCTUnwrap(editor.displayImageRect)
        let start = editor.convert(CGPoint(x: rect.midX - 20, y: rect.midY + 10), to: nil)
        let end = editor.convert(CGPoint(x: rect.midX + 20, y: rect.midY - 10), to: nil)
        try send([(.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)], to: window)
        settle()
        let mark = try XCTUnwrap(doc.state.annotations.first)
        // Both history buttons must be clickable without scrolling the tool strip.
        let rightEdge = host.bounds.midX + ViewerToolbarMetrics.editorWidth / 2
        let redoX = rightEdge - ViewerToolbarMetrics.horizontalPadding
            - 3.5 * ViewerToolbarMetrics.viewerButtonSize - 2 * ViewerToolbarMetrics.editorSpacing
            - 2 * ViewerToolbarMetrics.editorGroupSpacing - 1
        for (x, count) in [(redoX - ViewerToolbarMetrics.viewerButtonSize - ViewerToolbarMetrics.editorSpacing, 0),
                           (redoX, 1)] {
            let point = CGPoint(x: x, y: 73)
            try send([(.leftMouseDown, point), (.leftMouseUp, point)], to: window)
            settle()
            XCTAssertEqual(doc.state.annotations.count, count)
        }
        func key(_ code: UInt16, _ characters: String, type: NSEvent.EventType = .keyDown) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero,
                modifierFlags: code == 49 ? [] : (characters == "S" ? [.command, .shift] : .command), timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        XCTAssertTrue(window.performKeyEquivalent(with: try key(1, "s")))
        settle()
        let confirmation = try XCTUnwrap(window.attachedSheet)
        window.endSheet(confirmation, returnCode: .alertThirdButtonReturn)
        settle()
        XCTAssertEqual(try Data(contentsOf: url), fixture)
        XCTAssertTrue(window.performKeyEquivalent(with: try key(1, "S")))
        let deadline = Date().addingTimeInterval(3)
        func savePanel() -> NSSavePanel? {
            NSApp.windows.compactMap { $0 as? NSSavePanel }.first { $0.isVisible }
        }
        while savePanel() == nil && Date() < deadline { settle() }
        let panel = try XCTUnwrap(savePanel())
        let accessory = panel.accessoryView as? ImageExportAccessoryView
        XCTAssertEqual(accessory?.selectedFormat, .png)
        XCTAssertEqual(panel.allowedContentTypes, [.png])
        XCTAssertNotEqual(panel.nameFieldStringValue, url.lastPathComponent)
        panel.cancel(nil)
        settle()
        XCTAssertTrue(model.isScreenshotEditing)
        XCTAssertEqual(doc.state.annotations.count, 1)
        XCTAssertEqual(mark.width, doc.strokeWidth * doc.pixelSize.width / rect.width, accuracy: 0.01)
        XCTAssertTrue(window.performKeyEquivalent(with: try key(24, "=")))
        settle()
        XCTAssertEqual(try XCTUnwrap(editor.displayImageRect).width, rect.width * 1.25, accuracy: 0.01)
        XCTAssertTrue(window.performKeyEquivalent(with: try key(27, "-")))
        settle()
        XCTAssertEqual(try XCTUnwrap(editor.displayImageRect).width, rect.width, accuracy: 0.01)
        // Space must reach the overlay even with focus outside it and no overflow.
        window.makeFirstResponder(nil)
        window.sendEvent(try key(49, " "))
        let moved = CGPoint(x: start.x + 21, y: start.y - 15)
        try send([(.leftMouseDown, start), (.leftMouseDragged, moved), (.leftMouseUp, moved)], to: window)
        window.sendEvent(try key(49, " ", type: .keyUp))
        settle()
        XCTAssertEqual(model.panOffset, CGSize(width: 21, height: -15))
        XCTAssertEqual(doc.state.annotations.count, 1)
        XCTAssertEqual(try XCTUnwrap(editor.displayImageRect).midX, rect.midX + 21, accuracy: 0.01)
        editor.onViewport?(.zoom(1.25, nil))
        settle()
        editor.onViewport?(.zoom(0.8, nil))
        settle()
        XCTAssertEqual(model.panOffset.width, 21, accuracy: 0.01)
        XCTAssertEqual(model.panOffset.height, -15, accuracy: 0.01)
        editor.onViewport?(.actualSize)
        settle()
        XCTAssertEqual(try XCTUnwrap(editor.displayImageRect).width * window.backingScaleFactor,
                       doc.pixelSize.width, accuracy: 0.01)
        editor.onViewport?(.zoom(10, nil))
        settle()
        window.sendEvent(try key(49, " "))
        let panEnd = CGPoint(x: start.x + 30, y: start.y)
        try send([(.leftMouseDown, start), (.leftMouseDragged, panEnd), (.leftMouseUp, panEnd)], to: window)
        window.sendEvent(try key(49, " ", type: .keyUp))
        XCTAssertEqual(doc.state.annotations.count, 1)
        settle()
        XCTAssertEqual(model.panOffset.width, 30, accuracy: 0.01)
        let canvas: CanvasNSView = try XCTUnwrap(find(in: host))
        XCTAssertEqual(editor.displayImageRect, canvas.debugGeometry.imageRect)
        XCTAssertEqual(doc.state.annotations.first?.points, mark.points)
        XCTAssertEqual(doc.state.annotations.first?.width, mark.width)
        doc.undo()
        XCTAssertTrue(doc.state.annotations.isEmpty)
        doc.redo()
        XCTAssertEqual(doc.state.annotations.count, 1)
        editor.onViewport?(.fit)
        doc.state.selection = CGRect(x: 0, y: 0, width: 96, height: 72)
        XCTAssertTrue(window.performKeyEquivalent(with: try key(1, "s")))
        settle()
        window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .alertFirstButtonReturn)
        settle()
        XCTAssertEqual(model.imagePixelSize, CGSize(width: 96, height: 72))
        XCTAssertEqual(LoadedImage.read(url)?.pixelSize, model.imagePixelSize)
        settle()
        XCTAssertFalse(model.isScreenshotEditing)
        NotificationCenter.default.post(name: ViewerOverlayPreference.beginScreenshotNotification, object: window)
        settle()
        let crop: ScreenshotCanvasNSView = try XCTUnwrap(find(in: host))
        XCTAssertEqual(crop.document.state.selection, crop.document.bounds)
        XCTAssertFalse(crop.document.hasAnnotationChanges)
        XCTAssertTrue(window.annotationCanvas === crop)
        XCTAssertEqual(crop.document.defaultExportMode, .selectedSize)
        XCTAssertEqual(crop.document.tool, .crop)
        UserDefaults.standard.set(true, forKey: suppression)
        crop.document.state.selection = CGRect(x: 4, y: 5, width: 60, height: 40)
        crop.onViewport?(.zoom(1.25, nil))
        settle()
        XCTAssertTrue(window.performKeyEquivalent(with: try key(1, "s")))
        settle()
        window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .alertFirstButtonReturn)
        settle()
        let capturePanel = try XCTUnwrap(savePanel())
        XCTAssertEqual((capturePanel.accessoryView as? ScreenshotExportAccessoryView)?.selectedMode, .selectedSize)
        capturePanel.cancel(nil)
        settle()
        XCTAssertEqual(LoadedImage.read(url)?.pixelSize, CGSize(width: 96, height: 72))
        XCTAssertTrue(window.performKeyEquivalent(with: try key(1, "s")))
        settle()
        window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .alertSecondButtonReturn)
        settle()
        XCTAssertEqual(LoadedImage.read(url)?.pixelSize, CGSize(width: 60, height: 40))
    }

    func testContinuousAnnotationNavigation() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: ViewerPreferencesSnapshot.annotateOnOpenKey)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let fixture = try editablePNG()
        let urls = (0..<3).map { directory.appendingPathComponent("\($0).png") }
        for url in urls { try fixture.write(to: url) }
        let model = ImageViewerViewModel(imageURL: urls[0], defaults: defaults)
        let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
            onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
        let window = ViewerWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        window.viewerModel = model
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); model.closeViewer() }
        func waitUntil(_ ready: () -> Bool) {
            let limit = Date().addingTimeInterval(4)
            while !ready() && Date() < limit { RunLoop.current.run(until: Date().addingTimeInterval(0.03)) }
        }
        func canvas() -> ScreenshotCanvasNSView? { find(in: host) }
        func editor(at index: Int) throws -> ScreenshotCanvasNSView {
            waitUntil { model.currentURL == urls[index] && model.isNavigationOrderReady && canvas() != nil }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            XCTAssertEqual(model.currentURL, urls[index])
            XCTAssertTrue(model.isScreenshotEditing)
            return try XCTUnwrap(canvas())
        }
        func arrow(_ editor: ScreenshotCanvasNSView, _ code: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
            editor.keyDown(with: event)
        }
        func answer(_ response: NSApplication.ModalResponse) throws {
            waitUntil { window.attachedSheet != nil }
            let sheet = try XCTUnwrap(window.attachedSheet)
            window.endSheet(sheet, returnCode: response)
            waitUntil { window.attachedSheet == nil }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        func clickNavigation(_ direction: ImageViewerViewModel.NavigationDirection) throws {
            // The centered toolbar grows with the localized pan hint.
            func width(_ key: String, size: CGFloat) -> CGFloat {
                ceil((L10n.text(key) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width)
            }
            let hintWidth = width("按住", size: 12) + width("空格", size: 11) + width("拖动平移", size: 12) + 20
            let toolbarWidth = 5 * ViewerToolbarMetrics.viewerButtonSize + 42 + 3 + 9 * 2 + 10 + 18 + 13 + hintWidth
            let firstX = host.bounds.midX - toolbarWidth / 2 + 5 + ViewerToolbarMetrics.viewerButtonSize / 2
            let point = CGPoint(x: firstX + (direction == .previous ? 0 : ViewerToolbarMetrics.viewerButtonSize + 2),
                                y: host.bounds.height - 32)
            try send([(.leftMouseDown, point), (.leftMouseUp, point)], to: window)
        }
        _ = try editor(at: 0)
        try clickNavigation(.next)
        _ = try editor(at: 1)
        try clickNavigation(.previous)
        let first = try editor(at: 0)
        first.onViewport?(.zoom(1.25, nil))
        try arrow(first, 124)
        let second = try editor(at: 1)
        XCTAssertFalse(first.document === second.document)
        XCTAssertFalse(second.document.hasAnnotationChanges)
        second.document.checkpoint()
        second.document.state.selection = second.document.bounds.insetBy(dx: 10, dy: 10)
        XCTAssertTrue(second.document.hasAnnotationChanges)
        try arrow(second, 123)
        try answer(NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 3))
        XCTAssertEqual(model.currentURL, urls[1])
        XCTAssertTrue(second.document.hasAnnotationChanges)
        try arrow(second, 123)
        try answer(.alertSecondButtonReturn)
        func visiblePanel() -> NSSavePanel? {
            NSApp.windows.compactMap { $0 as? NSSavePanel }.first { $0.isVisible }
        }
        waitUntil { visiblePanel() != nil }
        let panel = try XCTUnwrap(visiblePanel())
        let accessory = try XCTUnwrap(panel.accessoryView as? ImageExportAccessoryView)
        XCTAssertEqual(accessory.selectedFormat, .png)
        XCTAssertNotEqual(panel.nameFieldStringValue, urls[1].lastPathComponent)
        XCTAssertEqual(model.currentURL, urls[1])
        panel.cancel(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.45))
        XCTAssertEqual(try Data(contentsOf: urls[1]), fixture)
        XCTAssertTrue(canvas()?.document === second.document)
        XCTAssertEqual(model.currentURL, urls[1])
        XCTAssertTrue(second.document.hasAnnotationChanges)
        second.document.undo()
        XCTAssertFalse(second.document.hasAnnotationChanges)
        second.document.state.annotations = [second.document.makeAnnotation(tool: .rectangle,
            points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 60)], displayScale: 1)]
        try arrow(second, 123)
        try answer(.alertThirdButtonReturn)
        let back = try editor(at: 0)
        XCTAssertFalse(back.document.hasAnnotationChanges)
        back.document.state.selection = CGRect(x: 0, y: 0, width: 80, height: 40)
        try arrow(back, 124)
        try answer(.alertFirstButtonReturn)
        let saved = try editor(at: 1)
        let result = try XCTUnwrap(NSImage(contentsOf: urls[0]))
        XCTAssertEqual(ImageExporter.pixelSize(of: result), CGSize(width: 80, height: 40))
        XCTAssertEqual(try Data(contentsOf: urls[1]), fixture)
        XCTAssertFalse(saved.document.hasAnnotationChanges)
        saved.cancelOperation(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        model.navigateToPrevious()
        waitUntil { model.currentURL == urls[0] }
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        XCTAssertEqual(model.currentURL, urls[0])
        XCTAssertEqual(model.imagePixelSize, CGSize(width: 80, height: 40))
        XCTAssertFalse(model.isScreenshotEditing)
        XCTAssertNil(canvas())

        for notification in [ViewerOverlayPreference.beginScreenshotNotification,
                             ViewerOverlayPreference.beginAnnotationNotification] {
            NotificationCenter.default.post(name: notification, object: window)
            let manual = try editor(at: 0)
            try arrow(manual, 124)
            try arrow(manual, 123)
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            XCTAssertEqual(model.currentURL, urls[0])
            XCTAssertTrue(canvas()?.document === manual.document)
            XCTAssertNil(window.attachedSheet)
            manual.cancelOperation(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
    }

    func testEscapeReturnsRightMouseCloseGestureToViewerDuringEditorFade() throws {
        let key = ImageCloseGesturePreference.defaultsKey
        let prior = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        ViewerPreferences.shared.reload()
        defer {
            UserDefaults.standard.set(prior, forKey: key)
            ViewerPreferences.shared.reload()
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ViewerPreferencesSnapshot.annotateOnOpenKey)
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        func settle(_ seconds: Double) {
            if seconds > 0 { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
        }
        for delay in [0.0, 0.01, 0.05, 0.1, 0.2, 0.4] {
            let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: url, defaults: defaults)
            let window = ViewerWindow(contentRect: CGRect(x: 100, y: 100, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.viewerModel = model
            let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
                onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil); model.closeViewer() }
            let deadline = Date().addingTimeInterval(3)
            while window.annotationCanvas == nil && Date() < deadline { settle(0.02) }
            let editor = try XCTUnwrap(window.annotationCanvas)
            let canvas: CanvasNSView = try XCTUnwrap(find(in: host))
            canvas.debugReloadGesturePreferences()
            canvas.debugCloseGestureMenuPresenter = { _, _, _ in XCTFail("Unexpected context menu") }
            XCTAssertTrue(model.isScreenshotEditing)
            let start = CGPoint(x: 360, y: 350)
            XCTAssertTrue(host.hitTest(host.convert(start, from: nil)) === editor)
            let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            window.sendEvent(escape)
            settle(delay)
            XCTAssertFalse(model.isScreenshotEditing)
            XCTAssertTrue(window.isVisible)
            let hit = host.hitTest(host.convert(start, from: nil))
            guard hit !== editor else { return XCTFail("Editor intercepted gesture after \(delay)s") }
            let turn = CGPoint(x: 360, y: 290)
            let end = CGPoint(x: 420, y: 290)
            let events: [(NSEvent.EventType, CGPoint)] = [
                (.rightMouseDown, start), (.rightMouseDragged, turn),
                (.rightMouseDragged, end), (.rightMouseUp, end)
            ]
            for (type, point) in events {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point,
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                NSApp.sendEvent(event)
                settle(0.02)
            }
            settle(0.3)
            XCTAssertFalse(window.isVisible, "Gesture failed after \(delay)s")
            XCTAssertFalse(model.isScreenshotEditing)
        }
    }

    private func withBadgeWindow(automaticEditing: Bool,
                                 check: (ViewerWindow, NSView, ImageViewerViewModel) throws -> Void) throws {
        let prefs = ViewerPreferences.shared
        let saved = prefs.snapshot
        defer {
            prefs.set(\.titleBarVisible, to: saved.titleBarVisible)
            prefs.set(\.fileInfoVisible, to: saved.fileInfoVisible)
            prefs.set(\.closeButtonOnLeft, to: saved.closeButtonOnLeft)
        }
        prefs.set(\.titleBarVisible, to: false)
        prefs.set(\.fileInfoVisible, to: true)
        prefs.set(\.closeButtonOnLeft, to: false)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(automaticEditing, forKey: ViewerPreferencesSnapshot.annotateOnOpenKey)
        defaults.set(true, forKey: ViewerPreferencesSnapshot.ratingsKey)
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: url, defaults: defaults)
        let window = ViewerWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 600),
                                  styleMask: .borderless, backing: .buffered, defer: false)
        window.viewerModel = model
        let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
            onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
        window.contentView = host
        defer { window.orderOut(nil); model.closeViewer() }
        try check(window, host, model)
    }

    func testZoomBadgeStableOnFirstFrame() throws {
        try withBadgeWindow(automaticEditing: false) { window, host, model in
            @MainActor func capture(_ rect: CGRect) throws -> Data {
                host.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
                host.cacheDisplay(in: rect, to: rep)
                return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            }
            window.orderFront(nil)
            let zoom = CGRect(x: 20, y: 18, width: 45, height: 18)
            let filename = CGRect(x: 92, y: 18, width: 80, height: 18)
            let firstZoom = try capture(zoom)
            let firstName = try capture(filename)
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            XCTAssertLessThan(model.displayScale, 1)
            XCTAssertEqual(firstZoom, try capture(zoom))
            XCTAssertEqual(firstName, try capture(filename))

            model.zoomScale = 1.2 / model.displayScale
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            XCTAssertEqual(model.zoomPercentageText, "120%")
            XCTAssertNotEqual(firstZoom, try capture(zoom))
            XCTAssertEqual(firstName, try capture(filename))
        }
    }

    func testAutomaticEditorHidesBrowsingControlsFromFirstFrame() throws {
        try withBadgeWindow(automaticEditing: true) { window, host, model in
            try checkAutomaticEditorBadges(window: window, host: host, model: model)
        }
    }

    private func checkAutomaticEditorBadges(window: ViewerWindow, host: NSView, model: ImageViewerViewModel) throws {
        // The fixture leaves solid margins on both sides. Check for the glyphs in each
        // corner before allowing SwiftUI's opening task to run, then after returning to browse.
        func checkBadges(visible: Bool, line: UInt = #line) throws {
            host.layoutSubtreeIfNeeded()
            let width = host.bounds.width
            let rect = CGRect(x: 0, y: 0, width: width, height: 60)
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
            host.cacheDisplay(in: rect, to: rep)
            let scale = CGFloat(rep.pixelsWide) / width
            for (label, start) in [("zoom", 16.0), ("file", 91.0), ("rating", width - 120), ("close", width - 42)] {
                var low: CGFloat = 1
                var high: CGFloat = 0
                for x in Int(start * scale)..<Int((start + 28) * scale) {
                    for y in Int(19 * scale)..<Int(36 * scale) {
                        let value = try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).redComponent
                        low = min(low, value)
                        high = max(high, value)
                    }
                }
                XCTAssertEqual(high - low > 0.10, visible, label, line: line)
            }
        }
        window.orderFront(nil)
        try checkBadges(visible: false)
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        XCTAssertTrue(model.isScreenshotEditing)
        try checkBadges(visible: false)
        try XCTUnwrap(window.annotationCanvas).cancelOperation(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        XCTAssertFalse(model.isScreenshotEditing)
        try checkBadges(visible: true)
    }

    func testAutomaticAnnotationOnlyOncePerSession() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ViewerPreferences(defaults: defaults)
        XCTAssertFalse(prefs.snapshot.annotateOnOpen)
        prefs.set(\.annotateOnOpen, to: true)
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
        let model = ImageViewerViewModel(imageURL: url, defaults: defaults)
        let host = NSHostingView(rootView: ImageViewerView(viewModel: model, updateChecker: nil,
            onTitleBarVisibilityChanged: { _ in }, onFixedWindowChanged: { _ in }, onRequestDeletion: {}))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        // SwiftUI mounts the canvas on the layout pass after the model enters editing.
        func waitForEditor() async throws -> ScreenshotCanvasNSView {
            let deadline = Date().addingTimeInterval(3)
            while (find(in: host) as ScreenshotCanvasNSView?) == nil && Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            return try XCTUnwrap(find(in: host))
        }
        let editor = try await waitForEditor()
        XCTAssertTrue(model.isScreenshotEditing)
        XCTAssertEqual(editor.document.tool, .rectangle)
        editor.cancelOperation(nil)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(model.isScreenshotEditing)
        XCTAssertFalse(model.consumeAnnotationOnOpen())
        let pasted = await ClipboardImage.decode(try Data(contentsOf: url))
        model.openClipboardImage(try XCTUnwrap(pasted))
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(model.isScreenshotEditing)
        XCTAssertTrue(model.canSaveClipboardImage)
        XCTAssertNil(find(in: host) as ScreenshotCanvasNSView?)
        NotificationCenter.default.post(name: ViewerOverlayPreference.beginAnnotationNotification, object: window)
        let reopened = try await waitForEditor()
        XCTAssertFalse(reopened.document === editor.document)
        XCTAssertEqual(reopened.document.tool, .rectangle)
        XCTAssertTrue(model.isScreenshotEditing)
        XCTAssertFalse(model.canSaveClipboardImage)
        prefs.restoreDefaults()
        XCTAssertFalse(prefs.snapshot.annotateOnOpen)
    }

    private func find<T: NSView>(in view: NSView) -> T? {
        if let result = view as? T { return result }
        return view.subviews.lazy.compactMap { self.find(in: $0) as T? }.first
    }

    private func send(_ samples: [(NSEvent.EventType, CGPoint)], to window: NSWindow) throws {
        // Queue the release before dispatching mouseDown: native controls can run
        // their own tracking loop and consume the remaining gesture synchronously.
        for (type, point) in samples.reversed() {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            NSApp.postEvent(event, atStart: true)
        }
        while let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
            until: Date(), inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
    }

}

private struct ScreenshotTestOrder: FinderFolderOrderProviding {
    let urls: [URL]
    func orderedURLs(for folderURL: URL) async -> [URL]? { urls }
}
