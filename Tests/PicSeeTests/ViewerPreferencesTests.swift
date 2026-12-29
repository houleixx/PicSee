import AppKit
import Combine
import Testing
import XCTest
@testable import PicSee

@Test @MainActor
func dockIconPreferenceDefaultsToHiddenAndPersistsBothChoices() throws {
    let suite = "PicSee.DockIconPreference.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = ViewerPreferences(defaults: defaults)
    #expect(!preferences.snapshot.dockIconVisible)

    for visible in [true, false] {
        preferences.set(\.dockIconVisible, to: visible)
        #expect(preferences.snapshot.dockIconVisible == visible)
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(ViewerPreferences(defaults: reopened).snapshot.dockIconVisible == visible)
    }
}

@MainActor
final class ViewerPreferencesTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        suiteName = "PicSee.ViewerPreferencesTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testSavePreferencesAreIndependentAndOnlyRememberSelectableFormats() throws {
        let preferences = ViewerPreferences(defaults: defaults)
        XCTAssertTrue(preferences.snapshot.remembersSaveFormat)
        XCTAssertTrue(preferences.snapshot.remembersSaveLocation)
        let source = URL(fileURLWithPath: #filePath)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("test.png")
        SavePreferences.recordSave(to: image, format: .png, in: defaults)
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let view = ImageExportAccessoryView(defaultPixelSize: nil, initialFormat: SavePreferences.initialFormat(in: reopened))
        XCTAssertEqual(view.selectedFormat, .png)
        XCTAssertFalse(view.debugQualityControlsVisible)
        XCTAssertEqual(SavePreferences.initialDirectory(sourceURL: source, in: reopened)?.path, folder.path)
        SavePreferences.recordSave(to: image, format: .jpeg(quality: 0.6), in: defaults)
        SavePreferences.recordSave(to: source, in: defaults)
        XCTAssertEqual(SavePreferences.initialFormat(in: defaults), .jpeg(quality: 0.9))
        XCTAssertEqual(SavePreferences.initialDirectory(sourceURL: nil, in: defaults)?.path, source.deletingLastPathComponent().path)

        preferences.set(\.remembersSaveLocation, to: false)
        SavePreferences.recordSave(to: image, format: .png, in: defaults)
        XCTAssertEqual(SavePreferences.initialFormat(in: defaults), .png)
        XCTAssertNil(defaults.object(forKey: SavePreferences.directoryKey))
        XCTAssertEqual(SavePreferences.initialDirectory(sourceURL: source, in: defaults), source.deletingLastPathComponent())
        preferences.set(\.remembersSaveLocation, to: true)
        preferences.set(\.remembersSaveFormat, to: false)
        SavePreferences.recordSave(to: image, format: .png, in: defaults)
        XCTAssertEqual(SavePreferences.initialFormat(in: defaults), .jpeg(quality: 0.9))
        XCTAssertNil(defaults.object(forKey: SavePreferences.formatKey))
        XCTAssertEqual(SavePreferences.initialDirectory(sourceURL: nil, in: defaults)?.path, folder.path)
        try FileManager.default.removeItem(at: folder)
        XCTAssertEqual(SavePreferences.initialDirectory(sourceURL: source, in: defaults), source.deletingLastPathComponent())
        preferences.restoreDefaults()
        XCTAssertNil(defaults.object(forKey: SavePreferences.directoryKey))
        XCTAssertTrue(preferences.snapshot.remembersSaveFormat)
    }

    func testRestoreDefaultsResetsSettingsWithoutTouchingAssociationsOrUpdateHistory() async throws {
        let preferences = ViewerPreferences(defaults: defaults)
        let initial = preferences.snapshot
        let language = LanguageSettings(defaults: defaults)
        let checker = UpdateChecker(currentVersion: try XCTUnwrap(AppVersion("1.0.0")), defaults: defaults,
                                    fetchLatestRelease: { throw URLError(.notConnectedToInternet) },
                                    downloadAndOpen: { _, _ in })
        let selectionKey = "PicSee.DefaultImageAppSelectedFormats"
        defaults.set(["public.png"], forKey: selectionKey)
        let date = Date(timeIntervalSince1970: 12345)
        defaults.set(date, forKey: UpdateChecker.lastCheckDateDefaultsKey)
        defaults.set("test-owner", forKey: SingleWindowPreference.ownerKey)
        language.set(.english)
        checker.setFrequency(.never)
        preferences.setTheme(.dark)
        preferences.setToolbarMode(.hidden)
        preferences.setMouseWheelBehavior(.scroll)
        preferences.setImageDisplayMode(.fitWidth)
        preferences.setFullScreenSmallImageMode(.smart)
        preferences.setMaximumSmallImageScale(4)
        let flags: [WritableKeyPath<ViewerPreferencesSnapshot, Bool>] = [
            \.remembersSaveFormat, \.remembersSaveLocation,
            \.asksBeforeDeleting, \.dockIconVisible, \.titleBarVisible, \.closeButtonOnLeft, \.minimapEnabled,
            \.ratingsEnabled, \.fileInfoVisible, \.imageParametersVisible, \.alwaysOnTopEnabled, \.singleWindowEnabled,
            \.fixedWindowEnabled, \.automaticWindowSizeEnabled, \.windowFollowsZoomEnabled,
            \.automaticWindowResizeAnimationEnabled, \.rightMouseCloseGestureEnabled,
            \.imageNavigationAnimationEnabled
        ]
        for flag in flags { preferences.set(flag, to: !initial[keyPath: flag]) }
        let mirror = ViewerPreferences(defaults: defaults)
        let received = expectation(description: "Existing viewers reload the original defaults")
        let observation = mirror.$snapshot.dropFirst().first { $0 == initial }.sink { _ in received.fulfill() }
        defer { observation.cancel() }

        preferences.restoreDefaults()
        checker.reloadFrequency()
        await fulfillment(of: [received], timeout: 2)
        XCTAssertEqual(preferences.snapshot, initial)
        XCTAssertEqual(ViewerPreferences(defaults: defaults).snapshot, initial)
        XCTAssertEqual(language.selection, .system)
        XCTAssertEqual(checker.frequency, .daily)
        XCTAssertNil(defaults.object(forKey: SingleWindowPreference.ownerKey))
        XCTAssertEqual(defaults.stringArray(forKey: selectionKey), ["public.png"])
        XCTAssertEqual(defaults.object(forKey: UpdateChecker.lastCheckDateDefaultsKey) as? Date, date)
    }

    func testFullScreenSmallImageDefaultsAndInvalidValues() {
        XCTAssertEqual(FullScreenSmallImagePreference.mode(in: defaults), .original)
        XCTAssertEqual(FullScreenSmallImagePreference.maximumScale(in: defaults), 2)
        defaults.set("unsupported", forKey: FullScreenSmallImagePreference.modeKey)
        defaults.set(99, forKey: FullScreenSmallImagePreference.maximumScaleKey)
        let preferences = ViewerPreferences(defaults: defaults)
        XCTAssertEqual(preferences.snapshot.fullScreenSmallImageMode, .original)
        XCTAssertEqual(preferences.snapshot.maximumSmallImageScale, 2)
        preferences.setMaximumSmallImageScale(1.5)
        preferences.setMaximumSmallImageScale(-2)
        preferences.setMaximumSmallImageScale(.nan)
        XCTAssertEqual(preferences.snapshot.maximumSmallImageScale, 1.5)
        for mode in FullScreenSmallImageMode.allCases {
            XCTAssertEqual(mode.maximumPixelScale(isFullScreen: false, smartLimit: 4), 1)
        }
    }

    func testAutomaticWindowSizePersistsIndependentlyOfFixedWindow() {
        defaults.set(false, forKey: AutomaticWindowSizePreference.defaultsKey)
        let preferences = ViewerPreferences(defaults: defaults)
        XCTAssertFalse(preferences.snapshot.automaticWindowSizeEnabled)
        preferences.set(\.automaticWindowSizeEnabled, to: true)
        preferences.set(\.fixedWindowEnabled, to: true)
        XCTAssertTrue(preferences.snapshot.automaticWindowSizeEnabled)
        XCTAssertTrue(preferences.snapshot.fixedWindowEnabled)
        XCTAssertTrue(ViewerPreferences(defaults: defaults).snapshot.automaticWindowSizeEnabled)
    }

    func testCloseButtonPositionUpdatesExistingViewersAndPersistsAcrossTitleBarChanges() async throws {
        let preferences = ViewerPreferences(defaults: defaults)
        let mirror = ViewerPreferences(defaults: defaults)
        XCTAssertFalse(preferences.snapshot.closeButtonOnLeft)
        let received = expectation(description: "Existing viewer receives close button position")
        let observation = mirror.$snapshot.dropFirst().filter(\.closeButtonOnLeft).first()
            .sink { _ in received.fulfill() }
        defer { observation.cancel() }

        preferences.set(\.closeButtonOnLeft, to: true)
        await fulfillment(of: [received], timeout: 2)
        XCTAssertTrue(mirror.snapshot.closeButtonOnLeft)
        preferences.set(\.titleBarVisible, to: true)
        preferences.set(\.titleBarVisible, to: false)

        let reopened = ViewerPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        XCTAssertTrue(reopened.snapshot.closeButtonOnLeft)
        reopened.set(\.closeButtonOnLeft, to: false)
        XCTAssertFalse(ViewerPreferences(defaults: defaults).snapshot.closeButtonOnLeft)
    }

    func testSettingsChangesReachExistingCanvasAndPersistForNextLaunch() async throws {
        let preferences = ViewerPreferences(defaults: defaults)
        let canvas = CanvasNSView(frame: .zero, backend: .vision, defaults: defaults)
        let received = expectation(description: "Existing canvas receives settings")
        let mirror = ViewerPreferences(defaults: defaults)
        let observation = mirror.$snapshot.dropFirst().filter { $0.fixedWindowEnabled }.first()
            .sink { _ in received.fulfill() }
        defer { observation.cancel() }

        preferences.set(\.titleBarVisible, to: true)
        preferences.set(\.minimapEnabled, to: false)
        preferences.set(\.fileInfoVisible, to: false)
        preferences.setToolbarMode(.hidden)
        preferences.set(\.imageParametersVisible, to: true)
        preferences.setTheme(.dark)
        preferences.set(\.fixedWindowEnabled, to: true)

        await fulfillment(of: [received], timeout: 2)
        // Check the actual view, before opening its menu (which also refreshes).
        XCTAssertTrue(canvas.titleBarVisible)
        XCTAssertFalse(canvas.debugMinimapEnabled)
        XCTAssertFalse(canvas.fileInfoVisible)
        XCTAssertEqual(canvas.toolbarMode, .hidden)
        XCTAssertTrue(canvas.imageParametersVisible)
        XCTAssertTrue(canvas.fixedWindowEnabled)

        let reopened = ViewerPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        XCTAssertEqual(reopened.snapshot, preferences.snapshot)
        XCTAssertEqual(reopened.snapshot.theme, .dark)
        let menu = NSMenu()
        canvas.debugAppendPicSeeContextMenuItems(to: menu)
        XCTAssertEqual(menu.displayOptionsItems.first { $0.title == L10n.text("显示缩略图") }?.state, .off)
        XCTAssertEqual(menu.displayOptionsItems.first { $0.title == L10n.text("显示标题栏") }?.state, .on)
        XCTAssertEqual(menu.displayOptionsItems.first { $0.title == L10n.text("显示图片参数") }?.state, .on)
    }

    func testContextMenuChangesUpdateOpenSettingsWithoutManualReload() async {
        let preferences = ViewerPreferences(defaults: defaults)
        let canvas = CanvasNSView(frame: .zero, backend: .vision, defaults: defaults)
        let received = expectation(description: "Settings receives context menu changes")
        let observation = preferences.$snapshot.dropFirst().filter { $0.theme == .dark }.first()
            .sink { _ in received.fulfill() }
        defer { observation.cancel() }

        canvas.toggleTitleBarForMenu(nil)
        canvas.toggleMinimapForMenu(nil)
        canvas.toggleFileInfoForMenu(nil)
        let toolbar = NSMenuItem()
        toolbar.representedObject = ToolbarMode.autoHide.rawValue
        canvas.selectToolbarModeForMenu(toolbar)
        canvas.toggleImageParametersForMenu(nil)
        canvas.toggleFixedWindowForMenu(nil)
        let dark = NSMenuItem()
        dark.representedObject = ViewerTheme.dark.rawValue
        canvas.selectTheme(dark)

        await fulfillment(of: [received], timeout: 2)
        XCTAssertTrue(preferences.snapshot.titleBarVisible)
        XCTAssertFalse(preferences.snapshot.minimapEnabled)
        XCTAssertFalse(preferences.snapshot.fileInfoVisible)
        XCTAssertEqual(preferences.snapshot.toolbarMode, .autoHide)
        XCTAssertTrue(preferences.snapshot.imageParametersVisible)
        XCTAssertTrue(preferences.snapshot.fixedWindowEnabled)
    }

    func testToolbarVisibilityInWindowAndFullScreen() {
        defaults.set(true, forKey: ViewerOverlayPreference.toolbarVisibleDefaultsKey)
        XCTAssertEqual(ViewerOverlayPreference.toolbarMode(in: defaults), .always)
        for mode in ToolbarMode.allCases {
            for fullScreen in [false, true] {
                let persistent = mode == .always && !fullScreen
                for height: CGFloat in [300, 800] {
                    let edge = height - (fullScreen ? height * 0.20 : 64)
                    XCTAssertEqual(mode.isVisible(isFullScreen: fullScreen, pointerY: nil, viewerHeight: height), persistent)
                    XCTAssertEqual(mode.isVisible(isFullScreen: fullScreen, pointerY: edge - 1, viewerHeight: height), persistent)
                    XCTAssertEqual(mode.isVisible(isFullScreen: fullScreen, pointerY: edge, viewerHeight: height), mode != .hidden)
                    XCTAssertEqual(mode.isVisible(isFullScreen: fullScreen, pointerY: height, viewerHeight: height), mode != .hidden)
                }
            }
        }
    }

    func testLegacySettingsSurviveNewGeneralOptionsAndRelaunch() throws {
        // Use the actual pre-redesign keys so a rename cannot silently break upgrades.
        let legacy: [String: Any] = [
            "PicSee.DockIconVisible": true, "PicSee.CloseButtonOnLeft": true,
            "PicSee.WindowAlwaysOnTop": true, "PicSee.SingleWindowEnabled": true,
            "PicSee.WindowFollowsZoomEnabled": true, "PicSee.AutomaticWindowSizeEnabled": true,
            "PicSee.AutomaticWindowResizeAnimationEnabled": false,
            "PicSee.ImageNavigationAnimationEnabled": false, "PicSee.RightMouseCloseGesture": true,
            "PicSee.AskBeforeDeletingImage": true, "PicSee.DefaultImageAppSelectedFormats": ["public.png"],
            "PicSee.UpdateCheckFrequency": "weekly", "PicSee.Language": "en"
        ]
        for (key, value) in legacy { defaults.set(value, forKey: key) }
        let preferences = ViewerPreferences(defaults: defaults)
        preferences.set(\.remembersSaveFormat, to: false)
        preferences.set(\.remembersSaveLocation, to: false)
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let snapshot = ViewerPreferences(defaults: reopened).snapshot
        XCTAssertTrue(snapshot.dockIconVisible && snapshot.closeButtonOnLeft)
        XCTAssertTrue(snapshot.alwaysOnTopEnabled && snapshot.singleWindowEnabled)
        XCTAssertTrue(snapshot.windowFollowsZoomEnabled && snapshot.automaticWindowSizeEnabled)
        XCTAssertFalse(snapshot.automaticWindowResizeAnimationEnabled)
        XCTAssertFalse(snapshot.imageNavigationAnimationEnabled)
        XCTAssertTrue(snapshot.rightMouseCloseGestureEnabled && snapshot.asksBeforeDeleting)
        XCTAssertFalse(snapshot.remembersSaveFormat)
        XCTAssertFalse(snapshot.remembersSaveLocation)
        for (key, value) in legacy {
            XCTAssertEqual(reopened.object(forKey: key) as? NSObject, value as? NSObject, key)
        }
    }

    func testExistingPreferencesAreReadWithoutMigration() {
        defaults.set(true, forKey: "PicSee.TitleBarVisible")
        defaults.set(false, forKey: "PicSee.MinimapEnabled")
        defaults.set(false, forKey: "PicSee.FileInfoVisible")
        defaults.set(false, forKey: "PicSee.ToolbarVisible")
        defaults.set(true, forKey: "PicSee.ImageParametersVisible")
        defaults.set(true, forKey: "PicSee.FixedWindowFrameEnabled")
        defaults.set(ViewerTheme.light.rawValue, forKey: "PicSee.Theme")

        let preferences = ViewerPreferences(defaults: defaults)
        XCTAssertTrue(preferences.snapshot.titleBarVisible)
        XCTAssertFalse(preferences.snapshot.minimapEnabled)
        XCTAssertFalse(preferences.snapshot.fileInfoVisible)
        XCTAssertEqual(preferences.snapshot.toolbarMode, .hidden)
        XCTAssertTrue(preferences.snapshot.imageParametersVisible)
        XCTAssertTrue(preferences.snapshot.fixedWindowEnabled)
        XCTAssertEqual(preferences.snapshot.theme, .light)
    }

    func testReusedLiveTextMenuRefreshesCheckmarksAfterSettingsChange() {
        let canvas = CanvasNSView(frame: .zero, backend: .liveText, defaults: defaults)
        let menu = NSMenu()
        canvas.debugAppendPicSeeContextMenuItems(to: menu)
        let preferences = ViewerPreferences(defaults: defaults)
        preferences.setToolbarMode(.hidden)
        preferences.setTheme(.dark)

        let toolbar = menu.displayOptionsItems.first { $0.title == L10n.text("底部工具栏") }!
        let modes = toolbar.submenu!.items
        for item in modes { XCTAssertTrue(canvas.validateMenuItem(item)) }
        XCTAssertEqual(modes.filter { $0.state == .on }.map(\.title), [ToolbarMode.hidden.displayName])
        let themes = menu.items.first { $0.title == L10n.text("主题") }!.submenu!.items
        for item in themes { _ = canvas.validateMenuItem(item) }
        XCTAssertEqual(themes.filter { $0.state == .on }.count, 1)
        XCTAssertEqual(themes.first { $0.state == .on }?.representedObject as? Int, ViewerTheme.dark.rawValue)
    }

    func testNewSettingsEntryPreservesExistingMenuAndCommandShortcut() {
        let canvas = CanvasNSView(frame: .zero, backend: .vision, defaults: defaults)
        let menu = NSMenu()
        canvas.debugAppendPicSeeContextMenuItems(to: menu)
        canvas.debugAppendPicSeeContextMenuItems(to: menu)
        XCTAssertEqual(menu.items.filter { $0.action == #selector(AppDelegate.showSettings(_:)) }.count, 1)
        for title in [L10n.text("显示选项"), L10n.text("主题")] {
            XCTAssertNotNil(menu.items.first { $0.title == title })
        }
        let main = AppMenu.buildMainMenu(appName: "PicSee")
        let settings = main.items.first?.submenu?.items.first { $0.action == #selector(AppDelegate.showSettings(_:)) }
        XCTAssertEqual(settings?.keyEquivalent, ",")
        XCTAssertEqual(settings?.keyEquivalentModifierMask, .command)
    }

    func testPreferenceWrittenByAnotherProcessRefreshesOpenSettings() async throws {
        let preferences = ViewerPreferences(defaults: defaults)
        let received = expectation(description: "Distributed preference change")
        let observation = preferences.$snapshot.dropFirst().filter { $0.titleBarVisible }.first()
            .sink { _ in received.fulfill() }
        defer { observation.cancel() }

        let script = """
        import Foundation
        let defaults = UserDefaults(suiteName: CommandLine.arguments[1])!
        defaults.set(true, forKey: "PicSee.TitleBarVisible")
        defaults.synchronize()
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("local.picsee.viewer.preferencesChanged"),
            object: nil, userInfo: nil, deliverImmediately: true
        )
        """
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let scriptURL = directory.appendingPathComponent("change-preference.swift")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        process.arguments = ["-module-cache-path", directory.appendingPathComponent("cache").path, scriptURL.path, suiteName]
        let exited = expectation(description: "Preference writer exited")
        process.terminationHandler = { _ in exited.fulfill() }
        try process.run()
        await fulfillment(of: [received, exited], timeout: 30)
        if process.isRunning { process.terminate() }
        XCTAssertTrue(preferences.snapshot.titleBarVisible)
    }
}
