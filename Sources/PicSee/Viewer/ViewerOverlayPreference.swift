import Foundation
import Observation

enum ToolbarMode: String, CaseIterable {
    case always, autoHide, hidden

    var displayName: String {
        switch self {
        case .always: L10n.text("始终显示")
        case .autoHide: L10n.text("自动隐藏")
        case .hidden: L10n.text("始终隐藏")
        }
    }

    func isVisible(isFullScreen: Bool, pointerY: CGFloat?, viewerHeight: CGFloat,
                   alreadyRevealed: Bool = false) -> Bool {
        guard self != .hidden else { return false }
        guard isFullScreen || self == .autoHide else { return true }
        guard let pointerY, viewerHeight > 0, (0...viewerHeight).contains(pointerY) else { return false }
        // A wider exit zone absorbs small reversals without triggering an earlier reveal.
        let revealDepth: CGFloat = isFullScreen ? viewerHeight * 0.20 : 80
        let exitBuffer: CGFloat = alreadyRevealed ? 10 : 0
        return viewerHeight - pointerY <= revealDepth + exitBuffer
    }
}

/// Keep motion inside a hover region out of the viewer's SwiftUI update path.
@MainActor @Observable
final class ViewerHover {
    @ObservationIgnored private var point: CGPoint?
    @ObservationIgnored private var size: CGSize = .zero
    @ObservationIgnored private var fullScreen = false
    @ObservationIgnored private var pendingReveal: Task<Void, Never>?
    @ObservationIgnored private var revealAnchor: CGPoint?
    @ObservationIgnored private var pendingHide: Task<Void, Never>?
    @ObservationIgnored private var visibleUntil: ContinuousClock.Instant?
    @ObservationIgnored private var fadingOutUntil: ContinuousClock.Instant?

    // Start revealing before the pointer reaches the floating controls.
    static let dwell: Duration = .milliseconds(50)
    static let fadeDuration = 0.18
    private(set) var reversingToolbarFade = false
    private(set) var toolbarRevealed = false
    private(set) var edges = ImageNavigationVisibility(previous: false, next: false)

    func resize(_ size: CGSize, fullScreen: Bool) {
        self.size = size
        self.fullScreen = fullScreen
        update(point)
    }

    func update(_ location: CGPoint?) {
        point = location
        let next = ImageNavigationVisibilityPolicy.visibility(
            pointerX: location?.x, viewerWidth: size.width,
            hasPrevious: true, hasNext: true, revealsAvailableDirections: false)
        if next != edges { edges = next }

        if let location, ToolbarMode.autoHide.isVisible(
            isFullScreen: fullScreen, pointerY: location.y,
            viewerHeight: size.height, alreadyRevealed: toolbarRevealed) {
            pendingHide?.cancel()
            pendingHide = nil
            guard !toolbarRevealed else { return }
            if let fadingOutUntil, ContinuousClock.now < fadingOutUntil {
                reveal(reversing: true)
                return
            }
            // Restart dwell only for substantial sideways travel during the dwell period.
            if let anchor = revealAnchor {
                let dx = abs(location.x - anchor.x)
                let dy = abs(location.y - anchor.y)
                guard dx >= 30, dx > dy * 1.5 else { return }
                pendingReveal?.cancel()
            }
            revealAnchor = location
            pendingReveal = Task { [weak self] in
                do { try await Task.sleep(for: Self.dwell, tolerance: .milliseconds(1)) } catch { return }
                self?.reveal()
            }
        } else {
            pendingReveal?.cancel()
            pendingReveal = nil
            revealAnchor = nil
            guard toolbarRevealed, pendingHide == nil else { return }
            guard let visibleUntil, ContinuousClock.now < visibleUntil else {
                hide()
                return
            }
            pendingHide = Task { [weak self] in
                do { try await Task.sleep(until: visibleUntil, clock: .continuous) } catch { return }
                self?.hide()
            }
        }
    }

    private func reveal(reversing: Bool = false) {
        reversingToolbarFade = reversing
        pendingReveal = nil
        revealAnchor = nil
        visibleUntil = ContinuousClock.now.advanced(by: .milliseconds(300))
        toolbarRevealed = true
    }

    private func hide() {
        pendingHide = nil
        fadingOutUntil = ContinuousClock.now.advanced(by: .seconds(Self.fadeDuration))
        reversingToolbarFade = false
        toolbarRevealed = false
    }

    func reset() {
        pendingHide?.cancel()
        pendingHide = nil
        visibleUntil = nil
        fadingOutUntil = nil
        reversingToolbarFade = false
        toolbarRevealed = false
        update(nil)
    }
}

enum ViewerOverlayPreference {
    static let minimapEnabledDefaultsKey = "PicSee.MinimapEnabled"
    static let fileInfoVisibleDefaultsKey = "PicSee.FileInfoVisible"
    static let toolbarVisibleDefaultsKey = "PicSee.ToolbarVisible"
    static let imageParametersVisibleDefaultsKey = "PicSee.ImageParametersVisible"
    static let parametersSettingChanged = Notification.Name("PicSee.ParametersSettingChanged")
    static let toggleImageParametersNotification = Notification.Name("PicSee.ToggleImageParameters")
    static let beginAnnotationNotification = Notification.Name("PicSee.BeginAnnotation")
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
