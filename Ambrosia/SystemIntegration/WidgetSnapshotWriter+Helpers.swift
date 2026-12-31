import AmbrosiaShared
import Foundation

extension WidgetSnapshotWriter {

    static func diversifyByAuthor<T>(
        _ items: [T],
        limit: Int,
        maxPerAuthor: Int = 2,
        authorKey: (T) -> String
    ) -> [T] {
        guard limit > 0, !items.isEmpty else { return [] }
        let cap = max(1, maxPerAuthor)
        var selected: [T] = []
        var overflow: [T] = []
        var counts: [String: Int] = [:]
        selected.reserveCapacity(min(limit, items.count))

        for item in items {
            let key = authorKey(item).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let current = counts[key, default: 0]
            if current < cap {
                counts[key] = current + 1
                selected.append(item)
                if selected.count >= limit {
                    return selected
                }
            } else {
                overflow.append(item)
            }
        }

        if selected.count < limit && !overflow.isEmpty {
            let remaining = limit - selected.count
            selected.append(contentsOf: overflow.prefix(remaining))
        }
        return selected
    }

    static func filterFreeformTags(
        _ raw: [(tag: String, count: Int)],
        mode: WidgetTagMode,
        blockedTags: Set<String>,
        libraryHash: String,
        customMaxWorks: Int = 5
    ) -> [WidgetTagItem] {
        let maxResults = 60
        let threshold = max(2, customMaxWorks)
        let filtered = raw.filter { entry in
            let lowered = entry.tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !lowered.isEmpty, !blockedTags.contains(lowered) else { return false }
            switch mode {
            case .any:
                return true
            case .popular:
                return entry.count >= 3
            case .deepCuts:
                return entry.count <= 2
            case .customMaxWorks:
                return entry.count < threshold
            }
        }
        return filtered.prefix(maxResults).map { entry in
            WidgetTagItem(
                tag: entry.tag,
                workCount: entry.count,
                libraryHash: libraryHash
            )
        }
    }

    static func parseYearMonthDay(_ raw: String?) -> (year: Int, month: Int, day: Int)? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return nil }
        let prefix = String(trimmed.prefix(10))
        let parts = prefix.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        return (year, month, day)
    }

    struct WorkItemBuildContext: Sendable {
        let libraryHash: String
        let yearsAgo: Int?
        let anniversaryKind: String?
        let isLiked: Bool
        let isInReadLater: Bool

        init(
            libraryHash: String,
            yearsAgo: Int? = nil,
            anniversaryKind: String? = nil,
            isLiked: Bool = false,
            isInReadLater: Bool = false
        ) {
            self.libraryHash = libraryHash
            self.yearsAgo = yearsAgo
            self.anniversaryKind = anniversaryKind
            self.isLiked = isLiked
            self.isInReadLater = isInReadLater
        }
    }

    struct AnniversaryBuildOptions: Sendable {
        let calendar: Calendar
        let now: Date
        let libraryHash: String
        let windowDays: Int
        let ratingCeilingLevel: Int
        let likedIDs: Set<Int>
        let readLaterIDs: Set<Int>

        init(
            calendar: Calendar,
            now: Date,
            libraryHash: String,
            windowDays: Int = 30,
            ratingCeilingLevel: Int,
            likedIDs: Set<Int> = [],
            readLaterIDs: Set<Int> = []
        ) {
            self.calendar = calendar
            self.now = now
            self.libraryHash = libraryHash
            self.windowDays = windowDays
            self.ratingCeilingLevel = ratingCeilingLevel
            self.likedIDs = likedIDs
            self.readLaterIDs = readLaterIDs
        }
    }

    /// Filters `matchedBookIDs` to works whose AO3 published/updated date or Calibre
    /// `pubdate` falls within the `[-3, windowDays)` month-day anniversary window in a
    /// prior calendar year. Running this before the 240-book discovery cap prevents large
    /// libraries from starving "On This Day" pools.
    static func selectAnniversaryCandidateIDs(
        from matchedBookIDs: [Int],
        ao3Dates: [Int: (published: String?, updated: String?)],
        calibrePubdates: [Int: String],
        calendar: Calendar,
        now: Date,
        windowDays: Int = 30
    ) -> [Int] {
        guard !matchedBookIDs.isEmpty else { return [] }
        let today = calendar.startOfDay(for: now)
        let currentYear = calendar.component(.year, from: today)
        var targetMonthDays: Set<String> = []
        for offset in -3..<max(1, windowDays) {
            if let targetDate = calendar.date(byAdding: .day, value: offset, to: today) {
                let month = calendar.component(.month, from: targetDate)
                let day = calendar.component(.day, from: targetDate)
                targetMonthDays.insert(String(format: "%02d-%02d", month, day))
            }
        }

        return matchedBookIDs.filter { id in
            if let dates = ao3Dates[id] {
                if let pub = parseYearMonthDay(dates.published), pub.year < currentYear {
                    let key = String(format: "%02d-%02d", pub.month, pub.day)
                    if targetMonthDays.contains(key) { return true }
                }
                if let upd = parseYearMonthDay(dates.updated), upd.year < currentYear {
                    let key = String(format: "%02d-%02d", upd.month, upd.day)
                    if targetMonthDays.contains(key) { return true }
                }
            }
            if let calPub = parseYearMonthDay(calibrePubdates[id]), calPub.year < currentYear {
                let key = String(format: "%02d-%02d", calPub.month, calPub.day)
                if targetMonthDays.contains(key) { return true }
            }
            return false
        }
    }

    static func buildAnniversaryWorks(
        books: [CalibreBook],
        ao3ByID: [Int: AO3MetadataRecord],
        options: AnniversaryBuildOptions
    ) -> [String: [WidgetWorkItem]] {
        let calendar = options.calendar
        let today = calendar.startOfDay(for: options.now)
        let currentYear = calendar.component(.year, from: today)
        var targetMonthDays: Set<String> = []
        for offset in -3..<max(1, options.windowDays) {
            if let targetDate = calendar.date(byAdding: .day, value: offset, to: today) {
                let month = calendar.component(.month, from: targetDate)
                let day = calendar.component(.day, from: targetDate)
                targetMonthDays.insert(String(format: "%02d-%02d", month, day))
            }
        }

        var grouped: [String: [WidgetWorkItem]] = [:]
        for book in books.sorted(by: { $0.id < $1.id }) {
            let meta = ao3ByID[book.id]
            guard isWithinRatingCeiling(meta: meta, ceilingLevel: options.ratingCeilingLevel) else { continue }

            var matched: (monthDay: String, yearsAgo: Int, kind: String)?
            if let pub = parseYearMonthDay(meta?.publishedDate), pub.year < currentYear {
                let key = String(format: "%02d-%02d", pub.month, pub.day)
                if targetMonthDays.contains(key) {
                    matched = (key, currentYear - pub.year, "published")
                }
            }
            if matched == nil, let upd = parseYearMonthDay(meta?.updatedDate), upd.year < currentYear {
                let key = String(format: "%02d-%02d", upd.month, upd.day)
                if targetMonthDays.contains(key) {
                    matched = (key, currentYear - upd.year, "updated")
                }
            }
            if matched == nil, let pubDate = book.publishedDate {
                let pubYear = calendar.component(.year, from: pubDate)
                if pubYear < currentYear {
                    let month = calendar.component(.month, from: pubDate)
                    let day = calendar.component(.day, from: pubDate)
                    let key = String(format: "%02d-%02d", month, day)
                    if targetMonthDays.contains(key) {
                        matched = (key, currentYear - pubYear, "published")
                    }
                }
            }

            if let matched {
                let item = makeWorkItem(
                    book: book,
                    meta: meta,
                    state: nil,
                    context: WorkItemBuildContext(
                        libraryHash: options.libraryHash,
                        yearsAgo: matched.yearsAgo,
                        anniversaryKind: matched.kind,
                        isLiked: options.likedIDs.contains(book.id),
                        isInReadLater: options.readLaterIDs.contains(book.id)
                    )
                )
                var bucket = grouped[matched.monthDay] ?? []
                if bucket.count < 20 {
                    bucket.append(item)
                    grouped[matched.monthDay] = bucket
                }
            }
        }
        return grouped
    }

    static func resolveAnniversaryPool(
        from map: [String: [WidgetWorkItem]],
        calendar: Calendar,
        now: Date
    ) -> [WidgetWorkItem] {
        let today = calendar.startOfDay(for: now)
        let month = calendar.component(.month, from: today)
        let day = calendar.component(.day, from: today)
        let todayKey = String(format: "%02d-%02d", month, day)
        if let exact = map[todayKey], !exact.isEmpty {
            return exact
        }
        for delta in [-1, 1, -2, 2, -3, 3] {
            if let day = calendar.date(byAdding: .day, value: delta, to: today) {
                let key = String(
                    format: "%02d-%02d",
                    calendar.component(.month, from: day),
                    calendar.component(.day, from: day)
                )
                if let nearby = map[key], !nearby.isEmpty {
                    return nearby
                }
            }
        }
        return []
    }

    static func isWithinRatingCeiling(meta: AO3MetadataRecord?, ceilingLevel: Int) -> Bool {
        isWithinRatingCeiling(ratingRawValue: meta?.rating, ceilingLevel: ceilingLevel)
    }

    static func isWithinRatingCeiling(ratingRawValue: String?, ceilingLevel: Int) -> Bool {
        let ceiling = WidgetRatingCeiling.allCases.first { $0.level == ceilingLevel } ?? .explicit
        return ceiling.allows(ratingRawValue: ratingRawValue)
    }

    static func makeWorkItem(
        book: CalibreBook,
        meta: AO3MetadataRecord?,
        state: BookState?,
        context: WorkItemBuildContext
    ) -> WidgetWorkItem {
        let shortRating: String = {
            switch AO3Rating(rawValue: meta?.rating ?? "") {
            case .generalAudiences: return "G"
            case .teenAndUp:        return "T"
            case .mature:           return "M"
            case .explicit:         return "E"
            default:                return "NR"
            }
        }()

        let hasWarning = (meta?.warnings ?? []).contains { warning in
            warning != "No Archive Warnings Apply"
                && warning != "Creator Chose Not To Use Archive Warnings"
                && warning != "Choose Not To Use Archive Warnings"
        }

        let percent = Int(((state?.totalReadPercent ?? 0.0) * 100.0).rounded())
        let clampedPercent = max(0, min(100, percent))

        let allAdditionalTags = meta?.additionalTags ?? []
        let fallbackTags = Array(allAdditionalTags.prefix(12))
        let fandom = meta?.fandoms.first ?? ""
        let wordCount = meta?.wordCount ?? book.wordCount ?? 0

        var styledTags: [WidgetStyledTag] = []
        for fandomName in (meta?.fandoms ?? []).prefix(2) where !fandomName.isEmpty {
            styledTags.append(WidgetStyledTag(label: fandomName, role: .fandom))
        }
        for rel in (meta?.relationships ?? []).prefix(3) where !rel.isEmpty {
            styledTags.append(WidgetStyledTag(label: rel, role: .relationship))
        }
        for char in (meta?.characters ?? []).prefix(3) where !char.isEmpty {
            styledTags.append(WidgetStyledTag(label: char, role: .character))
        }
        for tag in allAdditionalTags where styledTags.count < 36 {
            if !tag.isEmpty {
                styledTags.append(WidgetStyledTag(label: tag, role: .freeform))
            }
        }

        let summary: String? = {
            guard let raw = book.displayComment else { return nil }
            let collapsed = raw
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !collapsed.isEmpty else { return nil }
            if collapsed.count <= 320 { return collapsed }
            return String(collapsed.prefix(319)).trimmingCharacters(in: .whitespaces) + "…"
        }()

        let chapterText: String? = {
            guard let current = meta?.chapterCurrent else { return nil }
            if let total = meta?.chapterTotal {
                return "\(current)/\(total) ch"
            }
            return "\(current)/? ch"
        }()

        let updatedDateText = formatWidgetMonthYear(
            isoDate: meta?.updatedDate ?? meta?.publishedDate,
            fallbackDate: book.publishedDate
        )

        return WidgetWorkItem(
            calibreID: book.id,
            libraryHash: context.libraryHash,
            title: book.displayTitle,
            author: book.authors.first ?? "Unknown",
            primaryFandom: fandom,
            wordCount: wordCount,
            readPercent: clampedPercent,
            lastOpenedDate: state?.lastOpenedDate,
            rating: shortRating,
            category: meta?.categories.first ?? "Gen",
            hasArchiveWarning: hasWarning,
            isComplete: meta?.isComplete ?? true,
            tags: fallbackTags,
            styledTags: styledTags,
            yearsAgo: context.yearsAgo,
            anniversaryKind: context.anniversaryKind,
            summary: summary,
            chapterText: chapterText,
            updatedDateText: updatedDateText,
            isLiked: context.isLiked,
            isInReadLater: context.isInReadLater
        )
    }

    static func formatWidgetMonthYear(isoDate: String?, fallbackDate: Date?) -> String? {
        let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        if let parsed = parseYearMonthDay(isoDate), parsed.month >= 1, parsed.month <= 12 {
            return "\(monthNames[parsed.month - 1]) \(parsed.year)"
        }
        if let fallbackDate {
            let comps = Calendar.current.dateComponents([.year, .month], from: fallbackDate)
            if let month = comps.month, let year = comps.year, month >= 1, month <= 12 {
                return "\(monthNames[month - 1]) \(year)"
            }
        }
        return nil
    }

    func computeStreakDays(history: [ReadingHistoryEntry], calendar: Calendar, now: Date) -> Int {
        let activeDays = Set(
            history
                .filter { ($0.wordsRead ?? 0) > 0 }
                .map { calendar.startOfDay(for: $0.sessionStart) }
        )
        return ReadingSpeedMath.streakDays(activeDays: activeDays, calendar: calendar, now: now)
    }

    static func buildHeatmapDays(
        history: [ReadingHistoryEntry],
        calendar: Calendar,
        now: Date
    ) -> [WidgetHeatmapDay] {
        var wordsByDay: [Date: Int] = [:]
        for entry in history {
            let day = calendar.startOfDay(for: entry.sessionStart)
            wordsByDay[day, default: 0] += max(0, entry.wordsRead ?? 0)
        }
        let today = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: today)
        let daysFromWeekStart = (weekday - calendar.firstWeekday + 7) % 7
        let weekCount = WidgetAppGroup.heatmapWeekCount
        let totalDays = WidgetAppGroup.heatmapDayCount
        guard let currentWeekStart = calendar.date(byAdding: .day, value: -daysFromWeekStart, to: today),
              let gridStart = calendar.date(byAdding: .day, value: -(weekCount - 1) * 7, to: currentWeekStart) else {
            return []
        }

        let formatter = ISO8601DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.formatOptions = [.withFullDate]

        let maxWords = max(1, wordsByDay.values.max() ?? 1)
        var days: [WidgetHeatmapDay] = []
        days.reserveCapacity(totalDays)
        for offset in 0..<totalDays {
            guard let day = calendar.date(byAdding: .day, value: offset, to: gridStart) else { continue }
            let words = day > today ? 0 : (wordsByDay[day] ?? 0)
            let level: Int
            if words == 0 {
                level = 0
            } else {
                let ratio = Double(words) / Double(maxWords)
                if ratio < 0.25 {
                    level = 1
                } else if ratio < 0.50 {
                    level = 2
                } else if ratio < 0.75 {
                    level = 3
                } else {
                    level = 4
                }
            }
            days.append(WidgetHeatmapDay(
                dateISO: formatter.string(from: day),
                words: words,
                level: level
            ))
        }
        return days
    }

    func buildMonthlyStats(history: [ReadingHistoryEntry], calendar: Calendar, now: Date) -> [WidgetMonthlyStat] {
        let currentYear = calendar.component(.year, from: now)
        var totals = Array(repeating: 0, count: 12)
        for entry in history where calendar.component(.year, from: entry.sessionStart) == currentYear {
            let month = calendar.component(.month, from: entry.sessionStart)
            if (1...12).contains(month) {
                totals[month - 1] += max(0, entry.wordsRead ?? 0)
            }
        }
        let symbols = calendar.veryShortMonthSymbols
        return (1...12).map { month in
            let label = symbols.indices.contains(month - 1) ? symbols[month - 1] : "\(month)"
            return WidgetMonthlyStat(monthIndex: month, label: label, words: totals[month - 1])
        }
    }
}
