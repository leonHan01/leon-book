import AppKit
import SwiftUI

struct TrashView: View {
    @ObservedObject var model: NativeAppModel
    @State private var restoredItem: NativeTrashItem?

    private var actionsUnavailable: Bool {
        model.isLoading || model.isBackingUp || model.isSwitchingWorkspace || model.loadingOperations.contains(.trash)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("回收站")
                        .font(.title2.weight(.semibold))
                    if let restoredItem {
                        Label(NativeLocalization.text("已恢复“\(restoredItem.title)”"), nativeIcon: "checkmark.circle")
                            .font(.callout)
                            .lineLimit(1)
                    } else {
                        Text("删除的文章和微博会保留 30 天，之后自动永久删除。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("清空回收站", role: .destructive, action: confirmEmptyTrash)
                    .disabled(model.trashItems.isEmpty || actionsUnavailable)
            }
            .padding(22)
            Divider()

            if model.trashItems.isEmpty && (model.isLoading || model.loadingOperations.contains(.refresh) || model.loadingOperations.contains(.trash)) {
                NativeLoadingPlaceholder(title: NativeLocalization.text("正在加载…"))
            } else if model.trashItems.isEmpty {
                EmptyState(
                    title: "回收站是空的",
                    message: "删除的文章和微博会先出现在这里。",
                    actionTitle: "返回概览"
                ) {
                    model.section = .dashboard
                }
            } else {
                List(model.trashItems) { item in
                    TrashRow(
                        item: item,
                        onRestore: { model.restoreTrash(item) { restoredItem = item } },
                        onPermanentDelete: { confirmPermanentDelete(item) }
                    )
                    .disabled(actionsUnavailable)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 7, leading: 18, bottom: 7, trailing: 18))
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .task(id: restoredItem?.id) {
            guard restoredItem != nil else { return }
            do { try await Task.sleep(nanoseconds: 5_000_000_000) }
            catch { return }
            restoredItem = nil
        }
        .onChange(of: model.workspaceGeneration) { _ in restoredItem = nil }
    }

    private func confirmPermanentDelete(_ item: NativeTrashItem) {
        if confirmsDeletion(
            title: NativeLocalization.text("彻底删除“\(item.title)”？"),
            detail: NativeLocalization.text("内容和关联的本地媒体会立即永久删除，无法恢复。"),
            action: NativeLocalization.text("永久删除")
        ) {
            model.permanentlyDeleteTrash(item)
        }
    }

    private func confirmEmptyTrash() {
        if confirmsDeletion(
            title: NativeLocalization.text("清空回收站？"),
            detail: NativeLocalization.text("回收站中的所有文章、微博和关联媒体都会立即永久删除，无法恢复。"),
            action: NativeLocalization.text("清空回收站")
        ) {
            model.emptyTrash()
        }
    }

    private func confirmsDeletion(title: String, detail: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: NativeLocalization.text("取消"))
        let deleteButton = alert.addButton(withTitle: action)
        deleteButton.hasDestructiveAction = true
        deleteButton.keyEquivalent = ""
        return alert.runModal() == .alertSecondButtonReturn
    }
}

private struct TrashRow: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let item: NativeTrashItem
    let onRestore: () -> Void
    let onPermanentDelete: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 9)
                .fill(appPalette.surfaceSecondary)
                .frame(width: 44, height: 44)
                .overlay {
                    NativeIcon.image(item.kind.systemImage)
                        .foregroundStyle(appPalette.textSecondary)
                }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(item.title)
                        .font(.headline)
                        .lineLimit(2)
                        .help(item.title)
                    Text(LocalizedStringKey(item.kind.label))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appPalette.textSecondary)
                }
                Group {
                    if item.preview.isEmpty {
                        Text("无摘要")
                    } else {
                        Text(item.preview)
                    }
                }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text(NativeLocalization.text("删除于 \(item.deletedAt.nativeDateLabel) · 将于 \(item.expiresAt.nativeDateLabel) 自动永久删除"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                Button("恢复", action: onRestore)
                    .buttonStyle(.bordered)
                Button("永久删除", role: .destructive, action: onPermanentDelete)
                    .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.quaternary)
                .allowsHitTesting(false)
        }
    }
}
