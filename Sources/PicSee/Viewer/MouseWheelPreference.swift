import AppKit

enum MouseWheelBehavior: String, CaseIterable, Sendable {
    case zoom
    case scroll

    var displayName: String {
        switch self {
        case .zoom: L10n.text("缩放图片")
        case .scroll: L10n.text("上下滚动")
        }
    }
}

enum MouseWheelPreference {
    static let defaultsKey = "PicSee.MouseWheelBehavior"

    static func behavior(in defaults: UserDefaults = .standard) -> MouseWheelBehavior {
        defaults.string(forKey: defaultsKey).flatMap(MouseWheelBehavior.init(rawValue:)) ?? .zoom
    }

    static func setBehavior(_ behavior: MouseWheelBehavior, in defaults: UserDefaults = .standard) {
        guard behavior != self.behavior(in: defaults) else { return }
        defaults.set(behavior.rawValue, forKey: defaultsKey)
        ViewerPreferenceChange.post(in: defaults)
    }
}

enum MouseWheelInput {
    static func zoomFactor(delta: CGFloat, precise: Bool, limitBurst: Bool = false) -> CGFloat {
        // Precise devices report points, discrete wheels report lines.
        let lines = abs(delta) * (precise ? 0.1 : 1)
        let multiplier = exp((limitBurst ? min(lines, 3) : lines) * 0.018)
        return delta > 0 ? multiplier : 1 / multiplier
    }

    static func isPan(_ event: NSEvent, scrollSourcePath: (pid_t) -> String? = sourcePath) -> Bool {
        // Smooth wheel input can carry the same phases as a two-finger swipe.
        event.hasPreciseScrollingDeltas && (event.phase != [] || event.momentumPhase != [])
            && !isKnownSmoothWheelScroll(event, scrollSourcePath: scrollSourcePath)
    }

    static func sourcePath(_ pid: pid_t) -> String? {
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0 else { return nil }
        return String(decoding: path.prefix(Int(length)), as: UTF8.self)
    }

    private static func isKnownSmoothWheelScroll(_ event: NSEvent, scrollSourcePath: (pid_t) -> String?) -> Bool {
        // Check the sender of this event only. A trackpad can be in use alongside the mouse.
        guard event.type == .scrollWheel,
              abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
              let scroll = event.cgEvent else { return false }

        // Mos marks its synthetic smooth scrolls even when the source PID is unavailable.
        let mosSmoothMarker: Int64 = 0x4D4F53534D4F4F54 // "MOSSMOOT" in Mos/ScrollCore/ScrollUtils.swift
        if scroll.getIntegerValueField(.eventSourceUserData) == mosSmoothMarker { return true }

        let source = scroll.getIntegerValueField(.eventSourceUnixProcessID)
        guard let pid = pid_t(exactly: source), pid > 0,
              let path = scrollSourcePath(pid) else { return false }
        return path.hasSuffix("/logioptionsplus_agent.app/Contents/MacOS/logioptionsplus_agent")
            || path.hasSuffix("/Mac Mouse Fix Helper.app/Contents/MacOS/Mac Mouse Fix Helper")
    }
}
