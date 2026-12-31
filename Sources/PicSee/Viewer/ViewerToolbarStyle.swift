import SwiftUI

/// Logical points shared by the viewing and screenshot toolbars.
enum ViewerToolbarMetrics {
    static let iconSize: CGFloat = 17
    static let imageInfoIconSize: CGFloat = 18
    static let strokeWidth: CGFloat = 2
    static let slideshowButtonWidth: CGFloat = 34
    static let badgeHeight: CGFloat = 30
    static let viewerButtonSize: CGFloat = 30
    static let viewerVerticalPadding: CGFloat = 5
    static let viewerSpacing: CGFloat = 5
    static let editorSpacing: CGFloat = 4
    static let editorGroupSpacing: CGFloat = 6
    static let horizontalPadding: CGFloat = 8
    static let viewerHorizontalPadding: CGFloat = 12
    static let viewerDividerPadding: CGFloat = 2
    static let viewerWidth = viewerButtonSize * 13 + viewerSpacing * 13 + 1
        + viewerDividerPadding * 2 + viewerHorizontalPadding * 2
    static let editorWidth = viewerButtonSize * 15 + editorSpacing * 12
        + editorGroupSpacing * 4 + 2 + horizontalPadding * 2
    static let secondaryForeground = Color.primary.opacity(0.72)
}

/// A single outline source keeps repeated actions identical across modes.
struct ViewerToolbarIcon: View {
    enum Symbol {
        case fit, fitWidth, actualSize, zoomOut, zoomIn, rotateLeft, rotateRight
        case copy, pin, crop, undo, redo, cancel, confirm
        case play, pause, previous, next, repeatImages, exitSlideshow
        case enterFullScreen, exitFullScreen, overview
    }

    let symbol: Symbol

    private var opticalScale: CGFloat {
        switch symbol {
        case .fit: return 0.97
        case .actualSize: return 1.03
        case .copy, .zoomOut, .zoomIn: return 0.94
        case .cancel: return 1.05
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
            // Start from a common frame before applying each symbol's optical scale.
            let frame = CGRect(x: 3.5, y: 3.5, width: 17, height: 17)
            switch symbol {
            case .fit:
                for x in [frame.minX, frame.maxX] {
                    for y in [frame.minY, frame.maxY] {
                        let dx: CGFloat = x < frame.midX ? 6 : -6
                        let dy: CGFloat = y < frame.midY ? 6 : -6
                        line([(x + dx, y), (x, y), (x, y + dy)])
                    }
                }
            case .fitWidth:
                path.addRoundedRect(in: frame.insetBy(dx: -1, dy: 0),
                                    cornerSize: CGSize(width: 1, height: 1))
                line([(6.5, 12), (17.5, 12)])
                line([(10, 8.5), (6.5, 12), (10, 15.5)])
                line([(14, 8.5), (17.5, 12), (14, 15.5)])
            case .actualSize:
                path.addRoundedRect(in: frame,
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
            case .overview:
                // Align 3 pt tiles and 2 pt gaps to the 17 pt toolbar canvas.
                let unit = 24 / ViewerToolbarMetrics.iconSize
                for y: CGFloat in [2, 7, 12] {
                    for x: CGFloat in [2, 7, 12] {
                        let tile = CGRect(x: x * unit, y: y * unit, width: 3 * unit, height: 3 * unit)
                        path.addRoundedRect(in: tile, cornerSize: CGSize(width: 1, height: 1))
                    }
                }
                context.fill(path, with: .foreground)
                return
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

struct ViewerSurface: View {
    enum Kind { case toolbar, notice, badge, parameters, navigation }

    let kind: Kind
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ kind: Kind) {
        self.kind = kind
    }

    var body: some View {
        switch kind {
        case .toolbar: surface(RoundedRectangle(cornerRadius: 14, style: .continuous))
        case .notice: surface(RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .badge: surface(Capsule())
        case .parameters: surface(RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .navigation: surface(Circle())
        }
    }

    private func surface(_ shape: some InsettableShape) -> some View {
        let dark = colorScheme == .dark
        let solid = dark ? Color(red: 0.27, green: 0.275, blue: 0.29)
                         : Color(red: 0.93, green: 0.935, blue: 0.945)
        let increased = contrast == .increased
        let edge: Color = dark ? .white : .black
        let opacity = increased ? 0.4 : (dark ? 0.10 : 0.08)

        return shape.fill(kind == .navigation ? Color.black.opacity(0.60) : solid)
            .overlay(shape.strokeBorder(edge.opacity(opacity), lineWidth: increased ? 1 : 0.5))
            .shadow(color: .black.opacity(0.12), radius: 5, y: 1)
            .allowsHitTesting(false)
    }
}

struct ViewerToolbarDivider: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 18)
            .accessibilityHidden(true)
    }
}

struct ViewerToolbarButtonStyle: ButtonStyle {
    var selected = false
    var tint: Color?
    var cornerRadius: CGFloat = 8
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = isEnabled && configuration.isPressed
        let hovering = isEnabled && hovered
        let fill = selected
            ? Color.accentColor.opacity(pressed ? 0.28 : (hovering ? 0.23 : 0.18))
            : Color.primary.opacity(pressed ? 0.14 : (hovering ? 0.10 : 0))

        configuration.label
            .foregroundStyle(selected ? Color.accentColor : (tint ?? .primary))
            .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius))
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.3)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovered)
            .animation(.easeOut(duration: 0.12), value: selected)
    }
}
