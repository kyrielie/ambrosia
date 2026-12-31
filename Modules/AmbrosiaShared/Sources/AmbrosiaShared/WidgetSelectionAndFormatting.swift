import Foundation

// MARK: - Selection & Snapshot Store Helpers

public struct WidgetTimelineSchedule: Equatable, Sendable {
    public let entryDates: [Date]
    public let reloadAfter: Date

    public init(entryDates: [Date], reloadAfter: Date) {
        self.entryDates = entryDates
        self.reloadAfter = reloadAfter
    }
}

public enum WidgetSelectionMath {
    /// Deterministic daily seed based on calendar day-of-year + year.
    public static func dailySeed(for date: Date = Date(), calendar: Calendar = .current) -> Int {
        let year = calendar.component(.year, from: date)
        let day = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        return max(0, (year * 366) + day)
    }

    /// Deterministic seed bucketed by `cadence`. Returns `0` for `.manualOnly` so items
    /// only advance when the user explicitly triggers a cycle intent.
    public static func bucketedSeed(
        for date: Date = Date(),
        cadence: WidgetRotationCadence,
        calendar: Calendar = .current
    ) -> Int {
        switch cadence {
        case .manualOnly:
            return 0
        case .daily:
            return dailySeed(for: date, calendar: calendar)
        case .hourly, .every4Hours, .every12Hours:
            let interval = cadence.intervalHours ?? 24
            let bucketsPerDay = max(1, 24 / interval)
            let hour = calendar.component(.hour, from: date)
            let bucket = hour / interval
            let daySeed = dailySeed(for: date, calendar: calendar)
            return max(0, (daySeed * bucketsPerDay) + bucket)
        }
    }

    /// Builds a DST-safe 24-hour pre-populated schedule of timeline entry dates and the next
    /// reload boundary so sub-daily cadences rotate on schedule without extra reload budget.
    public static func timelineSchedule(
        from now: Date = Date(),
        cadence: WidgetRotationCadence,
        calendar: Calendar = .current
    ) -> WidgetTimelineSchedule {
        let startOfToday = calendar.startOfDay(for: now)
        let nextMidnight = calendar.date(byAdding: .day, value: 1, to: startOfToday)
            ?? now.addingTimeInterval(86_400)

        switch cadence {
        case .manualOnly, .daily:
            return WidgetTimelineSchedule(entryDates: [now], reloadAfter: nextMidnight)
        case .hourly, .every4Hours, .every12Hours:
            let step = cadence.intervalHours ?? 24
            let boundaryCount = max(1, 24 / step)
            let currentHour = calendar.component(.hour, from: now)
            let nextAlignedHour = ((currentHour / step) + 1) * step
            var cursor = calendar.date(byAdding: .hour, value: nextAlignedHour, to: startOfToday)
                ?? now.addingTimeInterval(Double(step) * 3_600)
            while cursor <= now {
                cursor = calendar.date(byAdding: .hour, value: step, to: cursor)
                    ?? cursor.addingTimeInterval(Double(step) * 3_600)
            }

            var dates: [Date] = [now]
            dates.reserveCapacity(boundaryCount + 1)
            for _ in 0..<boundaryCount {
                dates.append(cursor)
                cursor = calendar.date(byAdding: .hour, value: step, to: cursor)
                    ?? cursor.addingTimeInterval(Double(step) * 3_600)
            }
            return WidgetTimelineSchedule(entryDates: dates, reloadAfter: cursor)
        }
    }

    /// Deterministically mixes a string salt (such as widget family + slot) into a base seed
    /// using FNV-1a so independent widget instances show different items while refreshing together.
    public static func saltedSeed(baseSeed: Int, salt: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in salt.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        let mixed = UInt64(max(0, baseSeed)) &+ (hash % 1_000_003)
        return Int(mixed % UInt64(Int.max / 2))
    }

    /// Returns the circular index `(seed + cursor) % count`, or `nil` when empty.
    public static func indexedPosition(count: Int, seed: Int, cursor: Int) -> Int? {
        guard count > 0 else { return nil }
        let raw = (seed + cursor) % count
        return raw >= 0 ? raw : (raw + count)
    }

    /// Computes a deterministic 64-bit FNV-1a + SplitMix64 avalanche rank for a `(seed, key)` pair
    /// so sequential numeric IDs distribute uniformly across the full 64-bit range.
    public static func stableRank(seed: Int, key: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in "\(seed):\(key)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        hash ^= hash >> 30
        hash = hash &* 0xBF58_476D_1CE4_E5B9
        hash ^= hash >> 27
        hash = hash &* 0x94D0_49BB_1331_11EB
        hash ^= hash >> 31
        return hash
    }

    /// Deterministically shuffles and selects up to `limit` IDs using a seeded rank so repeated
    /// snapshot flushes within the same rotation window always produce the same subset,
    /// without preserving Calibre import-order ID bias when `ids.count <= limit`.
    public static func deterministicSample(ids: [Int], limit: Int, seed: Int) -> [Int] {
        guard limit > 0, !ids.isEmpty else { return [] }
        let ranked = ids.sorted { lhs, rhs in
            let lhsRank = stableRank(seed: seed, key: "\(lhs)")
            let rhsRank = stableRank(seed: seed, key: "\(rhs)")
            if lhsRank == rhsRank { return lhs < rhs }
            return lhsRank < rhsRank
        }
        return Array(ranked.prefix(limit))
    }

    /// Selects an item by deterministic seeded rank instead of `(seed + cursor) % count`
    /// so adding or removing unrelated items from the pool does not shift today's pick.
    public static func selectStableItem<T>(
        from items: [T],
        seed: Int,
        cursor: Int,
        key: (T) -> String
    ) -> T? {
        guard !items.isEmpty else { return nil }
        let ranked = items.sorted { lhs, rhs in
            let lhsKey = key(lhs)
            let rhsKey = key(rhs)
            let lhsRank = stableRank(seed: seed, key: lhsKey)
            let rhsRank = stableRank(seed: seed, key: rhsKey)
            if lhsRank == rhsRank { return lhsKey < rhsKey }
            return lhsRank < rhsRank
        }
        let normalized = cursor % ranked.count
        let index = normalized >= 0 ? normalized : (normalized + ranked.count)
        return ranked[index]
    }
}

public struct WidgetHeatmapMonthTick: Equatable, Sendable {
    public let weekIndex: Int
    public let label: String

    public init(weekIndex: Int, label: String) {
        self.weekIndex = weekIndex
        self.label = label
    }
}

public enum WidgetHeatmapLayout {
    /// Computes column-aligned month tick positions directly from `heatmapDays` ISO dates
    /// (`YYYY-MM-DD`), placing each month label at the first week column where that month begins.
    public static func monthTicks(
        for days: [WidgetHeatmapDay],
        weekCount: Int = WidgetAppGroup.heatmapWeekCount,
        minWeekGap: Int = 3,
        calendar: Calendar = .current
    ) -> [WidgetHeatmapMonthTick] {
        guard weekCount > 0 else { return [] }
        let symbols = calendar.shortMonthSymbols
        var ticks: [WidgetHeatmapMonthTick] = []
        var lastMonth = -1
        var lastLabeledWeek = -minWeekGap

        for week in 0..<weekCount {
            let idx = week * 7
            guard idx < days.count else { break }
            let parts = days[idx].dateISO.split(separator: "-")
            guard parts.count >= 2, let month = Int(parts[1]), (1...12).contains(month) else {
                continue
            }
            if month != lastMonth {
                if week - lastLabeledWeek >= minWeekGap {
                    let label = symbols.indices.contains(month - 1) ? symbols[month - 1] : "\(month)"
                    ticks.append(WidgetHeatmapMonthTick(weekIndex: week, label: label))
                    lastLabeledWeek = week
                }
                lastMonth = month
            }
        }
        return ticks
    }
}

public enum WidgetFormatting {
    /// Formats a minute count as `"45m"`, `"2h"`, or `"2h 15m"`.
    public static func duration(minutes: Int) -> String {
        let clamped = max(0, minutes)
        if clamped < 60 { return "\(clamped)m" }
        let hours = clamped / 60
        let mins = clamped % 60
        return mins == 0 ? "\(hours)h" : "\(hours)h \(mins)m"
    }
}
