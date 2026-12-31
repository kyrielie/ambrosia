import AmbrosiaShared
import AppKit
import Foundation
import os

extension WidgetSnapshotWriter {

    // MARK: - Snapshot Builder

    func buildSnapshot(session: LibrarySession) async -> WidgetSnapshot? {
        guard !Task.isCancelled,
              let calibre = session.library,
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
        let likedIDs = session.effectiveLikedIDs
        let readLaterIDs = session.effectiveReadLaterIDs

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
            guard Self.isWithinRatingCeiling(meta: meta, ceilingLevel: ratingCeiling) else { continue }
            let state = inProgressStates[id]
            currentlyReading.append(Self.makeWorkItem(
                book: book,
                meta: meta,
                state: state,
                context: WorkItemBuildContext(
                    libraryHash: libraryHash,
                    isLiked: likedIDs.contains(book.id),
                    isInReadLater: readLaterIDs.contains(book.id)
                )
            ))
        }

        // 2. Random Book / Discovery Pool (FilterExpression + optional On This Day)
        let cal = Calendar.current
        let now = Date()
        let bookFilter = WidgetPreferences.bookFilter
        let matchedBookIDs = await evaluateFilterIDs(
            expression: bookFilter,
            session: session,
            excludedIDs: excludedIDs
        )
        guard !Task.isCancelled else { return nil }

        let basePoolSeed = WidgetPreferences.rotationCadence == .manualOnly
            ? 0
            : WidgetSelectionMath.dailySeed(for: now, calendar: cal)
        let poolSeed = basePoolSeed &+ (WidgetPreferences.manualRefreshNonce &* 7_919)
        let candidateBookIDs: [Int]
        if WidgetPreferences.onThisDayOnly {
            let ao3Dates = await metaDB.allAO3Dates()
            let calibreDates = await calibre.calibrePubdates(for: matchedBookIDs)
            candidateBookIDs = Self.selectAnniversaryCandidateIDs(
                from: matchedBookIDs,
                ao3Dates: ao3Dates,
                calibrePubdates: calibreDates,
                calendar: cal,
                now: now,
                windowDays: 30
            )
        } else {
            candidateBookIDs = matchedBookIDs
        }
        let sampledIDs = WidgetSelectionMath.deterministicSample(
            ids: candidateBookIDs,
            limit: 240,
            seed: poolSeed
        )
        let discoveryBooks = sampledIDs.isEmpty
            ? []
            : await calibre.books(
                ids: sampledIDs,
                offset: 0,
                limit: sampledIDs.count,
                sort: .title,
                ascending: true,
                context: "widget-book-discovery"
            )
        let discoveryAO3 = (try? await metaDB.ao3Metadata(for: discoveryBooks.map(\.id))) ?? [:]

        let anniversaryWorksByMonthDay: [String: [WidgetWorkItem]]
        if WidgetPreferences.onThisDayOnly {
            anniversaryWorksByMonthDay = Self.buildAnniversaryWorks(
                books: discoveryBooks,
                ao3ByID: discoveryAO3,
                options: AnniversaryBuildOptions(
                    calendar: cal,
                    now: now,
                    libraryHash: libraryHash,
                    windowDays: 30,
                    ratingCeilingLevel: ratingCeiling,
                    likedIDs: likedIDs,
                    readLaterIDs: readLaterIDs
                )
            )
        } else {
            anniversaryWorksByMonthDay = [:]
        }

        var readLaterPool: [WidgetWorkItem] = []
        if WidgetPreferences.onThisDayOnly {
            readLaterPool = Self.resolveAnniversaryPool(
                from: anniversaryWorksByMonthDay,
                calendar: cal,
                now: now
            )
        } else {
            let discoveryByID = Dictionary(uniqueKeysWithValues: discoveryBooks.map { ($0.id, $0) })
            var candidates: [WidgetWorkItem] = []
            for id in sampledIDs {
                guard let book = discoveryByID[id] else { continue }
                let meta = discoveryAO3[book.id]
                guard Self.isWithinRatingCeiling(meta: meta, ceilingLevel: ratingCeiling) else { continue }
                candidates.append(Self.makeWorkItem(
                    book: book,
                    meta: meta,
                    state: nil,
                    context: WorkItemBuildContext(
                        libraryHash: libraryHash,
                        isLiked: likedIDs.contains(book.id),
                        isInReadLater: readLaterIDs.contains(book.id)
                    )
                ))
            }
            readLaterPool = Self.diversifyByAuthor(candidates, limit: 60, maxPerAuthor: 2) { $0.author }
        }

        // 3. Today & Insights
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
        let resolvedSpeed: (wph: Double, activeSeconds: Double)
        if metaInsights.wordsPerHour > 0 {
            resolvedSpeed = (metaInsights.wordsPerHour, metaInsights.activeSeconds)
        } else {
            let allTimeInsights = (try? await metaDB.readingStatsInsights(start: nil, end: nil)) ?? ReadingStatsInsights()
            if allTimeInsights.wordsPerHour > 0 {
                resolvedSpeed = (allTimeInsights.wordsPerHour, allTimeInsights.activeSeconds)
            } else {
                resolvedSpeed = (ReadingSpeedMath.defaultWordsPerHour, 0)
            }
        }
        let heatmapDays = Self.buildHeatmapDays(history: history, calendar: cal, now: now)
        let monthlyWords = buildMonthlyStats(history: history, calendar: cal, now: now)

        let insights = WidgetInsightsSnapshot(
            wordsPerHour: resolvedSpeed.wph,
            activeSeconds: resolvedSpeed.activeSeconds,
            heatmapDays: heatmapDays,
            topFandoms: metaInsights.topFandoms.prefix(5).map {
                WidgetFandomStat(name: $0.name, words: $0.words, works: $0.works)
            },
            topRelationships: metaInsights.topRelationships.prefix(5).map {
                WidgetRelationshipStat(name: $0.name, words: $0.words, works: $0.works, isRomantic: $0.isRomantic)
            },
            monthlyWords: monthlyWords
        )

        // 4. Sentences / Quotes (Highlights, Summaries, or Fulltext Passages)
        let sentences = await buildSentencePool(
            session: session,
            calibre: calibre,
            metaDB: metaDB,
            context: SentencePoolContext(
                libraryHash: libraryHash,
                excludedIDs: excludedIDs,
                ratingCeiling: ratingCeiling
            )
        )

        // 5. Freeform Tags (Privacy-filtered by rating ceiling & blocked tag rules)
        let freeformTags = await buildFreeformTags(
            session: session,
            metaDB: metaDB,
            matchedBookIDs: matchedBookIDs,
            ratingCeiling: ratingCeiling,
            libraryHash: libraryHash
        )

        guard !Task.isCancelled else { return nil }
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
            nextInSeries: [],
            freeformTags: freeformTags,
            anniversaryWorksByMonthDay: anniversaryWorksByMonthDay
        )
    }

    // MARK: - Helpers

    func buildFreeformTags(
        session: LibrarySession,
        metaDB: AmbrosiaMetaDB,
        matchedBookIDs: [Int],
        ratingCeiling: Int,
        libraryHash: String
    ) async -> [WidgetTagItem] {
        let tagCandidateIDs = Set(matchedBookIDs)
        let tagRatings = (try? await metaDB.ao3Ratings(for: Array(tagCandidateIDs))) ?? [:]
        let ratingSafeTagBookIDs = Set(tagCandidateIDs.filter { id in
            Self.isWithinRatingCeiling(ratingRawValue: tagRatings[id], ceilingLevel: ratingCeiling)
        })
        let blockedTagValues = Set(
            session.cachedVisibilityRules
                .filter { $0.enabled && $0.ruleType == .block && $0.field == .tag }
                .map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )
        let activeTagMode = WidgetPreferences.tagMode
        let customThreshold = WidgetPreferences.tagMaxWorkCount
        let minTagCount: Int? = activeTagMode == .popular ? 3 : nil
        let maxTagCount: Int? = {
            switch activeTagMode {
            case .deepCuts:
                return 2
            case .customMaxWorks:
                return max(1, customThreshold - 1)
            case .any, .popular:
                return nil
            }
        }()
        let randomTagOrder = activeTagMode != .popular
        let rawFreeformTags = (try? await metaDB.freeformTagCounts(
            allowedBookIDs: ratingSafeTagBookIDs,
            minWorkCount: minTagCount,
            maxWorkCount: maxTagCount,
            orderByRandom: randomTagOrder,
            limit: 250
        )) ?? []
        return Self.filterFreeformTags(
            rawFreeformTags,
            mode: activeTagMode,
            blockedTags: blockedTagValues,
            libraryHash: libraryHash,
            customMaxWorks: customThreshold
        )
    }

    func buildThemeSnapshot() -> WidgetThemeSnapshot {
        let store = ThemePaletteStore.shared
        let prefs = ReaderPreferences.shared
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

        let lightReaderSet = readerTheme.resolvedColorSet(isDark: false, themeStore: store)
        let darkReaderSet = readerTheme.resolvedColorSet(isDark: true, themeStore: store)

        return WidgetThemeSnapshot(
            surfaceLightHex: store.resolvedSurfaceHexSet(isDark: false)?.cardBackground ?? "#FFFFFF",
            surfaceDarkHex: store.resolvedSurfaceHexSet(isDark: true)?.cardBackground ?? "#242426",
            accentPrimaryHex: store.resolvedAccentHex(isDark: false) ?? "#2F6690",
            accentSecondaryHex: store.resolvedAccentHex(isDark: true) ?? "#7EC8E3",
            romanticBarHex: "#EC4899",
            platonicBarHex: "#3B82F6",
            readerBgLightHex: lightReaderSet.background,
            readerBgDarkHex: darkReaderSet.background,
            readerFgLightHex: lightReaderSet.text,
            readerFgDarkHex: darkReaderSet.text,
            readerFontFamily: prefs.fontFamily,
            readerTextAlignment: prefs.textAlignment.rawValue,
            highlightColors: highlightMap,
            highlightColorsDark: highlightDarkMap,
            defaultWidgetStyle: WidgetDefaultStylePreference.current(),
            vibrantPaletteKey: vibrantKey,
            badgeRoleHexes: Self.badgeRoleHexes(
                for: store.badgeColorPalette,
                accent: accent,
                surface: store.resolvedDerivedSurface(isDark: false),
                isDark: false,
                pillStyle: store.badgePillStyle
            ),
            badgeRoleHexesDark: Self.badgeRoleHexes(
                for: store.badgeColorPalette,
                accent: accent,
                surface: store.resolvedDerivedSurface(isDark: true),
                isDark: true,
                pillStyle: store.badgePillStyle
            ),
            badgeStyleIsTinted: store.badgePillStyle == .tinted || store.badgePillStyle == .outline,
            badgePillStyleRaw: store.badgePillStyle.rawValue,
            rotationCadence: WidgetPreferences.rotationCadence,
            sentencePaperStyle: WidgetPreferences.sentencePaperStyle,
            sentenceFontStyle: WidgetPreferences.sentenceFontStyle,
            sentenceAlignment: WidgetPreferences.sentenceAlignment,
            sentenceTextSize: WidgetPreferences.sentenceTextSize,
            likedHex: store.likedHex,
            readLaterHex: store.readLaterHex,
            refreshNonce: WidgetPreferences.manualRefreshNonce
        )
    }

    static func badgeRoleHexes(
        for palette: BadgeColorPalette,
        accent: AppAccentPalette,
        surface: OKLCHDerivedSurface? = nil,
        isDark: Bool = false,
        pillStyle: BadgePillStyle = .tinted
    ) -> [String: String] {
        guard palette != .monochrome else { return [:] }
        let roles: [(String, AO3TagRole)] = [
            ("fandom", .fandom),
            ("relationship", .relationship),
            ("character", .character)
        ]
        var result: [String: String] = ["freeform": "#8E8E93"]
        for (key, role) in roles {
            let resolved = BadgeColorTable.colors(
                for: "",
                role: role,
                palette: palette,
                accent: accent,
                pillStyle: pillStyle,
                isDark: isDark,
                surface: surface
            )
            result[key] = resolved.solidBackgroundHex ?? resolved.foregroundHex
        }
        return result
    }

    func evaluateFilterIDs(
        expression: FilterExpression,
        session: LibrarySession,
        excludedIDs: Set<Int>
    ) async -> [Int] {
        guard let calibre = session.library else { return [] }
        if !expression.hasCompleteRules {
            do {
                let allIDs = try await calibre.tryAllBookIDs()
                return allIDs.filter { !excludedIDs.contains($0) }
            } catch {
                return []
            }
        }
        let evaluator = FilterEvaluator(
            library: calibre,
            ftsLibrary: session.ftsLibrary,
            metaDB: session.metaDB,
            collectionStore: session.collectionStore,
            ruleMatchCache: session.ruleMatchCache,
            bookTagsRevision: session.bookTagsRevision
        )
        let fulltextValues = expression.groups.flatMap(\.rules)
            .filter { $0.field == .fulltext && $0.isComplete }
            .map(\.value)
        let fulltextMap = LibraryQueryHelpers.fulltextMap(values: fulltextValues) {
            session.cachedFulltextIDs(for: $0)
        }
        guard let output = await evaluator.evaluate(
            expression: expression,
            fulltextMap: fulltextMap
        ) else {
            return []
        }
        return output.result.calibreIDs.filter { !excludedIDs.contains($0) }
    }

    static func collapseWhitespace(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func extractSummaryQuote(from rawHTML: String?, maxChars: Int = 240) -> String? {
        guard let rawHTML, !rawHTML.isEmpty else { return nil }
        var text = collapseWhitespace(HTMLStripper.strip(rawHTML))

        let lowered = text.lowercased()
        if lowered.hasPrefix("summary:") {
            text = String(text.dropFirst("summary:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard text.count >= 20 else { return nil }
        return clipAtSentenceBoundary(text, maxChars: maxChars)
    }

    static func cleanPassageQuote(_ raw: String, maxChars: Int = 240) -> String? {
        let text = collapseWhitespace(raw)
        guard text.count >= 40 else { return nil }

        let lowered = text.lowercased()
        let boilerplatePrefixes = ["chapter ", "archive of our own", "notes:", "rating:", "table of contents"]
        if boilerplatePrefixes.contains(where: { lowered.hasPrefix($0) }) {
            return nil
        }
        return clipAtSentenceBoundary(text, maxChars: maxChars)
    }

    static func clipAtSentenceBoundary(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        let prefix = String(text.prefix(maxChars))
        if let lastPunct = prefix.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" }),
           prefix.distance(from: prefix.startIndex, to: lastPunct) >= 40 {
            return String(prefix[...lastPunct]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let lastSpace = prefix.lastIndex(of: " ") {
            return String(prefix[..<lastSpace]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return prefix + "…"
    }

    struct SentencePoolContext {
        let libraryHash: String
        let excludedIDs: Set<Int>
        let ratingCeiling: Int
    }

    func buildSentencePool(
        session: LibrarySession,
        calibre: CalibreLibrary,
        metaDB: AmbrosiaMetaDB,
        context: SentencePoolContext
    ) async -> [WidgetSentenceItem] {
        let libraryHash = context.libraryHash
        let excludedIDs = context.excludedIDs
        let ratingCeiling = context.ratingCeiling
        switch WidgetPreferences.quoteField {
        case .highlights:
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
                guard Self.isWithinRatingCeiling(meta: meta, ceilingLevel: ratingCeiling) else { continue }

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
                    offsetUTF16: entry.annotation.startChar,
                    sourceLabel: "Highlight"
                ))
            }
            return sentences

        case .summaries:
            let eligibleIDs = await evaluateFilterIDs(
                expression: WidgetPreferences.quoteBookFilter,
                session: session,
                excludedIDs: excludedIDs
            )
            let basePoolSeed = WidgetPreferences.rotationCadence == .manualOnly
                ? 0
                : WidgetSelectionMath.dailySeed(for: Date(), calendar: .current)
            let poolSeed = basePoolSeed &+ (WidgetPreferences.manualRefreshNonce &* 7_919)
            let sampleLimit = ratingCeiling >= WidgetRatingCeiling.explicit.level ? 120 : 240
            let sampledIDs = WidgetSelectionMath.deterministicSample(
                ids: eligibleIDs,
                limit: sampleLimit,
                seed: poolSeed
            )
            let books = sampledIDs.isEmpty
                ? []
                : await calibre.books(
                    ids: sampledIDs,
                    offset: 0,
                    limit: sampledIDs.count,
                    sort: .title,
                    ascending: true,
                    context: "widget-summary-quotes"
                )
            let bookByID = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
            let ao3Map = (try? await metaDB.ao3Metadata(for: books.map(\.id))) ?? [:]
            var candidates: [WidgetSentenceItem] = []
            for id in sampledIDs {
                guard let book = bookByID[id] else { continue }
                let meta = ao3Map[book.id]
                guard Self.isWithinRatingCeiling(meta: meta, ceilingLevel: ratingCeiling) else { continue }
                guard let summary = Self.extractSummaryQuote(from: book.comment) else { continue }
                candidates.append(WidgetSentenceItem(
                    id: "summary-\(libraryHash)-\(book.id)",
                    calibreID: book.id,
                    libraryHash: libraryHash,
                    title: book.displayTitle,
                    author: book.authors.first ?? "Unknown",
                    sentence: summary,
                    highlightStartUTF16: nil,
                    highlightLengthUTF16: nil,
                    colorKey: "yellow",
                    annotationID: nil,
                    offsetUTF16: 0,
                    sourceLabel: "Summary"
                ))
            }
            return Self.diversifyByAuthor(candidates, limit: 50, maxPerAuthor: 2) { $0.author }

        case .fulltext:
            guard let passageDB = session.passageDB else { return [] }
            let eligibleIDs = await evaluateFilterIDs(
                expression: WidgetPreferences.quoteBookFilter,
                session: session,
                excludedIDs: excludedIDs
            )
            guard !eligibleIDs.isEmpty else { return [] }
            let basePoolSeed = WidgetPreferences.rotationCadence == .manualOnly
                ? 0
                : WidgetSelectionMath.dailySeed(for: Date(), calendar: .current)
            let poolSeed = basePoolSeed &+ (WidgetPreferences.manualRefreshNonce &* 7_919)
            let samples = await passageDB.randomPassages(bookIDs: eligibleIDs, limit: 120, seed: poolSeed)
            let sampleBookIDs = Array(Set(samples.map(\.bookID)))
            let books = sampleBookIDs.isEmpty
                ? []
                : await calibre.books(
                    ids: sampleBookIDs,
                    offset: 0,
                    limit: sampleBookIDs.count,
                    sort: .title,
                    ascending: true,
                    context: "widget-fulltext-quotes"
                )
            let bookMap = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
            let ao3Map = (try? await metaDB.ao3Metadata(for: sampleBookIDs)) ?? [:]

            var candidates: [WidgetSentenceItem] = []
            var seenBookOffsets: Set<String> = []
            for sample in samples {
                guard let book = bookMap[sample.bookID] else { continue }
                let meta = ao3Map[sample.bookID]
                guard Self.isWithinRatingCeiling(meta: meta, ceilingLevel: ratingCeiling) else { continue }
                guard let cleaned = Self.cleanPassageQuote(sample.text) else { continue }
                let dedupeKey = "\(sample.bookID)-\(sample.startOffset)"
                guard seenBookOffsets.insert(dedupeKey).inserted else { continue }

                candidates.append(WidgetSentenceItem(
                    id: "passage-\(libraryHash)-\(dedupeKey)",
                    calibreID: sample.bookID,
                    libraryHash: libraryHash,
                    title: book.displayTitle,
                    author: book.authors.first ?? "Unknown",
                    sentence: cleaned,
                    highlightStartUTF16: nil,
                    highlightLengthUTF16: nil,
                    colorKey: "yellow",
                    annotationID: nil,
                    offsetUTF16: sample.startOffset,
                    sourceLabel: "Passage"
                ))
            }
            return Self.diversifyByAuthor(candidates, limit: 50, maxPerAuthor: 2) { $0.author }
        }
    }

    /// Selects up to `limit` items preserving input order while capping any single author to
    /// `maxPerAuthor` in the primary pass. If fewer than `limit` items qualify across distinct
    /// authors (for example when the user's filter targets one author), remaining slots backfill
    /// from the skipped items in order.
}
