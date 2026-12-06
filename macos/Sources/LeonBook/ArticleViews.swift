import AVKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - Reader and tabs

struct ArticleReaderView: View {
    @Environment(\.nativeAppPalette) private var appPalette

    @ObservedObject var model: NativeAppModel
    @ObservedObject var workspaceLayout: NativeWorkspaceLayoutState
    @ObservedObject var readingPreferences: NativeReadingPreferences
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var isPresentingHistory = false
    @State private var isPresentingCompactInspector = false
    @State private var readerInspectorDragStart: Double?

    var body: some View {
        VStack(spacing: 0) {
            if !model.articleTabs.isEmpty {
                ArticleTabBar(model: model)
                Divider()
            }

            Group {
                if let article = model.selectedArticle {
                    let document = NativeMarkdownArticleDocumentCache.shared.document(for: article.body)
                    let outline = document.outline
                    GeometryReader { proxy in
                        let usesCompactInspector = proxy.size.width < 980
                        ScrollViewReader { scrollProxy in
                            HStack(spacing: 0) {
                                articleScroll(
                                    article: article,
                                    document: document,
                                    usesCompactInspector: usesCompactInspector
                                )

                                if !usesCompactInspector && workspaceLayout.isReaderInspectorVisible {
                                    Rectangle()
                                        .fill(appPalette.sidebar)
                                        .frame(width: 7)
                                        .overlay { appPalette.border.frame(width: 1) }
                                        .contentShape(Rectangle())
                                        .onHover { hovering in
                                            if hovering { NSCursor.resizeLeftRight.push() }
                                            else { NSCursor.pop() }
                                        }
                                        .gesture(
                                            DragGesture()
                                                .onChanged { value in
                                                    if readerInspectorDragStart == nil {
                                                        readerInspectorDragStart = workspaceLayout.readerInspectorWidth
                                                    }
                                                    let start = readerInspectorDragStart
                                                        ?? workspaceLayout.readerInspectorWidth
                                                    workspaceLayout.readerInspectorWidth = min(
                                                        max(start - Double(value.translation.width), 260),
                                                        480
                                                    )
                                                }
                                                .onEnded { _ in readerInspectorDragStart = nil }
                                        )
                                    ArticleInspectorView(
                                        model: model,
                                        selectedPane: $workspaceLayout.readerInspectorPane,
                                        article: article,
                                        outline: outline,
                                        relations: model.selectedArticleRelations,
                                        globalGraph: model.articleGraph,
                                        onClose: { workspaceLayout.isReaderInspectorVisible = false },
                                        onSelectOutline: { item in
                                            withAnimation(.easeInOut(duration: 0.2)) {
                                                scrollProxy.scrollTo(item.id, anchor: .top)
                                            }
                                        },
                                        onSelectCommentAnchor: { anchorID in
                                            withAnimation(.easeInOut(duration: 0.2)) {
                                                scrollProxy.scrollTo(anchorID, anchor: .top)
                                            }
                                        },
                                        onOpenArticle: model.openArticleLink,
                                        onConvertUnlinkedMention: model.convertUnlinkedMention
                                    )
                                    .frame(width: CGFloat(workspaceLayout.readerInspectorPane == .ai
                                                         ? max(workspaceLayout.readerInspectorWidth, 340)
                                                         : workspaceLayout.readerInspectorWidth))
                                }
                            }
                            .onChange(of: model.articleScrollRevision) { _ in
                                guard let anchorID = model.consumePendingArticleScrollAnchor() else { return }
                                DispatchQueue.main.async {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        scrollProxy.scrollTo(anchorID, anchor: .top)
                                    }
                                }
                            }
                            .sheet(isPresented: $isPresentingCompactInspector) {
                                ArticleInspectorView(
                                    model: model,
                                    selectedPane: $workspaceLayout.readerInspectorPane,
                                    article: article,
                                    outline: outline,
                                    relations: model.selectedArticleRelations,
                                    globalGraph: model.articleGraph,
                                    onClose: { isPresentingCompactInspector = false },
                                    onSelectOutline: { item in
                                        isPresentingCompactInspector = false
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            scrollProxy.scrollTo(item.id, anchor: .top)
                                        }
                                    },
                                    onSelectCommentAnchor: { anchorID in
                                        isPresentingCompactInspector = false
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            scrollProxy.scrollTo(anchorID, anchor: .top)
                                        }
                                    },
                                    onOpenArticle: { slug in
                                        isPresentingCompactInspector = false
                                        model.openArticleLink(slug)
                                    },
                                    onConvertUnlinkedMention: model.convertUnlinkedMention
                                )
                                .frame(width: 390, height: 680)
                            }
                        }
                    }
                } else {
                    EmptyState(title: "选择一篇文章", message: "从文章库选择要阅读的文章。", actionTitle: "前往全部文章", action: model.showAllArticles)
                }
            }
        }
        .sheet(isPresented: $isPresentingHistory) {
            ArticleHistoryView(model: model)
        }
    }

    private func articleScroll(
        article: NativeArticle,
        document: NativeMarkdownArticleDocument,
        usesCompactInspector: Bool
    ) -> some View {
        ScrollView {
            // The body is one self-sizing web view; measure every section so
            // scrolling cannot change estimated content height.
            VStack(alignment: .leading, spacing: 24) {
                ArticlePathBreadcrumb(
                    sourceRelativePath: article.sourceRelativePath,
                    draftFolderPath: nil,
                    showsCreateArticle: !model.isMarkdownSourceReadOnly,
                    onSelectRoot: { model.showAllArticles() },
                    onSelectFolder: { model.showArticleFolder($0) },
                    onCreateArticle: { model.newArticle(inFolder: $0) }
                )

                readerActions(article: article, outline: document.outline, usesCompactInspector: usesCompactInspector)

                Text(article.title)
                    .font(readingPreferences.profile.bodyFont.swiftUIFont(size: 32, weight: .semibold))
                    .id(NativeArticleCommentAnchor.articleTopID)
                HStack(spacing: 12) {
                    if article.isPrivate {
                        Label("私密", nativeIcon: "lock.fill", iconSize: 12)
                    }
                    Text(article.category)
                    Text("·")
                    Text(NativeLocalization.text("更新于 \(article.updatedAt.nativeDateLabel)"))
                    if let wordCount = article.wordCount { Text(NativeLocalization.text("· \(wordCount) 字")) }
                    Text("· \(article.pageViews) PV")
                }
                .font(.callout)
                .foregroundStyle(.secondary)

                if !article.tags.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        NativeIcon.image("tag.fill")
                            .foregroundStyle(.tint)
                        ForEach(article.tags, id: \.self) { tag in
                            Button {
                                model.showArticles(tag: tag)
                            } label: {
                                Text("#\(tag)")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(NativeLocalization.text("查看标签 #\(tag) 的文章"))
                        }
                    }
                }

                if !article.excerpt.isEmpty {
                    Text(article.excerpt)
                        .font(readingPreferences.profile.bodyFont.swiftUIFont(
                            size: readingPreferences.typography.fontSize + 2
                        ))
                        .foregroundStyle(.secondary)
                }

                if let banner = article.banner {
                    NativeImageView(url: banner.url, alt: banner.alt, store: model.store)
                }

                Divider()
                if RichArticleDocument.isHTML(article.body) {
                    RichArticleReader(
                        bodyHTML: article.body, store: model.store,
                        sourceRelativePath: article.sourceRelativePath,
                        fontSize: readingPreferences.typography.fontSize,
                        onOpenLink: { url in
                            if url.scheme == "leonbook" { model.handleAutomationURL(url) }
                            else { NSWorkspace.shared.open(url) }
                        },
                        onSelectText: { selectedText in
                            guard model.selectedArticle?.slug == article.slug else { return }
                            model.prepareArticleComment(from: selectedText, in: article.body)
                        }
                    )
                } else {
                MarkdownArticleBody(
                    document: document,
                    store: model.store,
                    articleLinkCollection: model.articleLinkCollection,
                    sourceRelativePath: article.sourceRelativePath,
                    rootArticleSlug: article.slug,
                    onOpenArticle: model.openArticleLink,
                    onToggleTask: { lineIndex, completed in
                        model.toggleArticleTask(
                            article: article,
                            lineIndex: lineIndex,
                            completed: completed
                        )
                    }
                )
                .background {
                    ArticleTextSelectionObserver { selectedText in
                        guard model.selectedArticle?.slug == article.slug else { return }
                        model.prepareArticleComment(from: selectedText, in: article.body)
                    }
                }
                }

                let embeddedAttachmentURLs = document.embeddedAttachmentURLs
                let attachmentMedia = article.media.filter { !embeddedAttachmentURLs.contains($0.url) }
                if !attachmentMedia.isEmpty {
                    Divider()
                    Text("媒体").font(.headline)
                    ForEach(attachmentMedia) { media in
                        if media.isVideo {
                            InlineVideoPlayer(media: media, store: model.store)
                        } else if media.isImage {
                            NativeImageView(url: media.url, alt: media.name, store: model.store)
                        } else {
                            Button {
                                model.openMedia(media)
                            } label: {
                                Label(media.name, nativeIcon: "doc.fill")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .help("打开导入的附件")
                        }
                    }
                }
            }
            .frame(maxWidth: CGFloat(readingPreferences.profile.readingWidth), alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(42)
        }
        .background(readingPreferences.profile.theme.background(system: systemColorScheme, palette: appPalette))
        .environment(
            \.colorScheme,
            readingPreferences.profile.theme.colorScheme(system: systemColorScheme)
        )
        .environment(\.nativeReadingTypography, readingPreferences.typography)
    }

    private func readerActions(
        article: NativeArticle,
        outline: [MarkdownOutlineItem],
        usesCompactInspector: Bool
    ) -> some View {
        let isBookmarked = model.isBookmarked(.article(slug: article.slug))
        let isInspectorVisible = usesCompactInspector
            ? isPresentingCompactInspector : workspaceLayout.isReaderInspectorVisible

        return HStack(spacing: 12) {
            Label(
                LocalizedStringKey(article.status.label),
                nativeIcon: article.status == .published ? "checkmark.circle" : "pencil.circle", iconSize: 12
            )
            .font(.system(size: 12))
            .foregroundStyle(appPalette.textSecondary)
            Spacer(minLength: 8)

            HStack(spacing: 4) {
                if let summary = model.articleSummary(for: article.slug) {
                    Button { model.toggleArticleBookmark(summary) } label: {
                        ArticleActionIcon(kind: .bookmark)
                            .foregroundStyle(isBookmarked ? appPalette.accent : appPalette.textSecondary)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(NativeChromeIconButtonStyle(isSelected: isBookmarked))
                    .accessibilityLabel(Text(LocalizedStringKey(isBookmarked ? "取消收藏" : "收藏文章")))
                    .accessibilityAddTraits(isBookmarked ? .isSelected : [])
                    .help(Text(LocalizedStringKey(isBookmarked ? "取消收藏" : "收藏文章")))
                }

                NativeWorkspaceLayoutMenu(model: model, workspaceLayout: workspaceLayout, usesArticleActionIcon: true)
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .tint(appPalette.textSecondary)
                    .fixedSize()

                if let summary = model.articleSummary(for: article.slug) {
                    ArticleExportButton(articles: [summary], store: model.store, compact: true)
                        .buttonStyle(NativeChromeIconButtonStyle())
                }

                EmailContentButton(content: { .article(article) }, store: model.store, compact: true)
                    .buttonStyle(NativeChromeIconButtonStyle())

                Button {
                    workspaceLayout.readerInspectorPane = .ai
                    if usesCompactInspector { isPresentingCompactInspector = true }
                    else { workspaceLayout.isReaderInspectorVisible = true }
                } label: {
                    NativeIcon.image("sparkles", size: 14).frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(NativeChromeIconButtonStyle(isSelected: isInspectorVisible && workspaceLayout.readerInspectorPane == .ai))
                .help("AI 阅读助手").accessibilityLabel("AI 阅读助手")

                Button {
                    if usesCompactInspector { isPresentingCompactInspector.toggle() }
                    else { workspaceLayout.isReaderInspectorVisible.toggle() }
                } label: {
                    ArticleActionIcon(kind: .inspector)
                        .foregroundStyle(isInspectorVisible ? appPalette.accent : appPalette.textSecondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(NativeChromeIconButtonStyle(isSelected: isInspectorVisible))
                .accessibilityLabel("文章面板")
                .accessibilityAddTraits(isInspectorVisible ? .isSelected : [])
                .help("文章面板")

                Menu {
                    if !outline.isEmpty {
                        Menu("收藏标题") {
                            ForEach(outline) { heading in
                                Button { model.bookmarkHeading(article: article, heading: heading) } label: {
                                    let target = NativeBookmarkTarget.heading(
                                        slug: article.slug, heading: heading.title, anchorID: heading.id
                                    )
                                    Label(heading.title, nativeIcon: model.isBookmarked(target) ? "bookmark.fill" : "textformat.size")
                                }
                            }
                        }
                    }
                    Button(
                        LocalizedStringKey(article.isPrivate ? "取消私密" : "设为私密"),
                        nativeIcon: article.isPrivate ? "lock.open" : "lock"
                    ) {
                        Task { await model.changeArticlePrivacy(article) }
                    }
                    .disabled(model.isSaving || model.isBackingUp)

                    Button("版本历史", nativeIcon: "clock.arrow.circlepath") {
                        model.refreshArticleHistory()
                        isPresentingHistory = true
                    }
                    Divider()
                    Button("移入回收站", nativeIcon: "trash", role: .destructive) {
                        Task { await model.deleteSelected() }
                    }
                    .disabled(model.isMarkdownSourceReadOnly || model.isBackingUp)
                } label: {
                    Label {
                        Text("页面操作")
                    } icon: {
                        ArticleActionIcon.menuImage(kind: .more)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                }
                .labelStyle(.iconOnly)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(appPalette.textSecondary)
                .fixedSize()
                .help("页面操作")

                Button("编辑") { model.editSelected() }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .font(.system(size: 12, weight: .medium))
                    .disabled(model.isMarkdownSourceReadOnly || model.isSaving || model.isUploadingMedia || model.isBackingUp)
            }
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .foregroundStyle(appPalette.textSecondary)
    }

}

private struct ArticleTabBar: View {
    @Environment(\.nativeAppPalette) private var appPalette

    @ObservedObject var model: NativeAppModel

    var body: some View {
        HStack(spacing: 8) {
            Button(action: model.navigateArticleBack) {
                NativeIcon.image("chevron.left")
            }
            .buttonStyle(.borderless)
            .disabled(!model.canNavigateArticleBack)
            .help("后退（⌘[）")

            Button(action: model.navigateArticleForward) {
                NativeIcon.image("chevron.right")
            }
            .buttonStyle(.borderless)
            .disabled(!model.canNavigateArticleForward)
            .help("前进（⌘]）")

            Menu {
                if model.recentArticles.isEmpty {
                    Text("还没有最近文章")
                } else {
                    ForEach(model.recentArticles) { article in
                        Menu(article.title) {
                            Button("在当前标签页打开") { model.openArticleLink(article.slug) }
                            Button("在新标签页打开") {
                                model.openArticleLinkInNewTab(article.slug)
                            }
                        }
                    }
                }
            } label: {
                Label("最近文章", nativeIcon: "clock.arrow.circlepath")
            }
            .menuStyle(.borderlessButton)
            .labelStyle(.iconOnly)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("打开最近浏览的文章")

            Divider().frame(height: 22)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(model.articleTabs) { tab in
                            ArticleTabItem(
                                tab: tab,
                                title: model.articleTabTitle(for: tab),
                                isActive: tab.id == model.activeArticleTabID,
                                onActivate: { model.activateArticleTab(tab.id) },
                                onTogglePin: { model.toggleArticleTabPin(tab.id) },
                                onClose: { model.closeArticleTab(tab.id) }
                            )
                            .id(tab.id)
                        }
                    }
                    .padding(.vertical, 5)
                }
                .task(id: model.activeArticleTabID) {
                    if let id = model.activeArticleTabID { proxy.scrollTo(id) }
                }
            }
            .frame(height: 38)

            Divider().frame(height: 22)

            Button(action: model.toggleActiveArticleTabPin) {
                NativeIcon.image(model.isActiveArticleTabPinned ? "pin.slash" : "pin")
            }
            .buttonStyle(.borderless)
            .help(Text(LocalizedStringKey(model.isActiveArticleTabPinned ? "取消固定当前标签页" : "固定当前标签页")))

            Button(action: model.closeActiveArticleTab) {
                NativeIcon.image("xmark")
            }
            .buttonStyle(.borderless)
            .help("关闭当前标签页")
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .background(appPalette.sidebar)
    }
}

private struct ArticleTabItem: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let tab: NativeArticleTab
    let title: String
    let isActive: Bool
    let onActivate: () -> Void
    let onTogglePin: () -> Void
    let onClose: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onActivate) {
                HStack(spacing: 6) {
                    if tab.isPinned {
                        NativeIcon.image("pin.fill", size: 12)
                            .foregroundStyle(.tint)
                    }
                    Text(title)
                        .lineLimit(1)
                        .frame(maxWidth: 150, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tab.isPinned ? Text(NativeLocalization.text("\(title)，已固定")) : Text(title))
            .accessibilityAddTraits(isActive ? .isSelected : [])

            if isHovered || isActive {
                Button(action: onClose) {
                    NativeIcon.image("xmark", size: 12)
                }
                .buttonStyle(.plain)
                .help("关闭标签页")
                .accessibilityLabel(NativeLocalization.text("关闭标签页“\(title)”"))
            }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(
            isActive ? appPalette.selection : (isHovered ? appPalette.surfaceSecondary : .clear),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onHover { isHovered = $0 }
        .contextMenu {
            Button(LocalizedStringKey(tab.isPinned ? "取消固定" : "固定标签页"), action: onTogglePin)
            Button("关闭标签页", action: onClose)
        }
        .help(tab.isPinned ? Text("已固定；打开其他文章时不会替换此标签页") : Text(title))
    }
}

// MARK: - Inspector and comments

private struct ArticleInspectorView: View {
    @Environment(\.nativeAppPalette) private var appPalette

    @ObservedObject var model: NativeAppModel
    @Binding var selectedPane: ArticleInspectorPane
    let article: NativeArticle
    let outline: [MarkdownOutlineItem]
    let relations: NativeArticleRelations
    let globalGraph: NativeArticleGraph
    let onClose: () -> Void
    let onSelectOutline: (MarkdownOutlineItem) -> Void
    let onSelectCommentAnchor: (String) -> Void
    let onOpenArticle: (String) -> Void
    let onConvertUnlinkedMention: (NativeArticleMention) -> Void
    private var localGraph: NativeArticleGraph {
        let relatedSlugs = Set(
            [article.slug]
                + relations.incoming.map(\.slug)
                + relations.outgoing.map(\.slug)
        )
        let nodes = globalGraph.nodes.filter { relatedSlugs.contains($0.slug) }
        let edges = globalGraph.edges.filter {
            relatedSlugs.contains($0.sourceSlug) && relatedSlugs.contains($0.targetSlug)
        }
        return NativeArticleGraph(nodes: nodes, edges: edges)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 9) {
                HStack(alignment: .firstTextBaseline) {
                    Label("阅读面板", nativeIcon: "sidebar.right")
                        .font(.headline)
                    Spacer()
                    Text(LocalizedStringKey(selectedPane == .comments ? "划词评论" : selectedPane == .ai ? "AI 阅读助手" : "上下文导航"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(action: onClose) {
                        NativeIcon.image("xmark", size: 12)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("关闭")
                    .help("关闭")
                }
                Picker("阅读面板", selection: $selectedPane) {
                    Text(NativeLocalization.text("评论 \(model.articleComments.count)")).tag(ArticleInspectorPane.comments)
                    Text("文章").tag(ArticleInspectorPane.context)
                    Text("AI 聊天").tag(ArticleInspectorPane.ai)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if selectedPane == .comments {
                ArticleCommentsSidebar(
                    model: model,
                    article: article,
                    onSelectAnchor: onSelectCommentAnchor
                )
            } else {
                if selectedPane == .ai {
                    AIReadingChatView(model: model, context: .article(article))
                        .id("\(model.workspaceGeneration):article:\(article.slug)")
                } else {
                    contextNavigation
                }
            }
        }
        .background(appPalette.sidebar)
        .task(id: "\(article.slug):\(article.updatedAt):\(selectedPane.rawValue)") {
            if selectedPane == .context { await model.loadArticleRelations(for: article) }
        }
        .onChange(of: model.articleCommentSelectionRevision) { _ in
            if model.pendingArticleCommentSelection != nil {
                selectedPane = .comments
            }
        }
    }

    private var contextNavigation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ArticleInspectorSection(
                    title: "大纲",
                    systemImage: "list.bullet.indent",
                    count: outline.count
                ) {
                    if outline.isEmpty {
                        ArticleInspectorEmpty(message: "正文中还没有标题")
                    } else {
                        ArticleTableOfContents(items: outline, onSelect: onSelectOutline)
                    }
                }

                ArticleInspectorSection(
                    title: "反向链接",
                    systemImage: "arrow.uturn.backward",
                    count: relations.incoming.count
                ) {
                    articleLinks(relations.incoming, emptyMessage: "还没有文章链接到这里")
                }

                ArticleInspectorSection(
                    title: "出链",
                    systemImage: "arrow.up.forward",
                    count: relations.outgoing.count
                ) {
                    articleLinks(relations.outgoing, emptyMessage: "正文中还没有有效双链")
                }

                ArticleInspectorSection(
                    title: "未链接提及",
                    systemImage: "text.magnifyingglass",
                    count: relations.unlinkedMentions.count
                ) {
                    if relations.unlinkedMentions.isEmpty {
                        ArticleInspectorEmpty(message: "其他文章尚未直接提及本文标题")
                    } else {
                        ForEach(relations.unlinkedMentions) { mention in
                            ArticleUnlinkedMentionRow(
                                mention: mention,
                                onOpen: { onOpenArticle(mention.article.slug) },
                                onConvert: { onConvertUnlinkedMention(mention) }
                            )
                        }
                    }
                }

                if model.isKnowledgeGraphModuleEnabled {
                    let localGraph = self.localGraph
                    ArticleInspectorSection(
                        title: "局部关系图",
                        systemImage: "point.3.connected.trianglepath.dotted",
                        count: max(0, localGraph.nodes.count - 1)
                    ) {
                        ArticleLocalGraphView(
                            graph: localGraph,
                            selectedSlug: article.slug,
                            onOpenArticle: onOpenArticle
                        )
                    }
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func articleLinks(_ articles: [NativeArticleSummary], emptyMessage: LocalizedStringKey) -> some View {
        if articles.isEmpty {
            ArticleInspectorEmpty(message: emptyMessage)
        } else {
            ForEach(articles) { relatedArticle in
                ArticleInspectorLinkRow(article: relatedArticle) {
                    onOpenArticle(relatedArticle.slug)
                }
            }
        }
    }
}

private struct ArticleCommentsSidebar: View {
    @Environment(\.nativeAppPalette) private var appPalette

    @ObservedObject var model: NativeAppModel
    let article: NativeArticle
    let onSelectAnchor: (String) -> Void
    @State private var commentText = ""
    @State private var replyingTo: NativeArticleComment?
    @State private var commentPendingDeletion: NativeArticleComment?
    @FocusState private var isComposerFocused: Bool

    private var commentsByID: [String: NativeArticleComment] {
        Dictionary(uniqueKeysWithValues: model.articleComments.map { ($0.id, $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            commentComposer
                .padding(12)

            Divider()

            if model.articleComments.isEmpty && model.loadingOperations.contains(.articleDetails) {
                NativeLoadingPlaceholder(title: NativeLocalization.text("正在加载评论…"))
            } else if model.articleComments.isEmpty {
                VStack(spacing: 10) {
                    NativeIcon.image("text.bubble", size: 32)
                        .foregroundStyle(.secondary)
                    Text("还没有评论")
                        .font(.headline)
                    Text("拖选或双击正文中的文字，即可针对原文发表评论；也可以直接评论整篇文章。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else {
                let commentsByID = self.commentsByID
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(model.articleComments) { comment in
                            ArticleCommentRow(
                                comment: comment,
                                parent: comment.parentID.flatMap { commentsByID[$0] },
                                canDelete: comment.authorName == model.currentUser.name,
                                onSelectSelection: { selection in
                                    let currentAnchor = NativeArticleCommentAnchor.selection(
                                        for: selection.quote,
                                        in: article.body
                                    )?.anchorID ?? selection.anchorID
                                    onSelectAnchor(currentAnchor)
                                },
                                onReply: {
                                    model.clearPendingArticleCommentSelection()
                                    replyingTo = comment
                                    isComposerFocused = true
                                },
                                onDelete: { commentPendingDeletion = comment }
                            )
                        }
                    }
                    .padding(12)
                }
            }
        }
        .onChange(of: model.articleCommentSelectionRevision) { _ in
            guard model.pendingArticleCommentSelection != nil else { return }
            replyingTo = nil
        }
        .onChange(of: article.slug) { _ in
            commentText = ""
            replyingTo = nil
        }
        .alert(item: $commentPendingDeletion) { comment in
            Alert(
                title: Text("删除这条评论？"),
                message: Text("该评论下的回复也会一并删除。"),
                primaryButton: .destructive(Text("删除")) {
                    Task { await model.deleteArticleComment(comment) }
                },
                secondaryButton: .cancel()
            )
        }
    }

    private var commentComposer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let replyingTo {
                HStack(spacing: 7) {
                    NativeIcon.image("arrowshape.turn.up.left")
                        .foregroundStyle(.tint)
                    Text(NativeLocalization.text("回复 \(replyingTo.authorName)"))
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Button {
                        self.replyingTo = nil
                    } label: {
                        NativeIcon.image("xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .help("取消回复")
                }
            } else if let selection = model.pendingArticleCommentSelection {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("评论所选原文", nativeIcon: "quote.opening", iconSize: 12)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tint)
                        Spacer()
                        Button(action: model.clearPendingArticleCommentSelection) {
                            NativeIcon.image("xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .help("改为评论整篇文章")
                    }
                    Text(selection.quote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(9)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Label("评论整篇文章", nativeIcon: "text.bubble", iconSize: 12)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            TextEditor(text: $commentText)
                .font(.callout)
                .frame(minHeight: 62, maxHeight: 96)
                .padding(5)
                .background(appPalette.surface, in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.secondary.opacity(0.2))
                }
                .focused($isComposerFocused)
                .onChange(of: commentText) { value in
                    if value.count > 2_000 {
                        commentText = String(value.prefix(2_000))
                    }
                }

            HStack {
                Text("\(commentText.count)/2000")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if model.isSavingArticleComment {
                    ProgressView().controlSize(.small)
                }
                Button(LocalizedStringKey(replyingTo == nil ? "发表评论" : "回复")) {
                    let parentID = replyingTo?.id
                    Task {
                        if await model.createArticleComment(text: commentText, parentID: parentID) {
                            commentText = ""
                            replyingTo = nil
                        }
                    }
                }
                .nativePrimaryButton()
                .controlSize(.small)
                .disabled(
                    commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || model.isSavingArticleComment
                )
            }
        }
    }
}

private struct ArticleCommentRow: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let comment: NativeArticleComment
    let parent: NativeArticleComment?
    let canDelete: Bool
    let onSelectSelection: (NativeArticleCommentSelection) -> Void
    let onReply: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(String(comment.authorName.prefix(1)).uppercased())
                    .font(.caption.bold())
                    .frame(width: 24, height: 24)
                    .background(Color.accentColor.opacity(0.17), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(comment.authorName)
                        .font(.caption.weight(.semibold))
                    Text(comment.createdAt.nativeDateLabel)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Menu {
                    Button("回复", action: onReply)
                    if canDelete {
                        Divider()
                        Button("删除", role: .destructive, action: onDelete)
                    }
                } label: {
                    NativeIcon.image("ellipsis")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if let parent {
                Label(NativeLocalization.text("回复 \(parent.authorName)"), nativeIcon: "arrowshape.turn.up.left", iconSize: 12)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let selection = comment.selection {
                Button {
                    onSelectSelection(selection)
                } label: {
                    HStack(alignment: .top, spacing: 7) {
                        Rectangle()
                            .fill(Color.accentColor.opacity(0.65))
                            .frame(width: 3)
                        Text(selection.quote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(8)
                    .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("回到评论对应的原文")
            }

            Text(comment.text)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button("回复", action: onReply)
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(.tint)
        }
        .padding(11)
        .padding(.leading, comment.parentID == nil ? 0 : 14)
        .background(appPalette.canvas, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.13))
        }
    }
}

// MARK: - Native text selection

private struct ArticleTextSelectionObserver: NSViewRepresentable {
    let onSelection: (String) -> Void

    func makeNSView(context: Context) -> ArticleTextSelectionObserverView {
        ArticleTextSelectionObserverView(onSelection: onSelection)
    }

    func updateNSView(_ nsView: ArticleTextSelectionObserverView, context: Context) {
        nsView.onSelection = onSelection
    }

    static func dismantleNSView(_ nsView: ArticleTextSelectionObserverView, coordinator: ()) {
        nsView.stopMonitoring()
    }
}

private final class ArticleTextSelectionObserverView: NSView {
    var onSelection: (String) -> Void
    private var eventMonitor: Any?
    private var mouseDownLocation: NSPoint?

    init(onSelection: @escaping (String) -> Void) {
        self.onSelection = onSelection
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp]
        ) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func stopMonitoring() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        mouseDownLocation = nil
    }

    private func handle(_ event: NSEvent) {
        guard let window, event.window === window else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        switch event.type {
        case .leftMouseDown:
            mouseDownLocation = bounds.contains(localPoint) ? localPoint : nil
        case .leftMouseUp:
            guard let start = mouseDownLocation, bounds.contains(localPoint) else {
                mouseDownLocation = nil
                return
            }
            mouseDownLocation = nil
            let dragged = hypot(localPoint.x - start.x, localPoint.y - start.y) >= 3
            guard dragged || event.clickCount >= 2 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self, weak window] in
                guard let self, let window,
                      let selection = NativeReadableTextSelection.read(in: window) else { return }
                self.onSelection(selection)
            }
        default:
            break
        }
    }
}

private enum NativeReadableTextSelection {
    static func read(in window: NSWindow) -> String? {
        if let textView = window.firstResponder as? NSTextView {
            let range = textView.selectedRange()
            guard range.length > 0, NSMaxRange(range) <= (textView.string as NSString).length else {
                return nil
            }
            return normalized((textView.string as NSString).substring(with: range))
        }

        let pasteboard = NSPasteboard.general
        let snapshot = NativePasteboardSnapshot(pasteboard: pasteboard)
        let previousChangeCount = pasteboard.changeCount
        guard NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil),
              pasteboard.changeCount != previousChangeCount else { return nil }
        let selectedText = pasteboard.string(forType: .string)
        snapshot.restore(to: pasteboard)
        return selectedText.flatMap(normalized)
    }

    private static func normalized(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

private struct NativePasteboardSnapshot {
    let items: [[NSPasteboard.PasteboardType: Data]]

    init(pasteboard: NSPasteboard) {
        items = pasteboard.pasteboardItems?.map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            })
        } ?? []
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let restoredItems = items.map { values -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in values {
                item.setData(data, forType: type)
            }
            return item
        }
        if !restoredItems.isEmpty {
            pasteboard.writeObjects(restoredItems)
        }
    }
}

private struct ArticleInspectorSection<Content: View>: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let title: LocalizedStringKey
    let systemImage: String
    let count: Int
    @ViewBuilder let content: () -> Content
    @State private var isExpanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 6) {
                content()
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 8) {
                NativeIcon.image(systemImage)
                    .foregroundStyle(.tint)
                    .frame(width: 18)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
        }
        .padding(11)
        .background(appPalette.canvas, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.13))
        }
    }
}

private struct ArticleTableOfContents: View {
    let items: [MarkdownOutlineItem]
    let onSelect: (MarkdownOutlineItem) -> Void

    private var baseLevel: Int {
        items.map(\.level).min() ?? 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(items) { item in
                Button {
                    onSelect(item)
                } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(Color.secondary.opacity(0.55))
                            .frame(width: 4, height: 4)
                        Text(item.title)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.leading, CGFloat(max(0, item.level - baseLevel)) * 12)
                .padding(.vertical, 4)
                .help(NativeLocalization.text("跳转到“\(item.title)”"))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("文章大纲")
    }
}

struct ArticleInspectorLinkRow: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let article: NativeArticleSummary
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: 8) {
                NativeIcon.image(article.status == .published ? "doc.text" : "doc.text.fill")
                    .foregroundStyle(article.status == .published ? appPalette.accent : appPalette.textSecondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(article.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(2)
                    Text("\(NativeLocalization.string(article.status.label, language: NativeLocalization.currentLanguage)) · \(article.updatedAt.nativeDateLabel)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .articleHoverPreview(article)
        .accessibilityLabel(NativeLocalization.text("打开文章：\(article.title)"))
    }
}

struct ArticleUnlinkedMentionRow: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let mention: NativeArticleMention
    let onOpen: () -> Void
    let onConvert: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        NativeIcon.image("quote.bubble")
                            .foregroundStyle(appPalette.blue)
                        Text(mention.article.title)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Text(NativeLocalization.text("\(mention.count) 处"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(mention.snippet)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .articleHoverPreview(mention.article)

            Button(action: onConvert) {
                Label(NativeLocalization.text("将 \(mention.count) 处提及转为双链"), nativeIcon: "link.badge.plus", iconSize: 12)
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 6)
        .accessibilityLabel(NativeLocalization.text("未链接提及来自：\(mention.article.title)，共 \(mention.count) 处"))
    }
}

struct ArticleInspectorEmpty: View {
    let message: LocalizedStringKey

    var body: some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
    }
}

private struct ArticleLocalGraphView: View {
    let graph: NativeArticleGraph
    let selectedSlug: String
    let onOpenArticle: (String) -> Void

    private var displayedNodes: [NativeArticleSummary] {
        guard let selected = graph.nodes.first(where: { $0.slug == selectedSlug }) else {
            return Array(graph.nodes.prefix(9))
        }
        let neighbors = graph.nodes
            .filter { $0.slug != selectedSlug }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return [selected] + Array(neighbors.prefix(8))
    }

    private var displayedEdges: [NativeArticleGraphEdge] {
        let slugs = Set(displayedNodes.map(\.slug))
        return graph.edges.filter { slugs.contains($0.sourceSlug) && slugs.contains($0.targetSlug) }
    }

    var body: some View {
        if displayedNodes.isEmpty {
            ArticleInspectorEmpty(message: "当前文章尚未进入关系图")
        } else {
            GeometryReader { proxy in
                let positions = ArticleLocalGraphLayout.positions(
                    for: displayedNodes,
                    selectedSlug: selectedSlug,
                    in: proxy.size
                )
                ZStack {
                    Canvas { context, _ in
                        for edge in displayedEdges {
                            guard let source = positions[edge.sourceSlug],
                                  let target = positions[edge.targetSlug] else { continue }
                            var path = Path()
                            path.move(to: source)
                            path.addLine(to: target)
                            let color: Color
                            if edge.sourceSlug == selectedSlug {
                                color = .accentColor
                            } else if edge.targetSlug == selectedSlug {
                                color = .orange
                            } else {
                                color = .secondary
                            }
                            context.stroke(path, with: .color(color.opacity(0.55)), lineWidth: 1.2)
                        }
                    }

                    ForEach(displayedNodes) { node in
                        if let position = positions[node.slug] {
                            ArticleLocalGraphNode(
                                article: node,
                                isSelected: node.slug == selectedSlug
                            ) {
                                if node.slug != selectedSlug { onOpenArticle(node.slug) }
                            }
                            .position(position)
                        }
                    }
                }
            }
            .frame(height: 250)
            .overlay(alignment: .bottomTrailing) {
                if graph.nodes.count > displayedNodes.count {
                    Text(NativeLocalization.text("另有 \(graph.nodes.count - displayedNodes.count) 个邻居"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(NativeLocalization.text("局部关系图，共 \(graph.nodes.count) 个文章节点"))
        }
    }
}

private struct ArticleLocalGraphNode: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let article: NativeArticleSummary
    let isSelected: Bool
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            Text(article.title)
                .font(.caption2.weight(isSelected ? .bold : .medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(width: isSelected ? 96 : 80, height: isSelected ? 42 : 36)
                .background(
                    isSelected ? Color.accentColor.opacity(0.2) : appPalette.canvas,
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            isSelected ? Color.accentColor.opacity(0.7) : Color.secondary.opacity(0.28)
                        )
                }
        }
        .buttonStyle(.plain)
        .articleHoverPreview(article)
        .help(isSelected ? Text("当前文章") : Text(NativeLocalization.text("打开文章：\(article.title)")))
    }
}

private enum ArticleLocalGraphLayout {
    static func positions(
        for nodes: [NativeArticleSummary],
        selectedSlug: String,
        in size: CGSize
    ) -> [String: CGPoint] {
        guard !nodes.isEmpty else { return [:] }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        var positions: [String: CGPoint] = [:]
        let selected = nodes.first(where: { $0.slug == selectedSlug }) ?? nodes[0]
        positions[selected.slug] = center
        let neighbors = nodes.filter { $0.slug != selected.slug }
        guard !neighbors.isEmpty else { return positions }

        let radiusX = max(76, size.width / 2 - 46)
        let radiusY = max(72, size.height / 2 - 32)
        for (index, node) in neighbors.enumerated() {
            let angle = -Double.pi / 2 + Double(index) * 2 * Double.pi / Double(neighbors.count)
            positions[node.slug] = CGPoint(
                x: center.x + radiusX * CGFloat(cos(angle)),
                y: center.y + radiusY * CGFloat(sin(angle))
            )
        }
        return positions
    }
}

private struct ArticleHoverPreviewModifier: ViewModifier {
    let article: NativeArticleSummary
    @State private var isPresented = false
    @State private var hoverTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onHover { isHovering in
                hoverTask?.cancel()
                guard isHovering else {
                    isPresented = false
                    return
                }
                hoverTask = Task {
                    try? await Task.sleep(nanoseconds: 320_000_000)
                    guard !Task.isCancelled else { return }
                    isPresented = true
                }
            }
            .popover(isPresented: $isPresented, arrowEdge: .leading) {
                ArticleHoverPreviewCard(article: article)
            }
            .onDisappear { hoverTask?.cancel() }
    }
}

private struct ArticleHoverPreviewCard: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let article: NativeArticleSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                NativeIcon.image(article.status == .published ? "doc.text" : "doc.text.fill")
                    .foregroundStyle(article.status == .published ? appPalette.accent : appPalette.textSecondary)
                Text(LocalizedStringKey(article.status.label))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(article.updatedAt.nativeDateLabel)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Text(article.title)
                .font(.headline)
            Group {
                if article.excerpt.isEmpty {
                    Text("暂无摘要")
                } else {
                    Text(article.excerpt)
                }
            }
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(6)
            if !article.tags.isEmpty {
                Text(article.tags.prefix(5).map { "#\($0)" }.joined(separator: "  "))
                    .font(.caption)
                    .foregroundStyle(.tint)
            }
            HStack(spacing: 10) {
                Label(article.category, nativeIcon: "folder")
                Label(NativeLocalization.text("\(article.wordCount) 字"), nativeIcon: "character.cursor.ibeam")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }
}

private extension View {
    func articleHoverPreview(_ article: NativeArticleSummary) -> some View {
        modifier(ArticleHoverPreviewModifier(article: article))
    }
}

// MARK: - Markdown document

enum MarkdownArticleBlock {
    case image(url: String, alt: String)
    case pdf(reference: String, title: String)
    case audio(reference: String, title: String)
    case transclusion(reference: String)
    case text(
        blocks: [MarkdownBlock],
        headingIDs: [String],
        blockAnchorIDs: [String?],
        lineOffset: Int
    )
}

final class NativeMarkdownArticleDocument {
    let blocks: [MarkdownArticleBlock]
    let outline: [MarkdownOutlineItem]
    let imageURLs: Set<String>
    let embeddedAttachmentURLs: Set<String>

    private static let embeddedBlockExpression = try! NSRegularExpression(
        pattern: #"!\[([^\]]*)\]\(([^)\s]+)\)|!\[\[([^\[\]\r\n]+)\]\]"#
    )

    init(markdown: String) {
        if RichArticleDocument.isHTML(markdown) {
            blocks = []
            outline = RichArticleDocument.outline(in: markdown)
            imageURLs = Set(RichArticleDocument.imageURLs(in: markdown))
            embeddedAttachmentURLs = imageURLs.union(RichArticleDocument.audioURLs(in: markdown))
                .union(RichArticleDocument.videoURLs(in: markdown))
            return
        }
        var parsedBlocks: [MarkdownArticleBlock] = []
        var parsedOutline: [MarkdownOutlineItem] = []
        var parsedImageURLs = Set<String>()
        var parsedEmbeddedAttachmentURLs = Set<String>()

        func appendTextBlock(_ source: String, lineOffset: Int) {
            let parsed = NativeParsedMarkdownDocument(source: source, lineOffset: lineOffset)
            let headingIDs = parsed.outline.map { heading -> String in
                let id = MarkdownOutline.anchorID(for: parsedOutline.count)
                parsedOutline.append(MarkdownOutlineItem(
                    id: id,
                    level: heading.level,
                    title: heading.title
                ))
                return id
            }
            parsedBlocks.append(.text(
                blocks: parsed.blocks,
                headingIDs: headingIDs,
                blockAnchorIDs: parsed.blockAnchorIDs,
                lineOffset: lineOffset
            ))
        }

        func appendEmbeddedFile(reference: String, alt: String, allowsTransclusion: Bool) {
            let target = NativeArticleLink.Reference(rawValue: reference).target
            let extensionName = URL(fileURLWithPath: target).pathExtension.lowercased()
            let title = alt.isEmpty
                ? URL(fileURLWithPath: target).deletingPathExtension().lastPathComponent
                : alt
            if extensionName == "pdf" {
                parsedBlocks.append(.pdf(reference: target, title: title))
                parsedEmbeddedAttachmentURLs.insert(target)
            } else if ["mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac"]
                .contains(extensionName) {
                parsedBlocks.append(.audio(reference: target, title: title))
                parsedEmbeddedAttachmentURLs.insert(target)
            } else if ["png", "jpg", "jpeg", "gif", "bmp", "webp", "heic", "tif", "tiff", "svg"]
                .contains(extensionName) {
                parsedBlocks.append(.image(url: target, alt: title))
                parsedImageURLs.insert(target)
                parsedEmbeddedAttachmentURLs.insert(target)
            } else if allowsTransclusion {
                parsedBlocks.append(.transclusion(reference: reference))
            } else {
                parsedBlocks.append(.image(url: target, alt: title))
                parsedImageURLs.insert(target)
                parsedEmbeddedAttachmentURLs.insert(target)
            }
        }

        let searchRange = NSRange(markdown.startIndex..., in: markdown)
        let matches = Self.embeddedBlockExpression.matches(in: markdown, range: searchRange)
        if matches.isEmpty {
            if !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                appendTextBlock(markdown, lineOffset: 0)
            }
        } else {
            var cursor = markdown.startIndex
            var cursorLineOffset = 0
            for match in matches {
                guard let matchRange = Range(match.range, in: markdown) else { continue }
                let rawText = String(markdown[cursor..<matchRange.lowerBound])
                let textBefore = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !textBefore.isEmpty {
                    let leadingLines = rawText.prefix { $0.isWhitespace }.filter { $0 == "\n" }.count
                    appendTextBlock(textBefore, lineOffset: cursorLineOffset + leadingLines)
                }

                if let referenceRange = Range(match.range(at: 3), in: markdown) {
                    let reference = String(markdown[referenceRange])
                    appendEmbeddedFile(reference: reference, alt: "", allowsTransclusion: true)
                } else if let altRange = Range(match.range(at: 1), in: markdown),
                          let urlRange = Range(match.range(at: 2), in: markdown) {
                    let url = String(markdown[urlRange])
                    appendEmbeddedFile(
                        reference: url,
                        alt: String(markdown[altRange]),
                        allowsTransclusion: false
                    )
                }

                cursorLineOffset += rawText.filter { $0 == "\n" }.count
                cursorLineOffset += markdown[matchRange].filter { $0 == "\n" }.count
                cursor = matchRange.upperBound
            }

            let rawTrailingText = String(markdown[cursor...])
            let trailingText = rawTrailingText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trailingText.isEmpty {
                let leadingLines = rawTrailingText.prefix { $0.isWhitespace }.filter { $0 == "\n" }.count
                appendTextBlock(trailingText, lineOffset: cursorLineOffset + leadingLines)
            }
        }

        blocks = parsedBlocks
        outline = parsedOutline
        imageURLs = parsedImageURLs
        embeddedAttachmentURLs = parsedEmbeddedAttachmentURLs
    }
}

private final class NativeMarkdownArticleDocumentBox: NSObject {
    let document: NativeMarkdownArticleDocument

    init(_ document: NativeMarkdownArticleDocument) {
        self.document = document
    }
}

final class NativeMarkdownArticleDocumentCache {
    static let shared = NativeMarkdownArticleDocumentCache()

    private let cache = NSCache<NSString, NativeMarkdownArticleDocumentBox>()

    private init() {
        cache.countLimit = 24
        cache.totalCostLimit = 24 * 1_024 * 1_024
    }

    func document(for markdown: String) -> NativeMarkdownArticleDocument {
        let key = markdown as NSString
        if let cached = cache.object(forKey: key) { return cached.document }
        let document = NativeMarkdownArticleDocument(markdown: markdown)
        cache.setObject(
            NativeMarkdownArticleDocumentBox(document),
            forKey: key,
            cost: max(1, key.length * 2)
        )
        return document
    }
}

struct MarkdownArticleBody: View {
    private let document: NativeMarkdownArticleDocument
    let store: LocalBlogStore
    let sourceRelativePath: String?
    let articleLinks: NativeArticleLinkCollection
    let onOpenArticle: (NativeArticleLinkDestination) -> Void
    let onToggleTask: ((Int, Bool) -> Void)?
    let embeddedSlugs: Set<String>
    @Environment(\.nativeReadingTypography) private var typography

    init(
        body: String,
        store: LocalBlogStore,
        articleLinks: [NativeArticleSummary] = [],
        sourceRelativePath: String? = nil,
        rootArticleSlug: String? = nil,
        embeddedSlugs: Set<String> = [],
        onOpenArticle: @escaping (NativeArticleLinkDestination) -> Void = { _ in },
        onToggleTask: ((Int, Bool) -> Void)? = nil
    ) {
        document = NativeMarkdownArticleDocumentCache.shared.document(for: body)
        self.store = store
        self.sourceRelativePath = sourceRelativePath
        self.articleLinks = NativeArticleLinkCollection(articleLinks)
        self.onOpenArticle = onOpenArticle
        self.onToggleTask = onToggleTask
        self.embeddedSlugs = rootArticleSlug.map { embeddedSlugs.union([$0]) } ?? embeddedSlugs
    }

    init(
        document: NativeMarkdownArticleDocument,
        store: LocalBlogStore,
        articleLinks: [NativeArticleSummary] = [],
        sourceRelativePath: String? = nil,
        rootArticleSlug: String? = nil,
        embeddedSlugs: Set<String> = [],
        onOpenArticle: @escaping (NativeArticleLinkDestination) -> Void = { _ in },
        onToggleTask: ((Int, Bool) -> Void)? = nil
    ) {
        self.document = document
        self.store = store
        self.sourceRelativePath = sourceRelativePath
        self.articleLinks = NativeArticleLinkCollection(articleLinks)
        self.onOpenArticle = onOpenArticle
        self.onToggleTask = onToggleTask
        self.embeddedSlugs = rootArticleSlug.map { embeddedSlugs.union([$0]) } ?? embeddedSlugs
    }

    init(
        document: NativeMarkdownArticleDocument,
        store: LocalBlogStore,
        articleLinkCollection: NativeArticleLinkCollection,
        sourceRelativePath: String? = nil,
        rootArticleSlug: String? = nil,
        embeddedSlugs: Set<String> = [],
        onOpenArticle: @escaping (NativeArticleLinkDestination) -> Void = { _ in },
        onToggleTask: ((Int, Bool) -> Void)? = nil
    ) {
        self.document = document
        self.store = store
        self.sourceRelativePath = sourceRelativePath
        articleLinks = articleLinkCollection
        self.onOpenArticle = onOpenArticle
        self.onToggleTask = onToggleTask
        self.embeddedSlugs = rootArticleSlug.map { embeddedSlugs.union([$0]) } ?? embeddedSlugs
    }

    init(
        body: String,
        store: LocalBlogStore,
        articleLinkCollection: NativeArticleLinkCollection,
        sourceRelativePath: String? = nil,
        rootArticleSlug: String? = nil,
        embeddedSlugs: Set<String> = [],
        onOpenArticle: @escaping (NativeArticleLinkDestination) -> Void = { _ in },
        onToggleTask: ((Int, Bool) -> Void)? = nil
    ) {
        document = NativeMarkdownArticleDocumentCache.shared.document(for: body)
        self.store = store
        self.sourceRelativePath = sourceRelativePath
        articleLinks = articleLinkCollection
        self.onOpenArticle = onOpenArticle
        self.onToggleTask = onToggleTask
        self.embeddedSlugs = rootArticleSlug.map { embeddedSlugs.union([$0]) } ?? embeddedSlugs
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: max(12, typography.paragraphSpacing)) {
            ForEach(document.blocks.indices, id: \.self) { index in
                let block = document.blocks[index]
                switch block {
                case let .image(url, alt):
                    NativeImageView(
                        url: url,
                        alt: alt,
                        store: store,
                        sourceRelativePath: sourceRelativePath
                    )
                case let .pdf(reference, title):
                    NativePDFEmbedView(
                        reference: reference,
                        title: title,
                        store: store,
                        sourceRelativePath: sourceRelativePath
                    )
                case let .audio(reference, title):
                    NativeAudioEmbedView(
                        reference: reference,
                        title: title,
                        store: store,
                        sourceRelativePath: sourceRelativePath
                    )
                case let .transclusion(reference):
                    MarkdownArticleTransclusionView(
                        reference: reference,
                        store: store,
                        articleLinks: articleLinks,
                        embeddedSlugs: embeddedSlugs,
                        onOpenArticle: onOpenArticle
                    )
                case let .text(blocks, headingIDs, blockAnchorIDs, lineOffset):
                    MarkdownDocumentView(
                        blocks: blocks,
                        articleLinks: articleLinks,
                        onOpenArticle: onOpenArticle,
                        onToggleTask: onToggleTask,
                        headingIDs: headingIDs,
                        blockAnchorIDs: blockAnchorIDs,
                        lineOffset: lineOffset
                    )
                }
            }
        }
    }

    static func imageURLs(in markdown: String) -> Set<String> {
        NativeMarkdownArticleDocumentCache.shared.document(for: markdown).imageURLs
    }
}

// MARK: - Embeds and media

private struct MarkdownArticleTransclusionView: View {
    let reference: String
    let store: LocalBlogStore
    let articleLinks: NativeArticleLinkCollection
    let embeddedSlugs: Set<String>
    let onOpenArticle: (NativeArticleLinkDestination) -> Void
    @State private var article: NativeArticle?
    @State private var errorMessage: String?

    private var parsed: NativeArticleLink.Reference { .init(rawValue: reference) }
    private var target: NativeArticleSummary? { articleLinks.resolve(reference) }

    var body: some View {
        Group {
            if let target, embeddedSlugs.contains(target.slug) {
                transclusionMessage(NativeLocalization.text("检测到循环嵌入：\(target.title)"), systemImage: "arrow.triangle.2.circlepath")
            } else if let article {
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        if let destination = articleLinks.destination(for: reference) {
                            onOpenArticle(destination)
                        }
                    } label: {
                        Label(article.title, nativeIcon: "doc.text")
                            .font(.headline)
                    }
                    .buttonStyle(.plain)

                    if let fragment = NativeArticleEmbed.fragment(
                        in: article.body,
                        selector: parsed.heading
                    ) {
                        AnyView(MarkdownArticleBody(
                            body: fragment,
                            store: store,
                            articleLinkCollection: articleLinks,
                            sourceRelativePath: article.sourceRelativePath,
                            embeddedSlugs: embeddedSlugs.union([article.slug]),
                            onOpenArticle: onOpenArticle
                        ))
                    } else {
                        transclusionMessage(NativeLocalization.text("未找到嵌入片段 #\(parsed.heading ?? "")"), systemImage: "questionmark.folder")
                    }
                }
                .padding(16)
                .background(Color.accentColor.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(0.24))
                }
            } else if let errorMessage {
                transclusionMessage(errorMessage, systemImage: "exclamationmark.triangle")
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在载入嵌入…").foregroundStyle(.secondary)
                }
            }
        }
        .task(id: target?.slug) {
            guard article == nil else { return }
            guard let target else {
                errorMessage = NativeLocalization.text("找不到嵌入文章：\(parsed.target)")
                return
            }
            guard !embeddedSlugs.contains(target.slug) else { return }
            do { article = try await store.getArticle(slug: target.slug) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func transclusionMessage(_ message: String, systemImage: String) -> some View {
        Label(message, nativeIcon: systemImage, iconSize: 14)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct MarkdownWebEmbedView: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let embed: MarkdownWebEmbed

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(embed.title, nativeIcon: "safari", iconSize: 14)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    NSWorkspace.shared.open(embed.url)
                } label: {
                    Label("在浏览器中打开", nativeIcon: "arrow.up.right.square")
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.secondary.opacity(0.08))

            MarkdownEmbeddedWebView(url: embed.url)
                .frame(maxWidth: .infinity, minHeight: embed.height, maxHeight: embed.height)
        }
        .background(appPalette.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.24))
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

struct MarkdownHTMLComponentView: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let component: MarkdownHTMLComponent

    var body: some View {
        MarkdownHTMLWebView(html: component.html)
            .frame(maxWidth: .infinity, minHeight: component.height, maxHeight: component.height)
            .background(appPalette.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.2))
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel("HTML 组件")
    }
}

private struct MarkdownHTMLWebView: NSViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = NativeLoadingWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        loadHTML(in: webView, coordinator: context.coordinator)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        loadHTML(in: webView, coordinator: context.coordinator)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.stopLoading()
        (view as? NativeLoadingWebView)?.cancelLoadingFeedback()
    }

    private func loadHTML(in webView: WKWebView, coordinator: Coordinator) {
        let document = Self.document(containing: html)
        guard coordinator.loadedDocument != document else { return }
        coordinator.loadedDocument = document
        webView.loadHTMLString(document, baseURL: nil)
    }

    private static func document(containing html: String) -> String {
        """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <style>
            :root { color-scheme: light dark; }
            *, *::before, *::after { box-sizing: border-box; }
            html, body { min-height: 100%; }
            body {
              margin: 0;
              padding: 16px;
              overflow: auto;
              color: CanvasText;
              background: Canvas;
              font-family: -apple-system, BlinkMacSystemFont, sans-serif;
            }
            img, video, canvas, svg { max-width: 100%; }
          </style>
        </head>
        <body>
        \(html)
        </body>
        </html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var loadedDocument: String?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }

            if navigationAction.navigationType == .linkActivated {
                if Self.isHTTPURL(url) { NSWorkspace.shared.open(url) }
                decisionHandler(.cancel)
                return
            }

            decisionHandler(url.scheme?.lowercased() == "about" ? .allow : .cancel)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               Self.isHTTPURL(url) {
                NSWorkspace.shared.open(url)
            }
            return nil
        }

        private static func isHTTPURL(_ url: URL) -> Bool {
            guard let scheme = url.scheme?.lowercased() else { return false }
            return ["http", "https"].contains(scheme)
        }
    }
}

private struct MarkdownEmbeddedWebView: NSViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let webView = NativeLoadingWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.requestedURL = url
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.requestedURL != url else { return }
        context.coordinator.requestedURL = url
        webView.load(URLRequest(url: url))
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.stopLoading()
        (view as? NativeLoadingWebView)?.cancelLoadingFeedback()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var requestedURL: URL?
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard navigationAction.targetFrame == nil,
                  let url = navigationAction.request.url,
                  isAllowed(url) else { return nil }
            webView.load(URLRequest(url: url))
            return nil
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url, isAllowed(url) else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        private func isAllowed(_ url: URL) -> Bool {
            guard let scheme = url.scheme?.lowercased() else { return false }
            return ["http", "https"].contains(scheme)
        }
    }
}

struct NativeImageView: View {
    let url: String
    let alt: String
    let store: LocalBlogStore
    let sourceRelativePath: String?

    @State private var image: NSImage?
    @State private var failedToLoad = false

    init(
        url: String,
        alt: String,
        store: LocalBlogStore,
        sourceRelativePath: String? = nil
    ) {
        self.url = url
        self.alt = alt
        self.store = store
        self.sourceRelativePath = sourceRelativePath
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 680)
                    .accessibilityLabel(alt)
            } else if failedToLoad {
                Label(NativeLocalization.text("无法加载图片：\(alt)"), nativeIcon: "photo.badge.exclamationmark")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("正在加载图片…")
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .task(id: "\(url)|\(sourceRelativePath ?? "")") {
            image = nil
            failedToLoad = false
            guard let fileURL = await store.mediaURL(
                for: url,
                relativeToMarkdownSource: sourceRelativePath
            ) else {
                failedToLoad = true
                return
            }
            let decoded = await NativeImagePipeline.shared.image(
                from: fileURL,
                mode: .thumbnail(maxPixelSize: 2_400)
            )
            guard !Task.isCancelled else { return }
            image = decoded.image
            failedToLoad = image == nil
        }
    }
}

struct InlineVideoPlayer: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let media: NativeMedia
    let store: LocalBlogStore
    let preferredHeight: CGFloat?

    @StateObject private var playback: NativeInlineVideoPlayerModel

    init(media: NativeMedia, store: LocalBlogStore, preferredHeight: CGFloat? = nil) {
        self.media = media
        self.store = store
        self.preferredHeight = preferredHeight
        _playback = StateObject(
            wrappedValue: NativeInlineVideoPlayerModel(mediaID: media.url)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                switch playback.phase {
                case .resolving:
                    videoPlaceholder {
                        ProgressView("正在读取视频信息…")
                    }
                case .poster:
                    posterButton
                case .preparing:
                    if let player = playback.player {
                        NativeAVPlayerView(player: player)
                        loadingOverlay
                    } else {
                        videoPlaceholder { ProgressView("正在验证视频…") }
                    }
                case .ready:
                    if let player = playback.player {
                        NativeAVPlayerView(player: player)
                    } else {
                        videoPlaceholder { ProgressView("正在准备播放器…") }
                    }
                case let .failed(message):
                    failureView(message: message)
                }
            }
            .frame(minHeight: preferredHeight ?? 320, maxHeight: preferredHeight)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel(media.name)

            HStack(spacing: 10) {
                Label(media.name, nativeIcon: "video")
                    .lineLimit(1)
                Spacer(minLength: 8)
                if playback.phase == .ready {
                    Text(playback.progressLabel)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button {
                        playback.copyTimestamp(named: media.name)
                    } label: {
                        Label("复制时间点", nativeIcon: "text.badge.plus")
                    }
                    .buttonStyle(.borderless)
                    .help("复制当前播放时间，方便粘贴到笔记")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .task(id: media.url) {
            await playback.resolve(using: store)
        }
        .onDisappear { playback.release() }
    }

    private var posterButton: some View {
        Button {
            Task { await playback.play() }
        } label: {
            ZStack {
                if let poster = playback.poster {
                    Image(nsImage: poster)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity, minHeight: preferredHeight ?? 320, maxHeight: preferredHeight ?? 420)
                        .clipped()
                } else {
                    appPalette.canvas
                }
                Color.black.opacity(playback.poster == nil ? 0.05 : 0.24)
                VStack(spacing: 10) {
                    NativeIcon.image("play.circle.fill", size: 48)
                        .symbolRenderingMode(.monochrome)
                    Group {
                        if let resumeLabel = playback.resumeLabel {
                            Text(resumeLabel)
                        } else {
                            Text("点击播放")
                        }
                    }
                        .font(.headline)
                }
                .foregroundStyle(playback.poster == nil ? Color.accentColor : .white)
                .shadow(color: .black.opacity(playback.poster == nil ? 0 : 0.35), radius: 4, y: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("点击后才加载播放器")
    }

    private var loadingOverlay: some View {
        ZStack {
            Color.black.opacity(0.28)
            ProgressView("正在准备播放…")
                .controlSize(.large)
                .foregroundStyle(.white)
        }
    }

    private func videoPlaceholder<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            appPalette.canvas
            content()
        }
        .frame(maxWidth: .infinity, minHeight: preferredHeight ?? 320)
    }

    private func failureView(message: String) -> some View {
        videoPlaceholder {
            VStack(spacing: 12) {
                Label(NativeLocalization.text("无法播放 \(media.name)"), nativeIcon: "video.slash")
                    .font(.headline)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    Task { await playback.retry() }
                }
                .buttonStyle(.bordered)
            }
            .padding(24)
        }
    }
}

struct NativeAVPlayerView: NSViewRepresentable {
    let player: AVPlayer
    var isAudio = false

    func makeNSView(context: Context) -> AVPlayerView {
        let playerView = AVPlayerView()
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = !isAudio
        playerView.allowsPictureInPicturePlayback = !isAudio
        playerView.allowsVideoFrameAnalysis = false
        playerView.updatesNowPlayingInfoCenter = false
        playerView.player = player
        return playerView
    }

    func updateNSView(_ playerView: AVPlayerView, context: Context) {
        playerView.player = player
    }

    static func dismantleNSView(_ playerView: AVPlayerView, coordinator: ()) {
        playerView.player?.pause()
        playerView.player = nil
    }
}
