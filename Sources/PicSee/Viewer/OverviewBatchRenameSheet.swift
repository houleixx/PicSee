import AppKit
import SwiftUI

/// Names are generated immediately from the frozen selection. Filesystem
/// validation is read-only and debounced off the main actor for large folders.
struct OverviewBatchRenameSheet: View {
    let urls: [URL]
    let isOperationAvailable: Bool
    let onConfirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var prefixFocused: Bool
    @State private var prefix = ""
    @State private var validated: Validation?

    private struct Validation: Sendable {
        let prefix: String
        let issues: [URL: OverviewFileManagement.PlanError]
        let hasChanges: Bool
    }

    private var canConfirm: Bool {
        guard let validated, validated.prefix == prefix else { return false }
        return isOperationAvailable && validated.hasChanges && validated.issues.isEmpty
    }

    private var prefixBinding: Binding<String> {
        Binding(get: { prefix }, set: {
            guard $0 != prefix else { return }
            validated = nil
            prefix = $0
        })
    }

    var body: some View {
        let plan = (try? OverviewFileManagement.rename(urls, base: prefix)) ?? []
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(L10n.text("批量重命名"))
                    .font(.title2.weight(.semibold))
                Text(L10n.text("已选中 %1$@ 项", String(urls.count)))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Text(L10n.text("文件名前缀"))
                TextField("", text: prefixBinding)
                    .textFieldStyle(.roundedBorder)
                    .focused($prefixFocused)
                    .accessibilityLabel(L10n.text("文件名前缀"))
            }

            previewTable(plan: plan)

            HStack(alignment: .center, spacing: 10) {
                validationMessage
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L10n.text("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("重命名")) { onConfirm(prefix) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canConfirm)
            }
        }
        .padding(24)
        .frame(width: 560)
        .onAppear { prefixFocused = true }
        .task(id: prefix) { await checkPrefix(prefix) }
    }

    private func previewTable(plan: [OverviewFileManagement.Entry]) -> some View {
        VStack(spacing: 0) {
            columns(original: Text(L10n.text("原文件名")),
                    arrow: Text(""), proposed: Text(L10n.text("新文件名")))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(height: 28)
                .background(Color(nsColor: .windowBackgroundColor))
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(urls.indices, id: \.self) { index in
                        let source = urls[index]
                        let proposed = plan.indices.contains(index) ? plan[index].destination.lastPathComponent : "—"
                        let problem = validated?.prefix == prefix ? validated?.issues[source] : nil
                        columns(original: Text(source.lastPathComponent),
                                arrow: Text("→").foregroundColor(.secondary),
                                proposed: Text(proposed).fontWeight(.medium)
                                    .foregroundColor(problem != nil ? .red : .primary),
                                problem: problem)
                            .frame(height: 30)
                            .background(index.isMultiple(of: 2) ? Color.clear : Color(nsColor: NSColor.alternatingContentBackgroundColors.last ?? .controlBackgroundColor))
                            .help(source.lastPathComponent + " → " + proposed)
                        if index < urls.count - 1 { Divider() }
                    }
                }
            }
            .frame(height: CGFloat(min(urls.count, 7)) * 31 - 1)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1) }
    }

    private func columns(original: Text, arrow: Text, proposed: Text,
                         problem: OverviewFileManagement.PlanError? = nil) -> some View {
        HStack(spacing: 8) {
            original.lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            arrow.frame(width: 16)
            HStack(spacing: 4) {
                proposed.lineLimit(1).truncationMode(.middle)
                if let problem {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .help(problem == .conflict ? L10n.text("目标文件名已存在") : L10n.text("原文件不可用"))
                        .accessibilityLabel(problem == .conflict ? L10n.text("目标文件名已存在") : L10n.text("原文件不可用"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
    }

    @ViewBuilder private var validationMessage: some View {
        if prefix.isEmpty {
            Text(L10n.text("保留原文件扩展名")).foregroundStyle(.secondary)
        } else if !OverviewFileManagement.validName(prefix) {
            Text(L10n.text("文件名前缀无效")).foregroundStyle(.red)
        } else if let validated, validated.prefix == prefix {
            if !validated.issues.isEmpty {
                Text(L10n.text("%1$@ 项文件名冲突或文件不可用", String(validated.issues.count)))
                    .foregroundStyle(.red)
            } else if !validated.hasChanges {
                Text(L10n.text("文件名没有变化")).foregroundStyle(.secondary)
            } else {
                Text(L10n.text("保留原文件扩展名")).foregroundStyle(.secondary)
            }
        } else {
            Text(L10n.text("正在检查文件名…")).foregroundStyle(.secondary)
        }
    }

    @MainActor private func checkPrefix(_ value: String) async {
        guard OverviewFileManagement.validName(value) else { return }
        // Names are already displayed; only the filesystem preflight is delayed.
        do { try await Task.sleep(for: .milliseconds(120)) }
        catch { return }
        let urls = self.urls
        let result = await Task.detached(priority: .userInitiated) {
            let plan = (try? OverviewFileManagement.rename(urls, base: value)) ?? []
            let changes = OverviewFileManagement.changedEntries(plan)
            return Validation(prefix: value, issues: OverviewFileManagement.issues(in: changes),
                              hasChanges: !changes.isEmpty)
        }.value
        guard !Task.isCancelled, prefix == value else { return }
        validated = result
    }
}
