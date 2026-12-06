import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct MomentFeedView: View {
    @Environment(\.nativeAppPalette) private var appPalette

    @ObservedObject var model: NativeAppModel
    @ObservedObject var pageState: NativeMomentFeedPageState
    @Environment(\.locale) private var locale
    @State private var imageBrowser: MomentImageBrowserState?
    @State private var commentingMoment: NativeMoment?
    @State private var isPresentingImmersiveBrowser = false
    @AppStorage("momentFeedLayout") private var momentFeedLayoutRawValue = MomentFeedLayout.singleColumn.rawValue

    private var momentFeedLayout: MomentFeedLayout {
        MomentFeedLayout(rawValue: momentFeedLayoutRawValue) ?? .singleColumn
    }

    private func toggleTimelineDay(_ dayID: String) {
        pageState.toggleTimelineDay(dayID)
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                feed(viewportWidth: viewport.size.width)
                    .onReceive(model.momentComposer.focusRequested) {
                        proxy.scrollTo("moment-composer", anchor: .top)
                    }
            }
        }
        .background(appPalette.canvas)
        .tint(appPalette.accent)
        .sheet(item: $imageBrowser) { browser in
            MomentImageBrowserView(
                images: browser.images,
                initialIndex: browser.initialIndex,
                store: model.store
            )
        }
        .sheet(isPresented: $isPresentingImmersiveBrowser) {
            MomentImmersiveBrowserView(model: model)
        }
        .sheet(item: $commentingMoment) { moment in
            MomentCommentsView(model: model, moment: moment, store: model.store)
        }
    }

    private func feed(viewportWidth: CGFloat) -> some View {
        let inset: CGFloat = viewportWidth < 700 ? 18 : 30
        let maximumWidth: CGFloat = momentFeedLayout == .singleColumn ? 760 : 1_280
        let contentWidth = min(maximumWidth, max(0, viewportWidth - 2 * inset))
        let columnCount = min(momentFeedLayout.columnCount, max(1, Int((contentWidth + 16) / (250 + 16))))
        let availableMomentTagFilters = model.availableMomentTagFilters
        let momentTimeline = model.momentTimeline

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text("微博")
                        .font(.system(size: 30, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Group {
                        if model.isFilteringMoments {
                            Text(NativeLocalization.text("已加载 \(model.moments.count) / \(model.filteredMomentCount) 条"))
                        } else {
                            Text(NativeLocalization.text("\(model.totalMomentCount) 条"))
                        }
                    }
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)

                    Spacer()

                    Button {
                        isPresentingImmersiveBrowser = true
                    } label: {
                        Label("沉浸浏览", nativeIcon: "play.rectangle.fill")
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(appPalette.surfaceSecondary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.filteredMoments.isEmpty)
                    .help("像幻灯片一样逐页浏览当前微博，使用方向键翻页")
                    .accessibilityLabel("进入微博沉浸浏览模式")
                }
                .padding(.bottom, 16)

                MomentComposerSection(model: model)
                    .id("moment-composer")
                    .padding(.bottom, 22)

                VStack(alignment: .leading, spacing: 14) {
                    filterBar(compact: contentWidth < 680, columnCount: columnCount)

                    if !availableMomentTagFilters.isEmpty {
                        HStack(spacing: 12) {
                            Text("标签")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)

                            ScrollView(.horizontal) {
                                HStack(spacing: 8) {
                                    ForEach(availableMomentTagFilters) { tagFilter in
                                        let isSelected = model.isMomentTagSelected(tagFilter.tag)
                                        Button {
                                            model.toggleMomentTagFilter(tagFilter.tag)
                                        } label: {
                                            HStack(spacing: 6) {
                                                NativeIcon.image(isSelected ? "checkmark" : "number", size: 11)
                                                Text(tagFilter.tag)
                                                Text("\(tagFilter.count)")
                                                    .foregroundStyle(isSelected ? Color.white.opacity(0.78) : Color.secondary)
                                            }
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(isSelected ? Color.white : appPalette.textPrimary)
                                            .padding(.horizontal, 11)
                                            .padding(.vertical, 4)
                                            .background(
                                                isSelected ? appPalette.brandBlue : appPalette.surfaceSecondary,
                                                in: Capsule()
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .help(NativeLocalization.text("筛选标签 #\(tagFilter.tag)：\(tagFilter.count) 条微博"))
                                        .accessibilityLabel(NativeLocalization.text("标签 #\(tagFilter.tag)，\(tagFilter.count) 条微博"))
                                        .accessibilityValue(Text(LocalizedStringKey(isSelected ? "已选中" : "未选中")))
                                    }
                                }
                            }
                            .scrollIndicators(.hidden)

                            if !model.selectedMomentTags.isEmpty {
                                Text(NativeLocalization.text("已选 \(model.selectedMomentTags.count) 个"))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(appPalette.accent)
                            }
                        }
                    }

                    if model.filteredMoments.isEmpty && (model.isLoading || model.isLoadingMoreMoments) {
                        NativeLoadingPlaceholder(title: NativeLocalization.text("正在加载微博…"))
                    } else if model.filteredMoments.isEmpty {
                        VStack(spacing: 12) {
                            NativeIcon.image(model.isFilteringMoments ? "line.3.horizontal.decrease.circle" : "quote.bubble", size: 32)
                                .foregroundStyle(appPalette.accent)
                                .frame(width: 68, height: 68)
                                .background(appPalette.accent.opacity(0.1), in: Circle())
                            Text(LocalizedStringKey(model.isFilteringMoments ? "没有符合筛选条件的微博" : "还没有微博"))
                                .font(.headline)
                            Group {
                                if model.isFilteringMoments {
                                    Button("清除筛选", action: model.clearMomentFilters)
                                } else {
                                    Text("发布第一条图文动态，它会显示在这里。")
                                }
                            }
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 280)
                    } else {
                        VStack(spacing: 28) {
                            ForEach(momentTimeline) { group in
                                VStack(alignment: .leading, spacing: 14) {
                                    Button {
                                        toggleTimelineDay(group.id)
                                    } label: {
                                        HStack(spacing: 10) {
                                            Capsule()
                                                .fill(appPalette.accent)
                                                .frame(width: 3, height: 15)
                                            Text(timelineLabel(group))
                                                .font(.title3.weight(.semibold))

                                            Text("\(group.moments.count)")
                                                .font(.caption.monospacedDigit().weight(.semibold))
                                                .foregroundStyle(appPalette.accent)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(appPalette.accent.opacity(0.1), in: Capsule())

                                            Rectangle()
                                                .fill(appPalette.border)
                                                .frame(height: 1)

                                            NativeIcon.image(pageState.collapsedTimelineDays.contains(group.id) ? "chevron.right" : "chevron.down", size: 12)
                                                .foregroundStyle(.secondary)
                                                .frame(width: 26, height: 26)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(pageState.collapsedTimelineDays.contains(group.id) ? Text(NativeLocalization.text("展开 \(timelineLabel(group)) 的微博")) : Text(NativeLocalization.text("折叠 \(timelineLabel(group)) 的微博")))
                                    .accessibilityLabel(pageState.collapsedTimelineDays.contains(group.id) ? Text(NativeLocalization.text("展开 \(timelineLabel(group)) 的微博")) : Text(NativeLocalization.text("折叠 \(timelineLabel(group)) 的微博")))

                                    if pageState.collapsedTimelineDays.contains(group.id) {
                                        Text(NativeLocalization.text("已折叠 \(group.moments.count) 条内容"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .padding(.leading, 2)
                                    } else {
                                        MomentCardsLayout(
                                            moments: group.moments,
                                            columnCount: columnCount,
                                            model: model,
                                            store: model.store,
                                            imageBrowser: $imageBrowser,
                                            commentingMoment: $commentingMoment
                                        )
                                        .equatable()
                                    }
                                }
                            }

                            if model.hasMoreMoments {
                                HStack {
                                    Spacer()
                                    Button {
                                        model.loadMoreMoments()
                                    } label: {
                                        if model.isLoadingMoreMoments {
                                            ProgressView()
                                                .controlSize(.small)
                                            Text("正在加载…")
                                        } else {
                                            Label("加载更多历史微博", nativeIcon: "arrow.down.circle")
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(model.isLoadingMoreMoments)
                                    Spacer()
                                }
                                .padding(.vertical, 8)
                            }
                        }
                        .padding(.top, 8)
                    }
                }
            }
            .frame(maxWidth: maximumWidth, alignment: .leading)
            .padding(.horizontal, inset)
            .frame(maxWidth: .infinity)
            .padding(.top, 26)
            .padding(.bottom, 44)
        }
    }

    private func filterBar(compact: Bool, columnCount: Int) -> some View {
        let layout = compact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 8) {
                NativeIcon.image("magnifyingglass", size: 14)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("搜索正文、标签或日期", text: Binding(
                    get: { model.momentSearchText },
                    set: {
                        model.momentSearchText = $0
                        model.refreshMomentFeed(after: 0.25)
                    }
                ))
                .textFieldStyle(.plain)
                .help("可搜索正文、#标签、2026-08-22 或 2026年8月22日")
            }
            .padding(.horizontal, 11)
            .frame(maxWidth: compact ? .infinity : 420, minHeight: 34)
            .background(appPalette.surfaceSecondary, in: RoundedRectangle(cornerRadius: 8))

            if compact {
                ScrollView(.horizontal) { filterActions(columnCount: columnCount) }
                    .scrollIndicators(.hidden)
            } else {
                Spacer(minLength: 0)
                filterActions(columnCount: columnCount)
            }
        }
    }

    private func filterActions(columnCount: Int) -> some View {
        let availableMomentMonths = model.availableMomentMonths
        let availableMomentYears = Set(availableMomentMonths.map(\.year)).sorted(by: >)
        return HStack(spacing: 8) {
            Menu {
                ForEach(MomentFeedLayout.allCases) { layout in
                    Button {
                        momentFeedLayoutRawValue = layout.rawValue
                    } label: {
                        if momentFeedLayout == layout {
                            Label(LocalizedStringKey(layout.title), nativeIcon: "checkmark")
                        } else {
                            Label(LocalizedStringKey(layout.title), nativeIcon: layout.systemImage)
                        }
                    }
                }
            } label: {
                if columnCount < momentFeedLayout.columnCount {
                    Label(NativeLocalization.text("最多 \(momentFeedLayout.columnCount) 列"), nativeIcon: momentFeedLayout.systemImage)
                } else {
                    Label(LocalizedStringKey(momentFeedLayout.title), nativeIcon: momentFeedLayout.systemImage)
                }
            }
            .help("切换微博的单列或多列瀑布流布局")
            .accessibilityLabel(NativeLocalization.text("微博布局：\(NativeLocalization.string(momentFeedLayout.title, language: NativeLocalization.currentLanguage))"))

            Menu {
                Button {
                    model.selectMomentDateFilter(.all)
                } label: {
                    if model.momentDateFilter == .all {
                        Label("全部时间", nativeIcon: "checkmark")
                    } else {
                        Text("全部时间")
                    }
                }
                Button {
                    model.selectMomentDateFilter(.today)
                } label: {
                    if model.momentDateFilter == .today {
                        Label("今天", nativeIcon: "checkmark")
                    } else {
                        Text("今天")
                    }
                }
                Button {
                    model.selectMomentDateFilter(.thisWeek)
                } label: {
                    if model.momentDateFilter == .thisWeek {
                        Label("本周", nativeIcon: "checkmark")
                    } else {
                        Text("本周")
                    }
                }

                if !availableMomentMonths.isEmpty {
                    Divider()
                    Menu("按月份回顾") {
                        ForEach(availableMomentMonths) { month in
                            let filter = NativeMomentDateFilter.month(year: month.year, month: month.month)
                            Button {
                                model.selectMomentDateFilter(filter)
                            } label: {
                                if model.momentDateFilter == filter {
                                    Label(monthLabel(month), nativeIcon: "checkmark")
                                } else {
                                    Text(monthLabel(month))
                                }
                            }
                        }
                    }
                    Menu("按年份回顾") {
                        ForEach(availableMomentYears, id: \.self) { year in
                            let filter = NativeMomentDateFilter.year(year)
                            Button {
                                model.selectMomentDateFilter(filter)
                            } label: {
                                if model.momentDateFilter == filter {
                                    Label(yearLabel(year), nativeIcon: "checkmark")
                                } else {
                                    Text(yearLabel(year))
                                }
                            }
                        }
                    }
                }
            } label: {
                Label(dateFilterLabel(model.momentDateFilter), nativeIcon: "calendar")
            }
            .help("按今天、本周、月份或年份回顾微博")

            Button {
                model.toggleFavoriteMomentFilter()
            } label: {
                Label(
                    LocalizedStringKey(model.showsOnlyFavoriteMoments ? "已筛选收藏" : "仅看收藏"),
                    nativeIcon: model.showsOnlyFavoriteMoments ? "heart.fill" : "heart"
                )
            }
            .buttonStyle(.bordered)
            .tint(model.showsOnlyFavoriteMoments ? appPalette.accent : appPalette.textSecondary)
            .labelStyle(.iconOnly)
            .accessibilityLabel(LocalizedStringKey(model.showsOnlyFavoriteMoments ? "已筛选收藏" : "仅看收藏"))
            .accessibilityValue(Text(LocalizedStringKey(model.showsOnlyFavoriteMoments ? "已选中" : "未选中")))
            .help("仅显示已收藏的微博")

            if model.isFilteringMoments {
                Button("清除筛选") {
                    model.clearMomentFilters()
                }
                .buttonStyle(.bordered)
            }
        }
        .controlSize(.large)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func monthLabel(_ month: NativeMomentMonth) -> String {
        guard let date = Calendar(identifier: .gregorian).date(from: DateComponents(
            year: month.year,
            month: month.month,
            day: 1
        )) else { return month.label }
        return date.formatted(.dateTime.year().month(.wide).locale(locale))
    }

    private func yearLabel(_ year: Int) -> String {
        guard let date = Calendar(identifier: .gregorian).date(from: DateComponents(
            year: year,
            month: 1,
            day: 1
        )) else { return String(year) }
        return date.formatted(.dateTime.year().locale(locale))
    }

    private func dateFilterLabel(_ filter: NativeMomentDateFilter) -> String {
        switch filter {
        case .all, .today, .thisWeek:
            let language: NativeAppLanguage = locale.identifier.lowercased().hasPrefix("en")
                ? .english
                : .simplifiedChinese
            return NativeLocalization.string(filter.label, language: language)
        case let .month(year, month):
            return monthLabel(NativeMomentMonth(year: year, month: month))
        case let .year(year):
            return yearLabel(year)
        }
    }

    private func timelineLabel(_ group: NativeMomentTimelineGroup) -> String {
        let language: NativeAppLanguage = locale.identifier.lowercased().hasPrefix("en")
            ? .english
            : .simplifiedChinese
        if ["今天", "昨天", "未知日期"].contains(group.label) {
            return NativeLocalization.string(group.label, language: language)
        }

        let components = group.id.split(separator: "-").compactMap { Int($0) }
        guard components.count == 3,
              let date = Calendar(identifier: .gregorian).date(from: DateComponents(
                year: components[0],
                month: components[1],
                day: components[2]
              )) else { return group.label }
        return date.formatted(.dateTime.year().month(.wide).day().locale(locale))
    }

}

/// Draft edits and upload progress must not invalidate the history's media views.
/// Actions use the live model; the browser binding stays attached to this feed.
private struct MomentCardsLayout: View, Equatable {
    let moments: [NativeMoment]
    let columnCount: Int
    let model: NativeAppModel
    let store: LocalBlogStore
    @Binding var imageBrowser: MomentImageBrowserState?
    @Binding var commentingMoment: NativeMoment?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.columnCount == rhs.columnCount
            && lhs.model === rhs.model
            && lhs.store === rhs.store
            && lhs.moments == rhs.moments
    }

    var body: some View {
        if columnCount == 1 {
            momentCards(for: moments)
        } else {
            let columns = NativeMomentColumns.distribute(moments, columnCount: columnCount)
            HStack(alignment: .top, spacing: 16) {
                ForEach(columns.indices, id: \.self) { index in
                    momentCards(for: columns[index])
                        .frame(maxWidth: .infinity, alignment: .top)
                }
                // Reserve unused tracks so short days line up with the rest of the feed.
                ForEach(columns.count..<columnCount, id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity).frame(height: 0)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    @ViewBuilder
    private func momentCards(for moments: [NativeMoment]) -> some View {
        MomentVirtualColumn(moments: moments) { moment, width in
            MomentCard(moment: moment, store: store, availableWidth: width,
                       videoPosterMaxPixelSize: columnCount == 1 ? 1_280 : columnCount == 2 ? 960 : 640) { imageIndex in
                imageBrowser = MomentImageBrowserState(
                    images: moment.imageAttachments,
                    initialIndex: imageIndex
                )
            } onEdit: {
                model.beginEditingMoment(moment)
            } onToggleFavorite: {
                model.toggleMomentFavorite(moment)
            } onSelectTag: { tag in
                model.toggleMomentTagFilter(tag)
            } onComment: {
                commentingMoment = moment
            } onDelete: {
                model.deleteMoment(moment)
            }
        }
    }

}

private enum MomentFeedLayout: String, CaseIterable, Identifiable {
    case singleColumn
    case doubleColumnWaterfall
    case threeColumnWaterfall
    case fourColumnWaterfall

    var id: String { rawValue }

    var columnCount: Int {
        switch self {
        case .singleColumn: return 1
        case .doubleColumnWaterfall: return 2
        case .threeColumnWaterfall: return 3
        case .fourColumnWaterfall: return 4
        }
    }

    var title: String {
        switch self {
        case .singleColumn: return "单列"
        case .doubleColumnWaterfall: return "双列瀑布"
        case .threeColumnWaterfall: return "三列瀑布"
        case .fourColumnWaterfall: return "四列瀑布"
        }
    }

    var systemImage: String {
        switch self {
        case .singleColumn: return "rectangle"
        case .doubleColumnWaterfall: return "rectangle.split.2x1"
        case .threeColumnWaterfall: return "rectangle.split.3x1"
        case .fourColumnWaterfall: return "rectangle.split.2x2"
        }
    }
}

private struct MomentComposerSection: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let model: NativeAppModel
    @ObservedObject var composer: NativeMomentComposerState
    @State private var isExpanded = false
    @State private var focusRequest = 0
    @State private var isDropTargeted = false

    init(model: NativeAppModel) {
        self.model = model
        _composer = ObservedObject(wrappedValue: model.momentComposer)
    }

    private var isEditing: Bool { composer.editingMomentID != nil }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                    if isExpanded { focusRequest += 1 }
                }
            } label: {
                HStack(spacing: 12) {
                    NativeIcon.image("square.and.pencil", size: 20)
                        .foregroundStyle(appPalette.accent)
                        .frame(width: 36, height: 36)
                        .background(appPalette.lightBlue, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)
                    Text(LocalizedStringKey(isEditing ? "继续编辑" : isExpanded ? "发布微博" : "这一刻，有什么想记录的？"))
                        .font(.body.weight(.medium))
                        .foregroundStyle(appPalette.textPrimary)

                    Spacer()

                    HStack(spacing: 5) {
                        Text(LocalizedStringKey(isExpanded ? "收起" : "开始创作"))
                        NativeIcon.image(isExpanded ? "chevron.up" : "plus", size: 11)
                    }
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(isExpanded ? appPalette.accent : .white)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(isExpanded ? appPalette.lightBlue : appPalette.buttonBlue, in: Capsule())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(LocalizedStringKey(isEditing ? "编辑微博" : "发布微博"))
            .accessibilityValue(Text(LocalizedStringKey(isExpanded ? "已展开" : "已折叠")))
            .background(isDropTargeted ? Color.accentColor.opacity(0.08) : .clear)
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTargeted) { providers in
                guard model.acceptMomentVideoDrop(providers) else { return false }
                withAnimation(.easeInOut(duration: 0.18)) { isExpanded = true }
                return true
            }

            if isExpanded {
                MomentComposerView(model: model, focusRequest: focusRequest)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let message = composer.saveMessage {
                Label(message, nativeIcon: "checkmark.circle", iconSize: 12)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
        .background(appPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(appPalette.accent.opacity(isDropTargeted ? 0.65 : 0.23))
                .allowsHitTesting(false)
        }
        .onAppear {
            // Do not hide an unsaved draft or an edit session when returning to this page.
            isExpanded = isEditing || !composer.draft.isEmpty
        }
        .onReceive(composer.focusRequested) {
            isExpanded = true
            focusRequest += 1
        }
    }
}

private struct MomentComposerView: View {
    @Environment(\.nativeAppPalette) private var appPalette

    @ObservedObject var model: NativeAppModel
    @ObservedObject var composer: NativeMomentComposerState
    @StateObject private var richTextController = MomentRichTextController()
    @State private var isDropTargeted = false

    let focusRequest: Int

    init(model: NativeAppModel, focusRequest: Int) {
        self.model = model
        self.focusRequest = focusRequest
        _composer = ObservedObject(wrappedValue: model.momentComposer)
    }

    private var tags: [String] {
        NativeMomentTag.extract(from: model.momentDraft.text)
    }

    private var tagSuggestions: [String] {
        guard let query = richTextController.activeTagQuery else { return [] }
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Array(
            model.availableMomentTags
                .filter { normalizedQuery.isEmpty || $0.lowercased().hasPrefix(normalizedQuery) }
                .prefix(8)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MomentRichTextEditor(
                text: $composer.draft.text,
                textRuns: $composer.draft.textRuns,
                controller: richTextController,
                onPasteImages: model.uploadMomentPastedImages,
                onDropVideos: model.uploadMomentVideos,
                removesBlankLines: true
            )
                .frame(height: 112)
                .task(id: focusRequest) {
                    guard focusRequest > 0 else { return }
                    await Task.yield()
                    if !Task.isCancelled { richTextController.focus() }
                }
                .overlay(alignment: .topLeading) {
                    if model.momentDraft.text.isEmpty {
                        Text("这一刻，有什么想记录的？")
                            .font(.system(size: 16))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .help("支持 # 标题、**加粗**、*斜体*、~~删除线~~、==高亮== 和 `代码`；#标签 可添加标签。")

            Text("按回车分段；可从访达拖入 MP4 视频")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let query = richTextController.activeTagQuery, !tagSuggestions.isEmpty {
                MomentTagSuggestionMenu(
                    query: query,
                    tags: tagSuggestions,
                    onSelect: richTextController.completeTagSuggestion,
                    onDismiss: richTextController.dismissTagSuggestions
                )
            }

            if !tags.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        Label("标签", nativeIcon: "tag", iconSize: 12)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(tags, id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.tint)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.tint.opacity(0.12), in: Capsule())
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }

            if !model.momentDraft.images.isEmpty {
                HStack {
                    Label("已添加媒体", nativeIcon: "photo.stack")
                    Spacer()
                    Text("\(model.momentDraft.images.count) / 9")
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(model.momentDraft.images) { media in
                            ZStack(alignment: .topTrailing) {
                                Group {
                                    if media.isAudio {
                                        VStack(spacing: 8) {
                                            NativeIcon.image("waveform", size: 32)
                                                .foregroundStyle(appPalette.accent)
                                            Text(media.name)
                                                .font(.caption2)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.center)
                                            Text("MP3").font(.caption2.weight(.semibold))
                                        }
                                        .padding(10)
                                    } else if media.isVideo {
                                        MomentVideoThumbnail(media: media, store: model.store)
                                    } else {
                                        MomentImage(
                                            media: media,
                                            store: model.store,
                                            maxPixelSize: 240
                                        )
                                    }
                                }
                                    .frame(width: 112, height: 112)
                                    .background(.black.opacity(media.isVideo ? 0.9 : 0.04))
                                    .clipShape(RoundedRectangle(cornerRadius: 9))

                                Button {
                                    model.removeMomentMedia(media)
                                } label: {
                                    NativeIcon.image("xmark", size: 12)
                                        .foregroundStyle(.white)
                                        .frame(width: 22, height: 22)
                                        .background(.black.opacity(0.7), in: Circle())
                                        .overlay {
                                            Circle().stroke(.white.opacity(0.8), lineWidth: 1)
                                        }
                                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                                }
                                .buttonStyle(.plain)
                                .padding(6)
                                .help(Text(LocalizedStringKey(media.isAudio ? "移除音频" : media.isVideo ? "移除视频" : "移除图片")))
                                .accessibilityLabel(media.isAudio ? Text(NativeLocalization.text("移除音频 \(media.name)")) : media.isVideo ? Text(NativeLocalization.text("移除视频 \(media.name)")) : Text(NativeLocalization.text("移除图片 \(media.name)")))
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }

            Divider()

            HStack(spacing: 10) {
                Button {
                    richTextController.toggleBold()
                } label: {
                    NativeIcon.image("bold")
                }
                .accessibilityLabel("加粗选中的文字")
                .help("加粗选中的文字")
                .keyboardShortcut("b", modifiers: .command)

                MomentHighlightPicker(controller: richTextController)

                Menu {
                    Button("默认颜色") {
                        richTextController.apply(color: nil)
                    }
                    Divider()
                    ForEach(NativeMomentTextColor.allCases) { color in
                        Button {
                            richTextController.apply(color: color)
                        } label: {
                            Label(LocalizedStringKey(color.label), nativeIcon: "circle.fill")
                                .foregroundStyle(color.swiftUIColor)
                        }
                    }
                } label: {
                    Label("文字颜色", nativeIcon: "paintpalette")
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel("文字颜色")
                .help("修改选中文字的颜色")


                Button {
                    model.chooseMomentImages()
                } label: {
                    Label("添加图片", nativeIcon: "photo.on.rectangle.angled")
                }
                .labelStyle(.iconOnly)
                .help("添加图片")
                .accessibilityLabel("添加图片")
                .disabled(model.momentDraft.images.count >= 9 || model.isUploadingMedia)

                Button {
                    model.chooseMomentVideo()
                } label: {
                    Label("添加视频", nativeIcon: "video.badge.plus")
                }
                .labelStyle(.iconOnly)
                .help("添加视频")
                .accessibilityLabel("添加视频")
                .disabled(model.momentDraft.images.count >= 9 || model.isUploadingMedia)

                Button {
                    model.chooseMomentAudio()
                } label: {
                    Label("添加音频", nativeIcon: "waveform")
                }
                .labelStyle(.iconOnly)
                .help("添加音频")
                .accessibilityLabel("添加音频")
                .disabled(model.momentDraft.images.count >= 9 || model.isUploadingMedia)

                if model.isUploadingMedia {
                    ProgressView()
                        .controlSize(.small)
                        .help("正在上传媒体")
                }

                Spacer()

                Toggle("私密", isOn: $composer.draft.isPrivate)
                    .toggleStyle(.checkbox)
                    .disabled(model.isPublishingMoment)

                Text("\((model.momentDraft.text as NSString).length) / \(NativeMoment.maximumTextLength)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(
                        (model.momentDraft.text as NSString).length >= NativeMoment.maximumTextLength * 9 / 10
                            ? appPalette.accent : Color.secondary
                    )

                if model.editingMomentID != nil {
                    Button("取消") {
                        model.cancelMomentEditing()
                    }
                    .disabled(model.isPublishingMoment)
                }

                if model.isPublishingMoment {
                    ProgressView().controlSize(.small)
                }
                Button {
                    model.publishMoment()
                } label: {
                    Label(
                        LocalizedStringKey(
                            model.isPublishingMoment
                                ? "正在保存…"
                                : model.editingMomentID == nil ? "发布" : "保存修改"
                        ),
                        nativeIcon: model.editingMomentID == nil ? "paperplane.fill" : "checkmark"
                    )
                }
                .nativePrimaryButton()
                .keyboardShortcut(.return, modifiers: .command)
                .help("⌘ Return 保存微博")
                .disabled(model.momentDraft.isEmpty || model.isPublishingMoment || model.isUploadingMedia)
            }

        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTargeted) {
            model.acceptMomentVideoDrop($0)
        }
    }
}

private struct MomentTagSuggestionMenu: View {
    let query: String
    let tags: [String]
    let onSelect: (String) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(
                    LocalizedStringKey(query.isEmpty ? "选择已有标签" : "匹配的标签"),
                    nativeIcon: "number.circle", iconSize: 12
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                Spacer()
                Button(action: onDismiss) {
                    NativeIcon.image("xmark", size: 12)
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("关闭标签建议")
            }

            ForEach(tags, id: \.self) { tag in
                Button {
                    onSelect(tag)
                } label: {
                    HStack(spacing: 8) {
                        NativeIcon.image("tag.fill")
                            .foregroundStyle(.tint)
                        Text("#\(tag)")
                            .font(.callout.weight(.medium))
                        Spacer()
                        Text("选择")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(10)
        .frame(maxWidth: 360, alignment: .leading)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.quaternary)
        }
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("标签建议")
    }
}

private struct MomentCard: View {
    @Environment(\.nativeAppPalette) private var appPalette
    @Environment(\.locale) private var locale

    let moment: NativeMoment
    let store: LocalBlogStore
    let availableWidth: CGFloat
    let videoPosterMaxPixelSize: Int
    let onOpenImage: (Int) -> Void
    let onEdit: () -> Void
    let onToggleFavorite: () -> Void
    let onSelectTag: (String) -> Void
    let onComment: () -> Void
    let onDelete: () -> Void
    @State private var isHovered = false
    @State private var isCollapsed = false
    @State private var emailContent: EmailContent?

    var body: some View {
        let displayContent = moment.displayContent
        let dateLabel = moment.createdAt.nativeDateLabel
        let images = moment.imageAttachments
        let videos = moment.videoAttachments

        let timeLabel = NativeTimestamp.date(from: moment.createdAt)
            .map { $0.formatted(.dateTime.hour().minute().locale(locale)) } ?? dateLabel

        VStack(alignment: .leading, spacing: 0) {
            if !isCollapsed {
                if !images.isEmpty {
                    MomentDeferredMedia(height: MomentMediaSizing.imageHeight(count: images.count, width: availableWidth)) {
                        MomentImageGrid(images: images, store: store, onOpenImage: onOpenImage)
                    }
                }

                if !displayContent.text.isEmpty || !moment.tags.isEmpty || !moment.audioAttachments.isEmpty || !videos.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        if !displayContent.text.isEmpty {
                            MomentStyledText(text: displayContent.text, runs: displayContent.runs)
                                .font(.body)
                                .lineSpacing(3)
                        }

                        if !moment.tags.isEmpty {
                            ScrollView(.horizontal) {
                                HStack(spacing: 7) {
                                    ForEach(moment.tags, id: \.self) { tag in
                                        Button {
                                            onSelectTag(tag)
                                        } label: {
                                            Text("#\(tag)")
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(appPalette.accent)
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 5)
                                                .background(appPalette.accent.opacity(0.09), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .help(NativeLocalization.text("筛选标签 #\(tag)"))
                                    }
                                }
                            }
                            .scrollIndicators(.hidden)
                        }

                        ForEach(moment.audioAttachments) { audio in
                            MomentInlineAudioPlayer(media: audio, store: store)
                        }

                        if !videos.isEmpty {
                            MomentDeferredMedia(height: MomentMediaSizing.videoHeight(count: videos.count, width: max(1, availableWidth - 28))) {
                                VStack(alignment: .leading, spacing: 10) {
                                    ForEach(videos) { video in
                                        MomentInlineVideoPlayer(media: video, store: store, posterMaxPixelSize: videoPosterMaxPixelSize)
                                    }
                                }
                            }
                        }
                    }
                    .padding(14)
                }
            }

            HStack(alignment: .center, spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { isCollapsed.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        NativeIcon.image(isCollapsed ? "chevron.right" : "chevron.down", size: 11)
                        Text(timeLabel)
                            .font(.callout.monospacedDigit())
                            .lineLimit(1)
                    }
                    .foregroundStyle(appPalette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LocalizedStringKey(isCollapsed ? "展开微博" : "折叠微博"))
                .accessibilityValue(Text(LocalizedStringKey(isCollapsed ? "已折叠" : "已展开")))

                if moment.isPrivate {
                    NativeIcon.image("lock.fill", size: 12)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("私密")
                }

                if !isCollapsed {
                    Button(action: onComment) {
                        HStack(spacing: 4) {
                            NativeIcon.image("text.bubble", size: 13)
                            if moment.commentCount > 0 {
                                Text("\(moment.commentCount)").monospacedDigit()
                            }
                        }
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(NativeLocalization.text("评论 \(moment.commentCount)"))
                    .help("查看和发表微博评论")
                }

                Button(action: onToggleFavorite) {
                    NativeIcon.image(moment.isFavorite ? "heart.fill" : "heart", size: 14)
                        .foregroundStyle(moment.isFavorite ? appPalette.accent : appPalette.textSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(Text(LocalizedStringKey(moment.isFavorite ? "取消收藏这条微博" : "收藏这条微博")))
                .accessibilityLabel(LocalizedStringKey(moment.isFavorite ? "取消收藏这条微博" : "收藏这条微博"))

                Menu {
                    Button(action: onEdit) {
                        Label("编辑微博", nativeIcon: "pencil")
                    }
                    Button { emailContent = .moment(moment) } label: {
                        Label("发送邮件…", nativeIcon: "envelope")
                    }
                    if moment.isPrivate {
                        NativeIcon.image("lock.fill", size: 12)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("私密")
                    }

                    Button(action: onToggleFavorite) {
                        Label(
                            LocalizedStringKey(moment.isFavorite ? "取消收藏" : "收藏微博"),
                            nativeIcon: moment.isFavorite ? "heart.slash" : "heart"
                        )
                    }
                    Divider()
                    Button(role: .destructive, action: confirmDeletion) {
                        Label("移入回收站", nativeIcon: "trash")
                    }
                } label: {
                    NativeIcon.image("ellipsis", size: 14)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("更多操作")
                .accessibilityLabel("微博更多操作")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
        }
        .background(appPalette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isHovered ? appPalette.blue.opacity(0.5) : appPalette.border)
                .allowsHitTesting(false)
        }
        .shadow(color: appPalette.shadow.opacity(0.045), radius: 4, y: 2)
        .animation(.easeOut(duration: 0.16), value: isHovered)
        .onHover { isHovered = $0 }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(EmailComposerPresenter(content: $emailContent, store: store))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary(text: displayContent.text, dateLabel: dateLabel))
        .accessibilityHint("可执行收藏、编辑、删除、筛选标签和查看媒体操作")
        .accessibilityAction(named: Text(LocalizedStringKey(moment.isFavorite ? "取消收藏" : "收藏"))) {
            onToggleFavorite()
        }
        .accessibilityAction(named: Text("编辑")) {
            onEdit()
        }
        .accessibilityAction(named: Text("评论")) {
            onComment()
        }
        .accessibilityAction(named: Text("删除")) {
            confirmDeletion()
        }
        .accessibilityActions {
            ForEach(moment.tags, id: \.self) { tag in
                Button(NativeLocalization.text("筛选标签 #\(tag)")) {
                    onSelectTag(tag)
                }
            }
        }
        .modifier(
            MomentCardImageAccessibilityModifier(
                hasImages: !images.isEmpty,
                onOpenImage: { onOpenImage(0) }
            )
        )
    }

    private func accessibilitySummary(text: String, dateLabel: String) -> String {
        var parts = ["leon-book", dateLabel]
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedText.isEmpty {
            parts.append(trimmedText)
        }
        if !moment.tags.isEmpty {
            parts.append(NativeLocalization.text("标签 ") + moment.tags.map { "#\($0)" }.joined(separator: "、"))
        }
        if !moment.imageAttachments.isEmpty {
            parts.append(NativeLocalization.text("\(moment.imageAttachments.count) 张图片"))
        }
        if !moment.audioAttachments.isEmpty {
            parts.append(NativeLocalization.text("\(moment.audioAttachments.count) 个音频"))
        }
        if !moment.videoAttachments.isEmpty {
            parts.append(NativeLocalization.text("\(moment.videoAttachments.count) 个视频"))
        }
        if moment.isFavorite {
            parts.append(NativeLocalization.text("已收藏"))
        }
        return parts.joined(separator: "，")
    }

    private func confirmDeletion() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NativeLocalization.text("将这条微博移入回收站？")
        alert.informativeText = NativeLocalization.text("微博和媒体文件会保留 30 天，可在回收站中恢复，之后自动永久删除。")
        alert.addButton(withTitle: NativeLocalization.text("移入回收站"))
        alert.addButton(withTitle: NativeLocalization.text("取消"))
        alert.buttons.first?.hasDestructiveAction = true

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        onDelete()
    }
}

/// Do not construct dozens of image/player subviews for a card that flashes
/// through the viewport during a fast fling. Keep its footprint while waiting;
/// leaving the virtual column cancels this short, nonblocking warm-up.
struct MomentDeferredMedia<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var ready = false
    @Environment(\.momentMediaIsScrolling) private var isScrolling

    var body: some View {
        ZStack(alignment: .topLeading) {
            if ready {
                content()
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.quinary)
                    .frame(height: height)
            }
        }
        .task(id: isScrolling) {
            // Keep already-visible media in place. Defer only new cards until
            // the wheel settles, rather than repeatedly decoding passing rows.
            guard !isScrolling, !ready else { return }
            do { try await Task.sleep(nanoseconds: 120_000_000) }
            catch { return }
            guard !Task.isCancelled else { return }
            ready = true
        }
        .onDisappear { ready = false }
    }
}

private struct MomentCardImageAccessibilityModifier: ViewModifier {
    let hasImages: Bool
    let onOpenImage: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if hasImages {
            content.accessibilityAction(named: Text("查看图片")) {
                onOpenImage()
            }
        } else {
            content
        }
    }
}

private struct MomentHighlightPicker: View {
    @ObservedObject var controller: MomentRichTextController
    @State private var isPresented = false

    var body: some View {
        HStack(spacing: 2) {
            Button {
                controller.toggleHighlight()
            } label: {
                VStack(spacing: 1) {
                    NativeIcon.image("highlighter")
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color(controller.highlightColor.nsColor.withAlphaComponent(1)))
                        .frame(width: 14, height: 3)
                }
            }
            .accessibilityLabel("高亮文字")
            .help("使用所选颜色高亮；再次点击可取消")

            Button {
                isPresented.toggle()
            } label: {
                NativeIcon.image("chevron.down", size: 9)
                    .frame(width: 14, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择高亮颜色")
            .help("选择高亮颜色")
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("高亮颜色").font(.headline)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(60), spacing: 8), count: 3), spacing: 10) {
                        ForEach(NativeMomentHighlightColor.allCases) { color in
                            Button {
                                controller.apply(highlight: color)
                                isPresented = false
                            } label: {
                                VStack(spacing: 5) {
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color(color.nsColor))
                                        .frame(width: 54, height: 30)
                                        .overlay {
                                            if color == controller.highlightColor {
                                                NativeIcon.image("checkmark", size: 12)
                                                    .foregroundStyle(.primary)
                                            }
                                        }
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 6)
                                                .strokeBorder(color == controller.highlightColor ? Color.accentColor : Color.primary.opacity(0.1))
                                        }
                                    Text(LocalizedStringKey(color.label)).font(.caption)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(LocalizedStringKey(color.label)))
                            .accessibilityAddTraits(color == controller.highlightColor ? .isSelected : [])
                        }
                    }
                    Divider()
                    Button("取消高亮") {
                        controller.apply(highlight: nil)
                        isPresented = false
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)
            }
        }
    }
}

private struct MomentStyledText: View {
    let text: String
    let runs: [NativeMomentTextRun]

    var body: some View {
        renderedText
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private var renderedText: Text {
        let resolvedRuns = runs.map(\.text).joined() == text && !runs.isEmpty
            ? runs
            : [NativeMomentTextRun(text: text, bold: false, color: nil)]
        return resolvedRuns.reduce(Text("")) { partial, run in
            partial + styled(run)
        }
    }

    private func styled(_ run: NativeMomentTextRun) -> Text {
        var attributed = AttributedString(run.text)
        if let color = run.resolvedHighlightColor { attributed.backgroundColor = Color(color.nsColor) }
        var text = Text(attributed)
        if let level = run.headingLevel { text = text.font(.system(size: MomentMarkdownInput.fontSize(for: level))) }
        if run.code == true { text = text.font(.system(.body, design: .monospaced)) }
        if run.italic == true { text = text.italic() }
        if run.strikethrough == true { text = text.strikethrough() }
        let weighted = run.bold ? text.bold() : text
        return run.color.map { weighted.foregroundColor($0.swiftUIColor) } ?? weighted
    }
}

struct MomentImageGrid: View {
    @Environment(\.nativeAppPalette) private var appPalette
    let images: [NativeMedia]
    let store: LocalBlogStore
    let onOpenImage: (Int) -> Void

    var body: some View {
        let columns = MomentMediaSizing.imageColumns(count: images.count)
        // Each post has at most nine attachments. The column already virtualizes
        // posts, so an additional scroll-aware lazy grid only adds layout work.
        VStack(alignment: .leading, spacing: MomentMediaSizing.imageGap) {
            ForEach(0..<((images.count + columns - 1) / columns), id: \.self) { row in
                HStack(spacing: MomentMediaSizing.imageGap) {
                    ForEach(0..<columns, id: \.self) { column in
                        let index = row * columns + column
                        if images.indices.contains(index) {
                            imageButton(images[index], at: index)
                        } else {
                            Color.clear.aspectRatio(1, contentMode: .fit)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(images.count == 1 ? Text("1 张图片") : Text(NativeLocalization.text("\(images.count) 张图片")))
        .accessibilityHint("打开图片浏览器，可在浏览器中逐张查看")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpenImage(0) }
    }

    private func imageButton(_ image: NativeMedia, at index: Int) -> some View {
        Button {
            onOpenImage(index)
        } label: {
            Color.clear
                .aspectRatio(images.count == 1 ? MomentMediaSizing.singleImageRatio : 1, contentMode: .fit)
                .frame(maxHeight: images.count == 1 ? MomentMediaSizing.singleImageMaxHeight : nil)
                .frame(maxWidth: .infinity)
                .background(appPalette.surfaceSecondary)
                .overlay {
                    MomentSizedThumbnail(media: image, store: store)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(NativeLocalization.text("放大浏览图片 \(image.name)"))
        .accessibilityHint("点按打开图片浏览器")
    }
}

private struct MomentSizedThumbnail: View {
    let media: NativeMedia
    let store: LocalBlogStore
    @Environment(\.displayScale) private var displayScale
    @State private var pointSize = CGSize.zero
    @State private var isNearViewport = false

    var body: some View {
        Color.clear.overlay {
            if isNearViewport, pointSize.width > 0 {
                MomentImage(media: media, store: store, maxPixelSize: MomentThumbnailSizing.maxPixelSize(
                    for: pointSize, displayScale: displayScale
                ))
            }
        }
        .background(NativeMediaVisibility(onSizeChange: { pointSize = $0 }) { isNearViewport = $0 })
    }
}

private enum MomentThumbnailSizing {
    private static let minimumPixelSize = 192
    private static let maximumPixelSize = 720
    private static let pixelBucketSize = 64

    static func maxPixelSize(for pointSize: CGSize, displayScale: CGFloat) -> Int {
        let longestSide = max(pointSize.width, pointSize.height)
        let requiredPixels = Int(ceil(longestSide * max(1, displayScale)))
        let bucketedPixels = ((requiredPixels + pixelBucketSize - 1) / pixelBucketSize) * pixelBucketSize
        return min(maximumPixelSize, max(minimumPixelSize, bucketedPixels))
    }
}

private struct MomentImage: View {
    let media: NativeMedia
    let store: LocalBlogStore
    let maxPixelSize: Int
    @Environment(\.nativeImagePipeline) private var imagePipeline

    @State private var image: NSImage?
    @State private var failedToLoad = false

    init(
        media: NativeMedia,
        store: LocalBlogStore,
        maxPixelSize: Int = 480
    ) {
        self.media = media
        self.store = store
        self.maxPixelSize = maxPixelSize
    }

    var body: some View {
        ZStack {
            Color.clear
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else if failedToLoad {
                NativeIcon.image("photo.badge.exclamationmark")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .clipped()
        .task(id: "\(media.url)|\(maxPixelSize)") {
            image = nil
            failedToLoad = false
            guard let url = await store.mediaURL(for: media.url) else {
                guard !Task.isCancelled else { return }
                failedToLoad = true
                return
            }
            guard !Task.isCancelled else { return }
            let decoded = await imagePipeline.image(from: url, mode: .thumbnail(maxPixelSize: maxPixelSize))
            guard !Task.isCancelled else { return }
            image = decoded.image
            failedToLoad = image == nil
        }
        .onDisappear { image = nil }
        .accessibilityLabel(media.name)
    }
}

private struct MomentVideoThumbnail: View {
    let media: NativeMedia
    let store: LocalBlogStore

    @State private var poster: NSImage?
    @State private var isLoadingPoster = true

    var body: some View {
        ZStack {
            Color.black.opacity(0.9)
            if let poster {
                Image(nsImage: poster)
                    .resizable()
                    .scaledToFit()
            }
            NativeIcon.image("play.circle.fill", size: 32)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            Text("MP4")
                .font(.caption2.monospaced().weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(.black.opacity(0.7), in: Capsule())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(6)
        }
        .clipped()
        .overlay(alignment: .topTrailing) {
            if media.isVideo && isLoadingPoster {
                ProgressView().controlSize(.small).padding(8)
                    .accessibilityLabel("正在加载视频封面…")
            }
        }
        .task(id: media.url) {
            isLoadingPoster = true
            defer { if !Task.isCancelled { isLoadingPoster = false } }
            poster = nil
            guard let url = await store.mediaURL(for: media.url) else { return }
            let result = await NativeVideoThumbnailPipeline.shared.thumbnail(for: url, maxPixelSize: 240)
            guard !Task.isCancelled else { return }
            poster = result.image
        }
        .accessibilityLabel(NativeLocalization.text("视频 \(media.name)"))
    }
}

private struct MomentInlineVideoPlayer: View {
    let media: NativeMedia
    let store: LocalBlogStore
    let posterMaxPixelSize: Int
    @Environment(\.displayScale) private var displayScale

    @StateObject private var playback: NativeInlineVideoPlayerModel
    @State private var isNearViewport = false
    @State private var posterPointSize = CGSize.zero

    private var visiblePosterPixelSize: Int? {
        guard posterPointSize.width > 0 else { return nil }
        let required = Int(ceil(max(posterPointSize.width, posterPointSize.height) * max(1, displayScale)))
        return min(posterMaxPixelSize, max(192, ((required + 63) / 64) * 64))
    }

    init(media: NativeMedia, store: LocalBlogStore, posterMaxPixelSize: Int = 1_280) {
        self.media = media
        self.store = store
        self.posterMaxPixelSize = posterMaxPixelSize
        _playback = StateObject(
            wrappedValue: NativeInlineVideoPlayerModel(mediaID: media.url)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // The canvas owns the size. Poster/player intrinsic sizes must not
            // participate in the waterfall's repeated scroll measurements.
            Color.black.opacity(0.92)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    ZStack {
                        switch playback.phase {
                        case .resolving:
                            if isNearViewport {
                                ProgressView("正在读取视频…")
                                    .foregroundStyle(.white)
                            }
                        case .poster:
                            posterButton
                        case .preparing:
                            if let player = playback.player {
                                MomentAVPlayerView(player: player)
                                loadingOverlay
                            } else {
                                ProgressView("正在验证视频…")
                                    .foregroundStyle(.white)
                            }
                        case .ready:
                            if let player = playback.player {
                                MomentAVPlayerView(player: player)
                            } else {
                                ProgressView("正在准备播放器…")
                                    .foregroundStyle(.white)
                            }
                        case let .failed(message):
                            failureView(message: message)
                        }
                    }
                }
            .frame(maxWidth: 840)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(.white.opacity(0.14), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .background(NativeMediaVisibility(onSizeChange: { posterPointSize = $0 }) { isNearViewport = $0 })

            HStack(spacing: 8) {
                Label(media.name, nativeIcon: "video")
                    .lineLimit(1)
                Spacer(minLength: 8)
                if playback.phase == .ready {
                    Text(playback.progressLabel)
                        .font(.caption.monospacedDigit())
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: 840)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(media.url)|\(visiblePosterPixelSize ?? 0)|\(isNearViewport)") {
            guard isNearViewport, let visiblePosterPixelSize else {
                playback.release(discardPoster: true)
                return
            }
            await playback.resolve(using: store, posterMaxPixelSize: visiblePosterPixelSize)
        }
        .onDisappear {
            playback.release(discardPoster: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(NativeLocalization.text("视频 \(media.name)"))
    }

    private var posterButton: some View {
        Button {
            Task { await playback.play() }
        } label: {
            ZStack {
                if let poster = playback.poster {
                    Image(nsImage: poster)
                        .resizable()
                        .scaledToFit()
                }
                Color.black.opacity(playback.poster == nil ? 0.04 : 0.18)
                VStack(spacing: 7) {
                    NativeIcon.image("play.circle.fill", size: 48)
                        .symbolRenderingMode(.monochrome)
                    Group {
                        if let resumeLabel = playback.resumeLabel {
                            Text(resumeLabel)
                        } else {
                            Text("点击播放")
                        }
                    }
                        .font(.callout.weight(.semibold))
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("在瀑布流中播放视频")
    }

    private var loadingOverlay: some View {
        ZStack {
            Color.black.opacity(0.3)
            ProgressView("正在准备播放…")
                .foregroundStyle(.white)
        }
    }

    private func failureView(message: String) -> some View {
        VStack(spacing: 9) {
            Label("无法播放视频", nativeIcon: "video.slash")
                .font(.headline)
            Text(message)
                .font(.caption)
                .multilineTextAlignment(.center)
            Button("重试") {
                Task { await playback.retry() }
            }
            .buttonStyle(.bordered)
        }
        .foregroundStyle(.white)
        .padding(18)
    }
}

private struct MomentInlineAudioPlayer: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let media: NativeMedia
    let store: LocalBlogStore
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var playbackRequested = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(media.name, nativeIcon: "waveform", iconSize: 14)
                .font(.callout.weight(.medium))
                .lineLimit(2)
            if let player {
                MomentAVPlayerView(player: player, audioOnly: true)
                    .frame(height: 44)
            } else if playbackRequested {
                ProgressView().controlSize(.small)
                    .frame(height: 44)
            } else {
                Button {
                    playbackRequested = true
                } label: {
                    Label("播放音频", nativeIcon: "play.circle.fill")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain)
                if failed {
                    Text("无法播放此音频，请检查文件是否损坏。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appPalette.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .task(id: playbackRequested) {
            guard playbackRequested else { return }
            defer { playbackRequested = false }
            failed = false
            player?.pause()
            player = nil
            guard let url = await store.mediaURL(for: media.url) else {
                failed = true
                return
            }
            let asset = AVURLAsset(url: url)
            do {
                let playable = try await asset.load(.isPlayable)
                guard !Task.isCancelled else { return }
                if playable {
                    player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                    player?.play()
                } else {
                    failed = true
                }
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
        .onDisappear {
            playbackRequested = false
            player?.pause()
            player = nil
        }
    }
}

private struct MomentAVPlayerView: NSViewRepresentable {
    let player: AVPlayer
    var audioOnly = false

    func makeNSView(context: Context) -> AVPlayerView {
        let playerView = AVPlayerView()
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = !audioOnly
        playerView.allowsPictureInPicturePlayback = !audioOnly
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

private struct MomentImmersiveBrowserView: View {
    @Environment(\.nativeAppPalette) private var appPalette

    @ObservedObject var model: NativeAppModel

    @Environment(\.dismiss) private var dismiss
    @State private var selectedIndex = 0
    @State private var imageBrowser: MomentImageBrowserState?
    @State private var keyboardMonitor: Any?
    @State private var advancesWhenMoreMomentsLoad = false
    @State private var commentingMoment: NativeMoment?

    private var moments: [NativeMoment] {
        model.filteredMoments
    }

    private var totalMomentCount: Int {
        max(model.filteredMomentCount, moments.count)
    }

    private var selectedMoment: NativeMoment? {
        guard moments.indices.contains(selectedIndex) else { return nil }
        return moments[selectedIndex]
    }

    private var browserSize: CGSize {
        let available = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1_440, height: 900)
        return CGSize(width: available.width * 0.96, height: available.height * 0.94)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Label("微博沉浸浏览", nativeIcon: "play.rectangle.fill")
                    .font(.headline)

                Text("方向键翻页")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                if let selectedMoment {
                    Button {
                        removeKeyboardMonitor()
                        commentingMoment = selectedMoment
                    } label: {
                        Label(NativeLocalization.text("评论 \(selectedMoment.commentCount)"), nativeIcon: "text.bubble")
                    }
                }

                Text(moments.isEmpty ? "0 / 0" : "\(selectedIndex + 1) / \(totalMomentCount)")
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)

                Button {
                    dismiss()
                } label: {
                    Label("退出", nativeIcon: "xmark")
                }
                .keyboardShortcut(.cancelAction)
                .help("退出沉浸浏览模式（Esc）")
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)

            Divider()

            ZStack {
                LinearGradient(
                    colors: [
                        appPalette.lightBlue,
                        appPalette.canvas,
                        appPalette.surfaceSecondary,
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()

                if let selectedMoment {
                    MomentImmersiveSlide(
                        moment: selectedMoment,
                        store: model.store,
                        onOpenImage: { imageIndex in
                            removeKeyboardMonitor()
                            imageBrowser = MomentImageBrowserState(
                                images: selectedMoment.imageAttachments,
                                initialIndex: imageIndex
                            )
                        }
                    )
                    .id(selectedMoment.id)
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
                } else {
                    VStack(spacing: 12) {
                        NativeIcon.image("rectangle.3.group", size: 32)
                            .foregroundStyle(.secondary)
                        Text("没有可浏览的微博")
                            .font(.headline)
                        Text("退出沉浸模式后发布或重新筛选微博。")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.2), value: selectedIndex)

            Divider()

            HStack(spacing: 18) {
                Button {
                    showPreviousMoment()
                } label: {
                    Label("上一页", nativeIcon: "chevron.left")
                        .frame(minWidth: 88)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(selectedIndex == 0 || moments.isEmpty)
                .keyboardShortcut(.leftArrow, modifiers: [])

                ProgressView(
                    value: moments.isEmpty ? 0 : Double(selectedIndex + 1),
                    total: Double(max(1, totalMomentCount))
                )
                .frame(maxWidth: 420)
                .accessibilityLabel("沉浸浏览进度")
                .accessibilityValue(moments.isEmpty ? Text("没有微博") : Text(NativeLocalization.text("第 \(selectedIndex + 1) 页，共 \(totalMomentCount) 页")))

                Button {
                    showNextMoment()
                } label: {
                    Label("下一页", nativeIcon: "chevron.right")
                        .labelStyle(.titleAndIcon)
                        .frame(minWidth: 88)
                }
                .nativePrimaryButton()
                .controlSize(.large)
                .disabled(moments.isEmpty || (!model.hasMoreMoments && selectedIndex == moments.count - 1))
                .keyboardShortcut(.rightArrow, modifiers: [])
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .frame(width: browserSize.width, height: browserSize.height)
        .background(appPalette.canvas)
        .onAppear {
            selectedIndex = min(selectedIndex, max(0, moments.count - 1))
            installKeyboardMonitor()
            preloadMoreMomentsIfNeeded()
        }
        .onChange(of: selectedIndex) { _ in
            preloadMoreMomentsIfNeeded()
        }
        .onChange(of: moments.count) { _ in
            guard advancesWhenMoreMomentsLoad, selectedIndex < moments.count - 1 else { return }
            advancesWhenMoreMomentsLoad = false
            selectedIndex += 1
        }
        .onDisappear {
            removeKeyboardMonitor()
        }
        .sheet(item: $imageBrowser, onDismiss: installKeyboardMonitor) { browser in
            MomentImageBrowserView(
                images: browser.images,
                initialIndex: browser.initialIndex,
                store: model.store
            )
        }
        .sheet(item: $commentingMoment, onDismiss: installKeyboardMonitor) { moment in
            MomentCommentsView(model: model, moment: moment, store: model.store)
        }
    }

    private func installKeyboardMonitor() {
        guard keyboardMonitor == nil else { return }

        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let navigationModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
            guard event.modifierFlags.intersection(navigationModifiers).isEmpty else {
                return event
            }

            switch event.keyCode {
            case 123, 126:
                showPreviousMoment()
                return nil
            case 124, 125:
                showNextMoment()
                return nil
            case 53:
                dismiss()
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyboardMonitor() {
        guard let keyboardMonitor else { return }
        NSEvent.removeMonitor(keyboardMonitor)
        self.keyboardMonitor = nil
    }

    private func showPreviousMoment() {
        guard selectedIndex > 0 else { return }
        selectedIndex -= 1
    }

    private func showNextMoment() {
        if selectedIndex < moments.count - 1 {
            selectedIndex += 1
        } else if model.hasMoreMoments {
            advancesWhenMoreMomentsLoad = true
            model.loadMoreMoments()
        }
    }

    private func preloadMoreMomentsIfNeeded() {
        guard model.hasMoreMoments,
              selectedIndex >= max(0, moments.count - 3) else { return }
        model.loadMoreMoments()
    }
}

private struct MomentImmersiveSlide: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let moment: NativeMoment
    let store: LocalBlogStore
    let onOpenImage: (Int) -> Void

    var body: some View {
        let displayContent = moment.displayContent
        let images = moment.imageAttachments
        let videos = moment.videoAttachments

        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .center, spacing: 12) {
                    NativeIcon.image("person.crop.circle.fill", size: 24)
                        .foregroundStyle(.tint)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("leon-book")
                            .font(.headline)
                        Text(moment.createdAt.nativeDateLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if moment.isFavorite {
                        Label("已收藏", nativeIcon: "heart.fill", iconSize: 12)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appPalette.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(appPalette.lightBlue, in: Capsule())
                    }
                }

                if !displayContent.text.isEmpty {
                    MomentStyledText(text: displayContent.text, runs: displayContent.runs)
                        .font(.system(size: 28, weight: .regular, design: .rounded))
                        .lineSpacing(8)
                }

                if !moment.tags.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(moment.tags, id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.tint)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(.tint.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }

                if !images.isEmpty {
                    MomentImmersiveImageGrid(
                        images: images,
                        store: store,
                        onOpenImage: onOpenImage
                    )
                }

                ForEach(moment.audioAttachments) { audio in
                    MomentInlineAudioPlayer(media: audio, store: store)
                }

                if !videos.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(videos) { video in
                            MomentInlineVideoPlayer(media: video, store: store)
                        }
                    }
                }
            }
            .padding(34)
            .frame(maxWidth: 1_520, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.12), radius: 28, y: 12)
            .padding(.horizontal, 36)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.automatic)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(NativeLocalization.text("第 \(moment.createdAt.nativeDateLabel) 发布的微博"))
    }
}

private struct MomentImmersiveImageGrid: View {
    let images: [NativeMedia]
    let store: LocalBlogStore
    let onOpenImage: (Int) -> Void

    private var columnCount: Int {
        if images.count == 1 { return 1 }
        if images.count <= 4 { return 2 }
        return 3
    }

    private var imageHeight: CGFloat {
        if images.count == 1 { return 600 }
        if images.count <= 4 { return 400 }
        return 290
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 10), count: columnCount)
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
                Button {
                    onOpenImage(index)
                } label: {
                    MomentImage(
                        media: image,
                        store: store,
                        maxPixelSize: 1_280
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: imageHeight)
                    .background(.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(NativeLocalization.text("放大浏览第 \(index + 1) 张图片"))
            }
        }
    }
}

private struct MomentImageBrowserState: Identifiable {
    let id = UUID()
    let images: [NativeMedia]
    let initialIndex: Int
}

struct MomentImageBrowserView: View {
    let images: [NativeMedia]
    let store: LocalBlogStore

    @Environment(\.dismiss) private var dismiss
    @State private var selectedIndex: Int
    @State private var scale: CGFloat = 1
    @State private var keyboardMonitor: Any?

    init(images: [NativeMedia], initialIndex: Int, store: LocalBlogStore) {
        self.images = images
        self.store = store
        _selectedIndex = State(initialValue: min(max(0, initialIndex), max(0, images.count - 1)))
    }

    private var selectedImage: NativeMedia { images[selectedIndex] }
    private var browserSize: CGSize {
        let available = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1_440, height: 900)
        return CGSize(width: available.width * 0.94, height: available.height * 0.90)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(selectedImage.name)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text("\(selectedIndex + 1) / \(images.count)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button {
                    scale = max(1, scale - 0.5)
                } label: {
                    NativeIcon.image("minus.magnifyingglass")
                }
                .disabled(scale <= 1)
                .help("缩小")
                Button {
                    scale = min(4, scale + 0.5)
                } label: {
                    NativeIcon.image("plus.magnifyingglass")
                }
                .disabled(scale >= 4)
                .help("放大")
                Button("适合窗口") {
                    scale = 1
                }
                .disabled(scale == 1)
                Button {
                    dismiss()
                } label: {
                    NativeIcon.image("xmark")
                }
                .help("关闭图片浏览器")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            HStack(spacing: 14) {
                Button {
                    showPreviousImage()
                } label: {
                    NativeIcon.image("chevron.left.circle.fill", size: 32)
                }
                .buttonStyle(.plain)
                .disabled(selectedIndex == 0)
                .accessibilityLabel("上一张图片")

                MomentZoomableImage(media: selectedImage, store: store, scale: $scale)
                    .id(selectedImage.id)

                Button {
                    showNextImage()
                } label: {
                    NativeIcon.image("chevron.right.circle.fill", size: 32)
                }
                .buttonStyle(.plain)
                .disabled(selectedIndex == images.count - 1)
                .accessibilityLabel("下一张图片")
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            ScrollView(.horizontal) {
                HStack(spacing: 9) {
                    ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
                        Button {
                            selectedIndex = index
                            scale = 1
                        } label: {
                            MomentImage(
                                media: image,
                                store: store,
                                maxPixelSize: 180
                            )
                                .frame(width: 74, height: 74)
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 7)
                                        .strokeBorder(
                                            index == selectedIndex ? Color.accentColor : .clear,
                                            lineWidth: 3
                                        )
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(NativeLocalization.text("查看第 \(index + 1) 张图片"))
                    }
                }
                .padding(14)
            }
            .scrollIndicators(.hidden)
            .frame(height: 104)
        }
        .frame(width: browserSize.width, height: browserSize.height)
        .background(Color.gray.opacity(0.72).ignoresSafeArea())
        .onAppear {
            installKeyboardMonitor()
        }
        .onDisappear {
            removeKeyboardMonitor()
        }
    }

    private func installKeyboardMonitor() {
        guard keyboardMonitor == nil else { return }

        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let navigationModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
            guard event.modifierFlags.intersection(navigationModifiers).isEmpty else {
                return event
            }

            switch event.keyCode {
            case 123:
                showPreviousImage()
                return nil
            case 124:
                showNextImage()
                return nil
            case 53:
                dismiss()
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyboardMonitor() {
        guard let keyboardMonitor else { return }
        NSEvent.removeMonitor(keyboardMonitor)
        self.keyboardMonitor = nil
    }

    private func showPreviousImage() {
        guard selectedIndex > 0 else { return }
        selectedIndex -= 1
        scale = 1
    }

    private func showNextImage() {
        guard selectedIndex < images.count - 1 else { return }
        selectedIndex += 1
        scale = 1
    }
}

private struct MomentZoomableImage: View {
    let media: NativeMedia
    let store: LocalBlogStore
    @Binding var scale: CGFloat
    @Environment(\.nativeImagePipeline) private var imagePipeline

    @State private var image: NSImage?
    @State private var failedToLoad = false
    @State private var gestureStartScale: CGFloat = 1

    var body: some View {
        GeometryReader { proxy in
            ScrollView([.horizontal, .vertical]) {
                ZStack {
                    Color.clear
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(
                                width: max(proxy.size.width, proxy.size.width * scale),
                                height: max(proxy.size.height, proxy.size.height * scale)
                            )
                    } else if failedToLoad {
                        NativeIcon.image("photo.badge.exclamationmark", size: 32)
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                .frame(
                    width: max(proxy.size.width, proxy.size.width * scale),
                    height: max(proxy.size.height, proxy.size.height * scale)
                )
            }
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        scale = min(4, max(1, gestureStartScale * value))
                    }
                    .onEnded { _ in
                        gestureStartScale = scale
                    }
            )
        }
        .background(Color.gray.opacity(0.48), in: RoundedRectangle(cornerRadius: 12))
        .task(id: media.url) {
            image = nil
            failedToLoad = false
            guard let url = await store.mediaURL(for: media.url) else {
                guard !Task.isCancelled else { return }
                failedToLoad = true
                return
            }
            guard !Task.isCancelled else { return }
            let decoded = await imagePipeline.image(from: url, mode: .fullSize)
            guard !Task.isCancelled else { return }
            image = decoded.image
            failedToLoad = image == nil
        }
        .onDisappear { image = nil }
        .accessibilityLabel(NativeLocalization.text("大图浏览：\(media.name)"))
    }
}

private extension NativeMomentTextColor {
    var swiftUIColor: Color {
        switch self {
        case .red: return .red
        case .orange: return .orange
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        case .pink: return .pink
        }
    }
}
