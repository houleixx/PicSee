import AppKit
import XCTest
@testable import PicSee

@MainActor
final class SettingsWindowTests: XCTestCase {
    private struct ReadOnlyDefaultAppHandler: DefaultImageAppHandling {
        func defaultApp(for contentType: String) -> DefaultImageApp { contentType == "public.png" ? .picSee : .other }
        func setDefaultApp(for contentType: String, to app: DefaultImageApp) throws {
            XCTFail("Opening settings must not change file associations")
        }
    }

    private final class ReopenTestWindow: NSWindow {
        private(set) var frontOrderingWhileMinimized = 0

        override func makeKeyAndOrderFront(_ sender: Any?) {
            if isMiniaturized { frontOrderingWhileMinimized += 1 }
            super.makeKeyAndOrderFront(sender)
        }
    }

    func testDockIconPreferenceUpdatesPolicyAndReopenRestoresMinimizedWindow() async throws {
        let application = NSApplication.shared
        let previousPolicy = application.activationPolicy()
        let suite = "PicSee.SettingsDockTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            application.setActivationPolicy(previousPolicy)
            defaults.removePersistentDomain(forName: suite)
        }
        let preferences = ViewerPreferences(defaults: defaults)
        let controller = SettingsWindowController(
            preferences: preferences, updateChecker: nil,
            defaultAppHandler: ReadOnlyDefaultAppHandler(), captureFixedWindowFrame: {}
        )
        let window = ReopenTestWindow(
            contentRect: NSRect(origin: .zero, size: SettingsWindowController.contentSize),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false
        )
        controller.window = window
        defer { window.orderOut(nil) }
        let delegate = AppDelegate(settingsWindowController: controller, windowManager: WindowManager(updateChecker: nil))
        delegate.configureDockIcon(for: application, preferences: preferences)
        XCTAssertEqual(application.activationPolicy(), .accessory)

        preferences.set(\.dockIconVisible, to: true)
        XCTAssertEqual(application.activationPolicy(), .regular)
        controller.show(page: .browsing)
        for _ in 0..<3 {
            let minimized = expectation(forNotification: NSWindow.didMiniaturizeNotification, object: window)
            window.miniaturize(nil)
            await fulfillment(of: [minimized], timeout: 3)
            XCTAssertTrue(window.isMiniaturized)

            let restored = expectation(forNotification: NSWindow.didDeminiaturizeNotification, object: window)
            XCTAssertFalse(delegate.applicationShouldHandleReopen(application, hasVisibleWindows: true))
            await fulfillment(of: [restored], timeout: 3)
            XCTAssertEqual(window.frontOrderingWhileMinimized, 0)
            XCTAssertFalse(window.isMiniaturized)
            XCTAssertTrue(window.isVisible)
        }

        preferences.set(\.dockIconVisible, to: false)
        XCTAssertEqual(application.activationPolicy(), .accessory)
        XCTAssertFalse(preferences.snapshot.dockIconVisible)
        XCTAssertTrue(window.isVisible)
    }

    // Native UI integration uses XCTest's serial lifecycle because application language
    // is a process-wide preference shared by existing windows and menus.
    func testLiveLanguageSwitchUpdatesNativeControlsAndPreservesEditingState() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: AppLanguage.defaultsKey)
        defer {
            if let original { defaults.set(original, forKey: AppLanguage.defaultsKey) }
            else { defaults.removeObject(forKey: AppLanguage.defaultsKey) }
            LanguageSettings.shared.reload()
        }
        defaults.set("zh-Hans", forKey: AppLanguage.defaultsKey)
        LanguageSettings.shared.reload()
        let controller = SettingsWindowController(updateChecker: nil,
            defaultAppHandler: ReadOnlyDefaultAppHandler(), captureFixedWindowFrame: {})
        let window = try XCTUnwrap(controller.window)
        let dialog = ImageDeletionDialog(filename: "照片.jpg")
        dialog.suppressionButton.state = .on
        let accessory = ScreenshotExportAccessoryView(sourceSize: CGSize(width: 100, height: 80), displayScale: 0.5)
        accessory.selectedMode = .imageScale
        let exportOptions = accessory.exportOptions
        let canvas = CanvasNSView(frame: .zero, backend: .liveText)
        let menu = NSMenu()
        canvas.debugAppendPicSeeContextMenuItems(to: menu)
        let associationController = DefaultImageAppSettingsViewController(handler: ReadOnlyDefaultAppHandler())
        func allButtons(_ view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(allButtons)
        }
        let buttons = allButtons(associationController.view)
        let png = try XCTUnwrap(buttons.first { $0.title.hasPrefix("PNG  .") })
        png.state = .off
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("language-\(UUID()).png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: url)
        model.zoomScale = 2.5
        model.panOffset = CGSize(width: 10, height: 20)
        model.rotationDegrees = 90
        let session = model.sessionID
        let document = try ScreenshotDocument(image: XCTUnwrap(model.image), rotationDegrees: 0)
        document.state.selection = CGRect(x: 2, y: 3, width: 20, height: 20)
        document.tool = .pen
        let selection = document.state.selection

        LanguageSettings.shared.set(.english)
        XCTAssertEqual(window.title, "PicSee Settings")
        XCTAssertEqual(dialog.messageText, "Move Image to Trash?")
        XCTAssertEqual(dialog.buttons.map(\.title), ["Cancel", "Move to Trash"])
        XCTAssertEqual(dialog.filename, "照片.jpg")
        XCTAssertEqual(dialog.suppressionButton.state, .on)
        XCTAssertTrue(menu.displayOptionsItems.contains { $0.title == "Show Title Bar" })
        XCTAssertTrue(menu.items.contains { $0.title == "Display Options" })
        XCTAssertEqual(png.state, .off)
        XCTAssertTrue(buttons.contains { $0.title == "Set as Default" })
        XCTAssertEqual(accessory.exportOptions.pixelSize, exportOptions.pixelSize)
        XCTAssertEqual(accessory.selectedMode, .imageScale)
        XCTAssertNil(model.fileSizeText?.range(of: "\\p{Han}", options: .regularExpression))
        XCTAssertEqual(model.sessionID, session)
        XCTAssertEqual(model.currentURL, url)
        XCTAssertEqual(model.zoomScale, 2.5)
        XCTAssertEqual(model.panOffset, CGSize(width: 10, height: 20))
        XCTAssertEqual(model.rotationDegrees, 90)
        XCTAssertEqual(document.state.selection, selection)
        XCTAssertEqual(document.tool, .pen)

        LanguageSettings.shared.set(.simplifiedChinese)
        XCTAssertEqual(window.title, "PicSee 设置")
        XCTAssertEqual(dialog.buttons.map(\.title), ["取消", "移到废纸篓"])
        XCTAssertTrue(menu.displayOptionsItems.contains { $0.title == "显示标题栏" })
        XCTAssertEqual(png.state, .off)
        window.close()
    }

    func testSettingDefaultFormatsRestoresSelectionAfterReopeningAndShowsTemporaryToast() async throws {
        _ = NSApplication.shared
        let suite = "PicSee.DefaultImageAppSelectionTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let formats = DefaultImageAppSettings.formats
        let pngFormat = try XCTUnwrap(formats.first { $0.label == "PNG" })
        let jpegFormat = try XCTUnwrap(formats.first { $0.label == "JPEG" })
        let handler = RecordingDefaultHandler(defaults: Set(pngFormat.contentTypes + jpegFormat.contentTypes))
        let controller = DefaultImageAppSettingsViewController(handler: handler, defaults: defaults)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: SettingsWindowController.contentSize),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)

        func buttons(in view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }

        let controls = buttons(in: try XCTUnwrap(window.contentView))
        window.contentView?.layoutSubtreeIfNeeded()
        for (label, hiddenSuffix) in [("JPEG 2000", ".j2c"), ("Netpbm", ".pfm")] {
            let option = try XCTUnwrap(controls.first { $0.title.hasPrefix(label + "  .") })
            XCTAssertTrue(option.toolTip?.contains(hiddenSuffix) == true)
            XCTAssertFalse(option.title.contains(hiddenSuffix))
            XCTAssertLessThanOrEqual(option.intrinsicContentSize.width, option.bounds.width + 1, label)
        }
        let png = try XCTUnwrap(controls.first { $0.title.hasPrefix("PNG  .") })
        XCTAssertEqual(png.state, .on)
        png.performClick(nil)
        let button = try XCTUnwrap(controls.first { $0.accessibilityIdentifier() == "set-default-image-formats" })
        let initialFrame = window.frame
        button.performClick(nil)
        let submission = try XCTUnwrap(controller.applyTask)
        XCTAssertTrue(controls.allSatisfy(\.isEnabled))
        png.performClick(nil)
        XCTAssertEqual(png.state, .off)
        button.performClick(nil)
        XCTAssertEqual(controller.applyTask, submission)
        await submission.value

        XCTAssertEqual(window.frame, initialFrame)
        XCTAssertEqual(handler.previewAttempts, Array(pngFormat.contentTypes.reversed()))
        XCTAssertEqual(png.state, .off)
        let toast = try XCTUnwrap(window.childWindows?.first)
        XCTAssertTrue(toast.ignoresMouseEvents)
        XCTAssertEqual(toast.frame.midX, window.frame.midX, accuracy: 1)
        XCTAssertEqual(toast.frame.midY, window.frame.midY, accuracy: 1)

        try await Task.sleep(for: .milliseconds(2200))
        XCTAssertFalse(toast.isVisible)
        XCTAssertTrue(window.childWindows?.isEmpty ?? true)

        window.close()
        let reopenedDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        // A stale selection must not override the current system associations.
        reopenedDefaults.set([pngFormat.id], forKey: "PicSee.DefaultImageAppSelectedFormats")
        let reopened = DefaultImageAppSettingsViewController(handler: handler, defaults: reopenedDefaults)
        window.contentViewController = reopened
        window.makeKeyAndOrderFront(nil)

        let reopenedControls = buttons(in: reopened.view)
        XCTAssertEqual(try XCTUnwrap(reopenedControls.first { $0.title.hasPrefix("PNG  .") }).state, .off)
        XCTAssertEqual(try XCTUnwrap(reopenedControls.first { $0.title.hasPrefix("JPEG  .") }).state, .on)
        XCTAssertEqual(handler.previewAttempts, Array(pngFormat.contentTypes.reversed()))

        let jpeg = try XCTUnwrap(reopenedControls.first { $0.title.hasPrefix("JPEG  .") })
        jpeg.performClick(nil)
        let reopenedApply = try XCTUnwrap(reopenedControls.first {
            $0.accessibilityIdentifier() == "set-default-image-formats"
        })
        reopenedApply.performClick(nil)
        await reopened.applyTask?.value
        XCTAssertEqual(handler.previewAttempts, Array(pngFormat.contentTypes.reversed()) + Array(jpegFormat.contentTypes.reversed()))
        reopened.setPageActive(false)
        reopened.setPageActive(true)
        XCTAssertEqual(jpeg.state, .off)
        XCTAssertEqual(try XCTUnwrap(reopenedControls.first { $0.title.hasPrefix("PNG  .") }).state, .off)
    }

    func testPartialAssociationIsUntouchedUntilExplicitlyCleared() async throws {
        _ = NSApplication.shared
        let photoshop = try XCTUnwrap(DefaultImageAppSettings.formats.first { $0.label == "Photoshop" })
        let handler = RecordingDefaultHandler(defaults: [photoshop.id, "public.png"])
        let suite = "PicSee.PartialAssociationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = DefaultImageAppSettingsViewController(handler: handler, defaults: defaults)
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        func buttons(_ view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }
        let controls = buttons(controller.view)
        let group = try XCTUnwrap(controls.first { $0.title.hasPrefix("Photoshop  .") })
        let apply = try XCTUnwrap(controls.first { $0.accessibilityIdentifier() == "set-default-image-formats" })
        XCTAssertEqual(group.state, .mixed)
        apply.performClick(nil)
        await controller.applyTask?.value
        XCTAssertTrue(handler.attempted.isEmpty)
        XCTAssertTrue(handler.previewAttempts.isEmpty)
        XCTAssertEqual(group.state, .mixed)

        group.performClick(nil)
        if group.state == .on { group.performClick(nil) }
        XCTAssertEqual(group.state, .off)
        apply.performClick(nil)
        await controller.applyTask?.value
        XCTAssertEqual(handler.previewAttempts, [photoshop.id])
        XCTAssertEqual(group.state, .off)
    }

    func testDefaultAppCardBorderResolvesUsingSelectedTheme() throws {
        _ = NSApplication.shared
        let controller = DefaultImageAppSettingsViewController(handler: ReadOnlyDefaultAppHandler())
        func cardLayers(in view: NSView) -> [CALayer] {
            let own = view.layer.map { $0.borderWidth == 0.5 ? [$0] : [] } ?? []
            return own + view.subviews.flatMap { cardLayers(in: $0) }
        }
        let layers = cardLayers(in: controller.view)
        XCTAssertEqual(layers.count, 1)
        for theme in [ViewerTheme.light, .dark, .light] {
            let opposite = try XCTUnwrap(NSAppearance(named: theme == .light ? .darkAqua : .aqua))
            opposite.performAsCurrentDrawingAppearance { controller.applyTheme(theme) }
            let color = try XCTUnwrap(layers.first?.borderColor)
            let rgb = try XCTUnwrap(NSColor(cgColor: color)?.usingColorSpace(.sRGB))
            let expected: CGFloat = theme == .light ? 0 : 1
            XCTAssertEqual(rgb.redComponent, expected, accuracy: 0.01)
            XCTAssertEqual(rgb.greenComponent, expected, accuracy: 0.01)
            XCTAssertEqual(rgb.blueComponent, expected, accuracy: 0.01)
            XCTAssertEqual(rgb.alphaComponent, theme == .light ? 0.14 : 0.12, accuracy: 0.001)
            let card = try XCTUnwrap(layers.first)
            XCTAssertEqual(card.cornerRadius, 12)
            let fill = try XCTUnwrap(card.backgroundColor)
            let fillRGB = try XCTUnwrap(NSColor(cgColor: fill)?.usingColorSpace(.sRGB))
            XCTAssertEqual(fillRGB.redComponent, theme == .light ? 1 : 50 / 255, accuracy: 0.01)
            XCTAssertEqual(fillRGB.blueComponent, theme == .light ? 1 : 56 / 255, accuracy: 0.01)
        }
    }

    func testEveryInitialPageStaysCenteredAfterDisplayAndLayout() async throws {
        _ = NSApplication.shared
        let suite = "PicSee.SettingsCenterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for page in SettingsPage.allCases {
            let controller = SettingsWindowController(
                preferences: ViewerPreferences(defaults: defaults), updateChecker: nil,
                defaultAppHandler: ReadOnlyDefaultAppHandler(), captureFixedWindowFrame: {}
            )
            let window = try XCTUnwrap(controller.window)
            controller.show(page: page)
            let screen = try XCTUnwrap(window.screen)
            try await Task.sleep(for: .milliseconds(250))
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(window.contentView?.bounds.size, NSSize(width: 740, height: 568), page.rawValue)
            XCTAssertEqual(window.frame.midX, screen.visibleFrame.midX, accuracy: 1, "\(page) after layout")
            XCTAssertEqual(window.frame.midY, screen.visibleFrame.midY, accuracy: 1, "\(page) after layout")
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 12, y: screen.visibleFrame.minY + 12))
            window.orderOut(nil)
            controller.show()
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertEqual(window.frame.midX, screen.visibleFrame.midX, accuracy: 1, "\(page) reopened")
            XCTAssertEqual(window.frame.midY, screen.visibleFrame.midY, accuracy: 1, "\(page) reopened")
            window.orderOut(nil)
        }
    }

    func testAssociationControlsFitDetailPaneAndKeepEditsAcrossPages() async throws {
        _ = NSApplication.shared
        let controller = SettingsWindowController(updateChecker: nil,
            defaultAppHandler: ReadOnlyDefaultAppHandler(), captureFixedWindowFrame: {})
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil) }
        let root = try XCTUnwrap(window.contentView)
        func buttons(_ view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }
        controller.show(page: .defaultApps)
        try await Task.sleep(for: .milliseconds(150))
        root.layoutSubtreeIfNeeded()
        let controls = buttons(root)
        let apply = try XCTUnwrap(controls.first { $0.accessibilityIdentifier() == "set-default-image-formats" })
        let formats = try DefaultImageAppSettings.formats.map { format in
            try XCTUnwrap(controls.first { $0.toolTip?.hasPrefix(format.label + ":") == true })
        }
        for (button, format) in zip(formats, DefaultImageAppSettings.formats) {
            XCTAssertEqual(button.title, format.label + "  " + format.commonExtensions)
        }
        XCTAssertTrue(formats.contains { $0.title == "JPEG  .jpg, .jpeg" })
        XCTAssertTrue(formats.contains { $0.title == "Photoshop  .psd" })
        XCTAssertTrue(formats.contains { $0.title == "RAW  .dng, .cr2, .cr3" })
        let columns = Set(formats.map { $0.convert($0.bounds, to: root).minX.rounded() })
        XCTAssertEqual(columns.count, 3)
        let frames = (formats + [apply]).map { $0.convert($0.bounds, to: root) }
        XCTAssertEqual(root.bounds.height, 568, accuracy: 1)
        let rows = Set(frames.dropLast().map { $0.midY.rounded() }).sorted()
        XCTAssertEqual(rows.count, 8)
        XCTAssertTrue(formats.contains { $0.title == "AI  .ai" })
        for (first, next) in zip(rows, rows.dropFirst()) {
            XCTAssertEqual(next - first, 36, accuracy: 1)
        }
        let selectAll = try XCTUnwrap(controls.first { $0.title == L10n.text("全选") })
        let clear = try XCTUnwrap(controls.first { $0.title == L10n.text("清除") })
        func labels(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(labels)
        }
        let tip = try XCTUnwrap(labels(root).first { $0.stringValue == DefaultImageAppSettings.fallbackInstructions })
        let title = try XCTUnwrap(labels(root).first { $0.stringValue == L10n.text("支持的图片格式") })
        XCTAssertEqual(title.alignment, .left)
        func alignmentFrame(_ view: NSView) -> NSRect {
            root.convert(view.alignmentRect(forFrame: view.frame), from: view.superview)
        }
        let footer = try XCTUnwrap(apply.superview)
        func assertBottomControls() {
            root.layoutSubtreeIfNeeded()
            let button = alignmentFrame(apply)
            let selectFrame = alignmentFrame(selectAll)
            let clearFrame = alignmentFrame(clear)
            let tipFrame = alignmentFrame(tip)
            XCTAssertEqual(alignmentFrame(title).minX, selectFrame.minX, accuracy: 3)
            XCTAssertEqual(selectFrame.minX - button.minX, SettingsLayout.cardHorizontalInset, accuracy: 3)
            XCTAssertTrue(root.bounds.contains(tipFrame))
            XCTAssertLessThan(button.maxX, tipFrame.minX)
            XCTAssertEqual(tipFrame.midY, button.midY, accuracy: 14)
            let lastRow = frames[formats.count - 1]
            XCTAssertEqual(selectFrame.midY, clearFrame.midY, accuracy: 1)
            XCTAssertLessThan(selectFrame.maxX, clearFrame.minX)
            XCTAssertEqual(selectFrame.minX, frames[0].minX, accuracy: 10)
            XCTAssertTrue(root.isFlipped ? selectFrame.minY > lastRow.maxY : selectFrame.maxY < lastRow.minY)
            XCTAssertTrue(root.isFlipped ? button.minY > selectFrame.maxY : button.maxY < selectFrame.minY)
            let footerFrame = alignmentFrame(footer)
            // The selection buttons have 16 pt of card padding, then 16 pt to the footer.
            let gap = root.isFlipped ? footerFrame.minY - selectFrame.maxY : selectFrame.minY - footerFrame.maxY
            XCTAssertEqual(gap, 32, accuracy: 1)
            XCTAssertTrue(root.bounds.contains(footerFrame))
            XCTAssertEqual(button.minX, alignmentFrame(title).minX - SettingsLayout.cardHorizontalInset, accuracy: 2)
            XCTAssertEqual(root.bounds.maxX - footerFrame.maxX, SettingsLayout.pageInset, accuracy: 2)
        }
        assertBottomControls()
        for (index, button) in (formats + [apply]).enumerated() {
            XCTAssertFalse(button.isHiddenOrHasHiddenAncestor, button.title)
            XCTAssertTrue(root.bounds.contains(frames[index]), button.title)
            XCTAssertLessThanOrEqual(button.intrinsicContentSize.width, button.bounds.width + 1, button.title)
            XCTAssertFalse(frames.prefix(index).contains { $0.intersects(frames[index]) }, button.title)
        }
        let gif = try XCTUnwrap(formats.first { $0.title.hasPrefix("GIF  .") })
        // macOS versions differ on whether APNG resolves separately from PNG.
        // If PNG is fully associated, Apply starts an asynchronous no-op request.
        // Wait for that request before simulating a user's next edit.
        apply.performClick(nil)
        let associationController = try XCTUnwrap(apply.target as? DefaultImageAppSettingsViewController)
        await associationController.applyTask?.value
        assertBottomControls()
        gif.performClick(nil)
        XCTAssertEqual(gif.state, .on)
        controller.navigation.page = .about
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(apply.isHiddenOrHasHiddenAncestor)
        controller.navigation.page = .defaultApps
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(apply.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(gif.state, .on)
    }

    func testSettingsWindowReusesNavigationAndFollowsTheme() async throws {
        _ = NSApplication.shared
        let suite = "PicSee.SettingsWindowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ViewerPreferences(defaults: defaults)
        var latest: GitHubRelease?
        let checker = UpdateChecker(
            currentVersion: AppVersion("0.2.58")!, defaults: defaults,
            fetchLatestRelease: {
                if let latest { return latest }
                try await Task.sleep(for: .milliseconds(500))
                throw URLError(.notConnectedToInternet)
            },
            downloadAndOpen: { _, progress in
                progress(0.45)
                try await Task.sleep(for: .milliseconds(500))
                throw URLError(.networkConnectionLost)
            }
        )
        let controller = SettingsWindowController(
            preferences: preferences, updateChecker: checker,
            defaultAppHandler: ReadOnlyDefaultAppHandler(), captureFixedWindowFrame: {}
        )
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil) }
        controller.show(page: .defaultApps)
        XCTAssertEqual(controller.navigation.page, .defaultApps)
        let screen = try XCTUnwrap(window.screen)
        XCTAssertEqual(window.frame.midX, screen.visibleFrame.midX, accuracy: 1)
        XCTAssertEqual(window.frame.midY, screen.visibleFrame.midY, accuracy: 1)
        window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 12, y: screen.visibleFrame.minY + 12))
        controller.show()
        XCTAssertTrue(controller.window === window)
        XCTAssertEqual(controller.navigation.page, .defaultApps)
        XCTAssertEqual(window.frame.midX, screen.visibleFrame.midX, accuracy: 1)
        XCTAssertEqual(window.frame.midY, screen.visibleFrame.midY, accuracy: 1)

        preferences.setTheme(.dark)
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        preferences.setTheme(.system)
        XCTAssertNil(window.appearance)

        // Optional visual artifacts from the real AppKit/SwiftUI window.
        if let output = ProcessInfo.processInfo.environment["PICSEE_SETTINGS_SNAPSHOTS"] {
            try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
            func snapshot(_ name: String) throws {
                let frameView = try XCTUnwrap(window.contentView?.superview)
                frameView.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
                frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("\(name).png"))
            }
            preferences.setTheme(.system)
            controller.show(page: .appearance)
            try await Task.sleep(for: .milliseconds(150))
            try snapshot("0-appearance")
            for theme in [ViewerTheme.light, .dark] {
                preferences.setTheme(theme)
                for page in SettingsPage.allCases {
                    controller.show(page: page)
                    try await Task.sleep(for: .milliseconds(150))
                    try snapshot("\(theme.rawValue)-\(page)")
                }
            }
            // Capture changing status text to verify the check button stays put.
            let check = Task { await checker.checkForUpdatesManually() }
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(checker.status, .checking)
            try snapshot("2-about-checking")
            _ = await check.value
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertNotNil(checker.checkError)
            try snapshot("2-about-error")

            let version = try XCTUnwrap(AppVersion("0.2.59"))
            latest = GitHubRelease(tagName: "v0.2.59", version: version,
                                   dmgURL: GitHubReleaseClient.dmgDownloadURL(for: version))
            await checker.checkForUpdatesManually()
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(checker.status, .available)
            try snapshot("2-about-available")
            let download = Task { await checker.downloadAvailableUpdate() }
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(checker.status, .downloading)
            try snapshot("2-about-downloading")
            await download.value
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(checker.status, .failed)
            try snapshot("2-about-retry")

            let original = LanguageSettings.shared.selection
            defer { LanguageSettings.shared.set(original) }
            LanguageSettings.shared.set(.simplifiedChinese)
            preferences.setTheme(.light)
            controller.show(page: .defaultApps)
            try await Task.sleep(for: .milliseconds(150))
            try snapshot("zh-defaultApps")
            LanguageSettings.shared.set(.english)
            for page in SettingsPage.allCases {
                controller.show(page: page)
                try await Task.sleep(for: .milliseconds(150))
                try snapshot("en-\(page)")
            }
        }
    }
}
