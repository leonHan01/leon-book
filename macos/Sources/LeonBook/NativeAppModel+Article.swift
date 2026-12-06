import AppKit
import Foundation
import LeonBookPublishingModule

extension NativeAppModel {
    @discardableResult
    func applyArticlePageTemplate(_ template: NativeArticlePageTemplate) -> Bool {
        guard editor.isNew else {
            errorMessage = NativeLocalization.text("整页模板只能应用到尚未保存的新页面。")
            return false
        }
        if isEditorDirty {
            let alert = NSAlert()
            alert.messageText = NativeLocalization.text("应用“\(template.name)”模板？")
            alert.informativeText = NativeLocalization.text("当前新页面已有内容。模板会替换标题、正文、分类、标签和属性，并移除尚未保存的附件。")
            alert.addButton(withTitle: NativeLocalization.text("应用模板"))
            alert.addButton(withTitle: NativeLocalization.text("取消"))
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }

        let bannerMedia = editor.banner.map {
            NativeMedia(kind: "image", name: $0.name, size: $0.size, url: $0.url)
        }
        discardUnreferencedMedia(editor.media + (bannerMedia.map { [$0] } ?? []) + pendingEditorMediaCleanup)
        pendingEditorMediaCleanup = []
        template.apply(to: &editor)
        editorBodySelection = NSRange(location: 0, length: 0)
        editorAutosaveStatus = NativeLocalization.text("已应用页面模板“\(template.name)”")
        errorMessage = nil
        return true
    }

    func newArticle(inBoardGroup label: String, field: NativeArticleGroupField) {
        let previousRecoveryID = editor.recoveryID
        newArticle()
        guard editor.recoveryID != previousRecoveryID else { return }
        if NativeArticleDraftPrefill.applyBoardGroup(label: label, field: field, to: &editor) {
            editorAutosaveStatus = NativeLocalization.text("已按“\(label)”预填新页面")
        }
    }

    func newArticle(onCalendarDate value: String, propertyKey: String?) {
        let previousRecoveryID = editor.recoveryID
        newArticle()
        guard editor.recoveryID != previousRecoveryID else { return }
        if NativeArticleDraftPrefill.applyCalendarDate(value, propertyKey: propertyKey, to: &editor) {
            editorAutosaveStatus = NativeLocalization.text("已预填日期 \(value)")
        }
    }

    func schedulePostSaveArticleRefresh(_ saved: NativeArticle, resourcesChanged: Bool) {
        articlePostSaveTask?.cancel()
        let workspace = workspaceGeneration
        articlePostSaveTask = Task { [weak self] in
            guard let self else { return }

            var summaries = self.articles
            let summary = saved.summary
            if let index = summaries.firstIndex(where: { $0.slug == summary.slug }) {
                summaries[index] = summary
            } else {
                summaries.append(summary)
            }
            summaries.sort {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.slug < $1.slug
            }
            await self.replaceArticleSummaries(summaries)
            guard !Task.isCancelled, workspace == self.workspaceGeneration else { return }

            if !self.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.updateArticleListSearch(self.searchText, debounce: false)
            }
            do {
                if resourcesChanged {
                    try await self.reloadWorkspaceResources()
                }
                guard !Task.isCancelled,
                      workspace == self.workspaceGeneration,
                      self.selectedSlug == saved.slug else { return }
                try await self.refreshActivity()
            } catch {
                guard !Task.isCancelled, workspace == self.workspaceGeneration else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func toggleArticleTask(article: NativeArticle, lineIndex: Int, completed: Bool) {
        let loadingID = loadingOperations.begin(.articleEdit)
        let workspace = workspaceGeneration
        Task {
            defer { loadingOperations.end(loadingID) }
            do {
                let updated = try await store.toggleArticleTask(
                    slug: article.slug,
                    expectedUpdatedAt: article.updatedAt,
                    lineIndex: lineIndex,
                    completed: completed
                )
                guard workspace == workspaceGeneration else { return }
                if let current = selectedArticle, current.slug == updated.slug,
                   current.updatedAt == article.updatedAt {
                    selectedArticle = updated
                }
                var summaries = articles
                if let index = summaries.firstIndex(where: { $0.slug == updated.slug }) {
                    summaries[index] = updated.summary
                    summaries.sort {
                        $0.updatedAt == $1.updatedAt ? $0.slug < $1.slug : $0.updatedAt > $1.updatedAt
                    }
                    await replaceArticleSummaries(summaries)
                }
                guard workspace == workspaceGeneration else { return }
                if isKnowledgeGraphModuleEnabled {
                    let updatedSummary = updated.summary
                    var nodes: [NativeArticleSummary] = articleGraph.nodes.map { node in
                        node.slug == updated.slug ? updatedSummary : node
                    }
                    nodes.sort { left, right in
                        if left.updatedAt != right.updatedAt { return left.updatedAt > right.updatedAt }
                        return left.slug < right.slug
                    }
                    articleGraph = NativeArticleGraph(nodes: nodes, edges: articleGraph.edges)
                }
                scheduleBackup()
                errorMessage = nil
            } catch {
                guard workspace == workspaceGeneration else { return }
                errorMessage = NativeLocalization.text("更新任务失败：\(error.localizedDescription)")
            }
        }
    }

    @MainActor
    func transferEditorBlocks(
        _ markdownBlocks: [String],
        sourceBodyAfter: String?,
        toArticleSlug targetSlug: String,
        operation: EditorBlockTransferOperation
    ) async -> EditorBlockTransferReceipt? {
        guard !markdownBlocks.isEmpty, !isMarkdownSourceReadOnly else { return nil }
        let loadingID = loadingOperations.begin(.articleEdit)
        defer { loadingOperations.end(loadingID) }
        do {
            let targetBefore = try await store.getArticle(slug: targetSlug)
            var sourceBefore: NativeArticle?
            var updates: [NativeArticleBodyUpdate] = []
            if let sourceBodyAfter {
                guard !editor.slug.isEmpty, let expectedUpdatedAt = editor.updatedAt else { return nil }
                let source = try await store.getArticle(slug: editor.slug)
                guard source.updatedAt == expectedUpdatedAt else { throw NativeStoreError.conflict }
                if source.body != sourceBodyAfter {
                    sourceBefore = source
                    updates.append(NativeArticleBodyUpdate(
                        slug: source.slug,
                        body: sourceBodyAfter,
                        expectedUpdatedAt: expectedUpdatedAt
                    ))
                }
            }
            updates.append(NativeArticleBodyUpdate(
                slug: targetBefore.slug,
                body: NativeBlockEditorDocument.appending(markdownBlocks, to: targetBefore.body),
                expectedUpdatedAt: targetBefore.updatedAt
            ))
            let saved = try await store.updateArticleBodiesAtomically(updates)
            let sourceAfter = sourceBefore.flatMap { source in
                saved.first(where: { $0.slug == source.slug })
            }
            guard let targetAfter = saved.first(where: { $0.slug == targetBefore.slug }) else {
                throw NativeStoreError.notFound
            }
            await applyBlockTransferArticles(saved, sourceArticle: sourceAfter)
            scheduleBackup()
            errorMessage = nil
            return EditorBlockTransferReceipt(
                operation: operation,
                sourceBefore: sourceBefore,
                sourceAfter: sourceAfter,
                targetBefore: targetBefore,
                targetAfter: targetAfter
            )
        } catch {
            errorMessage = NativeLocalization.text("跨笔记写入块失败：\(error.localizedDescription)")
            return nil
        }
    }

    @MainActor
    func undoEditorBlockTransfer(_ receipt: EditorBlockTransferReceipt) async -> Bool {
        do {
            var updates: [NativeArticleBodyUpdate] = []
            if let sourceBefore = receipt.sourceBefore, let sourceAfter = receipt.sourceAfter {
                updates.append(NativeArticleBodyUpdate(
                    slug: sourceBefore.slug,
                    body: sourceBefore.body,
                    expectedUpdatedAt: sourceAfter.updatedAt
                ))
            }
            updates.append(NativeArticleBodyUpdate(
                slug: receipt.targetBefore.slug,
                body: receipt.targetBefore.body,
                expectedUpdatedAt: receipt.targetAfter.updatedAt
            ))
            let restored = try await store.updateArticleBodiesAtomically(updates)
            let restoredSource = receipt.sourceBefore.flatMap { source in
                restored.first(where: { $0.slug == source.slug })
            }
            await applyBlockTransferArticles(restored, sourceArticle: restoredSource)
            scheduleBackup()
            errorMessage = nil
            return true
        } catch {
            errorMessage = NativeLocalization.text("撤销跨笔记块操作失败：\(error.localizedDescription)")
            return false
        }
    }

    @MainActor
    private func applyBlockTransferArticles(
        _ updatedArticles: [NativeArticle],
        sourceArticle: NativeArticle?
    ) async {
        var summaries = articles
        for article in updatedArticles {
            if let index = summaries.firstIndex(where: { $0.slug == article.slug }) {
                summaries[index] = article.summary
            } else {
                summaries.append(article.summary)
            }
            if selectedArticle?.slug == article.slug { selectedArticle = article }
        }
        summaries.sort {
            $0.updatedAt == $1.updatedAt ? $0.slug < $1.slug : $0.updatedAt > $1.updatedAt
        }
        await replaceArticleSummaries(summaries)
        if let sourceArticle, editor.slug == sourceArticle.slug {
            editor.body = sourceArticle.body
            editor.updatedAt = sourceArticle.updatedAt
            editorOriginalArticle = sourceArticle
            editorAutosaveTask?.cancel()
            editorAutosaveStatus = NativeLocalization.text("跨笔记块操作已保存")
        }
        try? await reloadKnowledgeGraph()
        if let selectedSlug {
            selectedArticleRelations = (try? await store.articleRelations(for: selectedSlug)) ?? .empty
        }
    }

    func promptToExtractArticleSelection(_ selectedRange: NSRange) {
        guard !editor.isNew, let updatedAt = editor.updatedAt, selectedRange.length > 0 else {
            errorMessage = NativeStoreError.invalidArticleSelection.localizedDescription
            return
        }
        let source = editor.body as NSString
        guard NSMaxRange(selectedRange) <= source.length else {
            errorMessage = NativeStoreError.invalidArticleSelection.localizedDescription
            return
        }
        let selectedText = source.substring(with: selectedRange)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let suggestedTitle = selectedText.components(separatedBy: .newlines).first?
            .trimmingCharacters(in: CharacterSet(charactersIn: "# \t")) ?? ""

        let titleField = NSTextField(string: String(suggestedTitle.prefix(60)))
        titleField.placeholderString = NativeLocalization.text("新文章标题")
        let replacementPopup = NSPopUpButton()
        replacementPopup.addItems(withTitles: NativeArticleExtractionReplacement.allCases.map { NativeLocalization.string($0.label, language: NativeLocalization.currentLanguage) })
        let stack = NSStackView(views: [
            labeledRefactorControl(NativeLocalization.text("标题"), control: titleField),
            labeledRefactorControl(NativeLocalization.text("原位置"), control: replacementPopup),
        ])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: 76)

        let alert = NSAlert()
        alert.messageText = NativeLocalization.text("提取为新文章")
        alert.informativeText = NativeLocalization.text("选中文字会成为一篇新的 Markdown 文章；原位置可替换为双链或嵌入。")
        alert.addButton(withTitle: NativeLocalization.text("提取"))
        alert.addButton(withTitle: NativeLocalization.text("取消"))
        alert.accessoryView = stack
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            errorMessage = NativeLocalization.text("请输入新文章标题。")
            return
        }
        let replacement = NativeArticleExtractionReplacement.allCases[replacementPopup.indexOfSelectedItem]
        let slug = editor.slug
        let body = editor.body

        let loadingID = loadingOperations.begin(.articleEdit)
        Task {
            defer { loadingOperations.end(loadingID) }
            do {
                let result = try await store.extractArticleSelection(
                    sourceSlug: slug,
                    expectedUpdatedAt: updatedAt,
                    sourceBody: body,
                    selectedRange: selectedRange,
                    newTitle: title,
                    replacement: replacement
                )
                acceptArticleRefactor(result.primaryArticle)
                try await refreshAfterArticleRefactor(primarySlug: result.primaryArticle.slug)
                editorAutosaveStatus = NativeLocalization.text("已提取“\(title)”并保存 Markdown")
                scheduleBackup()
                errorMessage = nil
            } catch {
                errorMessage = NativeLocalization.text("提取文章失败：\(error.localizedDescription)")
            }
        }
    }

    func promptToSplitArticleByLevel2Headings() {
        guard !editor.isNew, let updatedAt = editor.updatedAt else { return }
        let split = ArticleKnowledgeComposer.level2Sections(in: editor.body)
        guard !split.sections.isEmpty else {
            errorMessage = NativeStoreError.noLevel2Sections.localizedDescription
            return
        }
        let replacementPopup = NSPopUpButton()
        replacementPopup.addItems(withTitles: NativeArticleExtractionReplacement.allCases.map { NativeLocalization.string($0.label, language: NativeLocalization.currentLanguage) })
        let alert = NSAlert()
        alert.messageText = NativeLocalization.text("按二级标题拆分文章？")
        alert.informativeText = NativeLocalization.text("将创建 \(split.sections.count) 篇草稿：\(split.sections.map(\.title).joined(separator: "、"))")
        alert.addButton(withTitle: NativeLocalization.text("拆分"))
        alert.addButton(withTitle: NativeLocalization.text("取消"))
        alert.accessoryView = labeledRefactorControl(NativeLocalization.text("原文保留"), control: replacementPopup)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let replacement = NativeArticleExtractionReplacement.allCases[replacementPopup.indexOfSelectedItem]
        let slug = editor.slug
        let body = editor.body

        let loadingID = loadingOperations.begin(.articleEdit)
        Task {
            defer { loadingOperations.end(loadingID) }
            do {
                let result = try await store.splitArticleByLevel2Headings(
                    sourceSlug: slug,
                    expectedUpdatedAt: updatedAt,
                    sourceBody: body,
                    replacement: replacement
                )
                acceptArticleRefactor(result.primaryArticle)
                try await refreshAfterArticleRefactor(primarySlug: result.primaryArticle.slug)
                editorAutosaveStatus = NativeLocalization.text("已拆分为 \(result.createdArticles.count) 篇 Markdown 草稿")
                scheduleBackup()
                errorMessage = nil
            } catch {
                errorMessage = NativeLocalization.text("拆分文章失败：\(error.localizedDescription)")
            }
        }
    }

    func promptToMergeEditedArticle() {
        guard !editor.isNew, let source = selectedArticle, source.slug == editor.slug else { return }
        guard !hasUnsavedEditorChanges else {
            errorMessage = NativeLocalization.text("合并前请先保存或放弃当前修改，避免丢失未保存内容。")
            return
        }
        let destinations = articles.filter { $0.slug != source.slug }
        guard !destinations.isEmpty else { throwMergeUnavailable() ; return }
        let destinationPopup = NSPopUpButton()
        destinationPopup.addItems(withTitles: destinations.map { "\($0.title)  ·  \($0.slug)" })
        let positionPopup = NSPopUpButton()
        positionPopup.addItems(withTitles: [NativeLocalization.text("追加到目标末尾"), NativeLocalization.text("插入到目标开头")])
        let stack = NSStackView(views: [
            labeledRefactorControl(NativeLocalization.text("合并到"), control: destinationPopup),
            labeledRefactorControl(NativeLocalization.text("位置"), control: positionPopup),
        ])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.frame = NSRect(x: 0, y: 0, width: 420, height: 76)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NativeLocalization.text("合并“\(source.title)”？")
        alert.informativeText = NativeLocalization.text("来源文章会移入回收站，所有指向它的双链和嵌入会批量改为目标文章。")
        alert.addButton(withTitle: NativeLocalization.text("合并并更新入链"))
        alert.addButton(withTitle: NativeLocalization.text("取消"))
        alert.buttons.first?.hasDestructiveAction = true
        alert.accessoryView = stack
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let destination = destinations[destinationPopup.indexOfSelectedItem]
        let position: NativeArticleMergePosition = positionPopup.indexOfSelectedItem == 0 ? .end : .beginning

        let loadingID = loadingOperations.begin(.articleEdit)
        Task {
            defer { loadingOperations.end(loadingID) }
            do {
                let destinationArticle = try await store.getArticle(slug: destination.slug)
                let result = try await store.mergeArticle(
                    sourceSlug: source.slug,
                    destinationSlug: destination.slug,
                    expectedSourceUpdatedAt: source.updatedAt,
                    expectedDestinationUpdatedAt: destinationArticle.updatedAt,
                    position: position
                )
                await replaceArticleSummaries(try await store.listArticles())
                try await reloadKnowledgeGraph()
                articleTabs.removeAll(where: { $0.slug == source.slug })
                recentArticleSlugs.removeAll(where: { $0 == source.slug })
                if let summary = articleSummary(for: result.primaryArticle.slug) {
                    _ = try await displayArticle(summary, disposition: .currentTab, recordsPageView: false)
                }
                scheduleBackup()
                errorMessage = nil
            } catch {
                errorMessage = NativeLocalization.text("合并文章失败：\(error.localizedDescription)")
            }
        }
    }

    private func refreshAfterArticleRefactor(primarySlug: String) async throws {
        await replaceArticleSummaries(try await store.listArticles())
        try await reloadKnowledgeGraph()
        selectedArticleRelations = try await store.articleRelations(for: primarySlug)
    }

    private func labeledRefactorControl(_ label: String, control: NSView) -> NSView {
        let caption = NSTextField(labelWithString: label)
        caption.font = .systemFont(ofSize: 12, weight: .semibold)
        let row = NSStackView(views: [caption, control])
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = 4
        control.widthAnchor.constraint(equalToConstant: 380).isActive = true
        return row
    }

    private func throwMergeUnavailable() {
        errorMessage = NativeLocalization.text("没有可作为合并目标的其他文章。")
    }

    func renameArticleProperty(from oldKey: String, to newKey: String) {
        guard !isRenamingArticleProperty, !isSaving, !isBackingUp, !isRestoringBackup else { return }
        isRenamingArticleProperty = true
        Task {
            defer { isRenamingArticleProperty = false }
            do {
                let editorProperties = try NativeArticleProperties.renaming(
                    oldKey,
                    to: newKey,
                    in: editor.properties
                )
                let changedCount = try await store.renameArticleProperty(from: oldKey, to: newKey)
                editor.properties = editorProperties
                await replaceArticleSummaries(try await store.listArticles())
                try await reloadKnowledgeGraph()
                if let slug = selectedArticle?.slug {
                    selectedArticle = try await store.getArticle(slug: slug)
                }
                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    updateArticleListSearch(searchText, debounce: false)
                }
                articlePropertyStatus = changedCount == 0
                    ? NativeLocalization.text("没有文章使用属性“\(oldKey)”")
                    : NativeLocalization.text("已在 \(changedCount) 篇文章中将“\(oldKey)”重命名为“\(newKey)”")
                if changedCount > 0 { scheduleBackup() }
                errorMessage = nil
            } catch {
                errorMessage = NativeLocalization.text("属性重命名失败：\(error.localizedDescription)")
            }
        }
    }

    func select(_ summary: NativeArticleSummary, recordsPageView: Bool = true) async throws {
        try await displayArticle(
            summary,
            disposition: .currentTab,
            recordsPageView: recordsPageView
        )
    }

    @discardableResult
    func displayArticle(
        _ summary: NativeArticleSummary,
        disposition: NativeArticleOpenDisposition,
        recordsPageView: Bool,
        persistsNavigation: Bool = true,
        showsReader: Bool = true
    ) async throws -> Bool {
        articleNavigationGeneration += 1
        let navigationGeneration = articleNavigationGeneration
        let loadingID = loadingOperations.begin(.article)
        defer { loadingOperations.end(loadingID) }
        let workspace = workspaceGeneration
        let selected: NativeArticle
        if let cached = articleSelectionCache.article(
            matching: summary,
            workspaceGeneration: workspace
        ) {
            selected = cached
        } else {
            selected = try await store.getArticle(slug: summary.slug)
        }
        guard navigationGeneration == articleNavigationGeneration,
              workspace == workspaceGeneration else { return false }
        if selectedSlug != summary.slug {
            articleRevisions = []
        }
        updateArticleTabs(for: summary.slug, disposition: disposition)
        selectedSlug = summary.slug
        selectedArticle = selected
        selectedArticleRelations = .empty
        articleComments = []
        pendingArticleCommentSelection = nil
        if showsReader {
            recordRecentArticle(summary.slug)
            section = .reader
        }
        if persistsNavigation {
            persistArticleNavigationState()
        }
        errorMessage = nil
        loadArticleAncillaryState(
            slug: summary.slug,
            navigationGeneration: navigationGeneration,
            workspaceGeneration: workspace
        )
        if recordsPageView {
            let activeStore = store
            Task { [weak self] in
                do {
                    let count = try await activeStore.incrementArticlePageViewCount(slug: summary.slug)
                    guard let self, self.workspaceGeneration == workspace else { return }
                    self.updateArticleSummaryPageViews(slug: summary.slug, pageViews: count)
                    if let current = self.selectedArticle, current.slug == summary.slug {
                        self.selectedArticle = current.withPageViews(max(current.pageViews, count))
                    }
                } catch {
                    guard let self, self.workspaceGeneration == workspace,
                          self.articleNavigationGeneration == navigationGeneration else { return }
                    self.errorMessage = error.localizedDescription
                }
            }
        }
        return true
    }

    func loadArticleAncillaryState(
        slug: String,
        navigationGeneration: Int,
        workspaceGeneration: Int
    ) {
        articleAncillaryLoadTask?.cancel()
        let activeStore = store
        articleAncillaryLoadTask = Task { [weak self] in
            guard let self else { return }
            let loadingID = self.loadingOperations.begin(.articleDetails)
            defer { self.loadingOperations.end(loadingID) }
            do {
                let comments = try await activeStore.listArticleComments(articleSlug: slug)
                guard !Task.isCancelled,
                      navigationGeneration == self.articleNavigationGeneration,
                      workspaceGeneration == self.workspaceGeneration,
                      self.selectedSlug == slug else { return }
                self.articleComments = comments

            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      navigationGeneration == self.articleNavigationGeneration,
                      workspaceGeneration == self.workspaceGeneration else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func loadArticleRelations(for article: NativeArticle) async {
        let activeStore = store
        let generation = workspaceGeneration
        let navigation = articleNavigationGeneration
        do {
            let relations = try await activeStore.articleRelations(for: article.slug)
            guard !Task.isCancelled, generation == workspaceGeneration,
                  store === activeStore,
                  navigation == articleNavigationGeneration,
                  selectedArticle?.slug == article.slug,
                  selectedArticle?.updatedAt == article.updatedAt else { return }
            selectedArticleRelations = relations
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == workspaceGeneration, store === activeStore,
                  navigation == articleNavigationGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func selectSlug(_ slug: String?) {
        guard let slug, let summary = articleSummary(for: slug) else { return }
        let opensNewTab = NSEvent.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .contains(.command)
        Task {
            do {
                try await displayArticle(
                    summary,
                    disposition: opensNewTab ? .newTab : .currentTab,
                    recordsPageView: true
                )
            }
            catch { errorMessage = error.localizedDescription }
        }
    }

    func showAllArticles() {
        selectedArticleFolderPath = nil
        clearArticleFilters()
        section = .articles
    }

    func showArticleFolder(_ path: String) {
        selectedArticleFolderPath = path
        clearArticleFilters()
        section = .articles
    }

    func promptToMoveArticleSource(_ summary: NativeArticleSummary) {
        guard !isSaving, !isBackingUp, !isRestoringBackup else { return }
        if let resourceID = workspaceResourceID(articleSlug: summary.slug),
           let resource = workspaceResource(id: resourceID) {
            promptToMoveWorkspaceResources([resource])
            return
        }
        let workspace = workspaceGeneration
        Task {
            do {
                try await reloadWorkspaceResources()
                guard workspace == workspaceGeneration else { return }
                guard let resourceID = workspaceResourceID(articleSlug: summary.slug),
                      let resource = workspaceResource(id: resourceID) else {
                    errorMessage = NativeLocalization.text("无法在文件资源树中定位这篇文章。请刷新后重试。")
                    return
                }
                promptToMoveWorkspaceResources([resource])
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
