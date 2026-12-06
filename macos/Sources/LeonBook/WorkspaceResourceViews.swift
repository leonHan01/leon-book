import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct NativeWorkspaceResourceSection: View {
    @Environment(\.nativeAppPalette) private var appPalette

    @ObservedObject var model: NativeAppModel
    @Binding var expandedFolderIDs: Set<String>
    @Binding var selectedResourceIDs: Set<String>
    @State private var dropTargetFolderPath: String?
    @State private var dropTargetRowID: String?

    var body: some View {
        let directory = model.workspaceArticleDirectory
        Section {
            if directory.isEmpty, model.loadingOperations.contains(.resources) {
                NativeLoadingStatus(title: NativeLoadingOperations.Kind.resources.title)
                    .padding(.vertical, 4)
            } else if directory.isEmpty {
                Text("还没有文章。请新建目录，或在“未分类”目录中开始写作。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                NativeWorkspaceResourceBranch(
                    model: model,
                    resources: directory,
                    expandedFolderIDs: $expandedFolderIDs,
                    selectedResourceIDs: $selectedResourceIDs,
                    dropTargetFolderPath: $dropTargetFolderPath,
                    dropTargetRowID: $dropTargetRowID
                )
            }
        } header: {
            HStack(spacing: 8) {
                Text("文章目录")
                Spacer(minLength: 4)
                Button {
                    model.newArticle(inFolder: "")
                } label: {
                    NativeIcon.image("plus", size: 12)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .foregroundStyle(appPalette.textSecondary)
                .accessibilityLabel("新文章")
                .help("在“未分类”目录新建文章")
                .disabled(model.isMarkdownSourceReadOnly)

                Button {
                    model.promptToCreateWorkspaceFolder(parentPath: "")
                } label: {
                    NativeIcon.image("folder", size: 12)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .foregroundStyle(appPalette.textSecondary)
                .accessibilityLabel("新建文件夹…")
                .help("在根目录新建文件夹")
                .disabled(model.isMarkdownSourceReadOnly)

                if !expandedFolderIDs.isEmpty {
                    Button {
                        expandedFolderIDs.removeAll()
                    } label: {
                        NativeIcon.image("chevron.up", size: 12)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(appPalette.textSecondary)
                    .accessibilityLabel("折叠全部")
                    .help("折叠全部")
                }
            }
        }
    }

}

private struct NativeWorkspaceResourceBranch: View {
    @Environment(\.nativeAppPalette) private var appPalette

    @ObservedObject var model: NativeAppModel
    let resources: [NativeWorkspaceResourceNode]
    @Binding var expandedFolderIDs: Set<String>
    @Binding var selectedResourceIDs: Set<String>
    @Binding var dropTargetFolderPath: String?
    @Binding var dropTargetRowID: String?
    @State private var hoveredResourceID: String?

    var body: some View {
        ForEach(resources) { resource in
            if resource.canContainPages && !resource.children.isEmpty {
                DisclosureGroup(
                    isExpanded: expansionBinding(for: resource.id),
                    content: {
                        NativeWorkspaceResourceBranch(
                            model: model,
                            resources: resource.children,
                            expandedFolderIDs: $expandedFolderIDs,
                            selectedResourceIDs: $selectedResourceIDs,
                            dropTargetFolderPath: $dropTargetFolderPath,
                            dropTargetRowID: $dropTargetRowID
                        )
                    },
                    label: {
                        resourceRow(resource)
                    }
                )
                .id(resource.id)
                .overlay {
                    if dropTargetFolderPath == resource.pageContainerPath {
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(appPalette.deepBlue, lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
            } else {
                resourceRow(resource)
                    .id(resource.id)
                    .overlay {
                        if resource.canContainPages && dropTargetFolderPath == resource.pageContainerPath {
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(appPalette.deepBlue, lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
            }
        }
    }

    private func resourceRow(_ resource: NativeWorkspaceResourceNode) -> some View {
        HStack(spacing: 3) {
            Button {
                select(resource)
            } label: {
                HStack(spacing: 7) {
                    NativeIcon.image(sidebarIcon(for: resource), size: 14)
                        .foregroundStyle(iconColor(resource))
                        .frame(width: 16)
                    Text(resource.articleTitle ?? resource.name)
                        .lineLimit(1)
                        .help(resource.relativePath)
                    Spacer(minLength: 4)
                    if resource.storage == .managedMedia {
                        NativeIcon.image("link", size: 12)
                            .foregroundStyle(.tertiary)
                            .help("由 LeonBook 管理的文章附件")
                    } else if resource.canContainPages && resource.articleCount > 1 {
                        Text("\(resource.articleCount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .background(rowBackground(resource), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selectedResourceIDs.contains(resource.id) ? .isSelected : [])

            if resource.canContainPages && (hoveredResourceID == resource.id || selectedResourceIDs == [resource.id]) {
                Button {
                    model.newArticle(inFolder: resource.pageContainerPath)
                } label: {
                    NativeIcon.image("plus", size: 12)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("在此目录新建文章")
                .accessibilityLabel("在此目录新建文章")
                .disabled(model.isMarkdownSourceReadOnly)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering { hoveredResourceID = resource.id }
            else if hoveredResourceID == resource.id { hoveredResourceID = nil }
        }
        .contextMenu { resourceContextMenu(resource) }
        .onDrag {
            let ids = selectedResourceIDs.contains(resource.id)
                ? Array(selectedResourceIDs)
                : [resource.id]
            return NativeWorkspaceResourceDragPayload(origin: model.articleLibraryLocation, ids: ids).provider
        }
        .onDrop(of: [UTType.fileURL.identifier, NativeWorkspaceResourceDragPayload.type.identifier],
                isTargeted: dropTargetBinding(for: resource)) { providers in
            guard !model.isMarkdownSourceReadOnly else { return false }
            return acceptResourceDrop(providers, destinationFolder: NativeWorkspaceResourceDropTarget.folderPath(for: resource))
        }
    }

    @ViewBuilder
    private func resourceContextMenu(_ resource: NativeWorkspaceResourceNode) -> some View {
        let resources = contextualResources(for: resource)

        if resource.canContainPages {
            Button("新建文章") {
                model.newArticle(inFolder: resource.pageContainerPath)
            }
            .disabled(model.isMarkdownSourceReadOnly)
            Button("新建文件夹…") {
                model.promptToCreateWorkspaceFolder(parentPath: resource.pageContainerPath)
            }
            .disabled(model.isMarkdownSourceReadOnly
                || NativeArticleDirectoryPolicy.depth(of: resource.pageContainerPath) >= NativeArticleDirectoryPolicy.maximumDepth)
            Divider()
        } else if resource.kind == .article {
            Button("打开") { select(resource, ignoresModifiers: true) }
            Divider()
        } else {
            Button("打开附件") { model.openWorkspaceAttachment(resource) }
            Divider()
        }

        if resources.count == 1, resource.canMutateSource {
            Button("重命名…") { model.promptToRenameWorkspaceResource(resource) }
                .disabled(model.isMarkdownSourceReadOnly)
        }
        if resources.contains(where: { $0.canMutateSource }) {
            Button(LocalizedStringKey(resources.count > 1 ? "移动所选项目…" : "移动…")) {
                model.promptToMoveWorkspaceResources(resources)
            }
            .disabled(model.isMarkdownSourceReadOnly)
        }
        Button("在 Finder 中显示") { model.revealWorkspaceResourceInFinder(resource) }
            .disabled(resource.absolutePath.isEmpty)
        if resources.contains(where: { $0.canMutateSource }) {
            Divider()
            Button(LocalizedStringKey(resources.count > 1 ? "将所选项目移到废纸篓" : "移到废纸篓"), role: .destructive) {
                model.promptToTrashWorkspaceResources(resources)
            }
            .disabled(model.isMarkdownSourceReadOnly)
        }
    }

    private func select(
        _ resource: NativeWorkspaceResourceNode,
        ignoresModifiers: Bool = false
    ) {
        let modifiers = ignoresModifiers
            ? []
            : NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.command) || modifiers.contains(.shift) {
            if selectedResourceIDs.contains(resource.id) {
                selectedResourceIDs.remove(resource.id)
            } else {
                selectedResourceIDs.insert(resource.id)
            }
            return
        }

        selectedResourceIDs = [resource.id]
        switch resource.kind {
        case .folder:
            if expandedFolderIDs.contains(resource.id) {
                expandedFolderIDs.remove(resource.id)
            } else {
                expandedFolderIDs.insert(resource.id)
            }
            model.showArticleFolder(resource.pageContainerPath)
        case .article:
            if let slug = resource.articleSlug { model.selectSlug(slug) }
        case .attachment:
            model.openWorkspaceAttachment(resource)
        }
    }

    private func contextualResources(
        for resource: NativeWorkspaceResourceNode
    ) -> [NativeWorkspaceResourceNode] {
        guard selectedResourceIDs.contains(resource.id), selectedResourceIDs.count > 1 else {
            return [resource]
        }
        return model.workspaceResources(ids: selectedResourceIDs)
    }

    private func expansionBinding(for resourceID: String) -> Binding<Bool> {
        Binding(
            get: { expandedFolderIDs.contains(resourceID) },
            set: { isExpanded in
                if isExpanded {
                    expandedFolderIDs.insert(resourceID)
                } else {
                    expandedFolderIDs.remove(resourceID)
                }
            }
        )
    }

    private func dropTargetBinding(for resource: NativeWorkspaceResourceNode) -> Binding<Bool> {
        let path = NativeWorkspaceResourceDropTarget.folderPath(for: resource)
        return Binding(
            get: { dropTargetRowID == resource.id },
            set: { targeted in
                if targeted && !model.isMarkdownSourceReadOnly {
                    dropTargetRowID = resource.id
                    dropTargetFolderPath = path
                } else if dropTargetRowID == resource.id {
                    dropTargetRowID = nil
                    dropTargetFolderPath = nil
                }
            }
        )
    }

    private func acceptResourceDrop(
        _ providers: [NSItemProvider],
        destinationFolder: String
    ) -> Bool {
        let generation = model.workspaceGeneration
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        if !files.isEmpty {
            guard files.count == 1 else {
                model.errorMessage = NativeLocalization.text("请每次拖入一个 HTML 文件。")
                return false
            }
            for provider in files {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                    let url: URL?
                    if let value = item as? URL { url = value }
                    else if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                    else { url = nil }
                    DispatchQueue.main.async {
                        guard model.workspaceGeneration == generation else { return }
                        guard let url else {
                            model.errorMessage = error?.localizedDescription ?? NativeLocalization.text("无法读取拖入的文件。")
                            return
                        }
                        model.importHTMLArticle(from: url, into: destinationFolder)
                    }
                }
            }
            return true
        }
        let type = NativeWorkspaceResourceDragPayload.type.identifier
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type) }) else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
            guard let data, let payload = try? JSONDecoder().decode(NativeWorkspaceResourceDragPayload.self, from: data) else { return }
            DispatchQueue.main.async {
                guard model.workspaceGeneration == generation, model.acceptsArticleDrop(from: payload.origin) else { return }
                let resources = model.workspaceResources(ids: Set(payload.ids))
                model.moveWorkspaceResources(resources, toFolder: destinationFolder)
            }
        }
        return true
    }

    private func rowBackground(_ resource: NativeWorkspaceResourceNode) -> Color {
        if selectedResourceIDs.contains(resource.id) {
            return appPalette.selection
        }
        return hoveredResourceID == resource.id ? appPalette.surfaceSecondary : .clear
    }

    private func iconColor(_ resource: NativeWorkspaceResourceNode) -> Color {
        switch resource.kind {
        case .folder:
            return appPalette.textSecondary
        case .article:
            return selectedResourceIDs.contains(resource.id) ? appPalette.deepBlue : appPalette.textPrimary
        case .attachment:
            return .secondary
        }
    }

    private func sidebarIcon(for resource: NativeWorkspaceResourceNode) -> String {
        switch resource.kind {
        case .folder: return "folder"
        case .article: return "doc"
        case .attachment: return resource.systemImage
        }
    }
}

private struct NativeWorkspaceResourceDragPayload: Codable {
    static let type = UTType(exportedAs: "com.leonbook.workspace-resources", conformingTo: .data)
    let origin: NativeArticleLibraryLocation
    let ids: [String]

    var provider: NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.type.identifier, visibility: .ownProcess) { completion in
            do { completion(try JSONEncoder().encode(self), nil) }
            catch { completion(nil, error) }
            return nil
        }
        return provider
    }
}
