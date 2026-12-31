import AppKit
import Combine

/// The existing preference keys remain the source of truth for every entry point.
enum ViewerPreferenceChange {
    static let notification = Notification.Name("PicSee.ViewerPreferencesChanged")
    static let distributedNotification = Notification.Name("local.picsee.viewer.preferencesChanged")

    static func post(in defaults: UserDefaults) {
        NotificationCenter.default.post(name: notification, object: defaults)
        if defaults === UserDefaults.standard {
            // Each image can live in a separate PicSee process.
            defaults.synchronize()
            DistributedNotificationCenter.default().postNotificationName(
                distributedNotification, object: nil, userInfo: nil, deliverImmediately: true
            )
        }
    }
}

enum DockIconPreference {
    static let defaultsKey = "PicSee.DockIconVisible"

    static func isVisible(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    static func setVisible(_ visible: Bool, in defaults: UserDefaults) {
        guard visible != isVisible(in: defaults) else { return }
        defaults.set(visible, forKey: defaultsKey)
        ViewerPreferenceChange.post(in: defaults)
    }
}

struct ViewerPreferencesSnapshot: Equatable {
    var theme: ViewerTheme
    var remembersSaveFormat: Bool
    var remembersSaveLocation: Bool
    var asksBeforeDeleting: Bool
    var dockIconVisible: Bool
    var titleBarVisible: Bool
    var closeButtonOnLeft: Bool
    var minimapEnabled: Bool
    static let annotateOnOpenKey = "PicSee.AnnotateOnOpen"
    var annotateOnOpen: Bool
    static let ratingsKey = "PicSee.RatingsEnabled"
    var ratingsEnabled: Bool
    var fileInfoVisible: Bool
    var toolbarMode: ToolbarMode
    var imageParametersVisible: Bool
    var alwaysOnTopEnabled: Bool
    var singleWindowEnabled: Bool
    var fixedWindowEnabled: Bool
    var automaticWindowSizeEnabled: Bool
    var windowFollowsZoomEnabled: Bool
    var automaticWindowResizeAnimationEnabled: Bool
    var rightMouseCloseGestureEnabled: Bool
    var imageNavigationAnimationEnabled: Bool
    var mouseWheelBehavior: MouseWheelBehavior
    var imageDisplayMode: ImageDisplayMode
    var fullScreenSmallImageMode: FullScreenSmallImageMode
    var maximumSmallImageScale: Double

    init(defaults: UserDefaults) {
        theme = ViewerTheme.current(in: defaults)
        remembersSaveFormat = SavePreferences.remembersFormat(in: defaults)
        remembersSaveLocation = SavePreferences.remembersLocation(in: defaults)
        asksBeforeDeleting = defaults.bool(forKey: ImageDeletionConfirmation.asksBeforeDeletingKey)
        dockIconVisible = DockIconPreference.isVisible(in: defaults)
        titleBarVisible = ViewerTitleBarPreference.isVisible(in: defaults)
        closeButtonOnLeft = ViewerCloseButtonPreference.isOnLeft(in: defaults)
        minimapEnabled = ViewerOverlayPreference.isMinimapEnabled(in: defaults)
        ratingsEnabled = defaults.bool(forKey: Self.ratingsKey)
        fileInfoVisible = ViewerOverlayPreference.isFileInfoVisible(in: defaults)
        toolbarMode = ViewerOverlayPreference.toolbarMode(in: defaults)
        imageParametersVisible = ViewerOverlayPreference.isImageParametersVisible(in: defaults)
        alwaysOnTopEnabled = WindowPinningPreference.isEnabled(in: defaults)
        singleWindowEnabled = SingleWindowPreference.isEnabled(in: defaults)
        fixedWindowEnabled = WindowFramePreference.isFixedEnabled(in: defaults)
        automaticWindowSizeEnabled = AutomaticWindowSizePreference.isEnabled(in: defaults)
        windowFollowsZoomEnabled = WindowFollowsZoomPreference.isEnabled(in: defaults)
        automaticWindowResizeAnimationEnabled = AutomaticWindowResizeAnimationPreference.isEnabled(in: defaults)
        annotateOnOpen = defaults.bool(forKey: Self.annotateOnOpenKey)
        rightMouseCloseGestureEnabled = ImageCloseGesturePreference.isEnabled(in: defaults)
        imageNavigationAnimationEnabled = ImageNavigationAnimationPreference.isEnabled(in: defaults)
        mouseWheelBehavior = MouseWheelPreference.behavior(in: defaults)
        imageDisplayMode = ImageDisplayPreference.mode(in: defaults)
        fullScreenSmallImageMode = FullScreenSmallImagePreference.mode(in: defaults)
        maximumSmallImageScale = FullScreenSmallImagePreference.maximumScale(in: defaults)
    }
}

@MainActor
final class ViewerPreferences: ObservableObject {
    static let shared = ViewerPreferences()

    @Published private(set) var snapshot: ViewerPreferencesSnapshot
    private let defaults: UserDefaults
    private var observations = Set<AnyCancellable>()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        snapshot = ViewerPreferencesSnapshot(defaults: defaults)
        NotificationCenter.default.publisher(for: ViewerPreferenceChange.notification, object: defaults)
            .sink { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in self?.reload() }
            }
            .store(in: &observations)
        DistributedNotificationCenter.default().publisher(for: ViewerPreferenceChange.distributedNotification)
            .sink { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.defaults.synchronize()
                    self?.reload()
                }
            }
            .store(in: &observations)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in self?.reload() }
            }
            .store(in: &observations)
    }

    func reload() {
        let latest = ViewerPreferencesSnapshot(defaults: defaults)
        if latest != snapshot { snapshot = latest }
    }

    /// Clear only preferences exposed in Settings. Leave file associations, session
    /// state and update history alone. Publish once after all keys have been removed.
    func restoreDefaults() {
        let keys = [
            SavePreferences.rememberFormatKey, SavePreferences.rememberLocationKey,
            SavePreferences.formatKey, SavePreferences.directoryKey,
            ImageDeletionConfirmation.asksBeforeDeletingKey, AnnotationOriginal.suppressConfirmationKey,
            AppLanguage.defaultsKey, DockIconPreference.defaultsKey, ViewerTheme.defaultsKey,
            ViewerTitleBarPreference.defaultsKey, ViewerCloseButtonPreference.defaultsKey,
            ViewerPreferencesSnapshot.ratingsKey,
            ViewerOverlayPreference.minimapEnabledDefaultsKey, ViewerOverlayPreference.fileInfoVisibleDefaultsKey,
            ViewerOverlayPreference.toolbarVisibleDefaultsKey, ViewerOverlayPreference.imageParametersVisibleDefaultsKey,
            WindowPinningPreference.defaultsKey, SingleWindowPreference.enabledKey, SingleWindowPreference.ownerKey,
            AutomaticWindowSizePreference.defaultsKey, WindowFollowsZoomPreference.defaultsKey,
            ViewerPreferencesSnapshot.annotateOnOpenKey,
            AutomaticWindowResizeAnimationPreference.defaultsKey, ImageCloseGesturePreference.defaultsKey,
            ImageNavigationAnimationPreference.defaultsKey, MouseWheelPreference.defaultsKey,
            ImageDisplayPreference.defaultsKey, FullScreenSmallImagePreference.modeKey,
            FullScreenSmallImagePreference.maximumScaleKey, UpdateChecker.frequencyDefaultsKey
        ]
        for key in keys { defaults.removeObject(forKey: key) }
        WindowFramePreference.resetFixedFrame(in: defaults)
        reload()
        NotificationCenter.default.post(name: ViewerOverlayPreference.parametersSettingChanged, object: self)
        ViewerPreferenceChange.post(in: defaults)
    }

    func setToolbarMode(_ mode: ToolbarMode) {
        ViewerOverlayPreference.setToolbarMode(mode, in: defaults)
        reload()
    }

    func setTheme(_ theme: ViewerTheme) {
        ViewerTheme.set(theme, in: defaults)
        reload()
    }

    func setFullScreenSmallImageMode(_ mode: FullScreenSmallImageMode) {
        FullScreenSmallImagePreference.setMode(mode, in: defaults)
        reload()
    }

    func setMouseWheelBehavior(_ behavior: MouseWheelBehavior) {
        MouseWheelPreference.setBehavior(behavior, in: defaults)
        reload()
    }

    func setImageDisplayMode(_ mode: ImageDisplayMode) {
        ImageDisplayPreference.setMode(mode, in: defaults)
        reload()
    }

    func setMaximumSmallImageScale(_ scale: Double) {
        FullScreenSmallImagePreference.setMaximumScale(scale, in: defaults)
        reload()
    }

    func set(_ keyPath: WritableKeyPath<ViewerPreferencesSnapshot, Bool>, to value: Bool) {
        switch keyPath {
        case \.remembersSaveFormat:
            defaults.set(value, forKey: SavePreferences.rememberFormatKey)
            if !value { defaults.removeObject(forKey: SavePreferences.formatKey) }
            ViewerPreferenceChange.post(in: defaults)
        case \.remembersSaveLocation:
            defaults.set(value, forKey: SavePreferences.rememberLocationKey)
            if !value { defaults.removeObject(forKey: SavePreferences.directoryKey) }
            ViewerPreferenceChange.post(in: defaults)
        case \.asksBeforeDeleting:
            defaults.set(value, forKey: ImageDeletionConfirmation.asksBeforeDeletingKey)
            ViewerPreferenceChange.post(in: defaults)
        case \.dockIconVisible: DockIconPreference.setVisible(value, in: defaults)
        case \.titleBarVisible: ViewerTitleBarPreference.setVisible(value, in: defaults)
        case \.closeButtonOnLeft: ViewerCloseButtonPreference.setOnLeft(value, in: defaults)
        case \.minimapEnabled: ViewerOverlayPreference.setMinimapEnabled(value, in: defaults)
        case \.ratingsEnabled:
            defaults.set(value, forKey: ViewerPreferencesSnapshot.ratingsKey)
            ViewerPreferenceChange.post(in: defaults)
        case \.fileInfoVisible: ViewerOverlayPreference.setFileInfoVisible(value, in: defaults)
        case \.imageParametersVisible:
            ViewerOverlayPreference.setImageParametersVisible(value, in: defaults)
            reload()
            NotificationCenter.default.post(name: ViewerOverlayPreference.parametersSettingChanged, object: self)
        case \.alwaysOnTopEnabled: WindowPinningPreference.setEnabled(value, in: defaults)
        case \.singleWindowEnabled: SingleWindowPreference.setEnabled(value, in: defaults)
        case \.fixedWindowEnabled: WindowFramePreference.setFixedEnabled(value, in: defaults)
        case \.automaticWindowSizeEnabled: AutomaticWindowSizePreference.setEnabled(value, in: defaults)
        case \.windowFollowsZoomEnabled: WindowFollowsZoomPreference.setEnabled(value, in: defaults)
        case \.automaticWindowResizeAnimationEnabled: AutomaticWindowResizeAnimationPreference.setEnabled(value, in: defaults)
        case \.annotateOnOpen:
            defaults.set(value, forKey: ViewerPreferencesSnapshot.annotateOnOpenKey)
            ViewerPreferenceChange.post(in: defaults)
        case \.rightMouseCloseGestureEnabled: ImageCloseGesturePreference.setEnabled(value, in: defaults)
        case \.imageNavigationAnimationEnabled: ImageNavigationAnimationPreference.setEnabled(value, in: defaults)
        default: preconditionFailure("Unknown viewer preference")
        }
        reload()
    }
}
