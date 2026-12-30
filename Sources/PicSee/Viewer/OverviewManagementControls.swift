import SwiftUI

extension OverviewOrdering.Key {
    var title: String {
        switch self {
        case .finder: L10n.text("跟随 Finder")
        case .name: L10n.text("文件名")
        case .created: L10n.text("创建时间")
        case .modified: L10n.text("修改时间")
        case .size: L10n.text("文件大小")
        case .rating: L10n.text("星级")
        }
    }
}

struct OverviewSortMenu: View {
    @ObservedObject var model: ImageViewerViewModel
    var compact = false

    var body: some View {
        Menu {
            ForEach(OverviewOrdering.Key.allCases, id: \.self) { key in
                if key != .rating || model.ratingsEnabled {
                    Button {
                        model.setOverviewOrdering(OverviewOrdering(key: key,
                            descending: key == .finder ? false : (key == .rating ? true : model.overviewOrdering.descending)))
                    } label: {
                        if model.overviewOrdering.key == key { Label(key.title, systemImage: "checkmark") }
                        else { Text(key.title) }
                    }
                }
            }
            Divider()
            ForEach([false, true], id: \.self) { descending in
                Button {
                    model.setOverviewOrdering(OverviewOrdering(key: model.overviewOrdering.key, descending: descending))
                } label: {
                    let name = descending ? L10n.text("降序") : L10n.text("升序")
                    if model.overviewOrdering.descending == descending { Label(name, systemImage: "checkmark") }
                    else { Text(name) }
                }
                .disabled(model.overviewOrdering.key == .finder)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 15))
                .frame(width: compact ? 22 : ViewerToolbarMetrics.viewerButtonSize, height: ViewerToolbarMetrics.viewerButtonSize)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(ViewerToolbarButtonStyle(selected: model.overviewOrdering.key != .finder))
        .help(L10n.text("排序"))
        .accessibilityLabel(L10n.text("排序"))
        .accessibilityValue(model.overviewOrdering.key.title)
        .disabled(model.isManagingOverviewFiles || model.isScreenshotEditing)
    }
}

/// The same actions are available from the detached toolbar and either grid's
/// context menu. Right-clicking an unselected thumbnail targets only that file.
struct OverviewManagementActions: View {
    @ObservedObject var model: ImageViewerViewModel
    var url: URL? = nil
    var allowsBatchRename = true

    var body: some View {
        let urls = model.overviewActionURLs(at: url)
        Group {
            if model.ratingsEnabled {
                Menu(L10n.text("设置星级")) {
                    ForEach(1...5, id: \.self) { stars in
                        Button { model.rateOverviewFiles(stars, at: url) } label: {
                            Label(RatingFilter.exact(stars).title,
                                  systemImage: !urls.isEmpty && urls.allSatisfy { model.ratings[$0] == stars } ? "checkmark" : "star")
                        }
                    }
                    Divider()
                    Button(L10n.text("清除评分")) { model.rateOverviewFiles(0, at: url) }
                }
                Divider()
            }
            Button(L10n.text("复制到…")) { model.transferOverviewFiles(urls, move: false) }
            Button(L10n.text("移动到…")) { model.transferOverviewFiles(urls, move: true) }
            if urls.count <= 1 || allowsBatchRename {
                Button(urls.count > 1 ? L10n.text("批量重命名…") : L10n.text("重命名…")) {
                    model.renameOverviewFiles(urls)
                }
            }
            Divider()
            Button(L10n.text("在 Finder 中显示")) { model.revealOverviewFiles(urls) }
            Button(L10n.text("复制文件路径")) { model.copyOverviewPaths(urls) }
            Divider()
            Button(L10n.text("移到废纸篓"), role: .destructive) { model.trashOverviewFiles(urls) }
        }
        .disabled(urls.isEmpty || model.isManagingOverviewFiles || model.isScreenshotEditing || model.isImageLoading)
    }
}

struct OverviewMoreMenu: View {
    @ObservedObject var model: ImageViewerViewModel

    var body: some View {
        Menu { OverviewManagementActions(model: model) } label: {
            Image(systemName: "ellipsis").font(.system(size: 15))
                .frame(width: ViewerToolbarMetrics.viewerButtonSize, height: ViewerToolbarMetrics.viewerButtonSize)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(ViewerToolbarButtonStyle())
        .help(L10n.text("更多操作"))
        .accessibilityLabel(L10n.text("更多操作"))
    }
}

struct ActiveOverviewSearch: View {
    @ObservedObject var model: ImageViewerViewModel

    var body: some View {
        if !model.overviewSearch.isEmpty {
            Button {
                model.setOverviewSearch("")
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                    Text(model.overviewSearch).lineLimit(1)
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 12))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.15), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(L10n.text("清除搜索"))
        }
    }
}
