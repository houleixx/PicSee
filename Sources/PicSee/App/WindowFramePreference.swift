import AppKit
import Foundation

enum WindowFramePreference {
    static let defaultsKey = "PicSee.WindowFrame"
    private static let fixedDefaultsKey = "PicSee.FixedWindowFrame"
    private static let fixedEnabledDefaultsKey = "PicSee.FixedWindowFrameEnabled"
    private static let temporaryDesktopFullScreenRestoreDefaultsKey = "PicSee.TemporaryDesktopFullScreenRestoreFrame"

    static func save(_ frame: NSRect, in defaults: UserDefaults = .standard) {
        defaults.set(NSStringFromRect(frame), forKey: defaultsKey)
    }

    static func savedFrame(
        in defaults: UserDefaults = .standard,
        fitting screenFrame: NSRect,
        minimumSize: NSSize
    ) -> NSRect? {
        guard
            let rawValue = defaults.string(forKey: defaultsKey),
            !rawValue.isEmpty
        else {
            return nil
        }

        let frame = NSRectFromString(rawValue)
        guard frame.width > 0, frame.height > 0 else { return nil }
        return WindowResizeGeometry.clamped(frame, to: screenFrame, minimumSize: minimumSize)
    }

    static func resetFixedFrame(in defaults: UserDefaults) {
        defaults.removeObject(forKey: fixedEnabledDefaultsKey)
        defaults.removeObject(forKey: fixedDefaultsKey)
    }

    static func setFixedEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        guard enabled != isFixedEnabled(in: defaults) else { return }
        defaults.set(enabled, forKey: fixedEnabledDefaultsKey)
        ViewerPreferenceChange.post(in: defaults)
    }

    static func isFixedEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: fixedEnabledDefaultsKey) as? Bool ?? false
    }

    static func saveFixedFrame(_ frame: NSRect, in defaults: UserDefaults = .standard) {
        defaults.set(NSStringFromRect(frame), forKey: fixedDefaultsKey)
    }

    static func fixedFrame(
        in defaults: UserDefaults = .standard,
        fitting screenFrame: NSRect,
        minimumSize: NSSize
    ) -> NSRect? {
        guard
            isFixedEnabled(in: defaults),
            let rawValue = defaults.string(forKey: fixedDefaultsKey),
            !rawValue.isEmpty
        else {
            return nil
        }

        let frame = NSRectFromString(rawValue)
        guard frame.width > 0, frame.height > 0 else { return nil }
        return WindowResizeGeometry.clamped(frame, to: screenFrame, minimumSize: minimumSize)
    }

    static func saveTemporaryDesktopFullScreenRestoreFrame(_ frame: NSRect, in defaults: UserDefaults = .standard) {
        defaults.set(NSStringFromRect(frame), forKey: temporaryDesktopFullScreenRestoreDefaultsKey)
    }

    static func temporaryDesktopFullScreenRestoreFrame(
        in defaults: UserDefaults = .standard,
        fitting screenFrame: NSRect,
        minimumSize: NSSize
    ) -> NSRect? {
        guard
            let rawValue = defaults.string(forKey: temporaryDesktopFullScreenRestoreDefaultsKey),
            !rawValue.isEmpty
        else {
            return nil
        }

        let frame = NSRectFromString(rawValue)
        guard frame.width > 0, frame.height > 0 else { return nil }
        return WindowResizeGeometry.clamped(frame, to: screenFrame, minimumSize: minimumSize)
    }
}

enum WindowResizeAnchor: Equatable {
    case bottomRight
    case topLeft
}

enum WindowResizeGeometry {
    static func frame(
        from startFrame: NSRect,
        anchor: WindowResizeAnchor,
        delta: CGSize,
        minimumSize: NSSize
    ) -> NSRect {
        switch anchor {
        case .bottomRight:
            var width = startFrame.width + delta.width
            var height = startFrame.height - delta.height
            width = max(width, minimumSize.width)
            height = max(height, minimumSize.height)
            return NSRect(
                x: startFrame.minX,
                y: startFrame.maxY - height,
                width: width,
                height: height
            )
        case .topLeft:
            var width = startFrame.width - delta.width
            var height = startFrame.height + delta.height
            width = max(width, minimumSize.width)
            height = max(height, minimumSize.height)
            return NSRect(
                x: startFrame.maxX - width,
                y: startFrame.minY,
                width: width,
                height: height
            )
        }
    }

    static func clamped(_ frame: NSRect, to screenFrame: NSRect, minimumSize: NSSize) -> NSRect {
        var width = min(max(frame.width, minimumSize.width), screenFrame.width)
        var height = min(max(frame.height, minimumSize.height), screenFrame.height)
        if !width.isFinite { width = minimumSize.width }
        if !height.isFinite { height = minimumSize.height }

        var x = frame.minX
        var y = frame.minY
        if x + width > screenFrame.maxX {
            x = screenFrame.maxX - width
        }
        if y + height > screenFrame.maxY {
            y = screenFrame.maxY - height
        }
        x = max(screenFrame.minX, x)
        y = max(screenFrame.minY, y)

        return NSRect(x: x, y: y, width: width, height: height)
    }
}

/// The docked gallery owns a separate frame, independent of media dimensions.
struct SidebarWindowPreference {
    static let sidebarWidth: CGFloat = 214
    private static let sidebarExtent = sidebarWidth + 1 // Including the divider.
    let defaults: UserDefaults
    private let modeKey = "PicSee.FolderOverview.UseSidebar"
    private let visibilityKey = "PicSee.FolderOverview.SidebarVisible"
    private let frameKey = "PicSee.FolderOverview.SidebarFrame"

    func registerDefaults() {
        defaults.register(defaults: [modeKey: true, visibilityKey: false])
    }

    var prefersSidebar: Bool {
        get { defaults.bool(forKey: modeKey) }
        nonmutating set { defaults.set(newValue, forKey: modeKey) }
    }

    // The display mode and the user's last explicit visibility choice are independent.
    // Existing installations have no visibility value and therefore start collapsed.
    var isSidebarVisible: Bool {
        get { defaults.bool(forKey: visibilityKey) }
        nonmutating set { defaults.set(newValue, forKey: visibilityKey) }
    }

    static func toggledFrame(from frame: NSRect, visible: Bool, in screen: NSRect) -> NSRect {
        let ordinaryMinimum = WindowPlacement.minimumWindowSize
        let minimum = NSSize(width: ordinaryMinimum.width + (visible ? sidebarExtent : 0),
                             height: ordinaryMinimum.height)
        var target = frame
        if visible {
            // Grow to the right, preserving the current left edge whenever the minimum fits.
            target.size.width = min(frame.width + sidebarExtent,
                                    max(minimum.width, screen.maxX - frame.minX))
        } else {
            // Remove only the sidebar from the current frame, not a stale initial position.
            target.size.width = max(minimum.width, frame.width - sidebarExtent)
        }
        return WindowResizeGeometry.clamped(target, to: screen, minimumSize: minimum)
    }

    func save(_ frame: NSRect) {
        defaults.set(NSStringFromRect(frame), forKey: frameKey)
    }

    func frame(in screen: NSRect, otherScreens: [NSRect] = []) -> NSRect {
        let minimum = NSSize(width: WindowPlacement.minimumWindowSize.width + Self.sidebarExtent,
                             height: WindowPlacement.minimumWindowSize.height)
        if let string = defaults.string(forKey: frameKey) {
            let saved = NSRectFromString(string)
            if saved.width > 0, saved.height > 0, saved.origin.x.isFinite, saved.origin.y.isFinite {
                let display = otherScreens.first { $0.contains(NSPoint(x: saved.midX, y: saved.midY)) } ?? screen
                return WindowResizeGeometry.clamped(saved, to: display, minimumSize: minimum)
            }
        }
        let size = NSSize(width: min(1440, (screen.width * 0.8).rounded()),
                          height: min(960, (screen.height * 0.85).rounded()))
        let centered = NSRect(x: (screen.midX - size.width / 2).rounded(),
                              y: (screen.midY - size.height / 2).rounded(),
                              width: size.width, height: size.height)
        return WindowResizeGeometry.clamped(centered, to: screen, minimumSize: minimum)
    }
}
