import Foundation
import os

public enum WidgetSnapshotStore {
    private static let logger = Logger(subsystem: "com.kyrielie.ambrosia.widgets", category: "snapshot")
    private static let loopbackURL = URL(string: "http://127.0.0.1:41927/widget-snapshot.json")

    private static var privateCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("widget_snapshot.json")
    }

    private static func decodeSnapshot(from data: Data) -> WidgetSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(WidgetSnapshot.self, from: data)
        } catch {
            logger.error("Failed to decode widget_snapshot.json: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    public static func writePrivateCache(_ data: Data, to cacheURL: URL) throws {
        try FileManager.default.createDirectory(
            at: cacheURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: cacheURL, options: .atomic)
    }

    public static func load() -> WidgetSnapshot? {
        load(privateCacheURL: privateCacheURL, groupSnapshotURL: nil)
    }

    public static func load(privateCacheURL: URL?, groupSnapshotURL: URL?) -> WidgetSnapshot? {
        let candidates = [privateCacheURL, groupSnapshotURL].compactMap { $0 }
        let decoded = candidates.compactMap { url -> WidgetSnapshot? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return decodeSnapshot(from: data)
        }
        return decoded.max(by: { $0.generatedAt < $1.generatedAt })
    }

    private actor LoopbackRefreshCoordinator {
        static let shared = LoopbackRefreshCoordinator()

        private var inFlightTask: Task<WidgetSnapshot?, Never>?
        private var lastSnapshot: WidgetSnapshot?
        private var lastFetchDate: Date?
        private var generation: UInt64 = 0
        private let memoizationWindow: TimeInterval = 1.0

        func load(
            timeout: TimeInterval,
            loopbackURL: URL?,
            cacheURL: URL?,
            groupSnapshotURL: URL?
        ) async -> WidgetSnapshot? {
            if let lastSnapshot,
               let lastFetchDate,
               Date().timeIntervalSince(lastFetchDate) < memoizationWindow {
                return lastSnapshot
            }
            if let existing = inFlightTask {
                return await existing.value
            }
            let startGeneration = generation
            let task = Task<WidgetSnapshot?, Never> {
                await WidgetSnapshotStore.loadWithLoopbackRefresh(
                    timeout: timeout,
                    loopbackURL: loopbackURL,
                    cacheURL: cacheURL,
                    groupSnapshotURL: groupSnapshotURL
                )
            }
            inFlightTask = task
            let result = await task.value
            inFlightTask = nil
            if let result, generation == startGeneration {
                lastSnapshot = result
                lastFetchDate = Date()
            }
            return (generation == startGeneration) ? result : (lastSnapshot ?? result)
        }

        func update(_ snapshot: WidgetSnapshot) {
            generation &+= 1
            lastSnapshot = snapshot
            lastFetchDate = Date()
        }
    }

    public static let loopbackActionURL = URL(string: "http://127.0.0.1:41927/widget-action")

    @discardableResult
    public static func performWidgetAction(
        _ actionRequest: WidgetLoopbackActionRequest,
        timeout: TimeInterval = 2.0,
        actionURL: URL? = nil,
        cacheURL: URL? = nil
    ) async -> Bool {
        guard let url = actionURL ?? loopbackActionURL else { return false }
        let encoder = JSONEncoder()
        guard let body = try? encoder.encode(actionRequest) else { return false }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return false
            }
            if let snapshot = decodeSnapshot(from: data) {
                let targetCache = cacheURL ?? privateCacheURL
                if let targetCache {
                    try? writePrivateCache(data, to: targetCache)
                }
                await LoopbackRefreshCoordinator.shared.update(snapshot)
            }
            return true
        } catch {
            logger.warning("Widget loopback action failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    public static func loadWithLoopbackRefresh(timeout: TimeInterval = 1.5) async -> WidgetSnapshot? {
        await LoopbackRefreshCoordinator.shared.load(
            timeout: timeout,
            loopbackURL: loopbackURL,
            cacheURL: privateCacheURL,
            groupSnapshotURL: nil
        )
    }

    public static func loadWithLoopbackRefresh(
        timeout: TimeInterval = 1.5,
        loopbackURL: URL?,
        cacheURL: URL?,
        groupSnapshotURL: URL?
    ) async -> WidgetSnapshot? {
        if let url = loopbackURL {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            request.httpMethod = "GET"
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 200, let snapshot = decodeSnapshot(from: data) {
                        if let cacheURL {
                            do {
                                try writePrivateCache(data, to: cacheURL)
                            } catch {
                                logger.warning("Failed to persist private widget cache: \(String(describing: error), privacy: .public)")
                            }
                        }
                        return snapshot
                    }
                    logger.warning("Loopback snapshot refresh returned HTTP \(http.statusCode, privacy: .public)")
                }
            } catch {
                logger.warning("Loopback snapshot refresh failed: \(String(describing: error), privacy: .public)")
            }
        }
        return load(privateCacheURL: cacheURL, groupSnapshotURL: groupSnapshotURL)
    }

    private static let cursorLock = NSLock()

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestSessionIdentifier"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    public static var cursorDefaults: UserDefaults {
        isRunningTests
            ? (UserDefaults(suiteName: "com.ambrosia.test-widget-cursor") ?? .standard)
            : .standard
    }

    public static func cursor(forKey key: String, userDefaults: UserDefaults? = nil) -> Int {
        let defaults = userDefaults ?? cursorDefaults
        cursorLock.lock()
        defer { cursorLock.unlock() }
        return defaults.integer(forKey: key)
    }

    @discardableResult
    public static func incrementCursor(forKey key: String, by step: Int = 1, userDefaults: UserDefaults? = nil) -> Int {
        let defaults = userDefaults ?? cursorDefaults
        cursorLock.lock()
        defer { cursorLock.unlock() }
        let next = defaults.integer(forKey: key) + step
        defaults.set(next, forKey: key)
        return next
    }
}

// MARK: - Freeform Tag Item & Widget Scope Enums

public struct WidgetTagItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(libraryHash)-\(tag.lowercased())" }
    public let tag: String
    public let workCount: Int
    public let libraryHash: String
    public let sampleTitles: [String]

    public var deepLinkURL: URL? {
        var comps = URLComponents()
        comps.scheme = "ambrosia"
        comps.host = "search"
        comps.queryItems = [
            URLQueryItem(name: "library", value: libraryHash),
            URLQueryItem(name: "tag", value: tag)
        ]
        return comps.url
    }

    public init(
        tag: String,
        workCount: Int,
        libraryHash: String,
        sampleTitles: [String] = []
    ) {
        self.tag = tag
        self.workCount = workCount
        self.libraryHash = libraryHash
        self.sampleTitles = sampleTitles
    }
}

public enum WidgetLibraryScope: Equatable, Hashable, Sendable {
    case allLibraries
    case specific(hash: String)

    public var storageValue: String {
        switch self {
        case .allLibraries: return "all"
        case .specific(let hash): return hash
        }
    }

    public init(storageValue: String?) {
        guard let raw = storageValue, !raw.isEmpty, raw != "all" else {
            self = .allLibraries
            return
        }
        self = .specific(hash: raw)
    }
}

public enum WidgetQuoteField: String, Codable, CaseIterable, Identifiable, Sendable {
    case highlights
    case summaries
    case fulltext

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .highlights: return "My Highlights"
        case .summaries:  return "Work Summaries"
        case .fulltext:   return "Fulltext Passages"
        }
    }
}

public enum WidgetTagMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case any
    case popular
    case deepCuts
    case customMaxWorks

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .any:            return "Any Freeform Tag"
        case .popular:        return "Popular (3+ Works)"
        case .deepCuts:       return "Deep Cuts (1-2 Works)"
        case .customMaxWorks: return "Custom (Fewer Than N Works)"
        }
    }
}

// MARK: - Multi-Library Snapshot Merger

public enum WidgetSnapshotMerger {
    /// Round-robin interleaves arrays from multiple libraries so large archives
    /// do not drown out smaller libraries, while deduplicating by stable ID.
    public static func interleave<T: Identifiable>(_ lists: [[T]], maxCount: Int) -> [T] where T.ID: Hashable {
        var result: [T] = []
        var seen: Set<T.ID> = []
        let maxDepth = lists.map(\.count).max() ?? 0
        for index in 0..<maxDepth {
            for list in lists where index < list.count {
                let item = list[index]
                if seen.insert(item.id).inserted {
                    result.append(item)
                    if result.count >= maxCount {
                        return result
                    }
                }
            }
        }
        return result
    }

    public static func withTheme(
        _ snapshot: WidgetSnapshot,
        theme: WidgetThemeSnapshot,
        generatedAt: Date = Date()
    ) -> WidgetSnapshot {
        WidgetSnapshot(
            schemaVersion: snapshot.schemaVersion,
            generatedAt: generatedAt,
            libraryHash: snapshot.libraryHash,
            libraryName: snapshot.libraryName,
            theme: theme,
            today: snapshot.today,
            currentlyReading: snapshot.currentlyReading,
            insights: snapshot.insights,
            sentences: snapshot.sentences,
            readLaterPool: snapshot.readLaterPool,
            nextInSeries: snapshot.nextInSeries,
            freeformTags: snapshot.freeformTags,
            anniversaryWorksByMonthDay: snapshot.anniversaryWorksByMonthDay
        )
    }

    public static func merge(
        snapshots: [WidgetSnapshot],
        theme: WidgetThemeSnapshot,
        generatedAt: Date = Date()
    ) -> WidgetSnapshot? {
        guard !snapshots.isEmpty else { return nil }
        if snapshots.count == 1, let only = snapshots.first {
            return withTheme(only, theme: theme, generatedAt: generatedAt)
        }

        let ordered = snapshots.sorted { $0.libraryHash < $1.libraryHash }
        let totalMinutes = ordered.reduce(0) { $0 + $1.today.activeMinutes }
        let totalWords = ordered.reduce(0) { $0 + $1.today.wordsRead }
        let maxStreak = ordered.map(\.today.currentStreakDays).max() ?? 0
        let totalGoalCompleted = ordered.reduce(0) { $0 + $1.today.goalCompleted }
        let maxGoalTarget = ordered.map(\.today.goalTarget).max() ?? 0

        let today = WidgetTodayStats(
            activeMinutes: totalMinutes,
            wordsRead: totalWords,
            currentStreakDays: maxStreak,
            goalCompleted: totalGoalCompleted,
            goalTarget: maxGoalTarget
        )

        var seenReading: Set<String> = []
        let currentlyReading = ordered
            .flatMap(\.currentlyReading)
            .sorted { ($0.lastOpenedDate ?? .distantPast) > ($1.lastOpenedDate ?? .distantPast) }
            .filter { seenReading.insert($0.id).inserted }
            .prefix(6)

        // Merge heatmap days by dateISO
        var wordsByDate: [String: Int] = [:]
        var orderedDates: [String] = []
        for snap in ordered {
            for day in snap.insights.heatmapDays {
                if wordsByDate[day.dateISO] == nil {
                    orderedDates.append(day.dateISO)
                }
                wordsByDate[day.dateISO, default: 0] += day.words
            }
        }
        let sortedDates = orderedDates.sorted()
        let maxDays = WidgetAppGroup.heatmapDayCount
        let tailDates = sortedDates.count > maxDays ? Array(sortedDates.suffix(maxDays)) : sortedDates
        let maxHeatWords = max(1, tailDates.compactMap { wordsByDate[$0] }.max() ?? 1)
        let heatmapDays = tailDates.map { dateISO -> WidgetHeatmapDay in
            let words = wordsByDate[dateISO] ?? 0
            let level: Int
            if words == 0 {
                level = 0
            } else {
                let ratio = Double(words) / Double(maxHeatWords)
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
            return WidgetHeatmapDay(dateISO: dateISO, words: words, level: level)
        }

        // Merge monthly words by monthIndex
        var monthlyTotals: [Int: (label: String, words: Int)] = [:]
        for snap in ordered {
            for stat in snap.insights.monthlyWords {
                let existing = monthlyTotals[stat.monthIndex]
                monthlyTotals[stat.monthIndex] = (
                    label: existing?.label ?? stat.label,
                    words: (existing?.words ?? 0) + stat.words
                )
            }
        }
        let monthlyWords = monthlyTotals.keys.sorted().compactMap { idx -> WidgetMonthlyStat? in
            guard let entry = monthlyTotals[idx] else { return nil }
            return WidgetMonthlyStat(monthIndex: idx, label: entry.label, words: entry.words)
        }

        // Merge top fandoms & relationships
        var fandomMap: [String: (words: Int, works: Int)] = [:]
        for stat in ordered.flatMap(\.insights.topFandoms) {
            let cur = fandomMap[stat.name] ?? (0, 0)
            fandomMap[stat.name] = (cur.words + stat.words, cur.works + stat.works)
        }
        let topFandoms = fandomMap
            .map { WidgetFandomStat(name: $0.key, words: $0.value.words, works: $0.value.works) }
            .sorted { $0.words > $1.words }
            .prefix(5)

        var relMap: [String: (words: Int, works: Int, isRomantic: Bool)] = [:]
        for stat in ordered.flatMap(\.insights.topRelationships) {
            let cur = relMap[stat.name] ?? (0, 0, stat.isRomantic)
            relMap[stat.name] = (cur.words + stat.words, cur.works + stat.works, cur.isRomantic || stat.isRomantic)
        }
        let topRelationships = relMap
            .map { WidgetRelationshipStat(name: $0.key, words: $0.value.words, works: $0.value.works, isRomantic: $0.value.isRomantic) }
            .sorted { $0.words > $1.words }
            .prefix(5)

        let measured = ordered.filter { $0.insights.wordsPerHour > 0 && $0.insights.activeSeconds > 0 }
        let totalMeasuredSeconds = measured.reduce(0.0) { $0 + $1.insights.activeSeconds }
        let wordsPerHour: Double
        if totalMeasuredSeconds > 0 {
            let weighted = measured.reduce(0.0) { $0 + ($1.insights.wordsPerHour * $1.insights.activeSeconds) }
            wordsPerHour = weighted / totalMeasuredSeconds
        } else {
            let avgWPH = ordered.map(\.insights.wordsPerHour).filter { $0 > 0 }
            wordsPerHour = avgWPH.isEmpty ? 0 : (avgWPH.reduce(0, +) / Double(avgWPH.count))
        }

        let insights = WidgetInsightsSnapshot(
            wordsPerHour: wordsPerHour,
            activeSeconds: totalMeasuredSeconds,
            heatmapDays: heatmapDays,
            topFandoms: Array(topFandoms),
            topRelationships: Array(topRelationships),
            monthlyWords: monthlyWords
        )

        let mergedReadLater = interleave(ordered.map(\.readLaterPool), maxCount: 60)
        let mergedSentences = interleave(ordered.map(\.sentences), maxCount: 60)
        let mergedTags = interleave(ordered.map(\.freeformTags), maxCount: 60)

        var allMonthDays: Set<String> = []
        for snap in ordered {
            allMonthDays.formUnion(snap.anniversaryWorksByMonthDay.keys)
        }
        var mergedAnniversaries: [String: [WidgetWorkItem]] = [:]
        for key in allMonthDays {
            let lists = ordered.compactMap { $0.anniversaryWorksByMonthDay[key] }
            let merged = interleave(lists, maxCount: 20)
            if !merged.isEmpty {
                mergedAnniversaries[key] = merged
            }
        }

        return WidgetSnapshot(
            schemaVersion: 1,
            generatedAt: generatedAt,
            libraryHash: "all",
            libraryName: "All Libraries",
            theme: theme,
            today: today,
            currentlyReading: Array(currentlyReading),
            insights: insights,
            sentences: mergedSentences,
            readLaterPool: mergedReadLater,
            nextInSeries: [],
            freeformTags: mergedTags,
            anniversaryWorksByMonthDay: mergedAnniversaries
        )
    }
}

// MARK: - Loopback Widget Actions

public enum WidgetLoopbackActionKind: String, Codable, Sendable {
    case toggleLike
    case toggleReadLater
}

public struct WidgetLoopbackActionRequest: Codable, Equatable, Sendable {
    public let action: WidgetLoopbackActionKind
    public let libraryHash: String
    public let calibreID: Int
    public let desiredState: Bool?

    public init(
        action: WidgetLoopbackActionKind,
        libraryHash: String,
        calibreID: Int,
        desiredState: Bool? = nil
    ) {
        self.action = action
        self.libraryHash = libraryHash
        self.calibreID = calibreID
        self.desiredState = desiredState
    }
}
