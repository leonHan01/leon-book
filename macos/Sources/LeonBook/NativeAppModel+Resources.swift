import AppKit
import Foundation

extension NativeAppModel {
    var articleLibraryLocation: NativeArticleLibraryLocation {
        NativeArticleLibraryLocation(workspace: store.rootURL.path, sourceDirectory: markdownSourceDirectoryPath)
    }

    func acceptsArticleDrop(from origin: NativeArticleLibraryLocation) -> Bool {
        guard !isMarkdownSourceReadOnly else { return false }
        guard origin == articleLibraryLocation else {
            errorMessage = NativeLocalization.text("请在项目所属的文章目录内移动。")
            return false
        }
        return true
    }

    var needsWorkspaceResourceRefresh: Bool {
        section.showsArticleDirectory || loadedAncillaryDomains.contains(.articleDirectory)
            || ancillaryDomainTasks[.articleDirectory] != nil
    }

    func reloadWorkspaceResources() async throws {
        try Task.checkCancellation()
        let workspace = workspaceGeneration
        let activeStore = store
        workspaceResourceLoadGeneration += 1
        let request = workspaceResourceLoadGeneration
        func isCurrent() -> Bool {
            !Task.isCancelled && workspace == workspaceGeneration && activeStore === store
                && request == workspaceResourceLoadGeneration
        }
        let loadingID = loadingOperations.begin(.resources)
        defer { loadingOperations.end(loadingID) }
        do {
            let resources = try await activeStore.listWorkspaceResources()
            guard isCurrent() else { return }
            workspaceResources = resources
            loadedAncillaryDomains.insert(.articleDirectory)
        } catch {
            guard isCurrent() else { return }
            throw error
        }
    }

    var workspaceResourceIndex: NativeWorkspaceResourceIndex {
        if let cachedWorkspaceResourceIndex { return cachedWorkspaceResourceIndex }
        let index = NativeWorkspaceResourceIndex(roots: workspaceResources)
        cachedWorkspaceResourceIndex = index
        return index
    }

    var workspaceResourceItems: [NativeWorkspaceResourceNode] {
        workspaceResourceIndex.items
    }

    var workspaceArticleDirectory: [NativeWorkspaceResourceNode] {
        workspaceResourceIndex.articleDirectory
    }

    var workspaceFolderPaths: [String] {
        workspaceResourceIndex.folderPaths
    }

    var articleCreationFolderPaths: [String] {
        let pending = pendingNewArticleFolderPath.map { [$0] } ?? []
        return Array(Set(workspaceFolderPaths + pending + [NativeArticleDirectoryPolicy.defaultFolderPath]))
            .filter { (try? NativeArticleDirectoryPolicy.validatedFolderPath($0)) != nil }
            .sorted()
    }

    func workspaceResource(id: String) -> NativeWorkspaceResourceNode? {
        workspaceResourceIndex.resource(id: id)
    }

    func workspaceResources(ids: Set<String>) -> [NativeWorkspaceResourceNode] {
        guard !ids.isEmpty else { return [] }
        return workspaceResourceIndex.resources(ids: ids)
    }

    func workspaceResourceID(articleSlug: String) -> String? {
        workspaceResourceIndex.resourceID(articleSlug: articleSlug)
    }

    func workspaceResourceAncestorIDs(resourceID: String) -> [String] {
        workspaceResourceIndex.ancestorIDs(resourceID: resourceID)
    }

    func promptToCreateWorkspaceFolder(parentPath: String) {
        guard !isMarkdownSourceReadOnly else {
            errorMessage = NativeStoreError.readOnlyArticleSource.localizedDescription
            return
        }
        guard NativeArticleDirectoryPolicy.depth(of: parentPath) < NativeArticleDirectoryPolicy.maximumDepth else {
            errorMessage = NativeLocalization.text("目录最多支持 5 级。")
            return
        }
        let field = NSTextField()
        field.placeholderString = NativeLocalization.text("文件夹名称")
        field.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
        let alert = NSAlert()
        alert.messageText = parentPath.isEmpty ? NativeLocalization.text("新建文件夹") : NativeLocalization.text("在“\(parentPath)”中新建文件夹")
        alert.addButton(withTitle: NativeLocalization.text("新建"))
        alert.addButton(withTitle: NativeLocalization.text("取消"))
        alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard !name.contains("/"), !name.contains("\\") else {
            errorMessage = NativeLocalization.text("文件夹名称不能包含路径分隔符。")
            return
        }
        let destination = joinedWorkspacePath(parentPath, name)
        let activeStore = store, generation = workspaceGeneration
        let loadingID = loadingOperations.begin(.resources)
        Task {
            defer { loadingOperations.end(loadingID) }
            do {
                guard generation == workspaceGeneration else { return }
                try await activeStore.createWorkspaceFolder(relativePath: destination)
                guard generation == workspaceGeneration else { return }
                try await reloadWorkspaceResources()
                guard generation == workspaceGeneration else { return }
                scheduleBackup()
                errorMessage = nil
            } catch {
                guard generation == workspaceGeneration else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func promptToRenameWorkspaceResource(_ resource: NativeWorkspaceResourceNode) {
        guard resource.canMutateSource, let sourcePath = resource.sourceRelativePath else { return }
        guard !isMarkdownSourceReadOnly else {
            errorMessage = NativeStoreError.readOnlyArticleSource.localizedDescription
            return
        }
        let field = NSTextField(string: resource.name)
        field.placeholderString = resource.kind == .folder ? NativeLocalization.text("文件夹名称") : NativeLocalization.text("文件名")
        field.frame = NSRect(x: 0, y: 0, width: 360, height: 24)
        let alert = NSAlert()
        alert.messageText = resource.kind == .folder ? NativeLocalization.text("重命名文件夹") : NativeLocalization.text("重命名文件")
        alert.informativeText = resource.kind == .article
            ? NativeLocalization.text("只修改 Markdown 文件名；文章标题与稳定 slug 保持不变，路径双链会自动更新。")
            : NativeLocalization.text("输入新名称，不需要填写完整路径。")
        alert.addButton(withTitle: NativeLocalization.text("重命名"))
        alert.addButton(withTitle: NativeLocalization.text("取消"))
        alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var nextName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nextName.isEmpty else { return }
        guard !nextName.contains("/"), !nextName.contains("\\") else {
            errorMessage = NativeLocalization.text("名称不能包含路径分隔符；如需移动，请使用“移动…”。")
            return
        }
        let sourceExtension = URL(fileURLWithPath: sourcePath).pathExtension
        if resource.kind == .article,
           URL(fileURLWithPath: nextName).pathExtension.caseInsensitiveCompare(sourceExtension) != .orderedSame {
            nextName += ".\(sourceExtension)"
        }
        let parentPath = sourcePath.split(separator: "/").dropLast().joined(separator: "/")
        let destination = joinedWorkspacePath(parentPath, nextName)
        performWorkspaceResourceMoves([
            NativeWorkspaceResourceMove(
                sourceRelativePath: sourcePath,
                destinationRelativePath: destination
            ),
        ])
    }

    func promptToMoveWorkspaceResources(_ resources: [NativeWorkspaceResourceNode]) {
        let eligible = topLevelMutableWorkspaceResources(resources)
        guard !eligible.isEmpty else {
            errorMessage = NativeLocalization.text("所选项目没有可移动的 Markdown 源文件。应用管理的媒体会继续跟随所属文章。")
            return
        }
        guard !isMarkdownSourceReadOnly else {
            errorMessage = NativeStoreError.readOnlyArticleSource.localizedDescription
            return
        }

        let excludedFolders = eligible.compactMap {
            $0.kind == .folder ? $0.sourceRelativePath : nil
        }
        let canMoveToRoot = !eligible.contains { $0.kind == .article }
        let candidates = (canMoveToRoot ? [""] : []) + articleCreationFolderPaths.filter { candidate in
            !excludedFolders.contains(where: {
                candidate == $0 || candidate.hasPrefix($0 + "/")
            })
        }
        guard !candidates.isEmpty else { return }
        let popup = NSPopUpButton()
        popup.addItems(withTitles: candidates.map { $0.isEmpty ? "资料库根目录" : $0 })
        popup.frame = NSRect(x: 0, y: 0, width: 380, height: 26)
        let alert = NSAlert()
        alert.messageText = eligible.count == 1 ? NativeLocalization.text("移动“\(eligible[0].name)”") : NativeLocalization.text("移动 \(eligible.count) 个项目")
        alert.informativeText = NativeLocalization.text("选择目标文件夹；文件名、文章 slug、评论和版本历史保持不变。")
        alert.addButton(withTitle: NativeLocalization.text("移动"))
        alert.addButton(withTitle: NativeLocalization.text("取消"))
        alert.accessoryView = popup
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        moveWorkspaceResources(eligible, toFolder: candidates[popup.indexOfSelectedItem])
    }

    func moveWorkspaceResources(
        _ resources: [NativeWorkspaceResourceNode],
        toFolder folderPath: String
    ) {
        let eligible = topLevelMutableWorkspaceResources(resources)
        let moves = eligible.compactMap { resource -> NativeWorkspaceResourceMove? in
            guard let sourcePath = resource.sourceRelativePath else { return nil }
            let filename = sourcePath.split(separator: "/").last.map(String.init) ?? resource.name
            return NativeWorkspaceResourceMove(
                sourceRelativePath: sourcePath,
                destinationRelativePath: joinedWorkspacePath(folderPath, filename)
            )
        }
        performWorkspaceResourceMoves(moves)
    }

    func promptToTrashWorkspaceResources(_ resources: [NativeWorkspaceResourceNode]) {
        let eligible = topLevelMutableWorkspaceResources(resources)
        guard !eligible.isEmpty else { return }
        guard !isMarkdownSourceReadOnly else {
            errorMessage = NativeStoreError.readOnlyArticleSource.localizedDescription
            return
        }
        let articleCount = eligible.reduce(0) { $0 + $1.articleCount }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = eligible.count == 1
            ? NativeLocalization.text("将“\(eligible[0].name)”移到废纸篓？")
            : NativeLocalization.text("将 \(eligible.count) 个项目移到废纸篓？")
        alert.informativeText = articleCount > 0
            ? NativeLocalization.text("其中包含 \(articleCount) 篇文章。文章会同时进入 LeonBook 回收站；普通附件和文件夹可从 macOS 废纸篓恢复。")
            : NativeLocalization.text("普通附件和文件夹可从 macOS 废纸篓恢复。")
        alert.addButton(withTitle: NativeLocalization.text("移到废纸篓"))
        alert.addButton(withTitle: NativeLocalization.text("取消"))
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let activeStore = store, generation = workspaceGeneration
        let loadingID = loadingOperations.begin(.resources)
        Task {
            defer { loadingOperations.end(loadingID) }
            do {
                guard generation == workspaceGeneration else { return }
                _ = try await activeStore.trashWorkspaceSourceItems(
                    relativePaths: eligible.compactMap(\.sourceRelativePath)
                )
                guard generation == workspaceGeneration else { return }
                try await reloadAfterArticleLibraryMutation(
                    refreshesTrash: true,
                    refreshesSelectedArticle: true
                )
                guard generation == workspaceGeneration else { return }
                reconcileArticleNavigationAfterWorkspaceMutation()
                scheduleBackup()
                errorMessage = nil
            } catch {
                guard generation == workspaceGeneration else { return }
                errorMessage = error.localizedDescription
                try? await reloadWorkspaceResources()
            }
        }
    }

    func openWorkspaceAttachment(_ resource: NativeWorkspaceResourceNode) {
        guard resource.kind == .attachment, !resource.absolutePath.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: resource.absolutePath))
    }

    func revealWorkspaceResourceInFinder(_ resource: NativeWorkspaceResourceNode) {
        guard !resource.absolutePath.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: resource.absolutePath)])
    }

    private func performWorkspaceResourceMoves(_ moves: [NativeWorkspaceResourceMove]) {
        guard !moves.isEmpty else { return }
        let activeStore = store, generation = workspaceGeneration
        let loadingID = loadingOperations.begin(.resources)
        Task {
            defer { loadingOperations.end(loadingID) }
            do {
                guard generation == workspaceGeneration else { return }
                _ = try await activeStore.moveWorkspaceSourceItems(moves)
                guard generation == workspaceGeneration else { return }
                try await reloadAfterArticleLibraryMutation(
                    refreshesSelectedArticle: true
                )
                guard generation == workspaceGeneration else { return }
                selectedArticleFolderPath = retargetedWorkspaceFolderPath(selectedArticleFolderPath, after: moves)
                pendingNewArticleFolderPath = retargetedWorkspaceFolderPath(pendingNewArticleFolderPath, after: moves)
                reconcileArticleNavigationAfterWorkspaceMutation()
                scheduleBackup()
                errorMessage = nil
            } catch {
                guard generation == workspaceGeneration else { return }
                errorMessage = error.localizedDescription
                try? await reloadWorkspaceResources()
            }
        }
    }

    private func reconcileArticleNavigationAfterWorkspaceMutation() {
        let liveSlugs = Set(articles.map(\.slug))
        if let selectedArticleFolderPath,
           !workspaceFolderPaths.contains(selectedArticleFolderPath) {
            self.selectedArticleFolderPath = nil
        }
        if let pendingNewArticleFolderPath,
           !workspaceFolderPaths.contains(pendingNewArticleFolderPath) {
            self.pendingNewArticleFolderPath = NativeArticleDirectoryPolicy.defaultFolderPath
            if editor.isNew { editorAutosaveStatus = NativeLocalization.text("目标目录已移除，将在“未分类”目录保存") }
        }
        articleTabs.removeAll(where: { !liveSlugs.contains($0.slug) })
        recentArticleSlugs.removeAll(where: { !liveSlugs.contains($0) })
        if let selectedSlug, !liveSlugs.contains(selectedSlug) {
            self.selectedSlug = nil
            selectedArticle = nil
            selectedArticleRelations = .empty
            articleComments = []
            pendingArticleCommentSelection = nil
            activeArticleTabID = articleTabs.first?.id
            if section == .reader { section = .articles }
        }
        persistArticleNavigationState()
    }

    private func retargetedWorkspaceFolderPath(
        _ folderPath: String?,
        after moves: [NativeWorkspaceResourceMove]
    ) -> String? {
        guard let folderPath else { return nil }
        for move in moves.sorted(by: {
            $0.sourceRelativePath.count > $1.sourceRelativePath.count
        }) {
            let source = move.sourceRelativePath
            guard folderPath == source || folderPath.hasPrefix(source + "/") else { continue }
            let suffix = String(folderPath.dropFirst(source.count))
            return move.destinationRelativePath + suffix
        }
        return folderPath
    }

    private func topLevelMutableWorkspaceResources(
        _ resources: [NativeWorkspaceResourceNode]
    ) -> [NativeWorkspaceResourceNode] {
        let mutable: [String: NativeWorkspaceResourceNode] = Dictionary(
            uniqueKeysWithValues: resources.compactMap { resource -> (String, NativeWorkspaceResourceNode)? in
            guard resource.canMutateSource, let path = resource.sourceRelativePath else { return nil }
            return (path, resource)
            }
        )
        let paths = mutable.keys.sorted {
            let leftDepth = $0.split(separator: "/").count
            let rightDepth = $1.split(separator: "/").count
            if leftDepth != rightDepth { return leftDepth < rightDepth }
            return $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        var selected: [NativeWorkspaceResourceNode] = []
        for path in paths where !selected.contains(where: {
            guard let parent = $0.sourceRelativePath else { return false }
            return path.hasPrefix(parent + "/")
        }) {
            if let resource = mutable[path] { selected.append(resource) }
        }
        return selected
    }

    private func joinedWorkspacePath(_ folder: String, _ name: String) -> String {
        let folder = folder.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return folder.isEmpty ? name : "\(folder)/\(name)"
    }
}
