import AppKit
import SwiftUI

/// Only original, locally readable files are handed to the receiver. Finder
/// owns the copy/move, including collision dialogs; PicSee never deletes a
/// source as a consequence of a drag callback.
@MainActor
final class OverviewFileDrag: NSObject, NSDraggingSource {
    private var completion: ((NSDragOperation) -> Void)?

    static func operation(for modifiers: NSEvent.ModifierFlags) -> NSDragOperation {
        modifiers.contains(.command) ? .move : .copy
    }

    static func eligible(_ urls: [URL], fileManager: FileManager = .default) -> Bool {
        !urls.isEmpty && urls.allSatisfy {
            $0.isFileURL && fileManager.isReadableFile(atPath: $0.path)
                && OverviewFileManagement.isRegularFile($0, files: fileManager)
        }
    }

    @discardableResult
    func begin(from view: NSView, event: NSEvent, urls: [URL],
               completion: @escaping (NSDragOperation) -> Void) -> Bool {
        guard self.completion == nil, Self.eligible(urls), let first = urls.first else { return false }
        let preview = NSWorkspace.shared.icon(forFile: first.path)
        let point = view.convert(event.locationInWindow, from: nil)
        let items = urls.enumerated().map { index, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let offset = CGFloat(min(index, 3)) * 3
            item.setDraggingFrame(NSRect(x: point.x - 24 + offset, y: point.y - 24 + offset,
                                         width: 48, height: 48), contents: preview)
            return item
        }
        self.completion = completion
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = .pile
        return true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? Self.operation(for: NSEvent.modifierFlags) : []
    }

    // Re-evaluate the live modifiers whenever AppKit requests the source mask.
    // Never offer both operations at once (same-volume Finder defaults to move).
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { false }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let callback = completion
        completion = nil
        callback?(operation)
    }
}

/// Delay selection until mouse-up, so pressing Command on an already selected
/// thumbnail to start a move does not toggle it off before the drag starts.
struct OverviewMouseSurface: NSViewRepresentable {
    let click: (NSEvent.ModifierFlags) -> Void
    let drag: (NSView, NSEvent) -> Void

    func makeNSView(context: Context) -> MouseView { MouseView() }
    func updateNSView(_ nsView: MouseView, context: Context) {
        nsView.click = click
        nsView.drag = drag
    }

    final class MouseView: NSView {
        var click: ((NSEvent.ModifierFlags) -> Void)?
        var drag: ((NSView, NSEvent) -> Void)?
        private var down: NSEvent?
        private var started = false

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Let the surrounding SwiftUI cell retain its rating context menu
            // and let scroll events reach the enclosing scroll view.
            if let event = NSApp.currentEvent, event.type != .leftMouseDown
                || event.modifierFlags.contains(.control) { return nil }
            return super.hitTest(point)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            down = event
            started = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let down, !started else { return }
            let delta = hypot(event.locationInWindow.x - down.locationInWindow.x,
                              event.locationInWindow.y - down.locationInWindow.y)
            guard delta >= 4 else { return }
            started = true
            drag?(self, event)
        }

        override func mouseUp(with event: NSEvent) {
            if let down, !started,
               bounds.contains(convert(event.locationInWindow, from: nil)) {
                click?(down.modifierFlags)
            }
            down = nil
            started = false
        }
    }
}
