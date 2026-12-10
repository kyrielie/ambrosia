import Foundation

public struct ReadingGoal: Identifiable, Sendable, Equatable, Hashable {
    public var id: Int64
    public var targetBooksCount: Int
    public var periodStart: Date
    public var periodEnd: Date

    public init(
        id: Int64 = 0,
        targetBooksCount: Int,
        periodStart: Date,
        periodEnd: Date
    ) {
        self.id = id
        self.targetBooksCount = targetBooksCount
        self.periodStart = periodStart
        self.periodEnd = periodEnd
    }

    /// Computes fractional progress clamped to [0.0, 1.0]. Returns 0.0 if target <= 0.
    public static func progress(booksRead: Int, target: Int) -> Double {
        guard target > 0 else { return 0.0 }
        return min(1.0, max(0.0, Double(booksRead) / Double(target)))
    }

    /// Computes integer percentage [0, 100].
    public static func percentage(booksRead: Int, target: Int) -> Int {
        Int((progress(booksRead: booksRead, target: target) * 100).rounded())
    }
}

public struct FandomInsight: Identifiable, Sendable, Equatable {
    public var id: String { name }
    public let name: String
    public let words: Int
    public let works: Int

    public init(name: String, words: Int, works: Int) {
        self.name = name
        self.words = words
        self.works = works
    }
}

public struct RelationshipInsight: Identifiable, Sendable, Equatable {
    public var id: String { name }
    public let name: String
    public let words: Int
    public let works: Int
    public let isRomantic: Bool

    public init(name: String, words: Int, works: Int, isRomantic: Bool) {
        self.name = name
        self.words = words
        self.works = works
        self.isRomantic = isRomantic
    }
}

public struct TagInsight: Identifiable, Sendable, Equatable {
    public var id: String { name }
    public let name: String
    public let words: Int
    public let works: Int

    public init(name: String, words: Int, works: Int) {
        self.name = name
        self.words = words
        self.works = works
    }
}

public struct ReadingStatsInsights: Sendable, Equatable {
    public let topFandoms: [FandomInsight]
    public let topRelationships: [RelationshipInsight]
    public let topTags: [TagInsight]
    public let totalWords: Int
    public let totalWorks: Int
    public let wordsPerHour: Double
    public let activeSeconds: Double

    public init(
        topFandoms: [FandomInsight] = [],
        topRelationships: [RelationshipInsight] = [],
        topTags: [TagInsight] = [],
        totalWords: Int = 0,
        totalWorks: Int = 0,
        wordsPerHour: Double = 0.0,
        activeSeconds: Double = 0.0
    ) {
        self.topFandoms = topFandoms
        self.topRelationships = topRelationships
        self.topTags = topTags
        self.totalWords = totalWords
        self.totalWorks = totalWorks
        self.wordsPerHour = wordsPerHour
        self.activeSeconds = activeSeconds
    }
}

public enum ReadingSpeedMath {
    public static let defaultWordsPerHour: Double = 15_000
    public static let minSessionSeconds: TimeInterval = 60
    public static let maxSessionSeconds: TimeInterval = 14_400
    public static let minSessionWPH: Double = 3_000
    public static let maxSessionWPH: Double = 60_000
    public static let minAggregateWPH: Double = 6_000
    public static let maxAggregateWPH: Double = 45_000

    /// Computes a clamped reading velocity (words/hour) from raw session samples,
    /// filtering out short jumps (< 60s) and implausible skim outliers outside
    /// [3,000, 60,000] w/h. Returns 0 when no valid samples exist.
    public static func wordsPerHour(
        from sessions: [(words: Int, durationSeconds: TimeInterval)]
    ) -> Double {
        var validWords = 0
        var validSeconds = 0.0

        for sample in sessions {
            guard sample.words > 0, sample.durationSeconds >= minSessionSeconds else { continue }
            let cappedDuration = min(sample.durationSeconds, maxSessionSeconds)
            let sessionHours = cappedDuration / 3600.0
            guard sessionHours > 0 else { continue }
            let sessionWPH = Double(sample.words) / sessionHours
            guard sessionWPH >= minSessionWPH, sessionWPH <= maxSessionWPH else { continue }
            validWords += sample.words
            validSeconds += cappedDuration
        }

        guard validSeconds > 0 else { return 0.0 }
        let aggregateWPH = Double(validWords) / (validSeconds / 3600.0)
        return min(maxAggregateWPH, max(minAggregateWPH, aggregateWPH))
    }

    /// Computes consecutive active reading days ending today (or yesterday if today
    /// has no recorded reading yet). Callers should pass start-of-day dates for
    /// days with positive `wordsRead`.
    public static func streakDays(
        activeDays: Set<Date>,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> Int {
        var streak = 0
        var cursor = calendar.startOfDay(for: now)
        if !activeDays.contains(cursor),
           let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor),
           activeDays.contains(yesterday) {
            cursor = yesterday
        }
        while activeDays.contains(cursor) {
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }
}
