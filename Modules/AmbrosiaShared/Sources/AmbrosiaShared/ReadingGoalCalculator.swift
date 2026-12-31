// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure stateless math helpers for reading goal periods, word totals, and active hours.
public enum ReadingGoalCalculator {

    public static func totalWords(from sessionWordCounts: [Int?]) -> Int {
        sessionWordCounts.compactMap { $0 }.reduce(0, +)
    }

    public static func totalActiveHours(from intervals: [(start: Date, end: Date)]) -> Double {
        let totalSeconds = intervals.reduce(0.0) { sum, interval in
            sum + max(0, interval.end.timeIntervalSince(interval.start))
        }
        return totalSeconds / 3600.0
    }

    public static func monthlyWordBreakdown(
        entries: [(date: Date, words: Int)],
        year: Int,
        calendar: Calendar = .current
    ) -> [Int: Int] {
        var counts: [Int: Int] = [:]
        for entry in entries where calendar.component(.year, from: entry.date) == year {
            let month = calendar.component(.month, from: entry.date)
            counts[month, default: 0] += entry.words
        }
        return counts
    }

    public static func presetPeriod(
        months: Int,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> (start: Date, end: Date) {
        let start = calendar.date(from: calendar.dateComponents([.year, .month], from: referenceDate)) ?? referenceDate
        let end = calendar.date(byAdding: DateComponents(month: months, day: -1), to: start) ?? start
        return (start, end)
    }
}
