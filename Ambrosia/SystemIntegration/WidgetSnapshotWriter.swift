// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Combine
import Foundation
import WidgetKit

// MARK: - Widget Preferences Helpers

enum WidgetRatingCeilingPreference {
    private static let defaultsKey = WidgetAppGroup.ratingCeilingKey

    static func current() -> WidgetRatingCeiling {
        if let raw = UserDefaults.standard.string(forKey: defaultsKey),
           let value = WidgetRatingCeiling(rawValue: raw) {
            return value
        }
        return .explicit
    }

    static func set(_ ceiling: WidgetRatingCeiling) {
        UserDefaults.standard.set(ceiling.rawValue, forKey: defaultsKey)
        WidgetAppGroup.sharedDefaults?.set(ceiling.rawValue, forKey: defaultsKey)
    }

    static func currentLevel() -> Int {
        current().level
    }
}

enum WidgetDefaultStylePreference {
    private static let defaultsKey = WidgetAppGroup.defaultStyleKey

    static func current() -> WidgetStyle {
        if let raw = UserDefaults.standard.string(forKey: defaultsKey),
           let value = WidgetStyle(rawValue: raw) {
            return value
        }
        return .modern
    }

    static func set(_ style: WidgetStyle) {
        UserDefaults.standard.set(style.rawValue, forKey: defaultsKey)
        WidgetAppGroup.sharedDefaults?.set(style.rawValue, forKey: defaultsKey)
    }
}

// MARK: - Widget Kind Identifiers

public enum WidgetKindID {
    public static let currentlyReading = "com.kyrielie.ambrosia.widgets.currently-reading"
    public static let dailyReading     = "com.kyrielie.ambrosia.widgets.daily-reading"
    public static let readingInsights  = "com.kyrielie.ambrosia.widgets.reading-insights"
    public static let plainSentence    = "com.kyrielie.ambrosia.widgets.plain-sentence"
    public static let readLater        = "com.kyrielie.ambrosia.widgets.read-later"
}

// MARK: - WidgetSnapshotWriter

/// Coalesces library/reading changes over an 8-second debounce window, enforces
/// visibility/rating-ceiling privacy rules, and writes `widget_snapshot.json`
/// atomically to the shared App Group container only when the content hash changes.
@MainActor
final class WidgetSnapshotWriter {
    static let shared = WidgetSnapshotWriter()

    var hasPendingWrite: Bool { debounceTask != nil }

    private let debounceNanoseconds: UInt64 = 8_000_000_000
    private var debounceTask: Task<Void, Never>?
    private var pendingKinds: Set<String> = []
    private var reloadAllPending = false
    private var lastContentHash: String?

    private var observerTokens: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()

    private init() {}

    func startObserving(session: LibrarySession) {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()

        let names: [Notification.Name] = [
            .libraryContentsDidChange,
            .bookStateDidChange,
            .appAccentDidChange,
            .surfacePaletteDidChange,
            .badgePaletteDidChange
        ]
        for name in names {
            let token = NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self, weak session] _ in
                guard let self, let session else { return }
                Task { @MainActor in
                    self.scheduleWrite(session: session)
                }
            }
            observerTokens.append(token)
        }
        let readyToken = NotificationCenter.default.addObserver(
            forName: .librarySnapshotsDidBecomeReady, object: nil, queue: .main
        ) { [weak self, weak session] _ in
            guard let self, let session else { return }
            Task { @MainActor in await self.flushNow(session: session) }
        }
        observerTokens.append(readyToken)
        cancellables.removeAll()
        ReaderPreferences.shared.preferenceChangeKind
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak session] _ in
                guard let self, let session else { return }
                self.scheduleWrite(session: session, affectedKinds: [WidgetKindID.plainSentence])
            }
            .store(in: &cancellables)
        if session.library != nil, session.metaDB != nil {
            Task { @MainActor [weak self, weak session] in
                guard let self, let session else { return }
                await self.flushNow(session: session)
            }
        }
    }

    func scheduleWrite(session: LibrarySession, affectedKinds: [String]? = nil) {
        if let affectedKinds {
            pendingKinds.formUnion(affectedKinds)
        } else {
            reloadAllPending = true
        }
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: self?.debounceNanoseconds ?? 8_000_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            await self.flushNow(session: session, affectedKinds: self.reloadAllPending ? nil : Array(self.pendingKinds))
        }
    }

    func flushNow(session: LibrarySession?, affectedKinds: [String]? = nil) async {
        debounceTask?.cancel()
        debounceTask = nil

        let kindsToReload = reloadAllPending ? nil : (affectedKinds ?? (pendingKinds.isEmpty ? nil : Array(pendingKinds)))
        pendingKinds.removeAll()
        reloadAllPending = false

        guard let session,
              let snapshot = await buildSnapshot(session: session) else {
            return
        }

        let hashEncoder = JSONEncoder()
        hashEncoder.dateEncodingStrategy = .iso8601
        hashEncoder.outputFormatting = [.sortedKeys]

        let normalizedForHash = WidgetSnapshot(
            schemaVersion: snapshot.schemaVersion,
            generatedAt: Date(timeIntervalSince1970: 0),
            libraryHash: snapshot.libraryHash,
            libraryName: snapshot.libraryName,
            theme: snapshot.theme,
            today: snapshot.today,
            currentlyReading: snapshot.currentlyReading,
            insights: snapshot.insights,
            sentences: snapshot.sentences,
            readLaterPool: snapshot.readLaterPool,
            nextInSeries: snapshot.nextInSeries
        )

        guard let hashData = try? hashEncoder.encode(normalizedForHash) else { return }
        let digest = SHA256.hash(data: hashData)
        let contentHash = digest.map { String(format: "%02x", $0) }.joined()
        guard contentHash != lastContentHash else { return }

        let writeEncoder = JSONEncoder()
        writeEncoder.dateEncodingStrategy = .iso8601
        guard let payload = try? writeEncoder.encode(snapshot) else { return }

        do {
            let canonicalURL = WidgetAppGroup.appSupportSnapshotURL
            if let canonicalURL {
                try FileManager.default.createDirectory(
                    at: canonicalURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try payload.write(to: canonicalURL, options: [.atomic])
            }
            if let groupURL = WidgetAppGroup.snapshotURL {
                try? FileManager.default.createDirectory(
                    at: groupURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try? payload.write(to: groupURL, options: [.atomic])
            }
            lastContentHash = contentHash

            if let kindsToReload, !kindsToReload.isEmpty {
                for kind in kindsToReload {
                    WidgetCenter.shared.reloadTimelines(ofKind: kind)
                }
            } else {
                WidgetCenter.shared.reloadAllTimelines()
            }
        } catch {
            #if DEBUG
            print("[WidgetSnapshotWriter] Failed to write snapshot: \(error)")
            #endif
        }
    }

    // MARK: - Snapshot Builder

    private func buildSnapshot(session: LibrarySession) async -> WidgetSnapshot? {
        guard let calibre = session.library,
              let metaDB = session.metaDB,
              let libraryHash = session.activeLibraryHash else {
            return nil
        }

        let libraryName = session.activePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Library"
        let excludedIDs = session.cachedBlockedIDs
            .union(session.cachedSkippedIDs)
            .union(session.cachedDuplicateLoserIDs)
            .union(session.cachedAnthologyIDs)
        let ratingCeiling = WidgetRatingCeilingPreference.currentLevel()

        let theme = buildThemeSnapshot()

        // 1. Currently Reading (Top 5 In Progress sorted by lastOpenedDate DESC)
        let inProgressRaw = (try? await session.collectionStore?.members(of: SystemCollectionID.inProgress)) ?? []
        let eligibleInProgressIDs = inProgressRaw.filter { !excludedIDs.contains($0) }
        let inProgressStates = await metaDB.bookStates(for: eligibleInProgressIDs)
        let sortedInProgressIDs = eligibleInProgressIDs.sorted { lhs, rhs in
            let lDate = inProgressStates[lhs]?.lastOpenedDate ?? .distantPast
            let rDate = inProgressStates[rhs]?.lastOpenedDate ?? .distantPast
            if lDate == rDate { return lhs < rhs }
            return lDate > rDate
        }
        let inProgressBooks = sortedInProgressIDs.isEmpty
            ? []
            : await calibre.books(
                ids: Array(sortedInProgressIDs.prefix(20)),
                offset: 0,
                limit: 20,
                sort: .title,
                ascending: true,
                context: "widget-in-progress"
            )
        let bookByID = Dictionary(uniqueKeysWithValues: inProgressBooks.map { ($0.id, $0) })
        let inProgressAO3 = (try? await metaDB.ao3Metadata(for: inProgressBooks.map(\.id))) ?? [:]
        var currentlyReading: [WidgetWorkItem] = []
        for id in sortedInProgressIDs {
            guard currentlyReading.count < 5, let book = bookByID[id] else { continue }
            let meta = inProgressAO3[id]
            guard isWithinRatingCeiling(meta: meta, ceilingLevel: ratingCeiling) else { continue }
            let state = inProgressStates[id]
            currentlyReading.append(makeWorkItem(
                book: book,
                meta: meta,
                state: state,
                libraryHash: libraryHash
            ))
        }

        // 2. Read Later Pool (Up to 60 filtered TBR works)
        let readLaterRaw = session.effectiveReadLaterIDs.subtracting(excludedIDs).sorted()
        let readLaterBooks = readLaterRaw.isEmpty
            ? []
            : await calibre.books(
                ids: Array(readLaterRaw.prefix(120)),
                offset: 0,
                limit: 120,
                sort: .title,
                ascending: true,
                context: "widget-read-later"
            )
        let readLaterAO3 = (try? await metaDB.ao3Metadata(for: readLaterBooks.map(\.id))) ?? [:]
        var readLaterPool: [WidgetWorkItem] = []
        for book in readLaterBooks {
            guard readLaterPool.count < 60 else { break }
            let meta = readLaterAO3[book.id]
            guard isWithinRatingCeiling(meta: meta, ceilingLevel: ratingCeiling) else { continue }
            readLaterPool.append(makeWorkItem(
                book: book,
                meta: meta,
                state: nil,
                libraryHash: libraryHash
            ))
        }

        // 3. Today & Insights
        let cal = Calendar.current
        let now = Date()
        let startOfToday = cal.startOfDay(for: now)
        let history = (try? await metaDB.recentReadingHistory(limit: 5000)) ?? []
        let todayEntries = history.filter { $0.sessionStart >= startOfToday }
        let todaySeconds = todayEntries.reduce(0.0) { partial, entry in
            partial + max(0, entry.sessionEnd.timeIntervalSince(entry.sessionStart))
        }
        let todayWords = todayEntries.reduce(0) { $0 + max(0, $1.wordsRead ?? 0) }
        let streakDays = computeStreakDays(history: history, calendar: cal, now: now)

        let activeGoal = await metaDB.currentReadingGoal()
        let goalTarget = activeGoal?.targetBooksCount ?? 0
        let goalCompleted: Int
        if let activeGoal {
            goalCompleted = await metaDB.completedBooksCount(from: activeGoal.periodStart, to: activeGoal.periodEnd)
        } else {
            goalCompleted = 0
        }

        let todayStats = WidgetTodayStats(
            activeMinutes: Int((todaySeconds / 60.0).rounded()),
            wordsRead: todayWords,
            currentStreakDays: streakDays,
            goalCompleted: goalCompleted,
            goalTarget: goalTarget
        )

        let thirtyDaysAgo = cal.date(byAdding: .day, value: -30, to: now)
        let metaInsights = (try? await metaDB.readingStatsInsights(start: thirtyDaysAgo, end: now)) ?? ReadingStatsInsights()
        let heatmapDays = buildHeatmapDays(history: history, calendar: cal, now: now)
        let monthlyWords = buildMonthlyStats(history: history, calendar: cal, now: now)

        let insights = WidgetInsightsSnapshot(
            wordsPerHour: metaInsights.wordsPerHour > 0 ? metaInsights.wordsPerHour : 15_000,
            heatmapDays: heatmapDays,
            topFandoms: metaInsights.topFandoms.prefix(5).map {
                WidgetFandomStat(name: $0.name, words: $0.words, works: $0.works)
            },
            topRelationships: metaInsights.topRelationships.prefix(5).map {
                WidgetRelationshipStat(name: $0.name, words: $0.words, works: $0.works, isRomantic: $0.isRomantic)
            },
            monthlyWords: monthlyWords
        )

        // 4. Sentences (Up to 50 from recent ranged annotations)
        let recentAnnotations = (try? await metaDB.recentAnnotations(limit: 120)) ?? []
        let rangedAnnotations = recentAnnotations.filter { item in
            !excludedIDs.contains(item.calibreID)
                && !item.annotation.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let annotatedBookIDs = Array(Set(rangedAnnotations.map(\.calibreID)))
        let annotatedBooks = annotatedBookIDs.isEmpty
            ? []
            : await calibre.books(
                ids: annotatedBookIDs,
                offset: 0,
                limit: annotatedBookIDs.count,
                sort: .title,
                ascending: true,
                context: "widget-sentences"
            )
        let annotatedBookMap = Dictionary(uniqueKeysWithValues: annotatedBooks.map { ($0.id, $0) })

        let annotatedAO3 = (try? await metaDB.ao3Metadata(for: annotatedBookIDs)) ?? [:]

        var sentences: [WidgetSentenceItem] = []
        for entry in rangedAnnotations {
            guard sentences.count < 50 else { break }
            guard let book = annotatedBookMap[entry.calibreID] else { continue }
            let meta = annotatedAO3[entry.calibreID]
            guard isWithinRatingCeiling(meta: meta, ceilingLevel: ratingCeiling) else { continue }

            let extracted = SentenceContext.extract(
                quotePrefix: entry.annotation.quotePrefix,
                selectedText: entry.annotation.selectedText,
                quoteSuffix: entry.annotation.quoteSuffix
            )
            guard !extracted.sentence.isEmpty else { continue }

            var hlStart: Int?
            var hlLength: Int?
            if let range = extracted.highlightRange {
                let prefix = String(extracted.sentence[..<range.lowerBound])
                let match = String(extracted.sentence[range])
                hlStart = prefix.utf16.count
                hlLength = match.utf16.count
            }

            let author = book.authors.first ?? "Unknown"
            sentences.append(WidgetSentenceItem(
                id: entry.annotation.id.uuidString,
                calibreID: entry.calibreID,
                libraryHash: libraryHash,
                title: book.displayTitle,
                author: author,
                sentence: extracted.sentence,
                highlightStartUTF16: hlStart,
                highlightLengthUTF16: hlLength,
                colorKey: entry.annotation.colorKey.rawValue,
                annotationID: entry.annotation.id.uuidString,
                offsetUTF16: entry.annotation.startChar
            ))
        }

        return WidgetSnapshot(
            schemaVersion: 1,
            generatedAt: now,
            libraryHash: libraryHash,
            libraryName: libraryName,
            theme: theme,
            today: todayStats,
            currentlyReading: currentlyReading,
            insights: insights,
            sentences: sentences,
            readLaterPool: readLaterPool,
            nextInSeries: []
        )
    }

    // MARK: - Helpers

    private func buildThemeSnapshot() -> WidgetThemeSnapshot {
        let store = ThemePaletteStore.shared
        let prefs = ReaderPreferences.shared
        let surface = store.surfacePalette
        let accent = store.appAccentPalette
        let readerTheme = prefs.selectedTheme
        let highlight = prefs.highlightPalette

        let highlightMap: [String: String] = [
            "yellow": highlight.lightHexSet.yellow,
            "red": highlight.lightHexSet.red,
            "green": highlight.lightHexSet.green,
            "blue": highlight.lightHexSet.blue,
            "purple": highlight.lightHexSet.purple
        ]
        let highlightDarkMap: [String: String] = [
            "yellow": highlight.darkHexSet.yellow,
            "red": highlight.darkHexSet.red,
            "green": highlight.darkHexSet.green,
            "blue": highlight.darkHexSet.blue,
            "purple": highlight.darkHexSet.purple
        ]

        let vibrantKey: String
        switch accent {
        case .default:  vibrantKey = "default"
        case .rosePine: vibrantKey = "rosePine"
        case .sepia:    vibrantKey = "sepia"
        case .forest:   vibrantKey = "forest"
        case .slate:    vibrantKey = "slate"
        case .berry:    vibrantKey = "berry"
        case .ocean:    vibrantKey = "ocean"
        case .sunset:   vibrantKey = "sunset"
        case .lavender: vibrantKey = "lavender"
        case .graphite: vibrantKey = "graphite"
        case .crimson:  vibrantKey = "crimson"
        case .amber:    vibrantKey = "amber"
        case .teal:     vibrantKey = "teal"
        }

        return WidgetThemeSnapshot(
            surfaceLightHex: surface.lightHexSet?.cardBackground ?? "#FFFFFF",
            surfaceDarkHex: surface.darkHexSet?.cardBackground ?? "#242426",
            accentPrimaryHex: accent.primaryHex ?? "#2F6690",
            accentSecondaryHex: accent.secondaryHex ?? "#7EC8E3",
            romanticBarHex: "#EC4899",
            platonicBarHex: "#3B82F6",
            readerBgLightHex: readerTheme.light.background,
            readerBgDarkHex: readerTheme.dark.background,
            readerFgLightHex: readerTheme.light.text,
            readerFgDarkHex: readerTheme.dark.text,
            readerFontFamily: prefs.fontFamily,
            readerTextAlignment: prefs.textAlignment.rawValue,
            highlightColors: highlightMap,
            highlightColorsDark: highlightDarkMap,
            defaultWidgetStyle: WidgetDefaultStylePreference.current(),
            vibrantPaletteKey: vibrantKey
        )
    }

    private func isWithinRatingCeiling(meta: AO3MetadataRecord?, ceilingLevel: Int) -> Bool {
        let ceiling = WidgetRatingCeiling.allCases.first { $0.level == ceilingLevel } ?? .explicit
        return ceiling.allows(ratingRawValue: meta?.rating)
    }

    private func makeWorkItem(
        book: CalibreBook,
        meta: AO3MetadataRecord?,
        state: BookState?,
        libraryHash: String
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

        let fallbackTags = Array((meta?.additionalTags ?? []).prefix(3))
        let fandom = meta?.fandoms.first ?? ""
        let wordCount = meta?.wordCount ?? book.wordCount ?? 0

        return WidgetWorkItem(
            calibreID: book.id,
            libraryHash: libraryHash,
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
            tags: fallbackTags
        )
    }

    private func computeStreakDays(history: [ReadingHistoryEntry], calendar: Calendar, now: Date) -> Int {
        let activeDays = Set(history.map { calendar.startOfDay(for: $0.sessionStart) })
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

    private func buildHeatmapDays(history: [ReadingHistoryEntry], calendar: Calendar, now: Date) -> [WidgetHeatmapDay] {
        var wordsByDay: [Date: Int] = [:]
        for entry in history {
            let day = calendar.startOfDay(for: entry.sessionStart)
            wordsByDay[day, default: 0] += max(0, entry.wordsRead ?? 0)
        }
        let today = calendar.startOfDay(for: now)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]

        let maxWords = max(1, wordsByDay.values.max() ?? 1)
        var days: [WidgetHeatmapDay] = []
        days.reserveCapacity(84)
        for offset in stride(from: 83, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let words = wordsByDay[day] ?? 0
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

    private func buildMonthlyStats(history: [ReadingHistoryEntry], calendar: Calendar, now: Date) -> [WidgetMonthlyStat] {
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
