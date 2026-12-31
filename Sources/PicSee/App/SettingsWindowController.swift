import AppKit
import Combine
import SwiftUI

private let settingsPickerWidth: CGFloat = 180

enum SettingsLayout {
    static let pageInset: CGFloat = 26
    static let cardHorizontalInset: CGFloat = 14
}

struct SettingsWindowSurface {
    static let cardRadius: CGFloat = 12
    static let light = SettingsWindowSurface(
        sidebar: NSColor(srgbRed: 242 / 255, green: 243 / 255, blue: 245 / 255, alpha: 1),
        page: NSColor(srgbRed: 248 / 255, green: 249 / 255, blue: 250 / 255, alpha: 1),
        card: .white, border: .black.withAlphaComponent(0.14), shadowOpacity: 0.05
    )
    static let dark = SettingsWindowSurface(
        sidebar: NSColor(srgbRed: 34 / 255, green: 37 / 255, blue: 40 / 255, alpha: 1),
        page: NSColor(srgbRed: 39 / 255, green: 42 / 255, blue: 45 / 255, alpha: 1),
        card: NSColor(srgbRed: 50 / 255, green: 53 / 255, blue: 56 / 255, alpha: 1),
        border: .white.withAlphaComponent(0.12), shadowOpacity: 0.12
    )
    static let detail = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(srgbRed: dark ? 0.74 : 0.38, green: dark ? 0.75 : 0.39,
                       blue: dark ? 0.77 : 0.42, alpha: 1)
    }

    let sidebar: NSColor
    let page: NSColor
    let card: NSColor
    let border: NSColor
    let shadowOpacity: Double
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, appearance, browsing, window, defaultApps, about

    var id: Self { self }

    var title: String {
        switch self {
        case .general: L10n.text("通用")
        case .appearance: L10n.text("外观")
        case .browsing: L10n.text("图片浏览")
        case .window: L10n.text("窗口")
        case .defaultApps: L10n.text("打开方式")
        case .about: L10n.text("关于")
        }
    }

    // Match the visible artwork, keeping every row on the same 18 pt grid.
    var sidebarIconSize: CGFloat {
        switch self {
        case .defaultApps: 20
        case .window, .browsing: 19
        default: 18
        }
    }

    var iconName: String {
        switch self {
        case .general: "gear"
        case .appearance: "circle-half"
        case .browsing: "images"
        case .window: "app-window"
        case .defaultApps: "squares-four"
        case .about: "info"
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var page: SettingsPage = .general
}

@MainActor
final class SettingsWindowController: NSWindowController {
    static let contentSize = NSSize(width: 740, height: 568)
    let navigation = SettingsNavigation()
    private let preferences: ViewerPreferences
    private var pinningController: WindowPinningController?
    private var appearanceObservation: AnyCancellable?
    private var languageObservation: AnyCancellable?

    init(
        preferences: ViewerPreferences = .shared,
        updateChecker: UpdateChecker?,
        defaultAppHandler: any DefaultImageAppHandling,
        captureFixedWindowFrame: @escaping () -> Void
    ) {
        self.preferences = preferences
        let window = SettingsWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = L10n.text("PicSee 设置")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        let hostingController = NSHostingController(rootView: SettingsView(
            navigation: navigation,
            preferences: preferences,
            updateChecker: updateChecker,
            defaultAppHandler: defaultAppHandler,
            captureFixedWindowFrame: captureFixedWindowFrame
        ))
        // The window owns its size; SwiftUI must not resize the titlebar or content.
        hostingController.sizingOptions = []
        window.contentViewController = hostingController
        // Attaching a hosting controller can reset the content size to zero
        // before its first layout pass. Restore the intended size before showing.
        window.setContentSize(Self.contentSize)
        languageObservation = LanguageSettings.shared.$revision.sink { [weak window] _ in
            window?.title = L10n.text("PicSee 设置")
        }
        pinningController = WindowPinningController(window: window, role: .settings, preferences: preferences)
        appearanceObservation = preferences.$snapshot.map(\.theme).removeDuplicates()
            .sink { [weak window] theme in window?.appearance = theme.appearance }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(page: SettingsPage? = nil) {
        preferences.reload()
        if let page { navigation.page = page }
        let targetScreen = NSApp.keyWindow?.screen ?? window?.screen ?? NSScreen.main
        // Hosting can finalize the window size on its first display.
        window?.makeKeyAndOrderFront(nil)
        if let window, let screen = targetScreen {
            window.contentView?.layoutSubtreeIfNeeded()
            let visibleFrame = screen.visibleFrame
            window.setFrameOrigin(NSPoint(
                x: visibleFrame.midX - window.frame.width / 2,
                y: visibleFrame.midY - window.frame.height / 2
            ))
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

private final class SettingsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}

private struct SettingsView: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject var preferences: ViewerPreferences
    let updateChecker: UpdateChecker?
    let defaultAppHandler: any DefaultImageAppHandling
    let captureFixedWindowFrame: () -> Void

    var body: some View {
        let surface = colorScheme == .dark ? SettingsWindowSurface.dark : .light
        HStack(spacing: 0) {
            SettingsSidebar(navigation: navigation)
                .background(Color(nsColor: surface.sidebar))
            Rectangle()
                .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08))
                .frame(width: 1 / displayScale)
            // Keep pending file associations and update status when changing pages.
            ZStack {
                if navigation.page != .defaultApps && navigation.page != .about {
                    PreferenceSettingsView(page: navigation.page, preferences: preferences,
                                           updateChecker: updateChecker,
                                           captureFixedWindowFrame: captureFixedWindowFrame)
                        .id(navigation.page)
                }
                DefaultAppsSettingsView(
                    handler: defaultAppHandler, theme: preferences.snapshot.theme,
                    isActive: navigation.page == .defaultApps
                )
                    .opacity(navigation.page == .defaultApps ? 1 : 0)
                    .disabled(navigation.page != .defaultApps)
                    .allowsHitTesting(navigation.page == .defaultApps)
                    .accessibilityHidden(navigation.page != .defaultApps)
                AboutSettingsView(updateChecker: updateChecker)
                    .opacity(navigation.page == .about ? 1 : 0)
                    .disabled(navigation.page != .about)
                    .allowsHitTesting(navigation.page == .about)
                    .accessibilityHidden(navigation.page != .about)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: surface.page))
        .ignoresSafeArea()
        .environment(\.locale, L10n.locale)
    }
}

private struct SettingsSidebar: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 42, height: 42)
                    .shadow(color: colorScheme == .light ? .black.opacity(0.22) : .clear,
                            radius: 1.5, y: 0.75)
                    .accessibilityHidden(true)
                Text("PicSee").font(.system(size: 18, weight: .semibold))
            }
            .padding(.leading, 6)
            .padding(.bottom, 18)

            ForEach(SettingsPage.allCases) { page in
                let selected = navigation.page == page
                Button {
                    navigation.page = page
                } label: {
                    HStack(spacing: 11) {
                        Image(nsImage: PhosphorImages.image(named: page.iconName))
                            .resizable().renderingMode(.template)
                            .frame(width: page.sidebarIconSize, height: page.sidebarIconSize)
                            .frame(width: 18, height: 18)
                            .opacity(selected ? 1 : 0.78)
                        Text(page.title).lineLimit(1)
                    }
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(page.title)
                .accessibilityIdentifier("settings-tab-\(page.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.top, 50)
        .frame(width: 177)
    }
}

private struct ThemeOptions: View {
    @ObservedObject var preferences: ViewerPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("主题")).font(.headline)
            HStack(spacing: 22) {
                ForEach(ViewerTheme.allCases, id: \.rawValue) { theme in
                    let selected = preferences.snapshot.theme == theme
                    Button {
                        preferences.setTheme(theme)
                    } label: {
                        VStack(spacing: 9) {
                            preview(theme, selected: selected)
                            Text(theme.displayName).font(.system(size: 12))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.displayName)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func preview(_ theme: ViewerTheme, selected: Bool) -> some View {
        let ringWidth: CGFloat = 2
        let gap: CGFloat = 2
        let outline = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return ZStack {
            LinearGradient(colors: [.blue, .cyan.opacity(0.5), .orange.opacity(0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(spacing: 0) {
                if theme != .dark { Color.white }
                if theme != .light { Color(white: 0.16) }
            }
            .overlay(alignment: .leading) {
                Color.gray.opacity(0.2).frame(width: 32)
            }
            .overlay {
                VStack(spacing: 6) {
                    ForEach(0..<3) { _ in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(.gray.opacity(0.22)).frame(height: 8)
                    }
                }
                .padding(.leading, 40)
                .padding(.trailing, 10)
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 3) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { color in
                        Circle().fill(color).frame(width: 4, height: 4)
                    }
                }.padding(6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .shadow(radius: 4)
            .padding(.horizontal, 23)
            .offset(y: 16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .padding(ringWidth + gap)
        .frame(height: 64)
        .overlay {
            if selected { outline.strokeBorder(Color.accentColor, lineWidth: ringWidth) }
        }
    }
}

private struct PreferenceSettingsView: View {
    @State private var confirmingReset = false
    let page: SettingsPage
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var preferences: ViewerPreferences
    let updateChecker: UpdateChecker?
    let captureFixedWindowFrame: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(page.title).font(.system(size: 21, weight: .semibold))
                switch page {
                case .general:
                    general
                case .appearance:
                    appearance
                case .browsing:
                    browsing
                case .window:
                    windowOptions
                case .about, .defaultApps:
                    EmptyView()
                }
            }
            .padding(SettingsLayout.pageInset)
        }
    }

    @ViewBuilder
    private var general: some View {
        settingsCard {
            HStack {
                Text(L10n.text("语言")).font(.system(size: 13, weight: .medium))
                Spacer()
                Picker(L10n.text("语言"), selection: Binding(
                    get: { language.selection }, set: { language.set($0) }
                )) {
                    ForEach(AppLanguage.allCases, id: \.rawValue) { option in
                        Text(option.title).tag(option)
                    }
                }
                .labelsHidden()
                .id(language.revision)
                .frame(width: settingsPickerWidth)
            }
            .padding(.vertical, 4)
            Divider()
            preferenceRow(
                L10n.text("显示 Dock 图标"),
                detail: L10n.text("点击 Dock 中的 PicSee 图标，即可回到看图窗口。"),
                keyPath: \.dockIconVisible
            )
            Divider()
            preferenceRow(
                L10n.text("删除前确认"),
                detail: L10n.text("将图片或视频移到废纸篓前，显示确认提示。"),
                keyPath: \.asksBeforeDeleting
            )
        }

        settingsCard(L10n.text("文件保存")) {
            preferenceRow(
                L10n.text("记住上次保存位置"),
                detail: L10n.text("另存图片或保存截图时，使用同一文件夹。"),
                keyPath: \.remembersSaveLocation
            )
            Divider()
            preferenceRow(
                L10n.text("记住上次保存格式"),
                detail: L10n.text("另存图片时，沿用上次选择的 JPEG 或 PNG 格式。"),
                keyPath: \.remembersSaveFormat
            )
        }

        settingsCard {
            HStack(spacing: 16) {
                preferenceLabel(L10n.text("恢复默认设置"), detail: L10n.text("恢复 PicSee 的偏好设置，保留图片的默认打开方式。"))
                Spacer()
                Button(L10n.text("恢复…")) { confirmingReset = true }
                    .accessibilityLabel(L10n.text("恢复默认设置…"))
                    .fixedSize()
                    .accessibilityIdentifier("settings-restore-defaults")
            }
            .padding(.vertical, 4)
        }
        .alert(L10n.text("恢复默认设置？"), isPresented: $confirmingReset) {
            Button(L10n.text("取消"), role: .cancel) {}
            Button(L10n.text("恢复默认设置"), role: .destructive) {
                preferences.restoreDefaults()
                language.reload()
                updateChecker?.reloadFrequency()
            }
        } message: {
            Text(L10n.text("通用、外观、图片浏览、窗口和自动检查更新频率将恢复为默认值。图片文件和默认打开方式不会改变。"))
        }
    }

    @ViewBuilder
    private var appearance: some View {
        ThemeOptions(preferences: preferences)
        settingsCard(L10n.text("窗口界面")) {
            preferenceRow(L10n.text("显示标题栏"), keyPath: \.titleBarVisible)
            Divider()
            HStack {
                Text(L10n.text("关闭按钮位置")).fontWeight(.medium)
                Spacer()
                Picker(L10n.text("关闭按钮位置"), selection: Binding(
                    get: { preferences.snapshot.closeButtonOnLeft },
                    set: { preferences.set(\.closeButtonOnLeft, to: $0) }
                )) {
                    Text(L10n.text("左上角")).tag(true)
                    Text(L10n.text("右上角")).tag(false)
                }
                .labelsHidden()
                .frame(width: settingsPickerWidth)
            }
            .disabled(preferences.snapshot.titleBarVisible)
            .help(L10n.text("隐藏标题栏时可用。选择“左上角”后，缩放比例和文件信息移至右上角。"))
            Divider()
            preferenceRow(
                L10n.text("启用星级评分"),
                detail: L10n.text("按 1～5 评分，按 0 清除评分。评分仅保存在本机，不修改原文件。"),
                keyPath: \.ratingsEnabled
            )
            Divider()
            preferenceRow(L10n.text("显示文件信息"), keyPath: \.fileInfoVisible)
            Divider()
            HStack {
                Text(L10n.text("底部工具栏")).font(.system(size: 13, weight: .medium))
                Spacer()
                Picker(L10n.text("底部工具栏"), selection: Binding(
                    get: { preferences.snapshot.toolbarMode },
                    set: { preferences.setToolbarMode($0) }
                )) {
                    ForEach(ToolbarMode.allCases, id: \.rawValue) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .id(language.revision)
                .frame(width: settingsPickerWidth)
            }
            .padding(.vertical, 4)
        }
        settingsCard(L10n.text("图片信息")) {
            preferenceRow(L10n.text("显示缩略图"), keyPath: \.minimapEnabled)
                .help(L10n.text("图片超出窗口时，显示用于快速定位的缩略图。"))
            Divider()
            preferenceRow(L10n.text("显示图片参数"), keyPath: \.imageParametersVisible)
        }
    }

    private var browsing: some View {
        settingsCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.text("图片默认显示方式")).font(.system(size: 13, weight: .medium))
                    Spacer()
                    Picker(L10n.text("图片默认显示方式"), selection: Binding(
                        get: { preferences.snapshot.imageDisplayMode },
                        set: { preferences.setImageDisplayMode($0) }
                    )) {
                        ForEach(ImageDisplayMode.allCases, id: \.rawValue) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .id(language.revision)
                    .frame(width: settingsPickerWidth)
                }
                Text(L10n.text("打开或切换图片时，使用所选的显示方式。“适合宽度”便于阅读长图，固定窗口时同样适用。"))
                    .font(.system(size: 11)).foregroundStyle(Color(nsColor: SettingsWindowSurface.detail))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.text("鼠标滚轮")).font(.system(size: 13, weight: .medium))
                    Spacer()
                    Picker(L10n.text("鼠标滚轮"), selection: Binding(
                        get: { preferences.snapshot.mouseWheelBehavior },
                        set: { preferences.setMouseWheelBehavior($0) }
                    )) {
                        ForEach(MouseWheelBehavior.allCases, id: \.rawValue) { behavior in
                            Text(behavior.displayName).tag(behavior)
                        }
                    }
                    .labelsHidden()
                    .id(language.revision)
                    .frame(width: settingsPickerWidth)
                }
                Text(preferences.snapshot.mouseWheelBehavior == .scroll
                    ? L10n.text("图片高度超出窗口时，才能上下滚动。请先放大图片，或将长图设为“适合宽度”。")
                    : L10n.text("若滚轮无法缩放图片，请尝试关闭鼠标软件中的“平滑滚动”。"))
                    .font(.system(size: 11)).foregroundStyle(Color(nsColor: SettingsWindowSurface.detail))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.text("全屏时小图显示方式")).font(.system(size: 13, weight: .medium))
                    Spacer()
                    Picker(L10n.text("全屏时小图显示方式"), selection: Binding(
                        get: { preferences.snapshot.fullScreenSmallImageMode },
                        set: { preferences.setFullScreenSmallImageMode($0) }
                    )) {
                        ForEach(FullScreenSmallImageMode.allCases, id: \.rawValue) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .id(language.revision)
                    .frame(width: settingsPickerWidth)
                }
                if preferences.snapshot.fullScreenSmallImageMode == .smart {
                    HStack {
                        Text(L10n.text("最大放大倍数")).font(.system(size: 13))
                        Spacer()
                        Picker(L10n.text("最大放大倍数"), selection: Binding(
                            get: { preferences.snapshot.maximumSmallImageScale },
                            set: { preferences.setMaximumSmallImageScale($0) }
                        )) {
                            ForEach(FullScreenSmallImagePreference.scaleOptions, id: \.self) { scale in
                                Text("\(scale.formatted(.number))×").tag(scale)
                            }
                        }
                        .labelsHidden()
                        .frame(width: settingsPickerWidth)
                    }
                }
                Text(L10n.text("仅在使用“适合窗口”时生效。此设置只影响全屏时小图的显示方式。"))
                    .font(.system(size: 11)).foregroundStyle(Color(nsColor: SettingsWindowSurface.detail))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            Divider()
            preferenceRow(
                L10n.text("打开图片时自动进入编辑模式"),
                detail: L10n.text("打开图片后可直接标注，支持左右切图。"),
                keyPath: \.annotateOnOpen
            )
            Divider()
            preferenceRow(
                L10n.text("图片切换动画"),
                detail: L10n.text("切换图片时，显示过渡动画。关闭后，直接显示图片。"),
                keyPath: \.imageNavigationAnimationEnabled
            )
            Divider()
            preferenceRow(
                L10n.text("右键手势关闭图片"),
                detail: L10n.text("按住鼠标右键，先向下拖动，再向右拖动（↓ →）。松开右键即可关闭图片。"),
                keyPath: \.rightMouseCloseGestureEnabled
            )
        }
    }

    private var windowOptions: some View {
        settingsCard {
            preferenceRow(
                L10n.text("单窗口看图"),
                detail: L10n.text("再次打开图片时，使用已有的看图窗口。"),
                keyPath: \.singleWindowEnabled
            )
            Divider()
            preferenceRow(
                L10n.text("全局置顶"),
                detail: L10n.text("默认置顶所有看图窗口，也可单独取消当前窗口置顶。切换此开关时，各窗口的置顶状态会重置。"),
                keyPath: \.alwaysOnTopEnabled
            )
            Divider()
            preferenceRow(
                L10n.text("固定窗口大小和位置"),
                detail: L10n.text("记住当前看图窗口的大小和位置，用于之后打开的图片。"),
                keyPath: \.fixedWindowEnabled
            )
            Divider()
            preferenceRow(
                L10n.text("根据图片自动调整窗口大小"),
                detail: L10n.text("打开或切换图片时，自动调整窗口大小。固定窗口后不可用。"),
                keyPath: \.automaticWindowSizeEnabled
            )
            .disabled(preferences.snapshot.fixedWindowEnabled)
            Divider()
            preferenceRow(
                L10n.text("窗口跟随缩放"),
                detail: L10n.text("缩放图片时，窗口大小随之变化。拖动窗口边缘时，保持图片比例。固定窗口或全屏时不可用。"),
                keyPath: \.windowFollowsZoomEnabled
            )
            .disabled(preferences.snapshot.fixedWindowEnabled)
            Divider()
            preferenceRow(
                L10n.text("窗口缩放动画"),
                detail: L10n.text("切换图片或视频时，平滑过渡到新的窗口大小。"),
                keyPath: \.automaticWindowResizeAnimationEnabled
            )
            .disabled(preferences.snapshot.fixedWindowEnabled)
        }
    }

    private func preferenceLabel(_ title: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 13, weight: .medium))
            if let detail {
                Text(detail).font(.system(size: 11)).foregroundStyle(Color(nsColor: SettingsWindowSurface.detail))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func preferenceRow(
        _ title: String,
        detail: String? = nil,
        keyPath: WritableKeyPath<ViewerPreferencesSnapshot, Bool>
    ) -> some View {
        HStack(spacing: 16) {
            preferenceLabel(title, detail: detail)
            Spacer()
            Toggle(title, isOn: Binding(
                get: { preferences.snapshot[keyPath: keyPath] },
                set: { value in
                    if keyPath == \.fixedWindowEnabled && value { captureFixedWindowFrame() }
                    preferences.set(keyPath, to: value)
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

private func settingsCard<Content: View>(
    _ title: String? = nil, @ViewBuilder content: () -> Content
) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        if let title { Text(title).font(.headline) }
        VStack(alignment: .leading, spacing: 6, content: content)
            .padding(.horizontal, SettingsLayout.cardHorizontalInset)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(SettingsCardSurface())
    }
}

private struct SettingsCardSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let surface = colorScheme == .dark ? SettingsWindowSurface.dark : .light
        let shape = RoundedRectangle(cornerRadius: SettingsWindowSurface.cardRadius, style: .continuous)
        content.background {
            shape.fill(Color(nsColor: surface.card))
                .overlay(shape.strokeBorder(Color(nsColor: surface.border), lineWidth: 0.5))
                .shadow(color: .black.opacity(surface.shadowOpacity), radius: 2, y: 1)
        }
    }
}

private struct DefaultAppsSettingsView: NSViewControllerRepresentable {
    let handler: any DefaultImageAppHandling
    let theme: ViewerTheme
    let isActive: Bool

    func makeNSViewController(context: Context) -> DefaultImageAppSettingsViewController {
        DefaultImageAppSettingsViewController(handler: handler)
    }

    func updateNSViewController(_ controller: DefaultImageAppSettingsViewController, context: Context) {
        controller.applyTheme(theme)
        // Hidden AppKit controls must not handle Return from another settings page.
        controller.setPageActive(isActive)
    }
}

private struct AboutSettingsView: View {
    @ObservedObject private var language = LanguageSettings.shared
    let updateChecker: UpdateChecker?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.text("关于")).font(.system(size: 21, weight: .semibold))
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().scaledToFit().frame(width: 72, height: 72)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("PicSee").font(.system(size: 18, weight: .semibold))
                        Text(AppMenu.versionSummary(from: Bundle.main.infoDictionary ?? [:]))
                            .foregroundStyle(Color(nsColor: SettingsWindowSurface.detail))
                    }
                }

                settingsCard(L10n.text("软件更新")) {
                    if let updateChecker {
                        SettingsUpdateView(updateChecker: updateChecker)
                    } else {
                        Text(L10n.text("当前构建缺少版本信息，无法检查更新。"))
                            .foregroundStyle(Color(nsColor: SettingsWindowSurface.detail))
                    }
                }

                settingsCard(L10n.text("相关链接")) {
                    let website = AppMenu.releasePageURL(from: Bundle.main.infoDictionary ?? [:])
                    linkRow(L10n.text("下载地址"), value: website.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")), url: website)
                    Divider()
                    linkRow(L10n.text("问题反馈"), value: L10n.text("小红书"), url: AppMenu.feedbackURL)
                        .help(L10n.text("前往小红书反馈"))
                }
                Text(L10n.text("感谢“大脑袋范同学”提出的优化建议。"))
                    .font(.system(size: 12)).foregroundStyle(Color(nsColor: SettingsWindowSurface.detail))
            }
            .padding(SettingsLayout.pageInset)
        }
    }

    private func linkRow(_ title: String, value: String, url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 5) {
                Text(title).foregroundStyle(.primary)
                Spacer()
                Text(value).foregroundStyle(.link)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsUpdateView: View {
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var updateChecker: UpdateChecker
    @State private var isUpToDate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.text("自动检查更新"))
                Spacer()
                Picker(L10n.text("自动检查更新"), selection: Binding(
                    get: { updateChecker.frequency }, set: { updateChecker.setFrequency($0) }
                )) {
                    ForEach(UpdateCheckFrequency.allCases) { frequency in
                        Text(frequency.title).tag(frequency)
                    }
                }
                .labelsHidden()
                .id(language.revision)
                .frame(width: settingsPickerWidth)
            }
            .padding(.vertical, 4)
            Divider()
            HStack(alignment: .top, spacing: 12) {
                updateStatus
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                Button(updateChecker.checkError == nil ? L10n.text("检查更新") : L10n.text("重试检查")) {
                    Task { isUpToDate = await updateChecker.checkForUpdatesManually() }
                }
                .buttonStyle(.bordered)
                .fixedSize()
                .accessibilityIdentifier("settings-check-for-updates")
                .disabled(updateChecker.status == .checking || updateChecker.status == .downloading)
            }
            .padding(.vertical, 3)
        }
        .onChange(of: updateChecker.status) { _, status in
            if status == .checking { isUpToDate = false }
        }
    }

    private var updateStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            if updateChecker.status == .checking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.text("正在检查更新…"))
                }
            } else if let error = updateChecker.checkError {
                Text(error).foregroundStyle(Color(nsColor: SettingsWindowSurface.detail))
            } else if let update = updateChecker.availableUpdate {
                Text(L10n.text("发现新版本 %1$@", String(describing: update.version.displayString)))
            } else if isUpToDate {
                HStack(spacing: 6) {
                    Image(nsImage: PhosphorImages.check)
                        .resizable().renderingMode(.template).scaledToFit()
                        .frame(width: 16, height: 16).foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text(L10n.text("已经是最新版本了"))
                }
            } else {
                Text(L10n.text("手动检查"))
            }

            if updateChecker.status == .downloading {
                ProgressView(value: updateChecker.downloadProgress ?? 0)
                    .frame(width: 220)
                Text(L10n.text("正在下载更新…")).foregroundStyle(Color(nsColor: SettingsWindowSurface.detail))
            } else if updateChecker.availableUpdate != nil && updateChecker.status != .checking {
                if updateChecker.status == .failed {
                    UpdateErrorDetails(message: updateChecker.downloadError ?? L10n.text("下载失败，请重试。"))
                }
                Button(updateChecker.status == .failed ? L10n.text("重试") : L10n.text("下载并安装")) {
                    Task { await updateChecker.downloadAvailableUpdate() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(updateChecker.status == .checking)
            }

        }
    }
}
