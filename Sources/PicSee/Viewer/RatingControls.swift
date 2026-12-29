import SwiftUI

extension Color {
    static let ratingGold = Color(.sRGB, red: 242 / 255, green: 193 / 255, blue: 78 / 255) // #F2C14E
}

extension RatingFilter {
    var title: String {
        switch self {
        case .all: L10n.text("全部")
        case .unrated: L10n.text("未评分")
        case .rated: L10n.text("已评分")
        case .minimum(let n): L10n.text("%1$@ 星及以上", String(n))
        case .exact(let n): L10n.text("%1$@ 星", String(n))
        }
    }
}

struct PhotoStarBar: View {
    let value: Int
    let rate: (Int) -> Void
    @State private var hover: Int?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { n in
                let filled = n <= (hover ?? value)
                let title = n == value ? L10n.text("清除评分") : RatingFilter.exact(n).title
                Button { rate(n == value ? 0 : n) } label: {
                    Image(systemName: filled ? "star.fill" : "star")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(filled ? Color.ratingGold : Color.primary.opacity(0.65))
                        .frame(width: 23, height: ViewerToolbarMetrics.badgeHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { over in
                    if over { hover = n } else if hover == n { hover = nil }
                }
                .help(title)
                .accessibilityLabel(title)
                .accessibilityAddTraits(n == value ? .isSelected : [])
            }
        }
        .padding(.horizontal, 7)
        .background(ViewerSurface(.badge))
        .onHover { if !$0 { hover = nil } }
        .contextMenu { Button(L10n.text("清除评分")) { rate(0) }.disabled(value == 0) }
    }
}

/// Rounded rim and stem, matched to the adjacent regular-weight 15 pt symbols.
private struct RatingFilterIcon: View {
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 2, y: 2))
            path.addLine(to: CGPoint(x: 15, y: 2))
            path.addQuadCurve(to: CGPoint(x: 15.75, y: 3.6), control: CGPoint(x: 17, y: 2))
            path.addLine(to: CGPoint(x: 10.75, y: 9))
            path.addQuadCurve(to: CGPoint(x: 10.5, y: 9.7), control: CGPoint(x: 10.5, y: 9.3))
            path.addLine(to: CGPoint(x: 10.5, y: 14.4))
            path.addQuadCurve(to: CGPoint(x: 9.4, y: 15.1), control: CGPoint(x: 10.5, y: 15.65))
            path.addLine(to: CGPoint(x: 7, y: 13.9))
            path.addQuadCurve(to: CGPoint(x: 6.5, y: 13.1), control: CGPoint(x: 6.5, y: 13.65))
            path.addLine(to: CGPoint(x: 6.5, y: 9.7))
            path.addQuadCurve(to: CGPoint(x: 6.25, y: 9), control: CGPoint(x: 6.5, y: 9.3))
            path.addLine(to: CGPoint(x: 1.25, y: 3.6))
            path.addQuadCurve(to: CGPoint(x: 2, y: 2), control: CGPoint(x: 0, y: 2))
            path.closeSubpath()
        }
        .stroke(style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        .frame(width: 17, height: 17)
    }
}

struct RatingFilterMenu: View {
    @ObservedObject var model: ImageViewerViewModel

    var body: some View {
        if model.ratingsEnabled {
            Menu {
                option(.all)
                option(.unrated)
                option(.rated)
                Divider()
                ForEach(2...4, id: \.self) { option(.minimum($0)) }
                option(.exact(5))
                Divider()
                Menu(L10n.text("指定星级")) {
                    ForEach(1...5, id: \.self) { option(.exact($0)) }
                }
            } label: {
                RatingFilterIcon()
                .frame(width: ViewerToolbarMetrics.viewerButtonSize, height: ViewerToolbarMetrics.viewerButtonSize)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(ViewerToolbarButtonStyle(selected: model.hasActiveFilter))
            .accessibilityValue(model.ratingFilter.title)
            .disabled(model.readingRatings || model.isScreenshotEditing)
            .help(L10n.text("按星级筛选"))
            .accessibilityLabel(L10n.text("按星级筛选"))
        }
    }

    private func option(_ filter: RatingFilter) -> some View {
        Button { model.setRatingFilter(filter) } label: {
            if filter == model.ratingFilter { Label(filter.title, systemImage: "checkmark") }
            else { Text(filter.title) }
        }
    }
}

struct ActiveRatingFilter: View {
    @ObservedObject var model: ImageViewerViewModel

    var body: some View {
        if model.hasActiveFilter {
            Button { model.setRatingFilter(.all) } label: {
                HStack(spacing: 6) {
                    Text(model.ratingFilter.title)
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .foregroundStyle(.white)
                .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .help(L10n.text("清除筛选"))
        }
    }
}

struct MediaRatingOptions: View {
    @ObservedObject var model: ImageViewerViewModel
    let url: URL

    var body: some View {
        let rating = model.ratings[url] ?? 0
        ForEach(1...5, id: \.self) { n in
            Button { model.rate(n, url: url) } label: {
                Label(RatingFilter.exact(n).title, systemImage: rating == n ? "checkmark" : "star")
            }
        }
        Divider()
        Button(L10n.text("清除评分")) { model.rate(0, url: url) }.disabled(rating == 0)
    }
}

struct ThumbnailRating: ViewModifier {
    @ObservedObject var model: ImageViewerViewModel
    let url: URL

    @ViewBuilder func body(content: Content) -> some View {
        if model.ratingsEnabled {
            content.contextMenu { MediaRatingOptions(model: model, url: url) }
        } else { content }
    }
}
