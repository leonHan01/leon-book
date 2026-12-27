import Charts
import SwiftUI

private extension ActivityKind {
    var label: LocalizedStringKey {
        switch self {
        case .articlePublished: return "文章发布"
        case .articleEdited: return "文章编辑"
        case .momentPublished: return "微博发布"
        case .momentEdited: return "微博编辑"
        case .imageUploaded: return "图片上传"
        case .other: return "其他活动"
        }
    }
}

struct UsageStatisticsView: View {
    @ObservedObject var model: NativeAppModel
    @Environment(\.nativeAppPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var showsArticles = false
    @State private var period = UsagePeriod.month
    @State private var filter: ActivityKind?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("使用统计", nativeIcon: "chart.bar").font(.title3.weight(.semibold))
                Spacer()
                Picker("使用统计", selection: $showsArticles) {
                    Text("创作活动").tag(false)
                    Text("文章概览").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if showsArticles {
                        articleReport(ArticleUsageStatistics(articles: model.articles, showsPrivate: model.privacyModeEnabled))
                    } else {
                        activityControls
                        activityReport(UsageStatistics(activity: model.activity, period: period, filter: filter))
                    }
                }
                .padding(20)
            }
            .id(showsArticles)
            .background(palette.canvas)
        }
        .frame(minWidth: 680, idealWidth: 840, maxWidth: 1100, minHeight: 460, idealHeight: 700, maxHeight: 900)
        .background(palette.surface)
    }

    private var activityControls: some View {
        HStack {
            Picker("时间范围", selection: $period) {
                ForEach(UsagePeriod.allCases, id: \.self) { range in
                    Text(NativeLocalization.text("近 \(range.rawValue) 天")).tag(range)
                }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            Spacer()
            Picker("活动类型", selection: $filter) {
                Text("全部").tag(nil as ActivityKind?)
                ForEach(ActivityKind.allCases, id: \.self) { kind in
                    if kind != .other || model.activity.contains(where: { $0.hoursByKind[.other] != nil }) {
                        Text(kind.label).tag(Optional(kind))
                    }
                }
            }
            .fixedSize()
        }
    }

    @ViewBuilder private func activityReport(_ stats: UsageStatistics) -> some View {
        summary {
            StatCard(title: "活动次数", value: stats.total.formatted())
            StatCard(title: "活跃天数", value: "\(stats.activeDays) / \(period.rawValue)")
            StatCard(title: "最长连续天数", value: stats.longestStreak.formatted())
            StatCard(title: "单日最高次数", value: stats.peakDay.formatted())
        }
        if stats.total == 0 {
            emptyState("所选范围内暂无创作活动")
        } else {
            ActivityCharts(stats: stats)
                .id(period)
        }
        Text("按本地时间汇总工作区保留的最近 10,000 条创作记录，包含私密内容的活动次数。")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func articleReport(_ stats: ArticleUsageStatistics) -> some View {
        Text("按当前可见文章汇总，阅读次数为历史累计值。")
            .font(.callout).foregroundStyle(.secondary)
        summary {
            StatCard(title: "全部文章", value: stats.articleCount.formatted())
            StatCard(title: "总字数", value: stats.wordCount.formatted())
            StatCard(title: "累计阅读次数", value: stats.views.formatted())
            StatCard(title: "读过的文章", value: stats.readCount.formatted())
        }
        if stats.articleCount == 0 {
            emptyState("还没有文章")
        } else {
            StatisticsPanel {
                Text("阅读排行 · 前五篇").font(.headline)
                if stats.topArticles.isEmpty {
                    Text("暂无阅读记录").foregroundStyle(.secondary).padding(.vertical)
                } else {
                    ranking(stats.topArticles, fallback: "未命名文章", color: palette.accent)
                }
            }
            HStack(alignment: .top, spacing: 16) {
                StatisticsPanel {
                    Text("分类篇数 · 前五名").font(.headline)
                    ranking(stats.topCategories, fallback: "未分类", color: .teal)
                }
                StatisticsPanel {
                    Text("文章篇幅分布").font(.headline)
                    let intervals = ["0–499", "500–999", "1,000–1,999", "2,000–4,999", "5,000+"]
                    ForEach(intervals.indices, id: \.self) { index in
                        StatisticsBar(label: Text(intervals[index]), value: stats.lengths[index],
                                      maximum: stats.articleCount, color: .indigo)
                    }
                }
            }
        }
    }

    private func ranking(_ items: [ArticleUsageStatistics.Ranking], fallback: LocalizedStringKey, color: Color) -> some View {
        ForEach(items.indices, id: \.self) { index in
            let item = items[index]
            StatisticsBar(label: item.name.isEmpty ? Text(fallback) : Text(verbatim: item.name),
                          value: item.count, maximum: items.first?.count ?? 0, color: color)
                .help(item.name)
        }
    }

    private func summary<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 0, content: content)
            .padding(.vertical, 8)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.border))
    }

    private func emptyState(_ message: LocalizedStringKey) -> some View {
        VStack(spacing: 12) {
            NativeIcon.image("chart.bar", size: 32)
            Text(message)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 220)
    }
}

private struct ActivityCharts: View {
    let stats: UsageStatistics
    @Environment(\.nativeAppPalette) private var palette
    @Environment(\.locale) private var locale

    private var weekdayLabels: [String] {
        var calendar = Calendar.current
        let first = calendar.firstWeekday - 1
        calendar.locale = locale
        let symbols = calendar.shortStandaloneWeekdaySymbols
        return (0..<7).map { symbols[($0 + first) % 7] }
    }

    private var trend: [StatisticsPoint] {
        stats.trend.map { bucket in
            let month = stats.period == .year
            let format = Date.FormatStyle(locale: locale).month(.defaultDigits).day()
            let start = bucket.start.formatted(format)
            let label = month ? bucket.start.formatted(Date.FormatStyle(locale: locale).month(.abbreviated)) : start
            let detail = month ? "\(bucket.start.formatted(format.year())) – \(bucket.end.formatted(format))" : start
            return StatisticsPoint(label: label, detail: detail, value: bucket.count)
        }
    }

    var body: some View {
        StatisticsPanel {
            StatisticsPlot(title: stats.period == .year ? "每月活动次数" : "每日活动次数",
                           points: trend, color: palette.accent, isTrend: true)
        }
        HStack(alignment: .top, spacing: 16) {
            StatisticsPanel {
                StatisticsPlot(title: "星期分布", points: weekdayLabels.enumerated().map { index, label in
                    StatisticsPoint(label: label, detail: label, value: stats.weekdays[index])
                }, color: .teal)
            }
            StatisticsPanel {
                StatisticsPlot(title: "活跃时段", points: stats.hours.indices.map { hour in
                    let time = String(format: "%02d", hour)
                    return StatisticsPoint(label: time, detail: "\(time):00–\(time):59", value: stats.hours[hour])
                }, color: .indigo)
            }
        }
        StatisticsPanel {
            Text("活动构成").font(.headline)
            ForEach(ActivityKind.allCases, id: \.self) { kind in
                if let count = stats.kinds[kind] {
                    StatisticsBar(label: Text(kind.label), value: count, maximum: stats.total,
                                  color: palette.accent, showsPercentage: true)
                }
            }
        }
    }
}

private struct StatisticsPanel<Content: View>: View {
    @Environment(\.nativeAppPalette) private var palette
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.border))
    }
}

private struct StatisticsBar: View {
    let label: Text
    let value: Int
    let maximum: Int
    let color: Color
    var showsPercentage = false

    var body: some View {
        let fraction = Double(value) / Double(max(1, maximum))
        HStack(spacing: 12) {
            label.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            GeometryReader { geometry in
                Capsule().fill(color.opacity(0.12))
                Capsule().fill(color).frame(width: geometry.size.width * fraction)
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            Text(value.formatted()).monospacedDigit().frame(minWidth: 36, alignment: .trailing)
            if showsPercentage {
                Text(fraction, format: .percent.precision(.fractionLength(1)))
                    .foregroundStyle(.secondary).monospacedDigit().frame(width: 56, alignment: .trailing)
            }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

private struct StatisticsPoint {
    let label: String
    let detail: String
    let value: Int
}

private struct StatisticsPlot: View {
    let title: LocalizedStringKey
    let points: [StatisticsPoint]
    let color: Color
    var isTrend = false
    @State private var hovered: Int?

    private var selected: Int? {
        if let hovered, points.indices.contains(hovered) { return hovered }
        return points.indices.max { points[$0].value < points[$1].value }
    }

    private var ticks: [Double] {
        let step = max(1, Int(ceil(Double(points.count) / (isTrend ? 8 : 7))))
        return stride(from: 0, to: points.count, by: step).map { Double($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                if let selected {
                    let point = points[selected]
                    Group {
                        if hovered == nil { Text("峰值") }
                        Text(point.detail)
                        Text(point.value.formatted()).bold().foregroundStyle(color)
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Chart {
                ForEach(points.indices, id: \.self) { index in
                    let x = PlottableValue.value("日期或时段", Double(index))
                    let y = PlottableValue.value("活动次数", Double(points[index].value))
                    if isTrend {
                        AreaMark(x: x, y: y)
                            .foregroundStyle(LinearGradient(colors: [color.opacity(0.25), color.opacity(0.01)],
                                                            startPoint: .top, endPoint: .bottom))
                            .accessibilityHidden(true)
                        LineMark(x: x, y: y)
                            .foregroundStyle(color)
                            .accessibilityLabel(Text(points[index].detail))
                            .accessibilityValue(Text(points[index].value.formatted()))
                    } else {
                        BarMark(x: x, y: y, width: .ratio(0.7))
                            .cornerRadius(3)
                            .foregroundStyle(color.opacity(selected == index ? 1 : 0.65))
                            .accessibilityLabel(Text(points[index].detail))
                            .accessibilityValue(Text(points[index].value.formatted()))
                    }
                }
                if isTrend, let selected {
                    RuleMark(x: .value("日期或时段", Double(selected)))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                        .foregroundStyle(color.opacity(0.5))
                        .accessibilityHidden(true)
                    PointMark(x: .value("日期或时段", Double(selected)), y: .value("活动次数", Double(points[selected].value)))
                        .foregroundStyle(color)
                        .accessibilityHidden(true)
                }
            }
            .chartXScale(domain: -0.5...(Double(points.count) - 0.5))
            .chartXAxis {
                AxisMarks(values: ticks) { tick in
                    if let x = tick.as(Double.self), points.indices.contains(Int(x)) {
                        AxisValueLabel { Text(points[Int(x)].label) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { tick in
                    if let value = tick.as(Double.self), value == value.rounded() {
                        AxisGridLine()
                        AxisValueLabel { Text(Int(value).formatted()) }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Color.clear.contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case let .active(location) = phase,
                               geometry[proxy.plotAreaFrame].contains(location),
                               let x: Double = proxy.value(atX: location.x - geometry[proxy.plotAreaFrame].minX) {
                                hovered = Int(x.rounded())
                            } else {
                                hovered = nil
                            }
                        }
                }
            }
            .frame(height: isTrend ? 155 : 120)
        }
    }
}
