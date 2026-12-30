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
        case .selected:
            tags.map(\.title)
                .joined(separator: L10n.languageCode == "zh-Hans" ? "、" : ", ")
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

struct RatingFilterMenu: View {
    @ObservedObject var model: ImageViewerViewModel

    var body: some View {
        if model.ratingsEnabled {
            Menu {
                scopeOption(.folder, title: L10n.text("当前文件夹"))
                scopeOption(.allRated, title: L10n.text("所有已评分"))
                Divider()
                option(.all)
                if model.ratingScope == .folder {
                    option(.unrated)
                    option(.rated)
                }
                Divider()
                ForEach(2...4, id: \.self) { option(.minimum($0)) }
                option(.exact(5))
                Divider()
                Menu(L10n.text("指定星级")) {
                    ForEach((model.ratingScope == .folder ? 0 : 1)...5, id: \.self) { stars in
                        Toggle(stars == 0 ? RatingFilter.unrated.title : RatingFilter.exact(stars).title,
                               isOn: Binding(
                                   get: { model.ratingFilter.isSelected(stars) },
                                   set: { model.setRatingFilter(model.ratingFilter.setting(stars, selected: $0)) }
                               ))
                    }
                }
            } label: {
                OverviewHeaderIcon.ratingFilter
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(ViewerToolbarButtonStyle(selected: model.hasActiveFilter))
            .accessibilityValue((model.ratingScope == .allRated ? L10n.text("所有已评分") : L10n.text("当前文件夹")) + " · " + model.ratingFilter.title)
            .disabled(model.readingRatings || model.isScreenshotEditing || model.isManagingOverviewFiles)
            .help(L10n.text("按星级筛选"))
            .accessibilityLabel(L10n.text("按星级筛选"))
        }
    }

    private func scopeOption(_ scope: RatingScope, title: String) -> some View {
        Button { model.setRatingScope(scope) } label: {
            if model.ratingScope == scope { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
        .disabled(model.isImageLoading)
    }

    private func option(_ filter: RatingFilter) -> some View {
        Button { model.setRatingFilter(filter) } label: {
            if filter == model.ratingFilter { Label(filter.title, systemImage: "checkmark") }
            else { Text(filter.title) }
        }
    }
}

struct RatingTagLayout: Layout {
    var trailing = false

    func frames(_ sizes: [CGSize], width: CGFloat) -> [CGRect] {
        let gap: CGFloat = 6
        var frames: [CGRect] = []
        var row: [CGSize] = []
        var rowWidth: CGFloat = 0
        var y: CGFloat = 0

        func finishRow() {
            var x = trailing && width.isFinite ? max(0, width - rowWidth) : 0
            for size in row {
                frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
                x += size.width + gap
            }
            y += (row.map(\.height).max() ?? 0) + gap
            row.removeAll(keepingCapacity: true)
            rowWidth = 0
        }

        for size in sizes {
            if !row.isEmpty && rowWidth + gap + size.width > width { finishRow() }
            rowWidth += (row.isEmpty ? 0 : gap) + size.width
            row.append(size)
        }
        finishRow()
        return frames
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let rows = RatingTagLayout().frames(sizes, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.maxX).max() ?? 0, height: rows.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let positions = frames(subviews.map { $0.sizeThatFits(.unspecified) }, width: bounds.width)
        for (view, rect) in zip(subviews, positions) {
            view.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY), proposal: .unspecified)
        }
    }
}

struct ActiveRatingFilter: View {
    @ObservedObject var model: ImageViewerViewModel
    var trailing = false

    var body: some View {
        if model.hasActiveFilter {
            RatingTagLayout(trailing: trailing) {
                if model.ratingScope == .allRated {
                    Button { model.setRatingScope(.folder) } label: {
                        HStack(spacing: 6) {
                            Text(L10n.text("所有已评分")).lineLimit(1)
                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        }
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .foregroundStyle(.white)
                        .background(Color.accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isImageLoading || model.isManagingOverviewFiles || model.isScreenshotEditing)
                    .help(L10n.text("当前文件夹"))
                }
                ForEach(model.ratingFilter.tags, id: \.self) { tag in
                    tagButton(tag)
                }
            }
        }
    }

    private func tagButton(_ tag: RatingFilter) -> some View {
        Button { model.setRatingFilter(model.ratingFilter.removingTag(tag)) } label: {
            HStack(spacing: 6) {
                Text(tag.title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 9).padding(.vertical, 4)
            .foregroundStyle(.white)
            .background(Color.accentColor, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("清除筛选") + " · " + tag.title)
        .help(L10n.text("清除筛选") + " · " + tag.title)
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

    func body(content: Content) -> some View {
        // Keep the cell mounted: disappearing releases its decoded thumbnail.
        content.contextMenu {
            if model.ratingsEnabled {
                MediaRatingOptions(model: model, url: url)
            }
        }
    }
}
