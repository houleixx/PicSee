import AppKit
import XCTest
@testable import PicSee

@MainActor
final class ClipboardImageTests: XCTestCase {
    private var fixture: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ocr-test.png")
    }

    func testShortcutAndMenu() throws {
        XCTAssertEqual(KeyboardNavigation.action(for: 9, modifiers: .command), .openClipboard)
        XCTAssertEqual(KeyboardNavigation.action(for: 9, modifiers: .command, isRepeat: true), .none)
        XCTAssertEqual(KeyboardNavigation.action(for: 9, modifiers: [.command, .shift]), .none)
        XCTAssertEqual(KeyboardNavigation.action(for: 9, modifiers: .command, charactersIgnoringModifiers: "x"), .none)
        XCTAssertEqual(KeyboardNavigation.action(for: 1, modifiers: .command), .saveClipboard)
        XCTAssertEqual(KeyboardNavigation.action(for: 1, modifiers: .command, isRepeat: true), .none)
        XCTAssertEqual(KeyboardNavigation.action(for: 1, modifiers: [.command, .shift]), .none)
        let canvas = CanvasNSView(frame: .zero, backend: .vision)
        let menu = NSMenu()
        canvas.debugAppendPicSeeContextMenuItems(to: menu)
        let item = try XCTUnwrap(menu.items.first { $0.action == #selector(CanvasNSView.openClipboardForMenu(_:)) })
        XCTAssertEqual(item.keyEquivalent, "v")
        XCTAssertTrue(item.image === PhosphorImages.image(named: "clipboard-image"))
        XCTAssertEqual(item.image?.size, NSSize(width: 16, height: 16))
        XCTAssertTrue(item.image?.isTemplate == true)
        XCTAssertEqual(menu.items.first { $0.action == #selector(CanvasNSView.exportImageForMenu(_:)) }?.keyEquivalent, "s")
        XCTAssertEqual(item.keyEquivalentModifierMask, .command)
        XCTAssertFalse(canvas.validateMenuItem(try XCTUnwrap(menu.items.first {
            $0.action == #selector(CanvasNSView.copyImagePathForMenu(_:))
        })))
    }

    func testSingleWindowPasteKeepsOriginalFileAndIsolatesNavigation() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let data = try Data(contentsOf: fixture)
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(), loadingMode: .immediate)
        let delegate = AppDelegate(windowManager: manager)
        manager.openViewer(for: fixture, presentsWindow: false)
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        let model = try XCTUnwrap(manager.currentViewModel)
        let original = model.sessionID
        let size = model.imagePixelSize
        board.setString("text only", forType: .string)
        XCTAssertNil(ClipboardImage.imageType(in: board))
        XCTAssertNil(delegate.pasteImage(in: window, from: board, singleWindow: true))
        XCTAssertNil(model.fileOperationError)
        XCTAssertEqual(model.toast?.kind, .emptyClipboard)
        board.clearContents()
        board.setData(data, forType: .png)
        model.isScreenshotEditing = true
        XCTAssertNil(delegate.pasteImage(in: window, from: board, singleWindow: true))
        XCTAssertEqual(model.sessionID, original)
        model.isScreenshotEditing = false
        let task = try XCTUnwrap(delegate.pasteImage(in: window, from: board, singleWindow: true))
        await task.value
        XCTAssertTrue(manager.currentWindow === window)
        XCTAssertNotEqual(model.sessionID, original)
        XCTAssertNil(model.toast)
        XCTAssertFalse(model.currentURL.isFileURL)
        XCTAssertNotNil(model.image)
        XCTAssertEqual(model.imagePixelSize, size)
        XCTAssertFalse(model.canTrashCurrentImage)
        XCTAssertNil(manager.captureUpdateViewer())
        XCTAssertNil(model.previousURL)
        XCTAssertNil(model.nextURL)
        XCTAssertTrue(model.showsClipboardSaveNotice)
        model.dismissClipboardSaveNotice()
        XCTAssertFalse(model.showsClipboardSaveNotice)
        XCTAssertTrue(model.canSaveClipboardImage)
        model.isScreenshotEditing = true
        XCTAssertFalse(model.canSaveClipboardImage)
        model.isScreenshotEditing = false
        let second = try XCTUnwrap(delegate.pasteImage(in: window, from: board, singleWindow: true))
        await second.value
        XCTAssertTrue(model.showsClipboardSaveNotice)
        let pastedURL = model.currentURL
        model.navigateToNext()
        model.startSlideshow()
        XCTAssertFalse(model.slideshow.isActive)
        XCTAssertEqual(model.currentURL, pastedURL)
        XCTAssertEqual(try Data(contentsOf: fixture), data)
        XCTAssertTrue(model.openImage(fixture))
        XCTAssertFalse(model.showsClipboardSaveNotice)
        XCTAssertFalse(model.canSaveClipboardImage)
        XCTAssertEqual(model.currentURL, fixture)
    }

    func testEmptyClipboardToastIsTransientAndDoesNotBlockSaveNotice() async throws {
        _ = NSApplication.shared
        let image = NSImage(size: NSSize(width: 640, height: 440))
        image.lockFocus()
        NSColor.black.setFill()
        NSRect(origin: .zero, size: image.size).fill()
        image.unlockFocus()
        let decoded = await ClipboardImage.decode(try XCTUnwrap(image.tiffRepresentation))
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(), loadingMode: .immediate)
        let delegate = AppDelegate(windowManager: manager)
        manager.openViewer(from: try XCTUnwrap(decoded))
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        window.setContentSize(NSSize(width: 320, height: 220))
        window.appearance = NSAppearance(named: .darkAqua)
        let model = try XCTUnwrap(manager.currentViewModel)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertNil(delegate.pasteImage(in: window, from: board))
        let firstID = try XCTUnwrap(model.toast?.id)
        try await Task.sleep(for: .milliseconds(450))
        if let path = ProcessInfo.processInfo.environment["PICSEE_SETTINGS_SNAPSHOTS"] {
            let view = try XCTUnwrap(window.contentView)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + "/clipboard-dark.png"))
        }
        XCTAssertNil(delegate.pasteImage(in: window, from: board))
        XCTAssertNotEqual(model.toast?.id, firstID)
        XCTAssertEqual(model.toast?.kind, .emptyClipboard)
        XCTAssertNil(model.fileOperationError)
        XCTAssertNil(window.attachedSheet)
        try await Task.sleep(for: .milliseconds(2300))
        XCTAssertNil(model.toast)
        XCTAssertTrue(model.showsClipboardSaveNotice)
    }

    func testClipboardNoticePersistsAndReturnsAfterEditing() async throws {
        _ = NSApplication.shared
        let decoded = await ClipboardImage.decode(try Data(contentsOf: fixture))
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(), loadingMode: .immediate)
        manager.openViewer(from: try XCTUnwrap(decoded))
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        let model = try XCTUnwrap(manager.currentViewModel)
        XCTAssertTrue(model.showsClipboardSaveNotice)
        if let path = ProcessInfo.processInfo.environment["PICSEE_SETTINGS_SNAPSHOTS"] {
            window.appearance = NSAppearance(named: .aqua)
            window.setContentSize(NSSize(width: 320, height: 220))
            try await Task.sleep(for: .milliseconds(300))
            let view = try XCTUnwrap(window.contentView)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + "/clipboard.png"))
        }
        try await Task.sleep(for: .milliseconds(5300))
        XCTAssertTrue(model.showsClipboardSaveNotice)
        model.isScreenshotEditing = true
        XCTAssertFalse(model.showsClipboardSaveNotice)
        model.isScreenshotEditing = false
        XCTAssertTrue(model.showsClipboardSaveNotice)
        model.dismissClipboardSaveNotice()
        model.isScreenshotEditing = true
        model.isScreenshotEditing = false
        XCTAssertFalse(model.showsClipboardSaveNotice)
        XCTAssertTrue(model.canSaveClipboardImage)
    }

    func testCancelKeepsNotice() async throws {
        _ = NSApplication.shared
        let decoded = await ClipboardImage.decode(try Data(contentsOf: fixture))
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(), loadingMode: .immediate)
        manager.openViewer(from: try XCTUnwrap(decoded))
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        let model = try XCTUnwrap(manager.currentViewModel)
        model.saveClipboardImage()
        let first = try await waitForSavePanel()
        first.cancel(nil)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(model.showsClipboardSaveNotice)
    }

    func testOnlySuccessfulExportOfCurrentPasteDismissesNotice() async throws {
        let decoded = await ClipboardImage.decode(try Data(contentsOf: fixture))
        let clipboard = try XCTUnwrap(decoded)
        let model = ImageViewerViewModel(loadingMode: .immediate, imageURL: clipboard.url, initialImage: clipboard.photo)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let options = ImageExportOptions(format: .png, pixelSize: nil)
        let destination = folder.appendingPathComponent("image.png")
        let first = try XCTUnwrap(model.clipboardSaveRequest())
        model.openClipboardImage(clipboard)
        try first.save(to: destination, options: options, defaults: defaults)
        XCTAssertNotNil(NSImage(contentsOf: destination))
        XCTAssertTrue(model.showsClipboardSaveNotice)

        let current = try XCTUnwrap(model.clipboardSaveRequest())
        // A file cannot be the parent directory of a new image.
        XCTAssertThrowsError(try current.save(to: destination.appendingPathComponent("bad.png"), options: options, defaults: defaults))
        XCTAssertTrue(model.showsClipboardSaveNotice)
        try current.save(to: folder.appendingPathComponent("second.png"), options: options, defaults: defaults)
        XCTAssertFalse(model.showsClipboardSaveNotice)
        XCTAssertTrue(model.canSaveClipboardImage)
    }

    func testSaveShortcutPresentsPanelAfterNoticeDismissal() async throws {
        _ = NSApplication.shared
        let decoded = await ClipboardImage.decode(try Data(contentsOf: fixture))
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(), loadingMode: .immediate)
        manager.openViewer(from: try XCTUnwrap(decoded))
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        let model = try XCTUnwrap(manager.currentViewModel)
        model.dismissClipboardSaveNotice()
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "s",
            charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        let panel = try await waitForSavePanel()
        defer { panel.cancel(nil) }
        let accessory = try XCTUnwrap(panel.accessoryView as? ImageExportAccessoryView)
        XCTAssertTrue(panel.nameFieldStringValue.hasSuffix("." + accessory.selectedFormat.pathExtension))
        XCTAssertEqual(panel.allowedContentTypes, [accessory.selectedFormat.contentType])
    }

    private func waitForSavePanel() async throws -> NSSavePanel {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let panel = NSApp.windows.compactMap({ $0 as? NSSavePanel }).first(where: { $0.isVisible }) {
                return panel
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try XCTUnwrap(nil, "Expected a visible save panel")
    }

    func testMultiWindowTIFFAndInvalidData() async throws {
        _ = NSApplication.shared
        let manager = WindowManager(updateChecker: nil, finderOrderProvider: FilenameFolderOrderProvider(), loadingMode: .immediate)
        let delegate = AppDelegate(windowManager: manager)
        manager.openViewer(for: fixture, presentsWindow: false)
        let window = try XCTUnwrap(manager.currentWindow)
        defer { window.close() }
        let model = try XCTUnwrap(manager.currentViewModel)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(try XCTUnwrap(model.image?.tiffRepresentation), forType: .tiff)
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let task = try XCTUnwrap(delegate.pasteImage(in: window, from: board, singleWindow: false))
        await task.value
        let pasted = try XCTUnwrap(NSApp.windows.first { $0 is ViewerWindow && !before.contains(ObjectIdentifier($0)) })
        defer { pasted.close() }
        XCTAssertTrue(pasted.isVisible)
        XCTAssertEqual(model.currentURL, fixture)
        XCTAssertNotNil(manager.captureUpdateViewer())

        board.clearContents()
        board.setData(Data([0, 1]), forType: .tiff)
        let invalid = try XCTUnwrap(delegate.pasteImage(in: window, from: board, singleWindow: false))
        await invalid.value
        XCTAssertEqual(model.fileOperationError, L10n.text("无法读取剪贴板中的图片。"))
    }
}
