import SwiftUI
import UniformTypeIdentifiers

struct NativeArticleCardDrag: Codable, Transferable {
    let origin: NativeArticleLibraryLocation
    let slug: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "com.leonbook.article-card", conformingTo: .data))
            .visibility(.ownProcess)
        ProxyRepresentation(exporting: \.slug)
    }

    @MainActor
    static func articles(for drops: [Self], in candidates: [NativeArticleSummary], model: NativeAppModel) -> [NativeArticleSummary] {
        guard !drops.isEmpty, drops.allSatisfy({ model.acceptsArticleDrop(from: $0.origin) }) else { return [] }
        let slugs = Set(drops.map(\.slug))
        let articles = candidates.filter { slugs.contains($0.slug) }
        return articles.count == slugs.count ? articles : []
    }
}

struct ArticleLibraryBoardView: View {
    @ObservedObject var model: NativeAppModel
    let articles: [NativeArticleSummary]
    let groupBy: NativeArticleGroupField
    let onChangeGroupBy: (NativeArticleGroupField) -> Void

    private var effectiveGroupBy: NativeArticleGroupField {
        groupBy == .none ? .status : groupBy
    }

    private var lanes: [BoardLane] {
        var values: [String: [NativeArticleSummary]] = [:]
        for article in articles {
            values[effectiveGroupBy.label(for: article), default: []].append(article)
        }
        let labels: [String]
        if effectiveGroupBy == .status {
            labels = [NativeArticleStatus.draft.label, NativeArticleStatus.published.label]
                + values.keys.filter {
                    $0 != NativeArticleStatus.draft.label && $0 != NativeArticleStatus.published.label
                }.sorted()
        } else {
            labels = values.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        return labels.map { BoardLane(label: $0, articles: values[$0, default: []]) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("按").foregroundStyle(.secondary)
                Menu {
                    ForEach([NativeArticleGroupField.status, .category, .tag], id: \.self) { field in
                        Button {
                            onChangeGroupBy(field)
                        } label: {
                            Label(
                                LocalizedStringKey(field.label),
                                nativeIcon: effectiveGroupBy == field ? "checkmark" : "rectangle.3.group"
                            )
                        }
                    }
                } label: {
                    Label(LocalizedStringKey(effectiveGroupBy.label), nativeIcon: "rectangle.3.group")
                }
                Text("分组；拖动卡片即可修改对应字段。")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .padding(.horizontal, 22)
            .padding(.top, 12)

            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(lanes) { lane in
                        BoardLaneColumn(
                            model: model,
                            allArticles: articles,
                            lane: lane,
                            groupBy: effectiveGroupBy
                        )
                    }
                }
                .padding(20)
            }
        }
    }

}

private struct BoardLane: Identifiable {
    let label: String
    let articles: [NativeArticleSummary]
    var id: String { label }
}

private struct BoardLaneColumn: View {
    @ObservedObject var model: NativeAppModel
    let allArticles: [NativeArticleSummary]
    let lane: BoardLane
    let groupBy: NativeArticleGroupField

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(groupBy == .status ? NativeLocalization.string(lane.label, language: NativeLocalization.currentLanguage) : lane.label).font(.headline)
                Text("\(lane.articles.count)")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                Spacer()
                Button {
                    model.newArticle(inBoardGroup: lane.label, field: groupBy)
                } label: {
                    NativeIcon.image("plus")
                }
                .buttonStyle(.plain)
                .disabled(model.isMarkdownSourceReadOnly)
                .help(NativeLocalization.text("在“\(lane.label)”中新建页面"))
            }

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(lane.articles) { article in
                        BoardArticleCard(model: model, article: article)
                            .draggable(NativeArticleCardDrag(origin: model.articleLibraryLocation, slug: article.slug))
                    }
                    if lane.articles.isEmpty {
                        Text("拖动页面到这里")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, minHeight: 72)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 272, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Color.secondary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
        .dropDestination(for: NativeArticleCardDrag.self) { cards, _ in
            let articles = NativeArticleCardDrag.articles(for: cards, in: allArticles, model: model)
            guard !articles.isEmpty else { return false }
            return model.moveArticles(articles, toGroup: lane.label, field: groupBy) != nil
        }
    }
}

private struct BoardArticleCard: View {
    @Environment(\.nativeAppPalette) private var appPalette

    @ObservedObject var model: NativeAppModel
    let article: NativeArticleSummary

    var body: some View {
        Button { model.selectSlug(article.slug) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(article.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if !article.excerpt.isEmpty {
                    Text(article.excerpt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack {
                    Label(article.category, nativeIcon: "folder")
                    Spacer()
                    Text(article.updatedAt.nativeDateLabel)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appPalette.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.14)) }
        }
        .buttonStyle(.plain)
    }
}

struct ArticleLibraryCalendarView: View {
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var environmentCalendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.nativeAppPalette) private var appPalette

    @ObservedObject var model: NativeAppModel
    let articles: [NativeArticleSummary]
    @AppStorage("articleLibraryCalendarDateProperty") private var allArticlesDatePropertyKey = ""
    @State private var displayedMonth = Calendar.current.date(
        from: Calendar.current.dateComponents([.year, .month], from: Date())
    ) ?? Date()
    @State private var projection = NativeArticleCalendarProjection()
    @State private var expandedDay: Date?

    private var calendar: Calendar {
        var value = environmentCalendar
        value.locale = locale
        value.timeZone = timeZone
        return value
    }

    private var datePropertyKey: String? {
        let value = allArticlesDatePropertyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private var availableDatePropertyKeys: [String] {
        projection.availableDatePropertyKeys
    }

    private var unscheduledArticles: [NativeArticleSummary] {
        projection.unscheduledArticles
    }

    private var weekdaySymbols: [String] {
        let symbols = calendar.veryShortWeekdaySymbols
        let start = calendar.firstWeekday - 1
        return Array(symbols[start...] + symbols[..<start])
    }

    private var monthTitle: String {
        displayedMonth.formatted(.dateTime.year().month(.wide).locale(locale))
    }

    private var days: [NativeArticleCalendarDay] {
        projection.days(in: displayedMonth, calendar: calendar)
    }

    var body: some View {
        let snapshot = NativeArticleCalendarSnapshot(
            articles: articles,
            datePropertyKey: datePropertyKey,
            calendar: calendar
        )
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button { shiftMonth(-1) } label: { NativeIcon.image("chevron.left") }
                        .accessibilityLabel("上个月")
                        .help("上个月")
                    Button("今天") {
                        displayedMonth = calendar.date(
                            from: calendar.dateComponents([.year, .month], from: Date())
                        ) ?? Date()
                    }
                    Button { shiftMonth(1) } label: { NativeIcon.image("chevron.right") }
                        .accessibilityLabel("下个月")
                        .help("下个月")
                    Text(monthTitle).font(.title3.weight(.semibold))
                    Spacer()
                    Menu {
                        Button {
                            setDateProperty(nil)
                        } label: {
                            Label("更新时间", nativeIcon: datePropertyKey == nil ? "checkmark" : "clock")
                        }
                        if !availableDatePropertyKeys.isEmpty { Divider() }
                        ForEach(availableDatePropertyKeys, id: \.self) { key in
                            Button {
                                setDateProperty(key)
                            } label: {
                                Label(key, nativeIcon: datePropertyKey == key ? "checkmark" : "calendar")
                            }
                        }
                    } label: {
                        Label {
                            if let datePropertyKey {
                                Text(datePropertyKey)
                            } else {
                                Text("更新时间")
                            }
                        } icon: {
                            NativeIcon.image("calendar.badge.clock")
                        }
                    }
                    .help("选择日历使用的日期属性")
                }

                if datePropertyKey != nil {
                    HStack(spacing: 8) {
                        Label(NativeLocalization.text("未排期 \(unscheduledArticles.count)"), nativeIcon: "tray", iconSize: 12)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 6) {
                                if unscheduledArticles.isEmpty {
                                    Text("拖到这里可清除日期")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                ForEach(unscheduledArticles) { article in
                                    Button(article.title) { model.selectSlug(article.slug) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .draggable(NativeArticleCardDrag(origin: model.articleLibraryLocation, slug: article.slug))
                                }
                            }
                        }
                    }
                    .padding(8)
                    .background(Color.secondary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
                    .dropDestination(for: NativeArticleCardDrag.self) { cards, _ in
                        updateDate(of: cards, to: "")
                    }
                    .help("把日历卡片拖到这里可清除日期")
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 7), spacing: 8) {
                    ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, weekday in
                        Text(weekday)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }

                    ForEach(days) { day in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(day.date.formatted(.dateTime.day().locale(locale)))
                                    .font(.caption.weight(calendar.isDateInToday(day.date) ? .bold : .regular))
                                    .foregroundStyle(day.isInDisplayedMonth ? .primary : .tertiary)
                                Spacer()
                                Button {
                                    model.newArticle(
                                        onCalendarDate: dateString(for: day.date),
                                        propertyKey: datePropertyKey
                                    )
                                } label: {
                                    NativeIcon.image("plus")
                                }
                                .buttonStyle(.plain)
                                .disabled(model.isMarkdownSourceReadOnly)
                                .help("在这一天新建页面")
                            }
                            ForEach(day.articles.prefix(4)) { article in
                                calendarArticle(article)
                            }
                            if day.articles.count > 4 {
                                Button(NativeLocalization.text("另有 \(day.articles.count - 4) 篇")) {
                                    expandedDay = day.date
                                }
                                .font(.caption)
                                .buttonStyle(.link)
                                .popover(isPresented: Binding(
                                    get: { expandedDay == day.date },
                                    set: { if !$0 && expandedDay == day.date { expandedDay = nil } }
                                )) {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text(day.date.formatted(.dateTime.year().month().day().locale(locale)))
                                            .font(.headline)
                                        ScrollView {
                                            LazyVStack(spacing: 5) {
                                                ForEach(day.articles) { article in calendarArticle(article) }
                                            }
                                        }
                                    }
                                    .padding(12)
                                    .frame(width: 290, height: min(340, CGFloat(day.articles.count) * 30 + 54))
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(7)
                        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
                        .background(
                            day.isInDisplayedMonth ? appPalette.surface : Color.secondary.opacity(0.025),
                            in: RoundedRectangle(cornerRadius: 9)
                        )
                        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Color.secondary.opacity(0.12)) }
                        .dropDestination(for: NativeArticleCardDrag.self) { cards, _ in
                            updateDate(of: cards, to: dateString(for: day.date))
                        }
                    }
                }
            }
            .padding(20)
        }
        .task(id: snapshot) {
            let build = Task.detached(priority: .userInitiated) {
                NativeArticleCalendarProjection(snapshot: snapshot)
            }
            let updated = await withTaskCancellationHandler {
                await build.value
            } onCancel: {
                build.cancel()
            }
            guard !Task.isCancelled else { return }
            projection = updated
        }
    }

    private func updateDate(of cards: [NativeArticleCardDrag], to value: String) -> Bool {
        guard let datePropertyKey else { return false }
        let dropped = NativeArticleCardDrag.articles(for: cards, in: articles, model: model)
        guard !dropped.isEmpty else { return false }
        return model.updateArticleProperties(articles: dropped, key: datePropertyKey, kind: .date, text: value) != nil
    }

    private func calendarArticle(_ article: NativeArticleSummary) -> some View {
        Button {
            expandedDay = nil
            model.selectSlug(article.slug)
        } label: {
            Text(article.title)
                .font(.caption)
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
        .help(article.title)
        .draggable(NativeArticleCardDrag(origin: model.articleLibraryLocation, slug: article.slug))
    }

    private func setDateProperty(_ key: String?) {
        allArticlesDatePropertyKey = key ?? ""
    }

    private func shiftMonth(_ amount: Int) {
        displayedMonth = calendar.date(byAdding: .month, value: amount, to: displayedMonth) ?? displayedMonth
    }

    private func dateString(for date: Date) -> String {
        NativeArticleCalendarProjection.propertyDateString(for: date, timeZone: calendar.timeZone)
    }
}
