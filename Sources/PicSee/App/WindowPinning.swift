import AppKit
import Combine

/// Only global pinning is persisted and shared across viewer processes.
enum WindowPinningPreference {
    static let defaultsKey = "PicSee.WindowAlwaysOnTop"

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        guard enabled != isEnabled(in: defaults) else { return }
        defaults.set(enabled, forKey: defaultsKey)
        ViewerPreferenceChange.post(in: defaults)
    }
}

/// Changes stacking only: never activates the app, grabs focus, or changes Spaces.
@MainActor
final class WindowPinningController: ObservableObject {
    enum Role { case viewer, settings }

    // Stay above common floating panels, with room for our settings and sheets.
    private static let pinnedLevel = NSWindow.Level(rawValue: 50)

    private static let localPinChanged = Notification.Name("PicSee.LocalPinChanged")
    private static var hasLocalPin: Bool {
        NSApp.windows.contains { ($0 as? ViewerWindow)?.pinningController?.isLocallyPinned == true }
    }

    static func prepareModalWindow(_ window: NSWindow, preferences: ViewerPreferences = .shared) {
        guard preferences.snapshot.alwaysOnTopEnabled || hasLocalPin else { return }
        window.level = NSWindow.Level(rawValue: max(window.level.rawValue, pinnedLevel.rawValue + 2))
    }

    private weak var window: NSWindow?
    private let role: Role
    @Published private var isGloballyPinned: Bool
    // nil follows the global setting. An explicit false unpins just this viewer.
    @Published private var localOverride: Bool?
    var isLocallyPinned: Bool { localOverride == true }
    var isPinned: Bool { localOverride ?? isGloballyPinned }
    private var isFullScreenActive = false
    private var observations = Set<AnyCancellable>()
    private weak var trackedSheet: NSWindow?
    private var originalSheetLevel: NSWindow.Level?

    init(window: NSWindow? = nil, role: Role = .viewer, preferences: ViewerPreferences = .shared) {
        self.window = window
        self.role = role
        self.isGloballyPinned = preferences.snapshot.alwaysOnTopEnabled
        guard let window else { return }
        preferences.$snapshot.map(\.alwaysOnTopEnabled).removeDuplicates()
            .sink { [weak self] enabled in
                guard let self else { return }
                self.isGloballyPinned = enabled
                self.setLocalOverride(nil)
            }
            .store(in: &observations)
        if role == .settings {
            NotificationCenter.default.publisher(for: Self.localPinChanged)
                .sink { [weak self] _ in self?.apply() }
                .store(in: &observations)
        } else {
            NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
                .sink { [weak self] _ in
                    self?.setLocalOverride(nil)
                    // Window-scoped notification subscriptions retain their sender.
                    self?.observations.removeAll()
                }
                .store(in: &observations)
        }
        for name in [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { [weak self] _ in
                    // The sheet is attached/detached after the notification is delivered.
                    DispatchQueue.main.async { [weak self] in self?.apply() }
                }
                .store(in: &observations)
        }
    }

    func toggleLocalPin() {
        guard role == .viewer else { return }
        setLocalOverride(localOverride == nil ? !isGloballyPinned : nil)
    }

    private func setLocalOverride(_ value: Bool?) {
        let changed = localOverride != value
        if changed { localOverride = value }
        apply()
        if changed { NotificationCenter.default.post(name: Self.localPinChanged, object: self) }
    }

    func setFullScreenActive(_ active: Bool) {
        isFullScreenActive = active
        apply()
    }

    func apply() {
        guard let window else { return }
        let enabled = isPinned || (role == .settings && Self.hasLocalPin)
        let pinned = enabled && !isFullScreenActive && !window.styleMask.contains(.fullScreen)
        let level: NSWindow.Level = pinned
            ? (role == .viewer ? Self.pinnedLevel : NSWindow.Level(rawValue: Self.pinnedLevel.rawValue + 1))
            : .normal
        if window.level != level { window.level = level }

        let sheet = window.attachedSheet
        if sheet !== trackedSheet {
            if let trackedSheet, let originalSheetLevel { trackedSheet.level = originalSheetLevel }
            trackedSheet = sheet
            originalSheetLevel = sheet?.level
        }
        if let sheet, let originalSheetLevel {
            sheet.level = pinned
                ? NSWindow.Level(rawValue: max(originalSheetLevel.rawValue, Self.pinnedLevel.rawValue + 2))
                : originalSheetLevel
        }
    }
}

extension NSAlert {
    @MainActor
    @discardableResult
    func runPicSeeModal(preferences: ViewerPreferences = .shared) -> NSApplication.ModalResponse {
        window.withPicSeeModalLevel(preferences: preferences) { runModal() }
    }
}

extension NSSavePanel {
    @MainActor
    func runPicSeeModal() -> NSApplication.ModalResponse {
        withPicSeeModalLevel(preferences: .shared) { runModal() }
    }
}

extension NSWindow {
    fileprivate func withPicSeeModalLevel(preferences: ViewerPreferences,
        run: () -> NSApplication.ModalResponse) -> NSApplication.ModalResponse {
        let modalWindow = self
        let originalLevel = modalWindow.level
        WindowPinningController.prepareModalWindow(modalWindow, preferences: preferences)
        // AppKit resets the level when entering its modal session. Apply it again
        // once the alert becomes key, after that reset has happened.
        let observation = NotificationCenter.default.publisher(
            for: NSWindow.didBecomeKeyNotification, object: modalWindow
        ).sink { _ in
            if modalWindow.level.rawValue < originalLevel.rawValue {
                modalWindow.level = originalLevel
            }
            WindowPinningController.prepareModalWindow(modalWindow, preferences: preferences)
        }
        // Becoming key can precede AppKit's modal-level reset, or be omitted
        // when another accessory app owns focus. Reapply inside the modal loop.
        RunLoop.main.perform(inModes: [.modalPanel]) {
            MainActor.assumeIsolated {
                guard NSApp.modalWindow === modalWindow else { return }
                modalWindow.level = NSWindow.Level(rawValue: max(modalWindow.level.rawValue, originalLevel.rawValue))
                WindowPinningController.prepareModalWindow(modalWindow, preferences: preferences)
            }
        }
        defer {
            observation.cancel()
            modalWindow.level = originalLevel
        }
        return run()
    }
}
