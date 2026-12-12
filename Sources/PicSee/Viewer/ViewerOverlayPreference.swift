import Foundation

enum ToolbarMode: String, CaseIterable {
    case always, autoHide, hidden

    var displayName: String {
        switch self {
        case .always: L10n.text("始终显示")
        case .autoHide: L10n.text("自动隐藏")
        case .hidden: L10n.text("始终隐藏")
        }
    }

    func isVisible(isFullScreen: Bool, pointerY: CGFloat?, viewerHeight: CGFloat) -> Bool {
        guard self != .hidden else { return false }
        guard isFullScreen || self == .autoHide else { return true }
        guard let pointerY, viewerHeight > 0 else { return false }
        if !isFullScreen {
            return pointerY >= 0 && (0...64).contains(viewerHeight - pointerY)
        }
        let fraction = 1 - pointerY / viewerHeight
        return fraction >= 0 && fraction <= 0.20
    }
}

enum ViewerOverlayPreference {
    static let minimapEnabledDefaultsKey = "PicSee.MinimapEnabled"
    static let fileInfoVisibleDefaultsKey = "PicSee.FileInfoVisible"
    static let toolbarVisibleDefaultsKey = "PicSee.ToolbarVisible"
    static let imageParametersVisibleDefaultsKey = "PicSee.ImageParametersVisible"
    static let toggleImageParametersNotification = Notification.Name("PicSee.ToggleImageParameters")
    static let beginScreenshotNotification = Notification.Name("PicSee.BeginScreenshot")
    static let didEnterFullScreenNotification = Notification.Name("PicSee.DidEnterFullScreen")
    static let didExitFullScreenNotification = Notification.Name("PicSee.DidExitFullScreen")

    static func isFileInfoVisible(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: fileInfoVisibleDefaultsKey) as? Bool ?? true
    }

    static func setFileInfoVisible(_ visible: Bool, in defaults: UserDefaults = .standard) {
        guard visible != isFileInfoVisible(in: defaults) else { return }
        defaults.set(visible, forKey: fileInfoVisibleDefaultsKey)
        ViewerPreferenceChange.post(in: defaults)
    }

    static func toolbarMode(in defaults: UserDefaults = .standard) -> ToolbarMode {
        let value = defaults.object(forKey: toolbarVisibleDefaultsKey)
        // Earlier versions stored a Boolean under this key.
        if let visible = value as? Bool { return visible ? .always : .hidden }
        return (value as? String).flatMap(ToolbarMode.init(rawValue:)) ?? .always
    }

    static func setToolbarMode(_ mode: ToolbarMode, in defaults: UserDefaults = .standard) {
        guard mode != toolbarMode(in: defaults) else { return }
        defaults.set(mode.rawValue, forKey: toolbarVisibleDefaultsKey)
        ViewerPreferenceChange.post(in: defaults)
    }

    static func isImageParametersVisible(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: imageParametersVisibleDefaultsKey) as? Bool ?? false
    }

    static func setImageParametersVisible(_ visible: Bool, in defaults: UserDefaults = .standard) {
        guard visible != isImageParametersVisible(in: defaults) else { return }
        defaults.set(visible, forKey: imageParametersVisibleDefaultsKey)
        ViewerPreferenceChange.post(in: defaults)
    }

    static func isMinimapEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: minimapEnabledDefaultsKey) as? Bool ?? true
    }

    static func setMinimapEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        guard enabled != isMinimapEnabled(in: defaults) else { return }
        defaults.set(enabled, forKey: minimapEnabledDefaultsKey)
        ViewerPreferenceChange.post(in: defaults)
    }
}
