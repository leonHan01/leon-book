import Foundation

@MainActor
enum NativeWorkspaceWindows {
    private static let models = NSHashTable<NativeAppModel>.weakObjects()

    static func register(_ model: NativeAppModel) { models.add(model) }

    static func setPrivacyMode(_ enabled: Bool, using privacy: NativeContentPrivacy) {
        privacy.setEnabled(enabled)
        for model in models.allObjects where model.contentPrivacy === privacy {
            model.applyPrivacyMode(enabled)
        }
    }

    static func reloadAfterContentPrivacyChange(
        in root: URL,
        excluding initiator: NativeAppModel,
        articleSlugs: Set<String> = [],
        momentIDs: Set<String> = [],
        questionIDs: Set<String> = []
    ) {
        for model in models.allObjects where model !== initiator && model.store.rootURL == root
            && model.storageReady && !model.isRestoringBackup {
            if model.privacyModeEnabled {
                model.invalidateContentPreviews()
            } else {
                model.concealPrivateContent(articleSlugs: articleSlugs, momentIDs: momentIDs, questionIDs: questionIDs)
            }
            model.schedulePrivacyReload()
        }
    }

    static func matching(_ root: URL) -> [NativeAppModel] {
        let path = root.standardizedFileURL.resolvingSymlinksInPath().path
        return models.allObjects.filter {
            URL(fileURLWithPath: $0.dataRootDirectoryPath)
                .standardizedFileURL.resolvingSymlinksInPath().path == path
        }
    }

    static func reloadTodos(in root: URL, excluding initiator: NativeAppModel) {
        for model in models.allObjects where model !== initiator && model.store.rootURL.standardizedFileURL == root.standardizedFileURL && model.storageReady && !model.isRestoringBackup {
            Task { [weak model] in
                do { try await model?.reloadTodos() }
                catch { model?.errorMessage = error.localizedDescription }
            }
        }
    }

    static func reloadDashboards(in root: URL, excluding initiator: NativeAppModel) {
        for model in models.allObjects where model !== initiator && model.store.rootURL.standardizedFileURL == root.standardizedFileURL && model.storageReady && !model.isRestoringBackup {
            Task { [weak model] in await model?.reloadDashboard() }
        }
    }

    static func reloadAfterAutomation(in workspace: URL, dataRoot: URL, change: AutomationChange) {
        for model in matching(dataRoot) where model.store.rootURL.standardizedFileURL.resolvingSymlinksInPath() == workspace.standardizedFileURL.resolvingSymlinksInPath() && model.storageReady && !model.isRestoringBackup {
            model.enqueueAutomationChange(change)
        }
    }

    static func automationCommand(_ request: AutomationRequest, root: URL) throws -> AutomationValue {
        let p = AutomationParameters(values: request.params ?? [:])
        let windowID: String? = try p.optional("windowID")
        let candidates = matching(root).filter {
            $0.storageReady && !$0.isRestoringBackup && $0.navigationScopeID != "settings"
                && (request.userID == nil || $0.currentUser.id == request.userID)
                && (windowID == nil || $0.navigationScopeID == windowID)
        }
        guard !candidates.isEmpty else { throw AutomationFailure("app_unavailable", "No matching app window is ready. Open the app or use a content operation.") }
        if request.method == "app.commands" {
            return .array(candidates.map { model in
                .object([
                    "windowID": model.navigationScopeID.map(AutomationValue.string) ?? .null,
                    "userID": .string(model.currentUser.id),
                    "commands": .array(model.commandRegistry.definitions.map {
                        .object(["id": .string($0.id.rawValue), "title": .string($0.title), "description": .string($0.detail), "available": .bool(model.canExecuteCommand($0.id))])
                    }),
                ])
            })
        }
        guard candidates.count == 1 else { throw AutomationFailure("ambiguous_window", "Multiple windows match; supply windowID from app.commands.") }
        let model = candidates[0], command = NativeCommandID(rawValue: try p.required("command"))
        guard model.commandRegistry.definition(for: command) != nil else { throw AutomationFailure("method_not_found", "Unknown or disabled app command") }
        guard model.canExecuteCommand(command) else { throw AutomationFailure("busy", "Command is unavailable in this window's current state") }
        model.executeCommand(.init(id: command, arguments: try p.optional("arguments") ?? [:]))
        return .object(["accepted": .bool(true), "command": .string(command.rawValue)])
    }

    static func pauseForRestore(in root: URL, initiatedBy initiator: NativeAppModel) throws -> [NativeAppModel] {
        let affected = matching(root)
        guard affected.allSatisfy({ model in
            !model.isSaving && !model.isEditorAutosaving && !model.isSavingArticleComment
                && !model.isSavingMomentComment
                && !model.isPublishingMoment && !model.isPublishingQuestion
                && !model.isPublishingQuestionAnswer && !model.isUploadingMedia
                && !model.isSavingTodo && !model.isSavingDashboard
                && !model.isImportingObsidianVault && !model.isSwitchingWorkspace
                && !model.isBackingUp && !model.isLoading
                && (model === initiator || !model.isRestoringBackup)
        }) else {
            throw NativeStoreError.fileSystem(NativeLocalization.text("其他窗口仍在处理资料库操作，请完成后再恢复。"))
        }
        for model in affected { model.pauseForWorkspaceRestore() }
        return affected
    }
}

extension NativeAppModel {
    func enqueueAutomationChange(_ change: AutomationChange) {
        pendingAutomationChanges.insert(change)
        guard automationRefreshTask == nil else { return }
        let activeStore = store
        automationRefreshTask = Task { [weak self] in
            // Coalesce bursts, including new notifications arriving during a refresh.
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard let self, self.store === activeStore else { return }
                let changes = self.pendingAutomationChanges
                self.pendingAutomationChanges.removeAll()
                do { try await self.refreshAutomationChanges(changes) }
                catch is CancellationError { }
                catch { self.errorMessage = error.localizedDescription }
                guard !Task.isCancelled, self.store === activeStore else { return }
                self.scheduleBackup()
                if self.pendingAutomationChanges.isEmpty {
                    self.automationRefreshTask = nil
                    return
                }
            }
        }
    }

    private func refreshAutomationChanges(_ changes: Set<AutomationChange>) async throws {
        if changes.contains(.workspace) {
            // Broad operations (moves, trash, imports) already reconciled their sources.
            _ = try await reconcileContentPrivacy()
            try Task.checkCancellation()
            try await reloadIndexedState()
            return
        }
        if changes.contains(.todos) { try await reloadTodos() }
        try Task.checkCancellation()
        if changes.contains(.bookmarks) {
            let items = try await store.listBookmarks()
            try Task.checkCancellation()
            bookmarks = items
        }
        let slugs = changes.compactMap { change -> String? in
            if case .article(let slug) = change { return slug }
            return nil
        }
        if let slug = selectedSlug, changes.contains(.articleComments(slug)), !slugs.contains(slug) {
            loadArticleAncillaryState(slug: slug, navigationGeneration: articleNavigationGeneration,
                                      workspaceGeneration: workspaceGeneration)
        }
        if changes.contains(.resources), slugs.isEmpty, needsWorkspaceResourceRefresh {
            try await reloadWorkspaceResources()
        }
        try Task.checkCancellation()
        if !slugs.isEmpty {
            try await reloadAfterMarkdownSourceChanges(NativeMarkdownSyncResult(
                updatedCount: slugs.count, affectedArticleSlugs: slugs
            ))
        } else if changes.contains(.moments) || changes.contains(.questions) {
            if try await reconcileContentPrivacy() { schedulePrivacyReload() }
        } else if !changes.contains(.resources) {
            return
        }
        try Task.checkCancellation()
        if changes.contains(.moments) { try await reloadMomentFeed(refreshesFacets: true) }
        try Task.checkCancellation()
        if changes.contains(.questions) { try await reloadQuestionList() }
        try Task.checkCancellation()
        try await refreshActivity()
    }

    func pauseForWorkspaceRestore() {
        isRestoringBackup = true
        isBackingUp = true
        isLoading = true
        storageReady = false
        workspaceGeneration += 1
        todoLoadGeneration += 1
        todoSession = NativeTodoSession()
        articleNavigationGeneration += 1
        stopMarkdownSourceMonitor()
        editorAutosaveTask?.cancel()
        editorRecoveryTask?.cancel()
        trashCleanupTask?.cancel()
        trashCleanupTask = nil
        articleAncillaryLoadTask?.cancel()
        articlePostSaveTask?.cancel()
        articleNavigationPersistenceTask?.cancel()
        compatibilityExportTask?.cancel()
        articleListSearchTask?.cancel()
        globalSearchTask?.cancel()
        momentSearchTask?.cancel()
        questionSearchTask?.cancel()
        knowledgeGraphTask?.cancel()
        obsidianScanTask?.cancel()
        backupOverviewTask?.cancel()
        automationRetryTask?.cancel()
    }

    func preserveEditorBeforeRestore() async throws {
        guard hasUnsavedEditorChanges else { return }
        _ = try await store.saveArticleAutosave(
            draftKey: editor.recoveryID,
            articleSlug: editor.slug.isEmpty ? nil : editor.slug,
            snapshot: currentArticleHistorySnapshot
        )
    }

    func refreshMarkdownWorkspaceConfiguration() async {
        guard storageReady, !isRestoringBackup else { return }
        do {
            let state = try await store.markdownWorkspaceSourceState()
            let directory = try await store.markdownSourceDirectoryURL()
            let changed = activeMarkdownWorkspaceMode != state.mode || markdownSourceDirectoryPath != directory.path
            guard changed else { return }
            activeMarkdownWorkspaceMode = state.mode
            selectedMarkdownWorkspaceMode = state.mode
            markdownSourceDirectoryPath = directory.path
            startMarkdownSourceMonitor()
            try await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
