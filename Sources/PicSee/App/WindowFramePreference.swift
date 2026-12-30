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

/// Sidebar state is independent of the shared viewer frame.
struct SidebarWindowPreference {
    static let sidebarWidth: CGFloat = 214
    static let sidebarExtent = sidebarWidth + 1 // Including the divider.
    let defaults: UserDefaults
    private let modeKey = "PicSee.FolderOverview.UseSidebar"
    private let visibilityKey = "PicSee.FolderOverview.SidebarVisible"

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

    static func viewerFrame(_ frame: NSRect, excluding sidebar: CGFloat) -> NSRect {
        guard sidebar > 0 else { return frame }
        var result = frame
        result.size.width = max(WindowPlacement.minimumWindowSize.width, frame.width - sidebar)
        return result
    }
}

extension NSWindow {
    var viewerSidebarExtent: CGFloat {
        (self as? ViewerWindow)?.viewerModel?.isOverviewSidebarVisible == true
            ? SidebarWindowPreference.sidebarExtent : 0
    }

    var viewerMinimumSize: NSSize {
        var size = WindowPlacement.minimumWindowSize
        size.width += viewerSidebarExtent
        return size
    }

    func viewerContentSize(for frame: NSRect) -> NSSize {
        var size = contentRect(forFrameRect: frame).size
        size.width = max(1, size.width - viewerSidebarExtent)
        return size
    }
}
