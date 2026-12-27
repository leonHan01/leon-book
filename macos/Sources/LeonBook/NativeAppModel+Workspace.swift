import Foundation

extension NativeAppModel {
    public func reload() async throws {
        let loadingID = loadingOperations.begin(.refresh)
        defer { loadingOperations.end(loadingID) }
        let syncResult = try await store.refreshMarkdownSources()
        try await reconcileContentPrivacy()
        try await reloadIndexedState()
        if !syncResult.warnings.isEmpty {
            errorMessage = syncResult.warnings.joined(separator: "\n")
        }
    }

    func reloadIndexedState() async throws {
        let generation = workspaceGeneration
        let navigationRequest = articleNavigationGeneration
        try await reloadArticleLibraryState()
        guard generation == workspaceGeneration else { return }
        try await reloadWorkspaceAncillaryState(generation: generation)
        if generation == workspaceGeneration, navigationRequest == articleNavigationGeneration, !isEditorDirty,
           let selectedSlug,
           let selected = articleSummary(for: selectedSlug) {
            try await displayArticle(
                selected,
                disposition: .refreshActiveTab,
                recordsPageView: false,
                showsReader: false
            )
        }
    }

    func reloadArticleLibraryState() async throws {
        let generation = workspaceGeneration
        try await reloadArticleLibraryMetadata()
        guard !Task.isCancelled, generation == workspaceGeneration else { return }
        async let resources: Void = reloadWorkspaceResources()
        async let graph: Void = reloadKnowledgeGraph()
        _ = try await (resources, graph)
    }

    private func reloadArticleLibraryMetadata() async throws {
        let generation = workspaceGeneration
        let activeStore = store
        let summaries = try await activeStore.listArticles()
        guard !Task.isCancelled, generation == workspaceGeneration, store === activeStore else { return }
        async let bookmarkLoad = activeStore.listBookmarks()
        await replaceArticleSummaries(summaries)
        let loadedBookmarks = try await bookmarkLoad
        guard !Task.isCancelled, generation == workspaceGeneration, store === activeStore else { return }
        bookmarks = loadedBookmarks
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updateArticleListSearch(searchText, debounce: false)
        }
    }

    func reloadAfterArticleLibraryMutation(
        refreshesTrash: Bool = false,
        refreshesActivity: Bool = false,
        refreshesSelectedArticle: Bool = false
    ) async throws {
        let generation = workspaceGeneration
        let navigationRequest = articleNavigationGeneration
        try await reloadArticleLibraryState()
        guard !Task.isCancelled, generation == workspaceGeneration else { return }
        if refreshesTrash {
            let loadedTrash = try await store.listTrash()
            guard !Task.isCancelled, generation == workspaceGeneration else { return }
            trashItems = loadedTrash
            loadedAncillaryDomains.insert(.trash)
        }
        if refreshesActivity {
            let loadedActivity = try await store.listActivity(since: activityWindowStart())
            guard !Task.isCancelled, generation == workspaceGeneration else { return }
            activity = loadedActivity
            loadedAncillaryDomains.insert(.activity)
        }
        if refreshesSelectedArticle, navigationRequest == articleNavigationGeneration,
           !isEditorDirty,
           let selectedSlug,
           let selected = articleSummary(for: selectedSlug) {
            try await displayArticle(
                selected,
                disposition: .refreshActiveTab,
                recordsPageView: false,
                showsReader: false
            )
        }
    }

    private func reloadWorkspaceAncillaryState(generation: Int) async throws {
        guard generation == workspaceGeneration else { return }
        let activeStore = store
        let activityStart = activityWindowStart()
        async let trashLoad = activeStore.listTrash()
        async let activityLoad = activeStore.listActivity(since: activityStart)
        async let dashboardLoad: Void = reloadDashboard()
        async let momentsLoad: Void = reloadMomentFeed(refreshesFacets: true)
        async let questionsLoad: Void = reloadQuestionList()
        async let todosLoad: Void = reloadTodos()

        let (loadedTrash, loadedActivity, _, _, _, _) = try await (
            trashLoad,
            activityLoad,
            dashboardLoad,
            momentsLoad,
            questionsLoad,
            todosLoad
        )
        guard !Task.isCancelled, generation == workspaceGeneration else { return }
        trashItems = loadedTrash
        activity = loadedActivity
        loadedAncillaryDomains.formUnion([.questions, .todos, .trash, .activity])
    }

    /// Load the dashboard layout before its widgets and the initial source verification.
    private func scheduleWorkspaceAncillaryReload(generation: Int) {
        workspaceAncillaryLoadTask?.cancel()
        workspaceAncillaryLoadTask = Task { [weak self] in
            guard let self, generation == self.workspaceGeneration else { return }
            defer {
                if !Task.isCancelled, generation == self.workspaceGeneration {
                    self.workspaceAncillaryLoadTask = nil
                    self.ensureAncillaryDataLoaded(for: self.section)
                    self.enqueueMarkdownSourceChanges(
                        NativeMarkdownSourceChangeSet(requiresFullScan: true),
                        generation: generation
                    )
                }
            }
            await self.reloadDashboard()
            guard !Task.isCancelled, generation == self.workspaceGeneration else { return }
            do {
                let activeStore = self.store
                let activityStart = self.activityWindowStart()
                async let activityLoad = activeStore.listActivity(since: activityStart)
                async let momentCountLoad = activeStore.countMoments(matching: NativeMomentFilter())
                let (loadedActivity, momentCount) = try await (activityLoad, momentCountLoad)
                guard !Task.isCancelled, generation == self.workspaceGeneration else { return }
                self.activity = loadedActivity
                if !self.loadedAncillaryDomains.contains(.moments) {
                    self.totalMomentCount = momentCount
                }
                self.loadedAncillaryDomains.insert(.activity)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, generation == self.workspaceGeneration else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func ensureAncillaryDataLoaded(for section: NativeSection) {
        guard storageReady else { return }
        let generation = workspaceGeneration
        switch section {
        case .dashboard:
            ensureDashboardLoaded()
            if workspaceAncillaryLoadTask == nil {
                ensureAncillaryDomainLoaded(.activity, generation: generation)
            }
            ensureDashboardTodosLoaded()
        case .articles, .reader, .editor:
            ensureAncillaryDomainLoaded(.articleDirectory, generation: generation)
        case .graph:
            scheduleKnowledgeGraphReload()
        case .moments:
            ensureAncillaryDomainLoaded(.moments, generation: generation)
        case .qAndA:
            ensureAncillaryDomainLoaded(.questions, generation: generation)
        case .todos:
            if isTodoModuleEnabled {
                ensureAncillaryDomainLoaded(.todos, generation: generation)
            }
        case .trash:
            ensureAncillaryDomainLoaded(.trash, generation: generation)
        case .canvas, .chat, .photos, .mediaLibrary, .settings:
            break
        }
    }

    func ensureDashboardLoaded() {
        guard storageReady, !isDashboardLoaded, dashboardLoadError == nil,
              workspaceAncillaryLoadTask == nil else { return }
        ensureAncillaryDomainLoaded(.dashboard, generation: workspaceGeneration)
    }

    func ensureDashboardTodosLoaded() {
        guard storageReady, section == .dashboard, isTodoModuleEnabled,
              (dashboardEditing.draft ?? dashboard).modules.contains(where: { $0.kind == .todos }) else { return }
        ensureAncillaryDomainLoaded(.todos, generation: workspaceGeneration)
    }

    private func ensureAncillaryDomainLoaded(_ domain: NativeAncillaryDomain, generation: Int) {
        guard generation == workspaceGeneration,
              !loadedAncillaryDomains.contains(domain),
              ancillaryDomainTasks[domain] == nil else { return }
        ancillaryDomainTasks[domain] = Task { [weak self] in
            defer {
                if let self, generation == self.workspaceGeneration {
                    self.ancillaryDomainTasks.removeValue(forKey: domain)
                }
            }
            guard let self, !Task.isCancelled, generation == self.workspaceGeneration,
                  !self.loadedAncillaryDomains.contains(domain) else { return }
            do {
                switch domain {
                case .dashboard:
                    await self.reloadDashboard()
                    return
                case .articleDirectory:
                    try await self.reloadWorkspaceResources()
                    return
                case .moments:
                    try await self.reloadMomentFeed(refreshesFacets: true)
                    return
                case .questions:
                    try await self.reloadQuestionList()
                case .todos:
                    try await self.reloadTodos()
                case .trash:
                    let loadingID = self.loadingOperations.begin(.trash)
                    defer { self.loadingOperations.end(loadingID) }
                    let items = try await self.store.listTrash()
                    guard !Task.isCancelled, generation == self.workspaceGeneration else { return }
                    self.trashItems = items
                case .activity:
                    let items = try await self.store.listActivity(since: self.activityWindowStart())
                    guard !Task.isCancelled, generation == self.workspaceGeneration else { return }
                    self.activity = items
                }
                guard !Task.isCancelled, generation == self.workspaceGeneration else { return }
                self.loadedAncillaryDomains.insert(domain)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, generation == self.workspaceGeneration else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func reloadAfterMarkdownSourceChanges(_ result: NativeMarkdownSyncResult) async throws {
        let generation = workspaceGeneration
        let navigationRequest = articleNavigationGeneration
        let activeStore = store
        let plan = NativeMarkdownRefreshPlan(
            result: result,
            selectedArticleSlug: selectedSlug
        )
        guard plan.reloadsArticleList else { return }
        if try await reconcileContentPrivacy() {
            schedulePrivacyReload()
            return
        }

        let affectedSlugs = result.affectedArticleSlugs
        let refreshed = try await activeStore.listArticleSummaries(slugs: affectedSlugs)
        guard !Task.isCancelled, generation == workspaceGeneration else { return }
        var summariesBySlug = Dictionary(uniqueKeysWithValues: articles.map { ($0.slug, $0) })
        for slug in affectedSlugs { summariesBySlug.removeValue(forKey: slug) }
        for summary in refreshed { summariesBySlug[summary.slug] = summary }
        let summaries = summariesBySlug.values.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.slug < $1.slug
        }
        await replaceArticleSummaries(summaries)
        guard !Task.isCancelled, generation == workspaceGeneration else { return }
        if needsWorkspaceResourceRefresh {
            try await reloadWorkspaceResources()
        }
        guard !Task.isCancelled, generation == workspaceGeneration else { return }
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updateArticleListSearch(searchText, debounce: false)
        }
        if plan.reloadsKnowledgeGraph, section == .graph {
            try await reloadKnowledgeGraph()
        }
        if plan.reloadsTrash {
            let loadedTrash = try await activeStore.listTrash()
            guard !Task.isCancelled, generation == workspaceGeneration else { return }
            trashItems = loadedTrash
        }

        guard !Task.isCancelled, generation == workspaceGeneration else { return }
        guard plan.reloadsSelectedArticle, navigationRequest == articleNavigationGeneration, !isEditorDirty, let selectedSlug else { return }
        guard let selected = articleSummary(for: selectedSlug) else {
            articleTabs.removeAll(where: { $0.slug == selectedSlug })
            recentArticleSlugs.removeAll(where: { $0 == selectedSlug })
            self.selectedSlug = nil
            selectedArticle = nil
            selectedArticleRelations = .empty
            articleComments = []
            pendingArticleCommentSelection = nil
            activeArticleTabID = articleTabs.first?.id
            if section == .reader { section = .articles }
            persistArticleNavigationState()
            return
        }

        try await displayArticle(
            selected,
            disposition: .refreshActiveTab,
            recordsPageView: false,
            showsReader: false
        )
    }

    var isMarkdownSourceReadOnly: Bool { activeMarkdownWorkspaceMode.isReadOnly }

    func startMarkdownSourceMonitor() {
        stopMarkdownSourceMonitor()
        let generation = workspaceGeneration
        let articlesURL = URL(fileURLWithPath: markdownSourceDirectoryPath, isDirectory: true)
        let monitor = MarkdownSourceEventMonitor(rootURL: articlesURL)
        markdownSourceEventMonitor = monitor
        do {
            try monitor.start { [weak self] changes in
                Task { @MainActor [weak self] in
                    self?.enqueueMarkdownSourceChanges(changes, generation: generation)
                }
            }
        } catch {
            markdownSourceEventMonitor = nil
            errorMessage = NativeLocalization.text("Markdown 事件监听启动失败，将使用低频校验：\(error.localizedDescription)")
        }
        markdownSourceVerificationTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 15 * 60 * 1_000_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self,
                      generation == self.workspaceGeneration else { return }
                self.enqueueMarkdownSourceChanges(
                    NativeMarkdownSourceChangeSet(requiresFullScan: true),
                    generation: generation
                )
            }
        }
    }

    func stopMarkdownSourceMonitor() {
        automationRefreshTask?.cancel()
        automationRefreshTask = nil
        pendingAutomationChanges.removeAll()
        markdownSourceEventMonitor?.stop()
        markdownSourceEventMonitor = nil
        markdownSourceSyncTask?.cancel()
        markdownSourceSyncTask = nil
        markdownSourceVerificationTask?.cancel()
        markdownSourceVerificationTask = nil
        pendingMarkdownSourceChanges = NativeMarkdownSourceChangeSet()
    }

    func enqueueMarkdownSourceChanges(
        _ changes: NativeMarkdownSourceChangeSet,
        generation: Int
    ) {
        guard generation == workspaceGeneration else { return }
        pendingMarkdownSourceChanges.merge(changes)
        guard markdownSourceSyncTask == nil else { return }
        markdownSourceSyncTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 700_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            await self.processPendingMarkdownSourceChanges(generation: generation)
        }
    }

    private func processPendingMarkdownSourceChanges(generation: Int) async {
        defer {
            if !Task.isCancelled, generation == workspaceGeneration {
                markdownSourceSyncTask = nil
                if !pendingMarkdownSourceChanges.isEmpty {
                    enqueueMarkdownSourceChanges(NativeMarkdownSourceChangeSet(), generation: generation)
                }
            }
        }
        guard generation == workspaceGeneration else { return }
        // A full verification can wait while the user is opening or editing an
        // article. Keep the merged events so the verification is retried.
        if pendingMarkdownSourceChanges.requiresFullScan,
           (loadingOperations.contains(.article) || (section == .editor && isEditorDirty)) {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return
        }
        let changes = pendingMarkdownSourceChanges
        pendingMarkdownSourceChanges = NativeMarkdownSourceChangeSet()
        guard !changes.isEmpty else { return }
        do {
            let result: NativeMarkdownSyncResult
            if changes.requiresFullScan {
                if changes.reloadsResources || !changes.relativePaths.isEmpty || !changes.directoryPrefixes.isEmpty {
                    result = try await store.refreshMarkdownSources()
                } else {
                    result = try await store.verifyMarkdownSources()
                }
            } else {
                result = try await store.refreshMarkdownSources(
                    changedRelativePaths: changes.relativePaths,
                    changedDirectoryPrefixes: changes.directoryPrefixes
                )
            }
            guard !Task.isCancelled, generation == workspaceGeneration else { return }
            if result.didChange { try await reloadAfterMarkdownSourceChanges(result) }
            if !result.didChange, changes.reloadsResources, needsWorkspaceResourceRefresh {
                try await reloadWorkspaceResources()
            }
            guard !Task.isCancelled, generation == workspaceGeneration else { return }
            if changes.reloadsPortableSidecar || changes.requiresFullScan {
                try await importPortableSidecarAfterExternalChange()
            }
            guard !Task.isCancelled, generation == workspaceGeneration else { return }
            if !result.warnings.isEmpty {
                errorMessage = result.warnings.joined(separator: "\n")
            }
        } catch {
            guard !Task.isCancelled, generation == workspaceGeneration else { return }
            errorMessage = NativeLocalization.text("Markdown 自动同步失败：\(error.localizedDescription)")
        }
    }

    func loadWorkspace(_ workspace: NativeWorkspaceState) async throws {
        let nextStore = LocalBlogStore(rootURL: workspace.workspaceURL, contentPrivacy: contentPrivacy)
        try await nextStore.prepareForInteractiveUse()
        let sourceState = try await nextStore.markdownWorkspaceSourceState()
        let sourceURL = try await nextStore.markdownSourceDirectoryURL()
        let portableStatus = try await nextStore.portableSidecarStatus()
        try Task.checkCancellation()
        storageReady = false
        stopMarkdownSourceMonitor()
        articleAncillaryLoadTask?.cancel()
        articlePostSaveTask?.cancel()
        editorRecoveryTask?.cancel()
        backupOverviewTask?.cancel()
        compatibilityExportTask?.cancel()
        privacyReloadTask?.cancel()
        articleListSearchTask?.cancel()
        globalSearchTask?.cancel()
        questionSearchTask?.cancel()
        workspaceGeneration += 1
        momentFeedGeneration += 1
        store = nextStore
        scheduleCompatibilityExportVerification(for: nextStore)
        users = workspace.users
        currentUser = workspace.activeUser
        dataDirectoryPath = workspace.workspaceURL.path
        if acceptsAutomationRequests {
            do {
                try await NativeAutomationServers.start(root: URL(fileURLWithPath: dataRootDirectoryPath, isDirectory: true))
            } catch {
                errorMessage = NativeLocalization.text("外部自动化接口启动失败：\(error.localizedDescription)")
            }
        }
        reloadDeclarativeExtensions()
        activeMarkdownWorkspaceMode = sourceState.mode
        selectedMarkdownWorkspaceMode = sourceState.mode
        markdownSourceDirectoryPath = sourceURL.path
        applyPortableSidecarStatus(portableStatus)
        portableSidecarRevision = UUID()
        await replaceArticleSummaries([])
        workspaceResources = []
        moments = []
        totalMomentCount = 0
        filteredMomentCount = 0
        questionSession.reset()
        todoLoadGeneration += 1
        todoSession = NativeTodoSession()
        clearMomentFacetRecords()
        nextMomentCursor = nil
        hasMoreMoments = false
        trashItems = []
        activity = []
        dashboard = .standard
        dashboardEditing.draft = nil
        isDashboardLoaded = false
        dashboardLoadError = nil
        isSavingDashboard = false
        selectedArticle = nil
        selectedArticleRelations = .empty
        articleComments = []
        pendingArticleCommentSelection = nil
        articleTabs = []
        activeArticleTabID = nil
        recentArticleSlugs = []
        articleGraph = .empty
        articleRevisions = []
        articleSourceConflict = nil
        selectedSlug = nil
        editor = NativeEditorDraft()
        pendingNewArticleFolderPath = nil
        editorAutosaveStatus = NativeLocalization.text("尚未自动保存")
        pendingEditorMediaCleanup = []
        editorOriginalArticle = nil
        momentDraft = NativeMomentDraft()
        momentComposer.saveMessage = nil
        editingMomentID = nil
        if privacyModeEnabled, let draft = concealedMomentDrafts.removeValue(forKey: "") {
            momentDraft = draft
        }
        searchText = ""
        momentSearchText = ""
        globalSearchText = ""
        globalSearchResults = []
        searchPresentation = nil
        articleSearchMatchSlugs = []
        articleSearchResolvedText = ""
        bookmarks = []
        pendingArticleScrollAnchor = nil
        isSearchingArticles = false
        isSearchingGlobally = false
        obsidianImportPreview = nil
        obsidianImportStatus = NativeLocalization.text("尚未选择 Vault")
        isScanningObsidianVault = false
        isImportingObsidianVault = false
        selectedArticleTags = []
        selectedArticleFolderPath = nil
        selectedMomentTags = []
        momentDateFilter = .all
        showsOnlyFavoriteMoments = false
        section = .dashboard
        try await reloadArticleLibraryMetadata()
        await restoreArticleNavigationState()
        try await restoreLatestUnsavedArticleDraftIfNeeded()
        try Task.checkCancellation()
        startMarkdownSourceMonitor()
        storageReady = true
        scheduleWorkspaceAncillaryReload(generation: workspaceGeneration)
    }

}
