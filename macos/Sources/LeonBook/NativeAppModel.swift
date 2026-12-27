import AppKit
import Foundation
import LeonBookBackupModule
import LeonBookExtensionKit
import LeonBookModuleKit
import LeonBookPublishingModule
import SwiftUI
import UniformTypeIdentifiers


@MainActor
final class NativeNavigationState: ObservableObject {
    @Published var section: NativeSection {
        didSet { if section != oldValue { revision &+= 1 } }
    }
    private(set) var revision: UInt64 = 0

    init(section: NativeSection = .dashboard) {
        self.section = section
    }
}

@MainActor
public final class NativeAppModel: ObservableObject {
    private static weak var backgroundMaintenanceOwner: NativeAppModel?

    let navigationScopeID: String?
    let contentPrivacy: NativeContentPrivacy
    @Published public internal(set) var privacyModeEnabled: Bool
    @Published var privacyPresentationRevision = UUID()
    var privacyReloadTask: Task<Void, Never>?
    typealias ConcealedAnswer = (draft: NativeQuestionAnswerDraft, id: String?, updatedAt: String?)
    // Hidden drafts belong to this window and workspace, even when the
    // visible composer is empty at the time of a user switch.
    private var momentDraftsByWorkspace: [String: [String: NativeMomentDraft]] = [:]
    private var answerDraftsByWorkspace: [String: [String: ConcealedAnswer]] = [:]
    var concealedMomentDrafts: [String: NativeMomentDraft] {
        get { momentDraftsByWorkspace[dataDirectoryPath] ?? [:] }
        set { momentDraftsByWorkspace[dataDirectoryPath] = newValue.isEmpty ? nil : newValue }
    }
    var concealedQuestionAnswerDrafts: [String: ConcealedAnswer] {
        get { answerDraftsByWorkspace[dataDirectoryPath] ?? [:] }
        set { answerDraftsByWorkspace[dataDirectoryPath] = newValue.isEmpty ? nil : newValue }
    }
    public var commandRegistry: NativeCommandRegistry {
        NativeCommandRegistry(
            definitions: NativeCommandRegistry.builtIn.definitions.filter {
                firstPartyModuleRuntime.authorization(forCommand: $0.id.rawValue).isAllowed
            } + declarativeExtensionCommandDefinitions
        )
    }
    public let commandPreferences = NativeCommandPreferences.shared
    @Published var firstPartyModuleRuntime = NativeFirstPartyModules.loadRuntime()
    @Published var latestFirstPartyModuleEvent: FirstPartyModuleEvent?
    @Published var declarativeExtensions = DeclarativeExtensionRuntime.empty
    @Published var declarativeExtensionStatus = NativeLocalization.text("尚未加载扩展")
    let firstPartyModuleEventBus = FirstPartyModuleEventBus()
    let navigation = NativeNavigationState()
    var section: NativeSection {
        get { navigation.section }
        set {
            guard navigation.section != newValue else { return }
            if newValue == .todos && !isTodoModuleEnabled { return }
            if newValue != .reader {
                articleNavigationGeneration += 1
            }
            navigation.section = newValue
            ensureAncillaryDataLoaded(for: newValue)
        }
    }
    @Published var articles: [NativeArticleSummary] = []
    @Published var workspaceResources: [NativeWorkspaceResourceNode] = [] {
        didSet { cachedWorkspaceResourceIndex = nil }
    }
    var cachedWorkspaceResourceIndex: NativeWorkspaceResourceIndex?
    var workspaceResourceLoadGeneration = 0
    @Published var activity: [NativeActivityDay] = []
    @Published var dashboard = NativeDashboardDocument.standard
    let dashboardEditing = NativeDashboardEditingState()
    @Published var isDashboardLoaded = false
    @Published var dashboardLoadError: String?
    @Published var isSavingDashboard = false
    var dashboardLoadGeneration = 0
    @Published var moments: [NativeMoment] = [] {
        didSet { rebuildMomentTimelineProjection() }
    }
    @Published var isSavingMomentComment = false
    @Published var totalMomentCount = 0
    @Published var filteredMomentCount = 0
    let questionSessionStore = NativeQuestionSessionStore()
    let todoSessionStore = NativeTodoSessionStore()
    var questionSession: NativeQuestionSessionState {
        get { questionSessionStore.state }
        set { questionSessionStore.state = newValue }
    }
    var todoSession: NativeTodoSession {
        get { todoSessionStore.state }
        set { todoSessionStore.state = newValue }
    }
    var todoLoadGeneration = 0
    var questions: [NativeQuestion] {
        get { questionSession.questions }
        set { questionSession.questions = newValue }
    }
    var totalQuestionCount: Int {
        get { questionSession.totalCount }
        set { questionSession.totalCount = newValue }
    }
    var questionTagFacets: [NativeQuestionTagFacet] {
        get { questionSession.tagFacets }
        set { questionSession.tagFacets = newValue }
    }
    var selectedQuestion: NativeQuestion? {
        get { questionSession.selectedQuestion }
        set { questionSession.selectedQuestion = newValue }
    }
    var questionAnswers: [NativeQuestionAnswer] {
        get { questionSession.answers }
        set { questionSession.answers = newValue }
    }
    var isLoadingQuestionAnswers: Bool {
        get { questionSession.isLoadingAnswers }
        set { questionSession.isLoadingAnswers = newValue }
    }
    var questionAnswerDraft: NativeQuestionAnswerDraft {
        get { questionSession.answerDraft }
        set { questionSession.answerDraft = newValue }
    }
    var editingQuestionAnswerID: String? {
        get { questionSession.editingAnswerID }
        set { questionSession.editingAnswerID = newValue }
    }
    var editingQuestionAnswerUpdatedAt: String? {
        get { questionSession.editingAnswerUpdatedAt }
        set { questionSession.editingAnswerUpdatedAt = newValue }
    }
    var isPublishingQuestion: Bool {
        get { questionSession.isPublishingQuestion }
        set { questionSession.isPublishingQuestion = newValue }
    }
    var isPublishingQuestionAnswer: Bool {
        get { questionSession.isPublishingAnswer }
        set { questionSession.isPublishingAnswer = newValue }
    }
    var questionSearchText: String {
        get { questionSession.searchText }
        set { questionSession.searchText = newValue }
    }
    var selectedQuestionTag: String? {
        get { questionSession.selectedTag }
        set { questionSession.selectedTag = newValue }
    }
    @Published var trashItems: [NativeTrashItem] = []
    @Published var selectedArticle: NativeArticle? {
        didSet {
            if let selectedArticle {
                articleSelectionCache.insert(
                    selectedArticle,
                    workspaceGeneration: workspaceGeneration
                )
            }
        }
    }
    @Published var selectedArticleRelations = NativeArticleRelations.empty
    @Published var articleComments: [NativeArticleComment] = []
    @Published var pendingArticleCommentSelection: NativeArticleCommentSelection?
    @Published var articleCommentSelectionRevision = UUID()
    @Published var isSavingArticleComment = false
    @Published var articleTabs: [NativeArticleTab] = []
    @Published var activeArticleTabID: UUID?
    @Published var recentArticleSlugs: [String] = []
    @Published var articleGraph = NativeArticleGraph.empty {
        didSet { cachedArticleGraphPresentation = nil }
    }
    var cachedArticleGraphPresentation: (
        query: NativeArticleGraphQuery,
        locale: Locale,
        value: NativeArticleGraphPresentation
    )?
    @Published var articleRevisions: [NativeArticleRevision] = []
    @Published var articleSourceConflict: NativeArticleSourceConflict?
    @Published var selectedSlug: String?
    let editorSession = NativeEditorSessionState()
    let articleLibraryUpdateCoordinator = NativeArticleLibraryUpdateCoordinator()
    var editor: NativeEditorDraft {
        get { editorSession.draft }
        set { editorSession.draft = newValue }
    }
    var editorBodySelection: NSRange {
        get { editorSession.bodySelection }
        set { editorSession.bodySelection = newValue }
    }
    var editorAutosaveStatus: String {
        get { editorSession.autosaveStatus }
        set { editorSession.autosaveStatus = newValue }
    }
    var isEditorAutosaving: Bool {
        get { editorSession.isAutosaving }
        set { editorSession.isAutosaving = newValue }
    }
    let momentComposer = NativeMomentComposerState()
    var momentDraft: NativeMomentDraft {
        get { momentComposer.draft }
        set { momentComposer.draft = newValue }
    }
    var editingMomentID: String? {
        get { momentComposer.editingMomentID }
        set { momentComposer.editingMomentID = newValue }
    }
    @Published var selectedArticleTags: Set<String> = []
    @Published var selectedArticleFolderPath: String?
    @Published var pendingNewArticleFolderPath: String?
    @Published var selectedMomentTags: Set<String> = []
    @Published var momentDateFilter: NativeMomentDateFilter = .all
    @Published var showsOnlyFavoriteMoments = false
    @Published var loadingOperations = NativeLoadingOperations()
    @Published var isLoading = true
    @Published private(set) var isPublishingMoment = false
    @Published private(set) var isLoadingMoreMoments = false
    @Published var hasMoreMoments = false
    @Published var isSaving = false
    @Published var isRenamingArticleProperty = false
    @Published var articlePropertyStatus = ""
    @Published private(set) var isUploadingMedia = false
    @Published var storageReady = false
    @Published private(set) var needsWorkDirectorySelection = false
    @Published var users: [NativeUser] = []
    @Published var currentUser = NativeUser.leon
    @Published private(set) var isSwitchingWorkspace = false
    @Published var dataDirectoryPath = LocalBlogStore.defaultRootURL.path
    @Published private(set) var dataRootDirectoryPath = LocalBlogStore.defaultRootURL.path
    @Published var selectedMarkdownWorkspaceMode = NativeMarkdownWorkspaceMode.copyImport
    @Published var activeMarkdownWorkspaceMode = NativeMarkdownWorkspaceMode.copyImport
    @Published var markdownSourceDirectoryPath = LocalBlogStore.defaultRootURL
        .appendingPathComponent("articles", isDirectory: true).path
    @Published var isPortableSidecarEnabled = false
    @Published var isPortableSidecarWritable = true
    @Published var isSynchronizingPortableSidecar = false
    @Published var portableSidecarStatus = NativeLocalization.text("未启用")
    @Published var portableSidecarDirectoryPath = ""
    @Published var portableSidecarRevision = UUID()
    @Published var backupDirectoryPath = LocalBlogStore.savedBackupDirectoryURL?.path ?? ""
    @Published var lastBackupPath = ""
    @Published var backupStatus = NativeLocalization.text("尚未生成备份")
    @Published var isBackingUp = false
    @Published var backupPolicy = LocalBlogStore.savedBackupPolicy
    @Published var backupSnapshots: [NativeBackupSnapshot] = []
    @Published var manualBackupSnapshots: [NativeBackupSnapshot] = []
    @Published var backupStorageEstimate: NativeBackupStorageEstimate?
    @Published var isValidatingBackup = false
    @Published var isRestoringBackup = false
    @Published var backupValidationStatus = NativeLocalization.text("尚未校验快照")
    @Published var isScanningObsidianVault = false
    @Published var isImportingObsidianVault = false
    @Published var obsidianImportPreview: NativeObsidianImportPreview?
    @Published var obsidianImportStatus = NativeLocalization.text("尚未选择 Vault")
    @Published var errorMessage: String?
    @Published var searchText = ""
    @Published var momentSearchText = ""
    @Published var searchPresentation: NativeSearchPresentation?
    @Published var globalSearchResults: [NativeGlobalSearchResult] = []
    @Published var isSearchingGlobally = false
    @Published var globalSearchText = ""
    @Published var isSearchingArticles = false
    @Published var articleSearchMatchSlugs: Set<String> = []
    @Published var articleSearchResolvedText = ""
    @Published var bookmarks: [NativeBookmark] = [] {
        didSet { bookmarkedTargets = Set(bookmarks.map(\.target)) }
    }
    private(set) var bookmarkedTargets: Set<NativeBookmarkTarget> = []
    @Published var pendingArticleScrollAnchor: String?
    @Published var articleScrollRevision = UUID()

    var userWorkspaces: UserWorkspaceStore
    var store: LocalBlogStore {
        didSet { mediaLibrary = NativeMediaLibraryModel(store: store) }
    }
    @Published var mediaLibrary: NativeMediaLibraryModel
    var trashCleanupTask: Task<Void, Never>?
    private var uploadCount = 0
    var workspaceGeneration = 0 {
        didSet {
            loadingOperations.reset()
            articleLibraryUpdateCoordinator.cancel()
            articleGraphLoadGeneration += 1
            workspaceAncillaryLoadTask?.cancel()
            workspaceAncillaryLoadTask = nil
            loadedAncillaryDomains.removeAll()
            for task in ancillaryDomainTasks.values { task.cancel() }
            ancillaryDomainTasks.removeAll()
            if isLoadingMoreMoments { isLoadingMoreMoments = false }
        }
    }
    var loadedAncillaryDomains: Set<NativeAncillaryDomain> = []
    var ancillaryDomainTasks: [NativeAncillaryDomain: Task<Void, Never>] = [:]
    var pendingEditorMediaCleanup: [NativeMedia] = []
    var editorOriginalArticle: NativeArticle?
    var backupTask: Task<Void, Never>?
    var editorAutosaveTask: Task<Void, Never>?
    var editorRecoveryTask: Task<Void, Never>?
    var articleAncillaryLoadTask: Task<Void, Never>?
    var articlePostSaveTask: Task<Void, Never>?
    var articleNavigationPersistenceTask: Task<Void, Never>?
    var articleNavigationPersistenceDefaultsKey: String?
    var backupOverviewTask: Task<Void, Never>?
    var compatibilityExportTask: Task<Void, Never>?
    var workspaceAncillaryLoadTask: Task<Void, Never>?
    let articleSelectionCache = NativeArticleSelectionCache()
    private var articleLibraryProjection = NativeArticleLibraryProjection()
    private var projectionRebuilds = NativeProjectionRebuildCoordinator()
    var projectionRebuildWillBuild: (@MainActor (NativeProjectionKind) async -> Void)?
    private var articlePageViewOverrides: [String: Int] = [:]
    private var momentFacetProjection = NativeMomentFacetProjection()
    private var momentFacetRecords: [NativeMomentFacetRecord] = []
    private var momentTimelineProjection = NativeMomentTimelineProjection()
    private var momentTimelineReferenceDay = Calendar.current.startOfDay(for: Date())
    var nextMomentCursor: NativeMomentCursor?
    var momentFeedGeneration = 0
    var momentSearchTask: Task<Void, Never>?
    var questionSearchTask: Task<Void, Never>?
    var questionListGeneration = 0
    var globalSearchTask: Task<Void, Never>?
    var globalSearchGeneration = 0
    var articleListSearchTask: Task<Void, Never>?
    var knowledgeGraphTask: Task<Void, Never>?
    var articleGraphLoadGeneration = 0
    var obsidianScanTask: Task<Void, Never>?
    var markdownSourceEventMonitor: MarkdownSourceEventMonitor?
    var markdownSourceSyncTask: Task<Void, Never>?
    var markdownSourceVerificationTask: Task<Void, Never>?
    var pendingMarkdownSourceChanges = NativeMarkdownSourceChangeSet()
    var articleListSearchGeneration = 0
    var articleNavigationGeneration = 0
    private var automationObserver: NSObjectProtocol?
    private var markdownConfigurationObserver: NSObjectProtocol?
    private var calendarObservers: [NSObjectProtocol] = []
    var pendingAutomationChanges = Set<AutomationChange>()
    var automationRefreshTask: Task<Void, Never>?
    var automationRetryTask: Task<Void, Never>?
    let acceptsAutomationRequests: Bool
    private let momentPageSize = 40

    public convenience init(navigationScopeID: String? = nil) {
        self.init(navigationScopeID: navigationScopeID, startsAutomatically: true)
    }

    init(
        navigationScopeID: String?,
        startsAutomatically: Bool,
        store injectedStore: LocalBlogStore? = nil,
        userWorkspaces injectedUserWorkspaces: UserWorkspaceStore? = nil
    ) {
        self.navigationScopeID = navigationScopeID
        acceptsAutomationRequests = startsAutomatically
        let contentPrivacy = injectedStore?.contentPrivacy ?? (startsAutomatically ? .shared : NativeContentPrivacy())
        self.contentPrivacy = contentPrivacy
        privacyModeEnabled = contentPrivacy.isEnabled
        let store = injectedStore ?? LocalBlogStore(rootURL: LocalBlogStore.defaultRootURL, contentPrivacy: contentPrivacy)
        self.store = store
        mediaLibrary = NativeMediaLibraryModel(store: store)
        userWorkspaces = injectedUserWorkspaces ?? UserWorkspaceStore(rootURL: store.rootURL)
        NativeWorkspaceWindows.register(self)
        markdownConfigurationObserver = NotificationCenter.default.addObserver(
            forName: .leonBookMarkdownConfigurationChanged, object: nil, queue: .main
        ) { [weak self] notification in
            guard let root = notification.object as? URL else { return }
            Task { @MainActor [weak self] in
                guard let self, self.store.rootURL == root else { return }
                await self.refreshMarkdownWorkspaceConfiguration()
            }
        }
        automationObserver = NotificationCenter.default.addObserver(
            forName: NativeAutomationInbox.didEnqueueNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.consumeAutomationInbox() }
        }
        calendarObservers = [
            Notification.Name.NSSystemTimeZoneDidChange,
            NSLocale.currentLocaleDidChangeNotification,
        ].map { name in
            NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    await self?.refreshCalendarDependentProjections()
                }
            }
        }
        if startsAutomatically {
            Task { await start() }
        }
    }

    deinit {
        trashCleanupTask?.cancel()
        backupTask?.cancel()
        editorAutosaveTask?.cancel()
        editorRecoveryTask?.cancel()
        articleAncillaryLoadTask?.cancel()
        articlePostSaveTask?.cancel()
        backupOverviewTask?.cancel()
        compatibilityExportTask?.cancel()
        workspaceAncillaryLoadTask?.cancel()
        for task in ancillaryDomainTasks.values { task.cancel() }
        privacyReloadTask?.cancel()
        momentSearchTask?.cancel()
        questionSearchTask?.cancel()
        globalSearchTask?.cancel()
        articleListSearchTask?.cancel()
        knowledgeGraphTask?.cancel()
        obsidianScanTask?.cancel()
        markdownSourceEventMonitor?.stop()
        markdownSourceSyncTask?.cancel()
        markdownSourceVerificationTask?.cancel()
        automationRetryTask?.cancel()
        if let automationObserver {
            NotificationCenter.default.removeObserver(automationObserver)
        }
        if let markdownConfigurationObserver { NotificationCenter.default.removeObserver(markdownConfigurationObserver) }
        for observer in calendarObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func rebuildProjection<Input: Sendable, Projection: Sendable>(
        _ kind: NativeProjectionKind,
        input: Input,
        using builder: @escaping @Sendable (Input) -> Projection
    ) async -> Projection? {
        let workspace = workspaceGeneration
        let token = projectionRebuilds.begin(kind)
        if let projectionRebuildWillBuild {
            await projectionRebuildWillBuild(kind)
        }
        let projection = await Task.detached(priority: .userInitiated) {
            builder(input)
        }.value
        guard !Task.isCancelled, workspace == workspaceGeneration,
              projectionRebuilds.isCurrent(token) else { return nil }
        return projection
    }

    func clearArticleSummaries() {
        projectionRebuilds.invalidate(.articleLibrary)
        articleLibraryProjection = NativeArticleLibraryProjection()
        articlePageViewOverrides.removeAll(keepingCapacity: false)
        articleSelectionCache.removeAll()
        articles = []
    }

    private func applyPageViewOverrides(
        to projection: inout NativeArticleLibraryProjection,
        prunesResolvedOverrides: Bool
    ) {
        var resolvedSlugs: [String] = []
        resolvedSlugs.reserveCapacity(articlePageViewOverrides.count)

        for (slug, pageViews) in articlePageViewOverrides {
            guard let projectedPageViews = projection.pageViews(for: slug) else {
                if prunesResolvedOverrides { resolvedSlugs.append(slug) }
                continue
            }
            if projectedPageViews >= pageViews {
                if prunesResolvedOverrides { resolvedSlugs.append(slug) }
            } else {
                projection.updatePageViews(for: slug, to: pageViews)
            }
        }

        for slug in resolvedSlugs {
            articlePageViewOverrides.removeValue(forKey: slug)
        }
    }

    func replaceArticleSummaries(_ summaries: [NativeArticleSummary]) async {
        let summaries = privacyModeEnabled ? summaries : summaries.filter { !$0.isPrivate }
        guard !summaries.isEmpty else {
            clearArticleSummaries()
            return
        }

        let batch = NativeProjectionBatch(summaries)
        guard var projection = await rebuildProjection(
            .articleLibrary,
            input: batch,
            using: { NativeArticleLibraryProjection(articles: $0.elements) }
        ) else { return }
        applyPageViewOverrides(to: &projection, prunesResolvedOverrides: true)
        articleLibraryProjection = projection
        articles = projection.articles
    }

    func mergeArticleSummaries(_ updates: [NativeArticleSummary], workspaceGeneration expectedWorkspace: Int) async {
        guard !updates.isEmpty else { return }
        while !Task.isCancelled, workspaceGeneration == expectedWorkspace {
            let baseline = articles
            let batch = NativeProjectionBatch([baseline, updates])
            let rebuilt = await rebuildProjection(.articleLibrary, input: batch) { batch in
                var replacements: [String: NativeArticleSummary] = [:]
                for summary in batch.elements[1] {
                    if let newer = replacements[summary.slug], newer.updatedAt > summary.updatedAt { continue }
                    replacements[summary.slug] = summary
                }
                // These mutations update existing records. Do not resurrect a
                // record that disappeared during an overlapping delete/reload.
                let merged = batch.elements[0].map { current in
                    guard let updated = replacements[current.slug], updated.updatedAt >= current.updatedAt else { return current }
                    return updated
                }.sorted {
                    if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                    return $0.slug < $1.slug
                }
                return NativeArticleLibraryProjection(articles: merged)
            }
            guard !Task.isCancelled, workspaceGeneration == expectedWorkspace else { return }
            guard var projection = rebuilt, articles == baseline else { continue }
            applyPageViewOverrides(to: &projection, prunesResolvedOverrides: true)
            articleLibraryProjection = projection
            articles = projection.articles
            return
        }
    }

    func updateArticleSummaryPageViews(slug: String, pageViews: Int) {
        articlePageViewOverrides[slug] = max(articlePageViewOverrides[slug] ?? 0, pageViews)
        if articleLibraryProjection.updatePageViews(for: slug, to: pageViews) {
            articles = articleLibraryProjection.articles
        }
    }

    var articleLinkCollection: NativeArticleLinkCollection {
        articleLibraryProjection.linkCollection
    }

    func resolveArticleLink(_ reference: String) -> NativeArticleSummary? {
        articleLibraryProjection.resolveArticleLink(reference)
    }

    func clearMomentFacetRecords() {
        projectionRebuilds.invalidate(.momentFacets)
        momentFacetRecords = []
        momentFacetProjection = NativeMomentFacetProjection()
    }

    func replaceMomentFacetRecords(
        _ records: [NativeMomentFacetRecord],
        calendar: Calendar = .current
    ) async {
        guard !Task.isCancelled else { return }
        guard !records.isEmpty else {
            clearMomentFacetRecords()
            return
        }

        let batch = NativeProjectionBatch(records)
        guard let projection = await rebuildProjection(
            .momentFacets,
            input: batch,
            using: { NativeMomentFacetProjection(records: $0.elements, calendar: calendar) }
        ) else { return }
        momentFacetRecords = records
        momentFacetProjection = projection
    }

    var publishedArticleCount: Int {
        articleLibraryProjection.publishedArticleCount
    }

    var draftArticleCount: Int {
        articleLibraryProjection.draftArticleCount
    }

    var filteredArticles: [NativeArticleSummary] {
        articleListProjection.filteredArticles(
            searchText: searchText,
            resolvedSearchText: articleSearchResolvedText,
            searchMatchSlugs: articleSearchMatchSlugs,
            selectedTags: selectedArticleTags,
            selectedFolderPath: selectedArticleFolderPath
        )
    }

    var availableArticleFolderFilters: [NativeArticleFolderFilter] {
        articleLibraryProjection.folderFilters
    }

    var availableArticleTagFilters: [NativeArticleTagFilter] {
        articleListProjection.tagFilters
    }

    var availableArticleTags: [String] {
        availableArticleTagFilters.map(\.tag)
    }

    var articleListTitle: String { selectedArticleFolderPath ?? "全部文章" }

    private var articleListProjection: NativeArticleLibraryProjection { articleLibraryProjection }

    func articleSearchProjectionSnapshot() -> NativeArticleLibraryProjection {
        articleListProjection
    }

    var activeArticleTab: NativeArticleTab? {
        guard let activeArticleTabID else { return nil }
        return articleTabs.first(where: { $0.id == activeArticleTabID })
    }

    public var canNavigateArticleBack: Bool {
        activeArticleTab?.canGoBack == true
    }

    public var canNavigateArticleForward: Bool {
        activeArticleTab?.canGoForward == true
    }

    public var isActiveArticleTabPinned: Bool {
        activeArticleTab?.isPinned == true
    }

    public var hasActiveArticleTab: Bool {
        activeArticleTab != nil
    }

    public var commandContext: NativeCommandContext {
        NativeCommandContext(
            storageReady: storageReady,
            isBusy: isLoading
                || isSwitchingWorkspace
                || isRestoringBackup
                || isSaving
                || isSavingArticleComment
                || isSavingMomentComment
                || isPublishingMoment
                || isPublishingQuestion
                || isPublishingQuestionAnswer
                || isSavingTodo
                || isSavingDashboard
                || isUploadingMedia
                || isBackingUp
                || isScanningObsidianVault
                || isImportingObsidianVault,
            isArticleEditor: section == .editor,
            hasActiveArticleTab: hasActiveArticleTab,
            canNavigateArticleBack: canNavigateArticleBack,
            canNavigateArticleForward: canNavigateArticleForward
        )
    }

    var recentArticles: [NativeArticleSummary] {
        articleLibraryProjection.articles(for: recentArticleSlugs)
    }

    func articleSummary(for slug: String) -> NativeArticleSummary? {
        articleLibraryProjection.article(for: slug)
    }

    func articleTabTitle(for tab: NativeArticleTab) -> String {
        articleSummary(for: tab.slug)?.title ?? tab.slug
    }

    var currentArticleHistorySnapshot: NativeArticleRevisionSnapshot {
        if section != .editor, let selectedArticle {
            return NativeArticleRevisionSnapshot(article: selectedArticle)
        }
        return editorRevisionSnapshot
    }

    var currentArticleHistoryTitle: String {
        let title = currentArticleHistorySnapshot.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "未命名文章" : title
    }

    var isFilteringArticles: Bool {
        !selectedArticleTags.isEmpty
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var availableMomentTagFilters: [NativeMomentTagFilter] {
        momentFacetProjection.tagFilters
    }

    var availableMomentTags: [String] {
        availableMomentTagFilters.map(\.tag)
    }

    var filteredMoments: [NativeMoment] {
        moments
    }

    var isFilteringMoments: Bool {
        !selectedMomentTags.isEmpty
            || momentDateFilter != .all
            || showsOnlyFavoriteMoments
            || !momentSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var availableMomentMonths: [NativeMomentMonth] {
        momentFacetProjection.months
    }

    var availableMomentYears: [Int] {
        momentFacetProjection.years
    }

    var momentTimeline: [NativeMomentTimelineGroup] {
        let calendar = Calendar.current
        let referenceDay = calendar.startOfDay(for: Date())
        if referenceDay != momentTimelineReferenceDay {
            momentTimelineProjection = NativeMomentTimelineProjection(
                moments: filteredMoments,
                now: referenceDay,
                calendar: calendar
            )
            momentTimelineReferenceDay = referenceDay
        }
        return momentTimelineProjection.groups
    }

    private func rebuildMomentTimelineProjection(
        calendar: Calendar = .current,
        now: Date = Date()
    ) {
        momentTimelineProjection = NativeMomentTimelineProjection(
            moments: moments,
            now: now,
            calendar: calendar
        )
        momentTimelineReferenceDay = calendar.startOfDay(for: now)
    }

    func refreshCalendarDependentProjections(
        calendar: Calendar = .current,
        now: Date = Date()
    ) async {
        rebuildMomentTimelineProjection(calendar: calendar, now: now)
        await replaceMomentFacetRecords(momentFacetRecords, calendar: calendar)
        objectWillChange.send()
    }

    func start() async {
        isLoading = true
        defer { isLoading = false }
        guard let rootURL = workDirectoryForStartup() else {
            storageReady = false
            needsWorkDirectorySelection = true
            errorMessage = NativeLocalization.text("未选择工作目录，应用不会创建空数据库。")
            return
        }
        do {
            try await connect(to: rootURL)
            consumeAutomationInbox()
            startTrashCleanupLoop()
            scheduleBackup()
            scheduleBackupOverviewRefresh()
        } catch {
            storageReady = false
            errorMessage = error.localizedDescription
        }
    }

    func chooseWorkDirectory() {
        guard !isLoading, !isSwitchingWorkspace, !isSaving, !isSavingTodo, !isPublishingMoment, !isSavingMomentComment,
              !isPublishingQuestion, !isPublishingQuestionAnswer, !isUploadingMedia, !isBackingUp,
              !isScanningObsidianVault, !isImportingObsidianVault,
              let rootURL = presentWorkDirectoryPicker() else { return }
        LocalBlogStore.rememberWorkDirectory(rootURL)
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                try await connect(to: rootURL)
                consumeAutomationInbox()
                startTrashCleanupLoop()
                scheduleBackup()
                scheduleBackupOverviewRefresh()
                errorMessage = nil
            } catch {
                storageReady = false
                errorMessage = error.localizedDescription
            }
        }
    }

    func connect(to rootURL: URL, preferredUserID: String? = nil) async throws {
        try WorkspaceStorageLifecycle.requireAvailable(rootURL)
        storageReady = false
        userWorkspaces = UserWorkspaceStore(rootURL: rootURL)
        store = LocalBlogStore(rootURL: rootURL, contentPrivacy: contentPrivacy)
        dataRootDirectoryPath = rootURL.standardizedFileURL.path
        var workspace = try await userWorkspaces.prepare()
        if let preferredUserID, let user = workspace.users.first(where: { $0.id == preferredUserID }) {
            workspace = NativeWorkspaceState(
                activeUser: user,
                users: workspace.users,
                workspaceURL: workspace.workspaceURL.deletingLastPathComponent().appendingPathComponent(user.id)
            )
        }
        try await loadWorkspace(workspace)
        needsWorkDirectorySelection = false
    }

    private func workDirectoryForStartup() -> URL? {
        guard LocalBlogStore.needsWorkDirectorySelection else {
            return LocalBlogStore.defaultRootURL
        }
        guard let selected = presentWorkDirectoryPicker() else { return nil }
        LocalBlogStore.rememberWorkDirectory(selected)
        return selected
    }

    private func presentWorkDirectoryPicker() -> URL? {
        let panel = NSOpenPanel()
        panel.title = NativeLocalization.text("选择工作目录")
        panel.message = NativeLocalization.text("默认工作目录 /Volumes/T7Shield/myblog 不可用，请选择一个用于保存博客数据的文件夹。")
        panel.prompt = NativeLocalization.text("使用此目录")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        let volumesURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        if FileManager.default.fileExists(atPath: volumesURL.path) {
            panel.directoryURL = volumesURL
        }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.standardizedFileURL
    }

    func selectUser(_ user: NativeUser) {
        guard user.id != currentUser.id, !isSwitchingWorkspace, !isSaving, !isSavingTodo, !isSavingDashboard, !isPublishingMoment, !isSavingMomentComment,
              !isPublishingQuestion, !isPublishingQuestionAnswer, !isUploadingMedia,
              !isBackingUp, !isScanningObsidianVault, !isImportingObsidianVault else { return }
        guard confirmDiscardUnsavedWork(includingMomentDraft: true) else { return }
        Task {
            isSwitchingWorkspace = true
            isLoading = true
            defer {
                isSwitchingWorkspace = false
                isLoading = false
                consumeAutomationInbox()
            }
            do {
                let workspace = try await userWorkspaces.selectUser(id: user.id)
                await discardCurrentMomentDraft()
                await discardCurrentQuestionAnswerDraft()
                await discardCurrentEditorDraft()
                try await loadWorkspace(workspace)
                scheduleBackup()
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func createUser(named name: String) async -> Bool {
        guard !isSwitchingWorkspace, !isSaving, !isSavingTodo, !isSavingDashboard, !isPublishingMoment, !isSavingMomentComment,
              !isPublishingQuestion, !isPublishingQuestionAnswer, !isUploadingMedia, !isBackingUp,
              !isScanningObsidianVault, !isImportingObsidianVault else { return false }
        guard confirmDiscardUnsavedWork(includingMomentDraft: true) else { return false }
        isSwitchingWorkspace = true
        isLoading = true
        defer {
            isSwitchingWorkspace = false
            isLoading = false
            consumeAutomationInbox()
        }
        do {
            let workspace = try await userWorkspaces.createUser(named: name)
            await discardCurrentMomentDraft()
            await discardCurrentQuestionAnswerDraft()
            await discardCurrentEditorDraft()
            try await loadWorkspace(workspace)
            scheduleBackup()
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private var currentMomentFilter: NativeMomentFilter {
        NativeMomentFilter(
            searchText: momentSearchText,
            tags: Array(selectedMomentTags),
            dateFilter: momentDateFilter,
            favoritesOnly: showsOnlyFavoriteMoments
        )
    }

    func reloadMomentFeed(refreshesFacets: Bool = false, showing moment: NativeMoment? = nil) async throws {
        guard !Task.isCancelled else { return }
        let activeStore = store
        let workspace = workspaceGeneration
        momentFeedGeneration += 1
        let generation = momentFeedGeneration
        isLoadingMoreMoments = true
        defer {
            if workspace == workspaceGeneration, generation == momentFeedGeneration { isLoadingMoreMoments = false }
        }
        func isCurrent() -> Bool {
            !Task.isCancelled && workspace == workspaceGeneration && store === activeStore && generation == momentFeedGeneration
        }

        let filteredTotal: Int
        let page: NativeMomentPage
        if let moment {
            filteredTotal = 1
            page = NativeMomentPage(moments: [moment], nextCursor: nil)
        } else {
            let filter = currentMomentFilter
            filteredTotal = try await activeStore.countMoments(matching: filter)
            guard isCurrent() else { return }
            page = try await activeStore.listMomentPage(matching: filter, limit: momentPageSize)
        }
        guard isCurrent() else { return }

        filteredMomentCount = filteredTotal
        moments = page.moments
        nextMomentCursor = page.nextCursor
        hasMoreMoments = page.nextCursor != nil

        if refreshesFacets || !loadedAncillaryDomains.contains(.moments) {
            let facets = try await activeStore.listMomentFacetRecords()
            guard isCurrent() else { return }
            await replaceMomentFacetRecords(facets)
            guard isCurrent() else { return }
            totalMomentCount = facets.count
            loadedAncillaryDomains.insert(.moments)
        }
    }

    func loadMoreMoments() {
        guard hasMoreMoments, !isLoadingMoreMoments, let cursor = nextMomentCursor else { return }
        let generation = momentFeedGeneration
        let filter = currentMomentFilter
        isLoadingMoreMoments = true

        Task {
            defer { if generation == momentFeedGeneration { isLoadingMoreMoments = false } }
            do {
                let page = try await store.listMomentPage(
                    matching: filter,
                    before: cursor,
                    limit: momentPageSize
                )
                guard generation == momentFeedGeneration, filter == currentMomentFilter else { return }
                moments.append(contentsOf: page.moments)
                nextMomentCursor = page.nextCursor
                hasMoreMoments = page.nextCursor != nil
            } catch {
                guard generation == momentFeedGeneration else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func refreshMomentFeed(after delay: TimeInterval = 0) {
        momentSearchTask?.cancel()
        momentSearchTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            let workspace = self.workspaceGeneration
            do {
                try await self.reloadMomentFeed()
            } catch {
                guard !Task.isCancelled, workspace == self.workspaceGeneration else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }


    func refreshActivity() async throws {
        let activeStore = store
        let workspace = workspaceGeneration
        let items = try await activeStore.listActivity(since: activityWindowStart())
        guard !Task.isCancelled, workspace == workspaceGeneration, store === activeStore else { return }
        activity = items
        loadedAncillaryDomains.insert(.activity)
    }

    public func newArticle() {
        guard !isSaving, !isUploadingMedia, !isBackingUp else { return }
        guard !isMarkdownSourceReadOnly else {
            errorMessage = NativeStoreError.readOnlyArticleSource.localizedDescription
            return
        }
        let destinationFolder = selectedArticleFolderPath
            ?? selectedArticle.map { NativeArticlePageHierarchy.parentFolderPath(for: $0.sourceRelativePath) }
            ?? NativeArticleDirectoryPolicy.defaultFolderPath
        let discardsDirtyEditor = isEditorDirty
        guard confirmDiscardUnsavedWork() else { return }
        articleNavigationGeneration += 1
        editorAutosaveTask?.cancel()
        editorRecoveryTask?.cancel()
        if discardsDirtyEditor {
            discardArticleAutosaves(
                draftKey: editor.recoveryID,
                newerThan: editorOriginalArticle?.updatedAt
            )
        }
        discardUnreferencedMedia(editorDraftMedia() + pendingEditorMediaCleanup)
        selectedSlug = nil
        selectedArticle = nil
        selectedArticleRelations = .empty
        articleComments = []
        pendingArticleCommentSelection = nil
        editor = NativeEditorDraft()
        pendingNewArticleFolderPath = NativeArticleDirectoryPolicy.displayFolderPath(destinationFolder)
        editorBodySelection = NSRange(location: 0, length: 0)
        articleRevisions = []
        editorAutosaveStatus = NativeLocalization.text("尚未自动保存")
        pendingEditorMediaCleanup = []
        editorOriginalArticle = nil
        section = .editor
        errorMessage = nil
    }

    func newArticle(inFolder folderPath: String) {
        let normalized: String
        do {
            normalized = try NativeArticleDirectoryPolicy.validatedFolderPath(
                folderPath.isEmpty ? NativeArticleDirectoryPolicy.defaultFolderPath : folderPath
            )
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let previousRecoveryID = editor.recoveryID
        newArticle()
        guard editor.recoveryID != previousRecoveryID else { return }
        pendingNewArticleFolderPath = normalized
        editorAutosaveStatus = NativeLocalization.text("将在“\(normalized)”目录保存")
    }

    func editSelected() {
        guard let article = selectedArticle else { return }
        guard !isSaving, !isUploadingMedia, !isBackingUp else { return }
        if isEditorDirty {
            guard confirmDiscardUnsavedWork() else { return }
            discardArticleAutosaves(
                draftKey: editor.recoveryID,
                newerThan: editorOriginalArticle?.updatedAt
            )
            discardUnreferencedMedia(editorDraftMedia() + pendingEditorMediaCleanup)
        }
        editorRecoveryTask?.cancel()
        editor = NativeEditorDraft(
            recoveryID: article.slug,
            slug: article.slug,
            title: article.title,
            category: article.category,
            excerpt: article.excerpt,
            tags: articleTagText(article.tags),
            body: article.body,
            banner: article.banner,
            media: article.media,
            properties: article.properties,
            status: article.status,
            updatedAt: article.updatedAt,
            isPrivate: article.isPrivate
        )
        pendingNewArticleFolderPath = nil
        editorBodySelection = NSRange(location: 0, length: 0)
        pendingEditorMediaCleanup = []
        editorOriginalArticle = article
        editorAutosaveStatus = NativeLocalization.text("已载入正式版本")
        section = .editor
        restoreLatestAutosaveIfNeeded(for: article)
    }

    func acceptArticleRefactor(_ article: NativeArticle) {
        editorRecoveryTask?.cancel()
        editor.body = article.body
        editor.updatedAt = article.updatedAt
        editorOriginalArticle = article
        selectedArticle = article
        selectedSlug = article.slug
        editorAutosaveTask?.cancel()
        editorAutosaveStatus = isEditorDirty ? NativeLocalization.text("正文已重构，其他修改尚未保存") : NativeLocalization.text("正文重构已保存")
        refreshArticleHistory()
    }

    var hasUnsavedEditorChanges: Bool { isEditorDirty }

    func scheduleEditorAutosave() {
        editorAutosaveTask?.cancel()
        guard storageReady, isEditorDirty, hasRecoverableEditorContent else {
            if !isEditorDirty {
                let status = editor.updatedAt == nil ? NativeLocalization.text("尚未自动保存") : NativeLocalization.text("已保存")
                if editorAutosaveStatus != status {
                    editorAutosaveStatus = status
                }
            }
            return
        }

        let recoveryID = editor.recoveryID
        let generation = workspaceGeneration
        let pendingStatus = NativeLocalization.text("等待自动保存…")
        if editorAutosaveStatus != pendingStatus {
            editorAutosaveStatus = pendingStatus
        }
        editorAutosaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self,
                  self.workspaceGeneration == generation,
                  self.editor.recoveryID == recoveryID else { return }
            await self.performEditorAutosave()
        }
    }

    func refreshArticleHistory() {
        let loadingID = loadingOperations.begin(.history)
        let recoveryID = editor.recoveryID
        let slug = editor.slug.isEmpty ? selectedArticle?.slug : editor.slug
        let generation = workspaceGeneration
        Task {
            defer { loadingOperations.end(loadingID) }
            do {
                let revisions = try await store.listArticleRevisions(
                    articleSlug: slug,
                    draftKey: recoveryID
                )
                let currentSlug = editor.slug.isEmpty ? selectedArticle?.slug : editor.slug
                guard generation == workspaceGeneration,
                      editor.recoveryID == recoveryID,
                      currentSlug == slug else { return }
                articleRevisions = revisions
            } catch {
                guard generation == workspaceGeneration else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func restoreArticleRevision(_ revision: NativeArticleRevision) -> Bool {
        let alert = NSAlert()
        alert.messageText = NativeLocalization.text("恢复这个版本？")
        alert.informativeText = NativeLocalization.text("当前编辑内容会被替换，但仍会先保留为自动保存版本。恢复后请确认内容并正式保存。")
        alert.addButton(withTitle: NativeLocalization.text("恢复到编辑器"))
        alert.addButton(withTitle: NativeLocalization.text("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        let slug = editor.slug.isEmpty ? selectedArticle?.slug ?? "" : editor.slug
        let recoveryID = slug.isEmpty ? editor.recoveryID : slug
        let expectedUpdatedAt = editor.updatedAt ?? selectedArticle?.updatedAt
        if let selectedArticle, selectedArticle.slug == slug {
            editorOriginalArticle = selectedArticle
        }
        editor = editorDraft(
            from: revision.snapshot,
            recoveryID: recoveryID,
            slug: slug,
            expectedUpdatedAt: expectedUpdatedAt
        )
        editorAutosaveStatus = NativeLocalization.text("已恢复版本，等待自动保存…")
        section = .editor
        scheduleEditorAutosave()
        return true
    }

    func saveEditor(as status: NativeArticleStatus) async {
        guard !isBackingUp else {
            errorMessage = NativeLocalization.text("备份进行中，请稍后再保存。")
            return
        }
        guard !isSaving else { return }
        let submitted = editor
        let activeStore = store
        let submittedFolder = pendingNewArticleFolderPath
        let cleanupCandidates = pendingEditorMediaCleanup
        let title = submitted.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = submitted.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, RichArticleDocument.hasContent(body) || !submitted.media.isEmpty else {
            errorMessage = NativeStoreError.invalidArticle.localizedDescription
            return
        }
        if status == .published {
            guard authorizeFirstPartyModule(
                PublishingFirstPartyModule.id,
                permission: .contentPublish,
                action: "发布文章"
            ) else { return }
            recordFirstPartyModuleEvent(
                moduleID: PublishingFirstPartyModule.id,
                name: "publishing.requested",
                payload: ["kind": "article"]
            )
            do {
                try FirstPartyPublicationPolicy.validate(.init(
                    kind: .article,
                    title: title,
                    body: body,
                    attachmentCount: submitted.media.count
                ))
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }

        editorRecoveryTask?.cancel()
        isSaving = true
        defer { isSaving = false }
        let slug: String
        do {
            slug = submitted.slug.isEmpty ? try await activeStore.allocateSlug(from: title) : submitted.slug
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let recoveryID = submitted.recoveryID
        let tags = NativeArticleTag.parse(submitted.tags)
        let payload = NativeSaveArticle(
            banner: submitted.banner,
            body: RichArticleDocument.convertingLegacyBody(submitted.body),
            category: submitted.category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Notes" : submitted.category.trimmingCharacters(in: .whitespacesAndNewlines),
            excerpt: submitted.excerpt,
            media: submitted.media,
            slug: slug,
            status: status,
            tags: tags,
            title: title,
            expectedUpdatedAt: submitted.updatedAt,
            properties: submitted.properties,
            sourceRelativePath: submitted.isNew
                ? "\(submittedFolder ?? NativeArticleDirectoryPolicy.defaultFolderPath)/\(slug).html"
                : nil,
            isPrivate: submitted.isPrivate
        )

        guard store === activeStore, editor.recoveryID == recoveryID else { return }
        do {
            let saved = try await activeStore.saveArticle(payload)
            try await activeStore.attachArticleRevisions(draftKey: recoveryID, toArticleSlug: saved.slug)
            guard store === activeStore, editor.recoveryID == recoveryID else { return }
            let previous = editorOriginalArticle
            if previous?.isPrivate != saved.isPrivate, (previous != nil || saved.isPrivate) {
                NativeWorkspaceWindows.reloadAfterContentPrivacyChange(in: activeStore.rootURL, excluding: self, articleSlugs: [saved.slug])
            }
            let hasLaterEdits = editor != submitted
            editor.slug = saved.slug
            editor.updatedAt = saved.updatedAt
            if editor.status == submitted.status { editor.status = saved.status }
            if editor.properties == submitted.properties { editor.properties = saved.properties }
            // Inbox media may have moved while the user continued typing.
            for (old, new) in zip(submitted.media, saved.media) where old.url != new.url {
                if let index = editor.media.firstIndex(of: old) { editor.media[index] = new }
                editor.body = editor.body.replacingOccurrences(of: old.url, with: new.url)
            }
            if editor.banner == submitted.banner { editor.banner = saved.banner }
            if editor.body == submitted.body { editor.body = saved.body }
            editorOriginalArticle = saved
            pendingNewArticleFolderPath = nil
            pendingEditorMediaCleanup.removeAll { cleanupCandidates.contains($0) }
            discardUnreferencedMedia(cleanupCandidates)
            scheduleBackup()
            if saved.isPrivate, !privacyModeEnabled {
                concealPrivateContent(articleSlugs: [saved.slug], preservesEditor: hasLaterEdits)
                schedulePrivacyReload()
                return
            }
            let resourcesChanged = previous == nil
                || previous?.sourceRelativePath != saved.sourceRelativePath
                || previous?.title != saved.title
                || previous?.isPrivate != saved.isPrivate
                || previous?.banner != saved.banner
                || previous?.media != saved.media
                || (previous?.body != saved.body
                    && (previous?.body.contains("/media/") == true || saved.body.contains("/media/")))
            updateArticleTabs(for: saved.slug, disposition: .currentTab)
            recordRecentArticle(saved.slug)
            selectedSlug = saved.slug
            selectedArticle = saved
            selectedArticleRelations = .empty
            articleComments = []
            pendingArticleCommentSelection = nil
            if hasLaterEdits {
                scheduleEditorAutosave()
            } else {
                editorAutosaveTask?.cancel()
                editorAutosaveStatus = NativeLocalization.text("已正式保存")
                section = .reader
            }
            persistArticleNavigationState()
            errorMessage = nil
            schedulePostSaveArticleRefresh(saved, resourcesChanged: resourcesChanged)
            loadArticleAncillaryState(
                slug: saved.slug,
                navigationGeneration: articleNavigationGeneration,
                workspaceGeneration: workspaceGeneration
            )
            if status == .published {
                recordFirstPartyModuleEvent(
                    moduleID: PublishingFirstPartyModule.id,
                    name: "publishing.completed",
                    payload: ["kind": "article", "id": saved.slug]
                )
            }
        } catch {
            if let storeError = error as? NativeStoreError,
               case .conflict = storeError,
               !slug.isEmpty,
               let latest = try? await store.getArticle(slug: slug) {
                selectedArticle = latest
                articleSourceConflict = NativeArticleSourceConflict(
                    external: latest,
                    local: editorRevisionSnapshot
                )
                errorMessage = NativeLocalization.text("Markdown 在编辑期间发生了外部修改，请比较两个版本后选择处理方式。")
                return
            }
            if !slug.isEmpty, let latest = try? await store.getArticle(slug: slug) {
                selectedArticle = latest
            }
            errorMessage = error.localizedDescription
        }
    }

    func resolveArticleSourceConflictUsingExternal() {
        guard let conflict = articleSourceConflict else { return }
        let article = conflict.external
        editor = NativeEditorDraft(
            recoveryID: article.slug,
            slug: article.slug,
            title: article.title,
            category: article.category,
            excerpt: article.excerpt,
            tags: articleTagText(article.tags),
            body: article.body,
            banner: article.banner,
            media: article.media,
            properties: article.properties,
            status: article.status,
            updatedAt: article.updatedAt,
            isPrivate: article.isPrivate
        )
        editorOriginalArticle = article
        selectedArticle = article
        articleSourceConflict = nil
        editorAutosaveStatus = NativeLocalization.text("已载入外部 Markdown 版本")
        errorMessage = nil
        section = .editor
    }

    func resolveArticleSourceConflictByOverwriting() {
        guard let conflict = articleSourceConflict else { return }
        editor.updatedAt = conflict.external.updatedAt
        editorOriginalArticle = conflict.external
        selectedArticle = conflict.external
        articleSourceConflict = nil
        let status = editor.status
        Task { await saveEditor(as: status) }
    }

    func resolveArticleSourceConflictAsCopy() {
        guard articleSourceConflict != nil else { return }
        editor.recoveryID = UUID().uuidString.lowercased()
        editor.slug = ""
        editor.updatedAt = nil
        editor.title = editor.title.trimmingCharacters(in: .whitespacesAndNewlines) + "（冲突副本）"
        editorOriginalArticle = nil
        selectedSlug = nil
        selectedArticle = nil
        articleSourceConflict = nil
        editorAutosaveStatus = NativeLocalization.text("将保存为新文章")
        errorMessage = nil
        section = .editor
    }

    func deleteSelected() async {
        guard !isBackingUp else { return }
        guard let article = selectedArticle else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NativeLocalization.text("将这篇文章移入回收站？")
        alert.informativeText = NativeLocalization.text("文章和关联的本地媒体会保留 30 天，可在回收站中恢复，之后自动永久删除。")
        alert.addButton(withTitle: NativeLocalization.text("移入回收站"))
        alert.addButton(withTitle: NativeLocalization.text("取消"))
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let loadingID = loadingOperations.begin(.trash)
        defer { loadingOperations.end(loadingID) }
        do {
            try await store.deleteArticle(slug: article.slug, expectedUpdatedAt: article.updatedAt)
            articleTabs.removeAll(where: { $0.slug == article.slug })
            recentArticleSlugs.removeAll(where: { $0 == article.slug })
            selectedArticle = nil
            selectedArticleRelations = .empty
            articleComments = []
            pendingArticleCommentSelection = nil
            selectedSlug = nil
            let nextTabID = articleTabs.first?.id
            activeArticleTabID = nil
            try await reloadAfterArticleLibraryMutation(
                refreshesTrash: true,
                refreshesActivity: true
            )
            if let nextTabID {
                activateArticleTab(nextTabID)
            } else {
                section = .articles
            }
            persistArticleNavigationState()
            scheduleBackup()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func restoreTrash(_ item: NativeTrashItem, onRestored: @escaping () -> Void = {}) -> Task<Void, Never>? {
        performTrashMutation(restoring: item.kind, onSuccess: onRestored) { store in
            try await store.restoreTrash(item)
        }
    }

    func permanentlyDeleteTrash(_ item: NativeTrashItem) {
        performTrashMutation { store in
            try await store.permanentlyDeleteTrash(item)
        }
    }

    func emptyTrash() {
        performTrashMutation { store in
            try await store.emptyTrash()
        }
    }

    @discardableResult
    private func performTrashMutation(
        restoring kind: NativeTrashKind? = nil,
        onSuccess: @escaping () -> Void = {},
        _ mutation: @escaping (LocalBlogStore) async throws -> Void
    ) -> Task<Void, Never>? {
        guard !isBackingUp, !isSwitchingWorkspace, !loadingOperations.contains(.trash) else { return nil }
        let activeStore = store
        let workspace = workspaceGeneration
        let loadingID = loadingOperations.begin(.trash)
        return Task {
            defer { loadingOperations.end(loadingID) }
            @MainActor
            func isCurrent() -> Bool {
                !Task.isCancelled && workspace == workspaceGeneration && store === activeStore
            }
            do {
                try await mutation(activeStore)
                guard isCurrent() else { return }
                switch kind {
                case .article:
                    try await reloadArticleLibraryState()
                case .moment:
                    if loadedAncillaryDomains.contains(.moments) || ancillaryDomainTasks[.moments] != nil {
                        try await reloadMomentFeed(refreshesFacets: true)
                    } else {
                        let count = try await activeStore.countMoments(matching: .all)
                        guard isCurrent() else { return }
                        if !loadedAncillaryDomains.contains(.moments) { totalMomentCount = count }
                    }
                case nil:
                    break
                }
                guard isCurrent() else { return }
                try await refreshTrash()
                guard isCurrent() else { return }
                if kind != nil { try await refreshActivity() }
                guard isCurrent() else { return }
                scheduleBackup()
                errorMessage = nil
                onSuccess()
            } catch {
                guard isCurrent() else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func chooseAndUpload(
        kind: NativeMediaUploadKind,
        forArticle slug: String? = nil,
        banner: Bool = false
    ) {
        guard !isBackingUp else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = kind == .video ? [.movie] : [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let activeStore = store
        let destination = slug.map(NativeMediaUploadDestination.article(slug:)) ?? .inbox
        Task {
            let generation = beginUpload()
            defer { endUpload() }
            do {
                guard let uploaded = try await NativeMediaUpload.files(
                    [url],
                    kind: kind,
                    destination: destination,
                    store: activeStore
                ).first else { return }
                guard generation == workspaceGeneration else {
                    try? await activeStore.discardUnreferencedMedia([uploaded])
                    return
                }
                if banner {
                    replaceEditorBanner(
                        NativeBanner(
                            alt: url.deletingPathExtension().lastPathComponent,
                            name: uploaded.name,
                            size: uploaded.size,
                            url: uploaded.url
                        )
                    )
                } else {
                    editor.media.append(uploaded)
                }
                try await refreshActivity()
                scheduleBackup()
            } catch {
                guard generation == workspaceGeneration else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func removeEditorMedia(_ media: NativeMedia) {
        editor.media.removeAll { $0.id == media.id }
        queueEditorMediaCleanup(media)
    }

    func toggleArticleTagFilter(_ tag: String) {
        let normalized = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }

        if let selectedTag = selectedArticleTags.first(where: {
            $0.caseInsensitiveCompare(normalized) == .orderedSame
        }) {
            selectedArticleTags.remove(selectedTag)
        } else {
            selectedArticleTags.insert(normalized)
        }
    }

    func isArticleTagSelected(_ tag: String) -> Bool {
        selectedArticleTags.contains {
            $0.caseInsensitiveCompare(tag) == .orderedSame
        }
    }

    func showArticles(tag: String) {
        let normalized = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        selectedArticleTags = [normalized]
        section = .articles
    }

    func clearArticleFilters() {
        searchText = ""
        updateArticleListSearch("")
        selectedArticleTags = []
    }

    func publishMoment() {
        guard authorizeFirstPartyModule(
            PublishingFirstPartyModule.id,
            permission: .contentPublish,
            action: "发布动态"
        ) else { return }
        recordFirstPartyModuleEvent(
            moduleID: PublishingFirstPartyModule.id,
            name: "publishing.requested",
            payload: ["kind": "moment"]
        )
        guard !isBackingUp else {
            errorMessage = NativeLocalization.text("备份进行中，请稍后再发布。")
            return
        }
        guard !momentDraft.isEmpty else {
            errorMessage = NativeStoreError.invalidMoment.localizedDescription
            return
        }
        do {
            try FirstPartyPublicationPolicy.validate(.init(
                kind: .moment,
                body: momentDraft.text,
                attachmentCount: momentDraft.images.count
            ))
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        guard !isPublishingMoment, !isUploadingMedia else { return }
        let submitted = momentDraft
        let submittedID = editingMomentID
        let generation = workspaceGeneration
        let targetStore = store
        let previous = moments.first { $0.id == submittedID }
        momentComposer.saveMessage = nil
        isPublishingMoment = true

        Task {
            defer { isPublishingMoment = false }
            do {
                let saved: NativeMoment
                if let submittedID {
                    guard let version = submitted.baseUpdatedAt else { throw NativeStoreError.conflict }
                    saved = try await targetStore.updateMoment(
                        id: submittedID,
                        text: submitted.text,
                        textRuns: submitted.textRuns,
                        images: submitted.images,
                        expectedUpdatedAt: version,
                        isPrivate: submitted.isPrivate
                    )
                    guard targetStore === store else { return }
                    if generation == workspaceGeneration, let index = moments.firstIndex(where: { $0.id == saved.id }) {
                        if saved.isPrivate, !privacyModeEnabled {
                            moments.remove(at: index)
                        } else {
                            moments[index] = saved
                        }
                    }
                } else {
                    saved = try await targetStore.saveMoment(
                        text: submitted.text,
                        textRuns: submitted.textRuns,
                        images: submitted.images,
                        isPrivate: submitted.isPrivate
                    )
                    guard targetStore === store else { return }
                    if generation == workspaceGeneration, privacyModeEnabled || !saved.isPrivate {
                        moments.insert(saved, at: 0)
                    }
                }
                // Visibility changes cancel view refreshes, not the committed write.
                scheduleBackup()
                if generation != workspaceGeneration, submitted.isPrivate || submittedID != nil,
                   var hiddenDraft = concealedMomentDrafts.removeValue(forKey: submittedID ?? "") {
                    if hiddenDraft != submitted {
                        hiddenDraft.baseUpdatedAt = saved.updatedAt
                        concealedMomentDrafts[saved.id] = hiddenDraft
                    }
                } else if editingMomentID == submittedID, momentDraft == submitted {
                    editingMomentID = nil
                    momentDraft = NativeMomentDraft()
                } else if editingMomentID == submittedID, !momentDraft.isEmpty {
                    momentDraft.baseUpdatedAt = saved.updatedAt
                    if !saved.isPrivate || privacyModeEnabled {
                        editingMomentID = saved.id
                    } else {
                        concealedMomentDrafts[saved.id] = momentDraft
                        editingMomentID = nil
                        momentDraft = NativeMomentDraft()
                    }
                }
                momentComposer.saveMessage = submittedID == nil
                    ? NativeLocalization.text("微博已发布。")
                    : NativeLocalization.text("微博修改已保存。")
                if editingMomentID == saved.id, momentDraft != submitted {
                    momentComposer.saveMessage = NativeLocalization.text("微博已保存，后续输入仍待保存。")
                }
                if (previous?.isPrivate ?? false) != saved.isPrivate {
                    NativeWorkspaceWindows.reloadAfterContentPrivacyChange(in: store.rootURL, excluding: self, momentIDs: [saved.id])
                }
                if saved.isPrivate, !privacyModeEnabled { invalidateContentPreviews() }
                guard generation == workspaceGeneration else {
                    schedulePrivacyReload()
                    return
                }
                try await reloadMomentFeed(refreshesFacets: true)
                try await refreshActivity()
                guard generation == workspaceGeneration else { return }
                errorMessage = nil
                recordFirstPartyModuleEvent(
                    moduleID: PublishingFirstPartyModule.id,
                    name: "publishing.completed",
                    payload: ["kind": "moment", "id": saved.id]
                )
            } catch {
                guard generation == workspaceGeneration else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func uploadPastedImage(_ image: NSImage, placeholder: String) {
        guard !isBackingUp else { return }
        let activeStore = store
        let destination = editor.slug.isEmpty
            ? NativeMediaUploadDestination.inbox
            : .article(slug: editor.slug)
        Task {
            let generation = beginUpload()
            defer { endUpload() }
            do {
                guard let uploaded = try await NativeMediaUpload.images(
                    [image],
                    destination: destination,
                    temporaryNamePrefix: "pasted-image",
                    invalidImageMessage: "无法读取剪贴板中的图片。",
                    store: activeStore
                ).first else { return }
                guard generation == workspaceGeneration else {
                    try? await activeStore.discardUnreferencedMedia([uploaded])
                    return
                }
                editor.media.append(uploaded)
                replacePastedImage(placeholder, with: "![粘贴的图片](\(uploaded.url))")
                try await refreshActivity()
                scheduleBackup()
            } catch {
                guard generation == workspaceGeneration else { return }
                replacePastedImage(placeholder, with: "[图片粘贴失败]")
                errorMessage = error.localizedDescription
            }
        }
    }

    func openMedia(_ media: NativeMedia) {
        Task {
            guard let url = await store.mediaURL(for: media.url) else { return }
            NSWorkspace.shared.open(url)
        }
    }

    func videoTimestampLabel(for media: NativeMedia) -> String? {
        guard media.isVideo,
              let seconds = NativeVideoPlaybackCoordinator.shared.resumePosition(
                for: media.url,
                duration: 0
              ) else { return nil }
        return NativeInlineVideoPlayerModel.timeLabel(seconds)
    }

    func insertVideoTimestamp(_ media: NativeMedia) {
        guard let timestamp = videoTimestampLabel(for: media) else {
            errorMessage = NativeLocalization.text("请先播放视频，再插入时间点。")
            return
        }
        let insertion = "视频《\(media.name)》@ \(timestamp)"
        if RichArticleDocument.isHTML(editor.body) {
            editor.body = RichArticleDocument.appending(insertion, to: editor.body)
            scheduleEditorAutosave()
            return
        }
        let source = editor.body as NSString
        let location = min(max(0, editorBodySelection.location), source.length)
        let length = min(max(0, editorBodySelection.length), source.length - location)
        let selection = NSRange(location: location, length: length)
        editor.body = source.replacingCharacters(in: selection, with: insertion)
        editorBodySelection = NSRange(
            location: location + (insertion as NSString).length,
            length: 0
        )
        scheduleEditorAutosave()
    }

    func beginUpload() -> Int {
        uploadCount += 1
        isUploadingMedia = true
        return workspaceGeneration
    }

    func endUpload() {
        uploadCount = max(0, uploadCount - 1)
        isUploadingMedia = uploadCount > 0
    }

    private var hasRecoverableEditorContent: Bool {
        !editor.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || RichArticleDocument.hasContent(editor.body)
            || !editor.excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !editor.tags.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || editor.category != "Notes"
            || !editor.properties.isEmpty
            || editor.status != .draft
            || editor.isPrivate
            || editor.banner != nil
            || !editor.media.isEmpty
    }

    var editorRevisionSnapshot: NativeArticleRevisionSnapshot {
        NativeArticleRevisionSnapshot(
            banner: editor.banner,
            body: editor.body,
            category: editor.category,
            excerpt: editor.excerpt,
            media: editor.media,
            status: editor.status,
            tags: NativeArticleTag.parse(editor.tags),
            title: editor.title,
            articleUpdatedAt: editor.updatedAt,
            properties: editor.properties,
            isPrivate: editor.isPrivate
        )
    }

    private func performEditorAutosave() async {
        guard storageReady, isEditorDirty, hasRecoverableEditorContent else { return }
        guard !isLoading, !isSwitchingWorkspace, !isSaving, !isPublishingMoment, !isUploadingMedia else {
            scheduleEditorAutosave()
            return
        }

        let recoveryID = editor.recoveryID
        let slug = editor.slug.isEmpty ? nil : editor.slug
        let snapshot = editorRevisionSnapshot
        let generation = workspaceGeneration
        let activeStore = store
        isEditorAutosaving = true
        defer { isEditorAutosaving = false }

        do {
            let revision = try await activeStore.saveArticleAutosave(
                draftKey: recoveryID,
                articleSlug: slug,
                snapshot: snapshot
            )
            guard !Task.isCancelled, generation == workspaceGeneration,
                  editor.recoveryID == recoveryID, editorRevisionSnapshot == snapshot else { return }
            editorAutosaveStatus = NativeLocalization.text("已自动保存：\(revision.updatedAt.nativeDateLabel)")
            scheduleCompatibilityExportVerification(for: activeStore)
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, generation == workspaceGeneration,
                  editor.recoveryID == recoveryID, editorRevisionSnapshot == snapshot else { return }
            editorAutosaveStatus = NativeLocalization.text("自动保存失败")
            errorMessage = NativeLocalization.text("自动保存失败：\(error.localizedDescription)")
        }
    }

    private func restoreLatestAutosaveIfNeeded(for article: NativeArticle) {
        editorRecoveryTask?.cancel()
        let generation = workspaceGeneration
        let navigationGeneration = articleNavigationGeneration
        let initialDraft = editor
        let activeStore = store
        editorRecoveryTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard let revision = try await activeStore.latestArticleAutosave(articleSlug: article.slug),
                      !Task.isCancelled, !isSaving,
                      generation == workspaceGeneration,
                      navigationGeneration == articleNavigationGeneration,
                      editor == initialDraft,
                      revision.snapshot != NativeArticleRevisionSnapshot(article: article),
                      let autosavedAt = NativeTimestamp.date(from: revision.updatedAt),
                      let articleUpdatedAt = NativeTimestamp.date(from: article.updatedAt),
                      autosavedAt > articleUpdatedAt else { return }

                editor = editorDraft(
                    from: revision.snapshot,
                    recoveryID: article.slug,
                    slug: article.slug,
                    expectedUpdatedAt: article.updatedAt
                )
                editorAutosaveStatus = NativeLocalization.text("已恢复自动保存：\(revision.updatedAt.nativeDateLabel)")
            } catch {
                guard !Task.isCancelled, generation == workspaceGeneration,
                      navigationGeneration == articleNavigationGeneration,
                      editor == initialDraft else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func restoreLatestUnsavedArticleDraftIfNeeded(onlyPrivate: Bool = false) async throws {
        guard !Task.isCancelled, !isSaving, !isEditorDirty else { return }
        let generation = workspaceGeneration
        let navigationGeneration = articleNavigationGeneration
        let initialDraft = editor
        let activeStore = store
        func canRestore() -> Bool {
            !Task.isCancelled && !isSaving && generation == workspaceGeneration
                && navigationGeneration == articleNavigationGeneration && editor == initialDraft
        }
        guard let revision = try await activeStore.latestUnsavedArticleAutosave(onlyPrivate: onlyPrivate), canRestore() else { return }
        let revisions = try await activeStore.listArticleRevisions(articleSlug: nil, draftKey: revision.draftKey)
        guard canRestore() else { return }
        editorOriginalArticle = nil
        pendingEditorMediaCleanup = []
        selectedSlug = nil
        selectedArticle = nil
        selectedArticleRelations = .empty
        articleComments = []
        pendingArticleCommentSelection = nil
        editor = editorDraft(
            from: revision.snapshot,
            recoveryID: revision.draftKey,
            slug: "",
            expectedUpdatedAt: nil
        )
        articleRevisions = revisions
        editorAutosaveStatus = NativeLocalization.text("已恢复自动保存：\(revision.updatedAt.nativeDateLabel)")
        section = .editor
    }

    private func editorDraft(
        from snapshot: NativeArticleRevisionSnapshot,
        recoveryID: String,
        slug: String,
        expectedUpdatedAt: String?
    ) -> NativeEditorDraft {
        NativeEditorDraft(
            recoveryID: recoveryID,
            slug: slug,
            title: snapshot.title,
            category: snapshot.category,
            excerpt: snapshot.excerpt,
            tags: articleTagText(snapshot.tags),
            body: snapshot.body,
            banner: snapshot.banner,
            media: snapshot.media,
            properties: snapshot.properties,
            status: snapshot.status,
            updatedAt: expectedUpdatedAt,
            isPrivate: snapshot.isPrivate || editorOriginalArticle?.isPrivate == true
        )
    }

    private func discardArticleAutosaves(draftKey: String, newerThan timestamp: String?) {
        let sourceStore = store
        Task {
            do {
                try await sourceStore.discardArticleAutosaves(draftKey: draftKey, newerThan: timestamp)
                if sourceStore === store { scheduleBackup() }
            } catch {
                if sourceStore === store { errorMessage = error.localizedDescription }
            }
        }
    }

    var isEditorDirty: Bool {
        if editor.isNew {
            return hasRecoverableEditorContent
        }
        guard let original = editorOriginalArticle else { return false }
        return editor.isPrivate != original.isPrivate
            || editor.title != original.title
            || editor.body != original.body
            || editor.excerpt != original.excerpt
            || editor.category != original.category
            || !articleTagsEqual(NativeArticleTag.parse(editor.tags), original.tags)
            || editor.banner != original.banner
            || editor.media != original.media
            || editor.properties != original.properties
            || editor.status != original.status
    }

    private func articleTagText(_ tags: [String]) -> String {
        NativeArticleTag.normalized(tags).map { "#\($0)" }.joined(separator: " ")
    }

    private func articleTagsEqual(_ lhs: [String], _ rhs: [String]) -> Bool {
        NativeArticleTag.normalized(lhs).map(NativeTagIdentity.facet)
            == NativeArticleTag.normalized(rhs).map(NativeTagIdentity.facet)
    }

    private func confirmDiscardUnsavedWork(includingMomentDraft: Bool = false) -> Bool {
        let willDiscardMomentDraft = includingMomentDraft && isMomentDraftDirty
        let willDiscardQuestionAnswerDraft = includingMomentDraft && !questionAnswerDraft.isEmpty
        let willDiscardDashboard = includingMomentDraft && dashboardEditing.draft.map { $0 != dashboard } == true
        guard isEditorDirty || willDiscardMomentDraft || willDiscardQuestionAnswerDraft || willDiscardDashboard else { return true }
        let alert = NSAlert()
        alert.messageText = NativeLocalization.text("放弃未保存的修改？")
        let draftCount = [isEditorDirty, willDiscardMomentDraft, willDiscardQuestionAnswerDraft, willDiscardDashboard]
            .filter { $0 }.count
        if draftCount > 1 {
            alert.informativeText = NativeLocalization.text("当前有多份草稿包含未保存的内容或媒体。")
        } else if willDiscardDashboard {
            alert.informativeText = NativeLocalization.string(NativeLocalization.text("首页还有未保存的模块或布局修改。"), language: NativeLocalization.currentLanguage)
        } else if willDiscardQuestionAnswerDraft {
            alert.informativeText = NativeLocalization.text("当前回答草稿还有未发布的文字或图片。")
        } else if willDiscardMomentDraft {
            alert.informativeText = NativeLocalization.text("当前微博草稿还有未发布的内容或媒体。")
        } else {
            alert.informativeText = NativeLocalization.text("当前文章还有未保存的标题、正文或附件。")
        }
        alert.addButton(withTitle: NativeLocalization.text("放弃"))
        alert.addButton(withTitle: NativeLocalization.text("继续编辑"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func editorDraftMedia() -> [NativeMedia] {
        let banner = editor.banner.map {
            NativeMedia(kind: "image", name: $0.name, size: $0.size, url: $0.url)
        }
        return editor.media + (banner.map { [$0] } ?? [])
    }

    private func replaceEditorBanner(_ banner: NativeBanner) {
        if let previous = editor.banner, previous.url != banner.url {
            queueEditorMediaCleanup(
                NativeMedia(kind: "image", name: previous.name, size: previous.size, url: previous.url)
            )
        }
        editor.banner = banner
    }

    private func queueEditorMediaCleanup(_ media: NativeMedia) {
        guard !pendingEditorMediaCleanup.contains(where: { $0.id == media.id }) else { return }
        pendingEditorMediaCleanup.append(media)
        if editor.isNew {
            discardUnreferencedMedia([media])
        }
    }

    func discardUnreferencedMedia(_ media: [NativeMedia]) {
        guard !media.isEmpty else { return }
        let sourceStore = store
        Task {
            try? await sourceStore.discardUnreferencedMedia(media)
        }
    }

    private func discardCurrentMomentDraft() async {
        let discardedMedia = momentDraft.images
        editingMomentID = nil
        momentDraft = NativeMomentDraft()
        guard !discardedMedia.isEmpty else { return }
        let sourceStore = store
        try? await sourceStore.discardUnreferencedMedia(discardedMedia)
    }

    private func discardCurrentQuestionAnswerDraft() async {
        let discardedMedia = questionSession.discardAnswerDraft()
        guard !discardedMedia.isEmpty else { return }
        let sourceStore = store
        try? await sourceStore.discardUnreferencedMedia(discardedMedia)
    }

    private func discardCurrentEditorDraft() async {
        editorRecoveryTask?.cancel()
        let discardsDirtyEditor = isEditorDirty
        let recoveryID = editor.recoveryID
        let discardedMedia = editorDraftMedia() + pendingEditorMediaCleanup
        pendingEditorMediaCleanup = []
        let sourceStore = store
        if discardsDirtyEditor {
            try? await sourceStore.discardArticleAutosaves(
                draftKey: recoveryID,
                newerThan: editorOriginalArticle?.updatedAt
            )
        }
        guard !discardedMedia.isEmpty else { return }
        try? await sourceStore.discardUnreferencedMedia(discardedMedia)
    }

    private func replacePastedImage(_ placeholder: String, with replacement: String) {
        guard editor.body.contains(placeholder) else { return }
        editor.body = editor.body.replacingOccurrences(of: placeholder, with: replacement)
    }

    func activityWindowStart(now: Date = Date()) -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -364, to: today) ?? today
    }

    func startTrashCleanupLoop() {
        guard claimBackgroundMaintenanceOwnership(), trashCleanupTask == nil else { return }
        trashCleanupTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60 * 60 * 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                try? await self.store.performMaintenance()
                try? await self.refreshTrash()
            }
        }
    }

    func claimBackgroundMaintenanceOwnership() -> Bool {
        if let owner = Self.backgroundMaintenanceOwner {
            return owner === self
        }
        Self.backgroundMaintenanceOwner = self
        return true
    }

    private func refreshTrash() async throws {
        let activeStore = store
        let workspace = workspaceGeneration
        let items = try await activeStore.listTrash()
        guard !Task.isCancelled, workspace == workspaceGeneration, store === activeStore else { return }
        trashItems = items
        loadedAncillaryDomains.insert(.trash)
    }
}
