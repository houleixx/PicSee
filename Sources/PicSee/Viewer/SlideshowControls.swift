import SwiftUI

struct SlideshowControls: View {
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var slideshow: SlideshowController
    let isReady: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void
    let isFullScreen: Bool
    let onToggleFullScreen: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                icon(.previous, label: L10n.text("上一张"), action: onPrevious)
                    .help(L10n.text("上一张图片（← / ↑）"))
                icon(slideshow.state == .playing ? .pause : .play,
                     label: slideshow.state == .playing ? L10n.text("暂停幻灯片") : L10n.text("继续幻灯片"),
                     action: slideshow.togglePause)
                    .help(L10n.text("空格：暂停或继续幻灯片"))
                icon(.next, label: L10n.text("下一张"), action: onNext)
                    .help(L10n.text("下一张图片（→ / ↓）"))
            }
            ViewerToolbarDivider(color: .white)
                .padding(.horizontal, 3)
            intervalMenu
            HStack(spacing: 0) {
                icon(.repeatImages, label: L10n.text("循环播放"), selected: slideshow.loops) {
                    slideshow.loops.toggle()
                }
                .accessibilityValue(slideshow.loops ? L10n.text("已开启") : L10n.text("已关闭"))
                .help(slideshow.loops ? L10n.text("关闭循环播放") : L10n.text("开启循环播放"))
                icon(isFullScreen ? .exitFullScreen : .enterFullScreen,
                     label: isFullScreen ? L10n.text("退出全屏") : L10n.text("全屏播放"),
                     action: onToggleFullScreen)
                    .disabled(slideshow.isFullScreenTransitioning)
                    .help(isFullScreen ? L10n.text("退出全屏（F / ⌃⌘F）") : L10n.text("全屏播放（F / ⌃⌘F）"))
                icon(.exitSlideshow, label: L10n.text("退出幻灯片（Esc）"), action: slideshow.stop)
                    .help(L10n.text("退出幻灯片，返回看图（Esc）"))
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(.black.opacity(0.46), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .padding(.horizontal, 12)
    }

    private var intervalMenu: some View {
        Menu {
            Picker(L10n.text("播放间隔"), selection: Binding(
                get: { slideshow.interval }, set: { slideshow.setInterval($0) }
            )) {
                ForEach(SlideshowController.intervals, id: \.self) { seconds in
                    Text(L10n.text("%1$@ 秒", String(describing: seconds))).tag(seconds)
                }
            }
            .id(language.revision)
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(isReady ? L10n.text("%1$@ 秒", String(describing: slideshow.interval)) : L10n.text("准备中…"))
                    .font(.system(size: 13, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.white.opacity(0.95))
            // Bring dense text closer to the divider for optical balance with
            // the outline arrow. Keep the label intrinsic so no spare gap grows.
            .padding(.leading, 8)
            .padding(.trailing, 2.5)
            .frame(height: ViewerToolbarMetrics.viewerButtonSize)
            .fixedSize()
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(ViewerToolbarButtonStyle.slideshow())
        .accessibilityLabel(L10n.text("播放间隔"))
        .accessibilityValue(isReady ? L10n.text("%1$@ 秒", String(describing: slideshow.interval)) : L10n.text("准备中"))
        .help(L10n.text("每张图片的展示时间"))
    }

    private func icon(
        _ symbol: ViewerToolbarIcon.Symbol,
        label: String,
        selected: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ViewerToolbarIcon(symbol: symbol)
                .frame(width: ViewerToolbarMetrics.slideshowButtonWidth, height: ViewerToolbarMetrics.viewerButtonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(ViewerToolbarButtonStyle.slideshow(selected: selected))
        .accessibilityLabel(label)
        .help(label)
    }
}
