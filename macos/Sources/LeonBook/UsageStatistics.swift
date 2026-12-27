import Foundation

enum ActivityKind: String, CaseIterable {
    case articlePublished = "article_published"
    case articleEdited = "article_edited"
    case momentPublished = "moment_published"
    case momentEdited = "moment_edited"
    case imageUploaded = "image_published"
    case other
}

enum UsagePeriod: Int, CaseIterable {
    case week = 7, month = 30, quarter = 90, year = 365
}

struct UsageStatistics {
    struct Bucket {
        let start: Date
        var end: Date
        var count: Int
    }

    let period: UsagePeriod
    private(set) var trend: [Bucket] = []
    private(set) var hours = Array(repeating: 0, count: 24)
    private(set) var weekdays = Array(repeating: 0, count: 7)
    private(set) var kinds: [ActivityKind: Int] = [:]
    private(set) var total = 0
    private(set) var activeDays = 0
    private(set) var longestStreak = 0
    private(set) var peakDay = 0

    init(activity: [NativeActivityDay], period: UsagePeriod, filter: ActivityKind? = nil,
         now: Date = Date(), calendar: Calendar = .current) {
        self.period = period
        let days = Dictionary(uniqueKeysWithValues: activity.map { ($0.date, $0) })
        let today = calendar.startOfDay(for: now)
        var streak = 0
        // Keep empty local days in the series so gaps break streaks, including across DST.
        for offset in (1 - period.rawValue)...0 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let day = days[NativeActivityDay.key(for: date, calendar: calendar)]
            var count = 0
            if let day {
                for (kind, histogram) in day.hoursByKind where filter == nil || kind == filter {
                    for (hour, value) in histogram {
                        hours[hour] += value
                        kinds[kind, default: 0] += value
                        count += value
                    }
                }
            }
            total += count
            if count > 0 { activeDays += 1 }
            streak = count == 0 ? 0 : streak + 1
            longestStreak = max(longestStreak, streak)
            peakDay = max(peakDay, count)
            let weekday = (calendar.component(.weekday, from: date) - calendar.firstWeekday + 7) % 7
            weekdays[weekday] += count

            if period == .year, let last = trend.last,
               calendar.isDate(last.start, equalTo: date, toGranularity: .month) {
                trend[trend.count - 1].end = date
                trend[trend.count - 1].count += count
            } else {
                trend.append(Bucket(start: date, end: date, count: count))
            }
        }
    }
}

struct ArticleUsageStatistics {
    struct Ranking {
        let name: String
        let count: Int
    }

    private(set) var articleCount = 0
    private(set) var wordCount = 0
    private(set) var views = 0
    private(set) var readCount = 0
    private(set) var lengths = Array(repeating: 0, count: 5)
    let topArticles: [Ranking]
    let topCategories: [Ranking]

    init(articles: [NativeArticleSummary], showsPrivate: Bool) {
        var categories: [String: Int] = [:]
        var ranked: [Ranking] = []
        for article in articles where showsPrivate || !article.isPrivate {
            articleCount += 1
            let words = max(0, article.wordCount)
            wordCount += words
            views += article.pageViews
            if article.pageViews > 0 {
                readCount += 1
                ranked.append(Ranking(name: article.title, count: article.pageViews))
            }
            let index = [500, 1000, 2000, 5000].prefix { words >= $0 }.count
            lengths[index] += 1
            categories[article.category.trimmingCharacters(in: .whitespacesAndNewlines), default: 0] += 1
        }

        func topFive(_ items: [Ranking]) -> [Ranking] {
            Array(items.sorted {
                $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count
            }.prefix(5))
        }
        topArticles = topFive(ranked)
        topCategories = topFive(categories.map { Ranking(name: $0.key, count: $0.value) })
    }
}
