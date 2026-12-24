import SwiftUI

/// Logical points shared by the viewing and screenshot toolbars.
enum ViewerToolbarMetrics {
    static let iconSize: CGFloat = 17
    static let imageInfoIconSize: CGFloat = 18
    static let strokeWidth: CGFloat = 2
    static let slideshowButtonWidth: CGFloat = 34
    static let viewerButtonSize: CGFloat = 30
    static let viewerVerticalPadding: CGFloat = 7
    static let viewerSpacing: CGFloat = 8
    static let editorSpacing: CGFloat = 4
    static let editorGroupSpacing: CGFloat = 6
    static let horizontalPadding: CGFloat = 8
    static let viewerHorizontalPadding: CGFloat = 12
    static let viewerDividerPadding: CGFloat = 2
    static let viewerWidth = viewerButtonSize * 11 + viewerSpacing * 11 + 1
        + viewerDividerPadding * 2 + viewerHorizontalPadding * 2
    static let editorWidth = viewerButtonSize * 15 + editorSpacing * 12
        + editorGroupSpacing * 4 + 2 + horizontalPadding * 2
    static let secondaryForeground = Color.primary.opacity(0.72)
}

/// A single outline source keeps repeated actions identical across modes.
struct ViewerToolbarIcon: View {
    enum Symbol {
        case fit, actualSize, zoomOut, zoomIn, rotateLeft, rotateRight
        case copy, pin, crop, undo, redo, cancel, confirm
        case play, pause, previous, next, repeatImages, exitSlideshow
        case enterFullScreen, exitFullScreen
    }

    let symbol: Symbol

    private var opticalScale: CGFloat {
        switch symbol {
        case .copy, .zoomOut, .zoomIn: return 0.94
        case .actualSize: return 0.96
        case .fit, .cancel: return 1.05
        case .repeatImages: return 0.90
        case .enterFullScreen, .exitFullScreen: return 0.945
        default: return 1
        }
    }

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 24, y: size.height / 24)
            var path = Path()
            func line(_ points: [(CGFloat, CGFloat)]) {
                guard let first = points.first else { return }
                path.move(to: CGPoint(x: first.0, y: first.1))
                for point in points.dropFirst() {
                    path.addLine(to: CGPoint(x: point.0, y: point.1))
                }
            }
            switch symbol {
            case .fit:
                line([(4, 9), (4, 4), (9, 4)])
                line([(15, 4), (20, 4), (20, 9)])
                line([(20, 15), (20, 20), (15, 20)])
                line([(9, 20), (4, 20), (4, 15)])
            case .actualSize:
                path.addRoundedRect(in: CGRect(x: 4, y: 3, width: 16, height: 18),
                                    cornerSize: CGSize(width: 1, height: 1))
                line([(10, 9), (13, 7), (13, 17)])
            case .zoomOut, .zoomIn:
                path.addEllipse(in: CGRect(x: 3, y: 3, width: 14, height: 14))
                line([(15, 15), (21, 21)])
                line([(7, 10), (13, 10)])
                if symbol == .zoomIn { line([(10, 7), (10, 13)]) }
            case .rotateLeft, .rotateRight:
                if symbol == .rotateRight {
                    context.translateBy(x: 24, y: 0)
                    context.scaleBy(x: -1, y: 1)
                }
                path.move(to: CGPoint(x: 5, y: 8))
                path.addCurve(to: CGPoint(x: 20, y: 12),
                              control1: CGPoint(x: 9, y: 0), control2: CGPoint(x: 20, y: 3))
                path.addCurve(to: CGPoint(x: 6, y: 18),
                              control1: CGPoint(x: 20, y: 20), control2: CGPoint(x: 11, y: 23))
                line([(5, 3), (5, 8), (10, 8)])
            case .copy:
                path.addRoundedRect(in: CGRect(x: 3, y: 8, width: 13, height: 13),
                                    cornerSize: CGSize(width: 1, height: 1))
                line([(8, 8), (8, 3), (21, 3), (21, 16), (16, 16)])
            case .pin:
                line([(15, 3), (21, 9), (16, 14), (16, 18), (14, 20),
                      (4, 10), (6, 8), (10, 8), (15, 3)])
                line([(9, 15), (3, 21)])
            case .crop:
                line([(7.5, 3), (7.5, 16.5), (21, 16.5)])
                line([(3, 7.5), (16.5, 7.5), (16.5, 21)])
            case .undo, .redo:
                if symbol == .redo {
                    context.translateBy(x: 24, y: 0)
                    context.scaleBy(x: -1, y: 1)
                }
                line([(9, 4), (3, 10), (9, 16)])
                path.move(to: CGPoint(x: 3, y: 10))
                path.addLine(to: CGPoint(x: 14, y: 10))
                path.addCurve(to: CGPoint(x: 14, y: 21),
                              control1: CGPoint(x: 23, y: 10), control2: CGPoint(x: 23, y: 21))
                path.addLine(to: CGPoint(x: 11, y: 21))
            case .cancel:
                line([(5, 5), (19, 19)])
                line([(19, 5), (5, 19)])
            case .confirm:
                line([(3, 12), (9, 18), (21, 6)])
            case .play:
                line([(7, 3), (21, 12), (7, 21), (7, 3)])
            case .pause:
                path.addRoundedRect(in: CGRect(x: 5, y: 4, width: 4, height: 16),
                                    cornerSize: CGSize(width: 1, height: 1))
                path.addRoundedRect(in: CGRect(x: 15, y: 4, width: 4, height: 16),
                                    cornerSize: CGSize(width: 1, height: 1))
            case .previous, .next:
                if symbol == .next {
                    context.translateBy(x: 24, y: 0)
                    context.scaleBy(x: -1, y: 1)
                }
                line([(4, 4), (4, 20)])
                line([(20, 4), (8, 12), (20, 20), (20, 4)])
            case .repeatImages:
                line([(16, 2), (20, 6), (16, 10)])
                path.move(to: CGPoint(x: 20, y: 6))
                path.addLine(to: CGPoint(x: 7, y: 6))
                path.addQuadCurve(to: CGPoint(x: 3, y: 10), control: CGPoint(x: 3, y: 6))
                line([(8, 14), (4, 18), (8, 22)])
                path.move(to: CGPoint(x: 4, y: 18))
                path.addLine(to: CGPoint(x: 17, y: 18))
                path.addQuadCurve(to: CGPoint(x: 21, y: 14), control: CGPoint(x: 21, y: 18))
            case .exitSlideshow:
                line([(11, 4), (4, 4), (4, 20), (11, 20)])
                line([(10, 12), (20, 12)])
                line([(16, 8), (20, 12), (16, 16)])
            case .enterFullScreen:
                line([(3, 9), (3, 3), (9, 3)])
                line([(3, 3), (10, 10)])
                line([(15, 21), (21, 21), (21, 15)])
                line([(14, 14), (21, 21)])
            case .exitFullScreen:
                line([(3, 10), (10, 10), (10, 3)])
                line([(3, 3), (10, 10)])
                line([(14, 21), (14, 14), (21, 14)])
                line([(14, 14), (21, 21)])
            }
            // Adjust the outline around its center while preserving stroke weight
            // and the shared icon frame / button hit area.
            let balanced = path.applying(CGAffineTransform(
                a: opticalScale, b: 0, c: 0, d: opticalScale,
                tx: 12 * (1 - opticalScale), ty: 12 * (1 - opticalScale)
            ))
            context.stroke(balanced, with: .foreground,
                           style: StrokeStyle(lineWidth: ViewerToolbarMetrics.strokeWidth,
                                              lineCap: .round, lineJoin: .round))
        }
        .frame(width: ViewerToolbarMetrics.iconSize, height: ViewerToolbarMetrics.iconSize)
        .accessibilityHidden(true)
    }
}

struct ViewerToolbarSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let base = dark ? Color(red: 40 / 255, green: 42 / 255, blue: 47 / 255)
                        : Color(red: 249 / 255, green: 250 / 255, blue: 252 / 255)
        let edge = dark ? Color.white.opacity(0.25) : Color.black.opacity(0.20)

        content
            .padding(.horizontal, ViewerToolbarMetrics.viewerHorizontalPadding)
            .padding(.vertical, ViewerToolbarMetrics.viewerVerticalPadding)
            .frame(maxWidth: ViewerToolbarMetrics.viewerWidth)
            .background {
                shape.fill(.regularMaterial)
                    .shadow(color: .black.opacity(dark ? 0.20 : 0.13), radius: 7, y: 4)
                    .overlay(shape.fill(base.opacity(reduceTransparency ? 1 : (dark ? 0.93 : 0.91))))
                    .overlay(shape.strokeBorder(edge, lineWidth: 1))
            }
            .padding(.horizontal, 12)
    }
}

struct ViewerToolbarDivider: View {
    var color: Color = .primary

    var body: some View {
        Rectangle().fill(color.opacity(0.22)).frame(width: 1, height: 18)
            .accessibilityHidden(true)
    }
}

struct ViewerToolbarButtonStyle: ButtonStyle {
    enum SelectionStyle { case system, mistBlue, viewer }

    var selected = false
    var tint: Color?
    var foreground: Color = .primary
    var selectionStyle: SelectionStyle = .system
    var cornerRadius: CGFloat = 7
    var hoverOpacity: Double = 0.07
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    static func viewer(selected: Bool = false) -> Self {
        Self(selected: selected, selectionStyle: .viewer, cornerRadius: 8, hoverOpacity: 0.10)
    }

    static func slideshow(selected: Bool = false) -> Self {
        Self(selected: selected, foreground: .white.opacity(0.95), selectionStyle: .mistBlue, cornerRadius: 8)
    }

    private var selectedTint: Color {
        if selectionStyle == .viewer {
            return colorScheme == .dark ? Color(red: 156 / 255, green: 211 / 255, blue: 1)
                                        : Color(red: 0, green: 95 / 255, blue: 198 / 255)
        }
        return selectionStyle == .mistBlue ? Color(red: 0, green: 122 / 255, blue: 1) : .accentColor
    }

    private var selectedBackground: Color {
        if selectionStyle == .viewer {
            return colorScheme == .dark ? Color(red: 18 / 255, green: 70 / 255, blue: 116 / 255)
                                        : Color(red: 214 / 255, green: 233 / 255, blue: 1)
        }
        guard selectionStyle == .mistBlue else { return .accentColor }
        return Color(red: 168 / 255, green: 211 / 255, blue: 1)
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? selectedTint : (tint ?? foreground))
            .background {
                let shape = RoundedRectangle(cornerRadius: cornerRadius)
                let fill = backgroundColor(isPressed: configuration.isPressed)
                if selected && selectionStyle == .mistBlue {
                    let glow = Color(red: 206 / 255, green: 232 / 255, blue: 1).opacity(0.08)
                    shape.fill(fill.shadow(.inner(color: glow, radius: 1, y: 0.5)))
                } else {
                    shape.fill(fill)
                }
            }
            .contentShape(Rectangle())
            .opacity(isEnabled || (selected && selectionStyle == .mistBlue) ? 1 : 0.3)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovered)
            .animation(.easeOut(duration: 0.12), value: selected)
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        let pressed = isEnabled && isPressed
        let hovering = isEnabled && hovered
        if selected {
            if selectionStyle == .viewer {
                return selectedBackground.opacity(pressed ? 0.72 : (hovering ? 0.86 : 1))
            }
            if selectionStyle == .mistBlue {
                return selectedBackground.opacity(pressed ? 0.25 : (hovering ? 0.20 : 0.15))
            }
            return selectedBackground.opacity(pressed ? 0.28 : (hovering ? 0.23 : 0.18))
        }
        return foreground.opacity(pressed ? 0.14 : (hovering ? hoverOpacity : 0))
    }
}
