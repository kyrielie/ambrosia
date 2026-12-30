// swiftlint:disable file_length type_body_length
// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import AppKit
import CryptoKit
import Combine
import Foundation
import os

private let snapshotWriterLogger = Logger(subsystem: "com.kyrielie.ambrosia", category: "widget-snapshot")
import WidgetKit

// MARK: - Widget Kind Identifiers

public enum WidgetKindID {
    public static let currentlyReading = "com.kyrielie.ambrosia.widgets.currently-reading"
    public static let dailyReading     = "com.kyrielie.ambrosia.widgets.daily-reading"
    public static let readingInsights  = "com.kyrielie.ambrosia.widgets.reading-insights"
    public static let plainSentence    = "com.kyrielie.ambrosia.widgets.plain-sentence"
    public static let readLater        = "com.kyrielie.ambrosia.widgets.read-later"
    public static let randomBook       = "com.kyrielie.ambrosia.widgets.random-book"
    public static let randomTag        = "com.kyrielie.ambrosia.widgets.random-tag"

    public static let rotatingKinds: [String] = [
        plainSentence,
        randomBook,
        readLater,
        randomTag
    ]
}

// MARK: - WidgetSnapshotWriter

/// Coalesces library/reading changes over an 8-second debounce window, enforces
/// visibility/rating-ceiling privacy rules, and writes `widget_snapshot.json`
/// atomically to the shared App Group container only when the content hash changes.
@MainActor
final class WidgetSnapshotWriter {
    static let shared = WidgetSnapshotWriter()

    var hasPendingWrite: Bool { debounceTask != nil }
    var hasPendingStyleWrite: Bool { styleDebounceTask != nil }

    private let debounceNanoseconds: UInt64
    private let styleDebounceNanoseconds: UInt64
    private let onReloadTimelines: ([String]?) -> Void
    private var debounceTask: Task<Void, Never>?
    private var pendingKinds: Set<String> = []
    private var reloadAllPending = false
    private var styleDebounceTask: Task<Void, Never>?
    private var pendingStyleKinds: Set<String> = []
    private var reloadAllStylePending = false
    private var lastContentHash: String?
    private(set) var lastWrittenSnapshot: WidgetSnapshot?
    private var writeGeneration: UInt64 = 0

    private let hashEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private let writeEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let readDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    private var observerTokens: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()

    init(
        debounceNanoseconds: UInt64 = 8_000_000_000,
        styleDebounceNanoseconds: UInt64 = 300_000_000,
        onReloadTimelines: (([String]?) -> Void)? = nil
    ) {
        self.debounceNanoseconds = debounceNanoseconds
        self.styleDebounceNanoseconds = styleDebounceNanoseconds
        self.onReloadTimelines = onReloadTimelines ?? { kinds in
            if let kinds, !kinds.isEmpty {
                for kind in kinds {
                    WidgetCenter.shared.reloadTimelines(ofKind: kind)
                }
            } else {
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }

    func startObserving(session: LibrarySession) {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()

        let dataRoutes: [(Notification.Name, [String]?)] = [
            (.libraryContentsDidChange, nil),
            (.collectionsDidChange, nil),
            (.visibilityRulesDidChange, nil),
            (.seriesOrMergedCollectionDidChange, nil),
            (.bookStateDidChange, [
                WidgetKindID.currentlyReading,
                WidgetKindID.dailyReading,
                WidgetKindID.readingInsights
            ]),
            (.annotationsDidChange, [WidgetKindID.plainSentence]),
            (.readingGoalDidChange, [
                WidgetKindID.dailyReading,
                WidgetKindID.readingInsights
            ])
        ]
        for (name, kinds) in dataRoutes {
            let token = NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self, weak session] _ in
                guard let self, let session else { return }
                Task { @MainActor in
                    self.scheduleWrite(session: session, affectedKinds: kinds)
                }
            }
            observerTokens.append(token)
        }

        let styleNames: [Notification.Name] = [
            .appAccentDidChange,
            .surfacePaletteDidChange,
            .badgePaletteDidChange
        ]
        for name in styleNames {
            let token = NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    self.scheduleStyleRefresh()
                }
            }
            observerTokens.append(token)
        }

        let readyToken = NotificationCenter.default.addObserver(
            forName: .librarySnapshotsDidBecomeReady, object: nil, queue: .main
        ) { [weak self, weak session] _ in
            guard let self, let session else { return }
            Task { @MainActor in await self.flushNow(session: session, force: true) }
        }
        observerTokens.append(readyToken)
        let closeToken = NotificationCenter.default.addObserver(
            forName: .libraryDidClose, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.clearSnapshot() }
        }
        observerTokens.append(closeToken)
        let dayChangedToken = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged, object: nil, queue: .main
        ) { [weak self, weak session] _ in
            guard let self, let session else { return }
            Task { @MainActor in
                self.scheduleWrite(session: session, affectedKinds: WidgetKindID.rotatingKinds)
            }
        }
        observerTokens.append(dayChangedToken)
        cancellables.removeAll()
        ReaderPreferences.shared.preferenceChangeKind
            .receive(on: DispatchQueue.main)
            .sink { [weak self] kind in
                guard let self, kind == .cosmetic else { return }
                self.scheduleStyleRefresh(affectedKinds: [WidgetKindID.plainSentence])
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
            // Clear debounceTask before calling flushNow so flushNow does not cancel its own Task.
            self.debounceTask = nil
            let kinds = self.reloadAllPending ? nil : Array(self.pendingKinds)
            await self.flushNow(session: session, affectedKinds: kinds)
        }
    }

    /// Coalesces aesthetic-only changes (theme, accent, badge palette, reader appearance)
    /// over a short debounce and updates only `snapshot.theme` without running database queries.
    func scheduleStyleRefresh(affectedKinds: [String]? = nil) {
        if let affectedKinds {
            pendingStyleKinds.formUnion(affectedKinds)
        } else {
            reloadAllStylePending = true
        }
        styleDebounceTask?.cancel()
        styleDebounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: self?.styleDebounceNanoseconds ?? 300_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            // Clear styleDebounceTask before calling flushStyleOnly so it does not cancel its own Task.
            self.styleDebounceTask = nil
            let kinds = self.reloadAllStylePending ? nil : Array(self.pendingStyleKinds)
            await self.flushStyleOnly(affectedKinds: kinds)
        }
    }

    /// Rewrites the cached canonical snapshot with a fresh `WidgetThemeSnapshot`
    /// without re-querying Calibre, MetaDB, FilterEvaluator, or PassageDatabase.
    func flushStyleOnly(
        affectedKinds: [String]? = nil,
        force: Bool = false
    ) async {
        styleDebounceTask?.cancel()
        styleDebounceTask = nil
        let generation = writeGeneration

        let kindsToReload = reloadAllStylePending
            ? nil
            : (affectedKinds ?? (pendingStyleKinds.isEmpty ? nil : Array(pendingStyleKinds)))
        pendingStyleKinds.removeAll()
        reloadAllStylePending = false

        guard let base = lastWrittenSnapshot ?? loadCanonicalSnapshotFromDisk() else {
            return
        }
        let updated = WidgetSnapshotMerger.withTheme(base, theme: buildThemeSnapshot())
        guard generation == writeGeneration else { return }
        await writeCanonicalSnapshot(updated, affectedKinds: kindsToReload, force: force, expectedGeneration: generation)
    }

    private func loadCanonicalSnapshotFromDisk() -> WidgetSnapshot? {
        guard let url = WidgetAppGroup.appSupportSnapshotURL,
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? readDecoder.decode(WidgetSnapshot.self, from: data)
    }

    func clearSnapshot() {
        writeGeneration &+= 1
        let generation = writeGeneration
        debounceTask?.cancel()
        debounceTask = nil
        pendingKinds.removeAll()
        reloadAllPending = false
        styleDebounceTask?.cancel()
        styleDebounceTask = nil
        pendingStyleKinds.removeAll()
        reloadAllStylePending = false
        lastContentHash = nil
        lastWrittenSnapshot = nil

        // Preserve per-library cached JSON files on library close/switch so pinned
        // and All Libraries widgets stay populated. Prune only removed libraries.
        if !AppEnvironment.isRunningTests {
            pruneRemovedLibraryCaches()
            if let resolved = resolveMergedSnapshot(currentLibrarySnapshot: nil, theme: buildThemeSnapshot()) {
                Task { @MainActor in
                    await writeCanonicalSnapshot(resolved, affectedKinds: nil, force: true, expectedGeneration: generation)
                }
                return
            }
            if let url = WidgetAppGroup.appSupportSnapshotURL {
                try? FileManager.default.removeItem(at: url)
            }
            Task { await WidgetLoopbackServer.shared.updateCachedPayload(nil, generation: generation) }
        }
        onReloadTimelines(nil)
    }

    private func persistPerLibrarySnapshot(_ snapshot: WidgetSnapshot) {
        guard snapshot.libraryHash != "all",
              snapshot.libraryHash != "sample",
              let url = WidgetAppGroup.perLibrarySnapshotURL(for: snapshot.libraryHash) else {
            return
        }
        guard let data = try? writeEncoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: [.atomic])
    }

    private func pruneRemovedLibraryCaches() {
        guard let dir = WidgetAppGroup.perLibraryCacheDirectoryURL,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return
        }
        let knownHashes = Set(LibraryIndexManager.shared.entries().map(\.hash))
        guard !knownHashes.isEmpty else { return }
        for file in files where file.lastPathComponent.hasPrefix("library_") && file.pathExtension == "json" {
            let hash = file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "library_", with: "")
            if !knownHashes.contains(hash) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func loadCachedLibrarySnapshot(hash: String) -> WidgetSnapshot? {
        guard let url = WidgetAppGroup.perLibrarySnapshotURL(for: hash),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? readDecoder.decode(WidgetSnapshot.self, from: data)
    }

    private func resolveMergedSnapshot(
        currentLibrarySnapshot: WidgetSnapshot?,
        theme: WidgetThemeSnapshot
    ) -> WidgetSnapshot? {
        switch WidgetPreferences.libraryScope {
        case .specific(let targetHash):
            if let current = currentLibrarySnapshot, current.libraryHash == targetHash {
                return WidgetSnapshotMerger.withTheme(current, theme: theme)
            }
            if let cached = loadCachedLibrarySnapshot(hash: targetHash) {
                return WidgetSnapshotMerger.withTheme(cached, theme: theme)
            }
            return currentLibrarySnapshot
        case .allLibraries:
            var byHash: [String: WidgetSnapshot] = [:]
            for entry in LibraryIndexManager.shared.entries() {
                if let cached = loadCachedLibrarySnapshot(hash: entry.hash) {
                    byHash[entry.hash] = cached
                }
            }
            if let current = currentLibrarySnapshot {
                byHash[current.libraryHash] = current
            }
            return WidgetSnapshotMerger.merge(snapshots: Array(byHash.values), theme: theme)
        }
    }

    func flushNow(
        session: LibrarySession?,
        affectedKinds: [String]? = nil,
        force: Bool = false
    ) async {
        debounceTask?.cancel()
        debounceTask = nil
        writeGeneration &+= 1
        let generation = writeGeneration

        let kindsToReload = reloadAllPending ? nil : (affectedKinds ?? (pendingKinds.isEmpty ? nil : Array(pendingKinds)))
        pendingKinds.removeAll()
        reloadAllPending = false

        let currentSnapshot: WidgetSnapshot?
        if let session {
            currentSnapshot = await buildSnapshot(session: session)
        } else {
            currentSnapshot = nil
        }

        guard generation == writeGeneration else { return }

        if let currentSnapshot {
            persistPerLibrarySnapshot(currentSnapshot)
            pruneRemovedLibraryCaches()
        }

        let theme = currentSnapshot?.theme ?? buildThemeSnapshot()
        guard let resolved = resolveMergedSnapshot(currentLibrarySnapshot: currentSnapshot, theme: theme) else {
            return
        }

        await writeCanonicalSnapshot(resolved, affectedKinds: kindsToReload, force: force, expectedGeneration: generation)
    }

    func writeSnapshot(
        _ snapshot: WidgetSnapshot,
        affectedKinds: [String]? = nil,
        force: Bool = false
    ) async {
        await writeCanonicalSnapshot(snapshot, affectedKinds: affectedKinds, force: force)
    }

    private func writeCanonicalSnapshot(
        _ snapshot: WidgetSnapshot,
        affectedKinds: [String]? = nil,
        force: Bool = false,
        expectedGeneration: UInt64? = nil
    ) async {
        if let expectedGeneration, expectedGeneration != writeGeneration {
            return
        }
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
            nextInSeries: snapshot.nextInSeries,
            freeformTags: snapshot.freeformTags,
            anniversaryWorksByMonthDay: snapshot.anniversaryWorksByMonthDay
        )

        guard let hashData = try? hashEncoder.encode(normalizedForHash) else { return }
        let digest = SHA256.hash(data: hashData)
        let contentHash = digest.map { String(format: "%02x", $0) }.joined()
        if !force && contentHash == lastContentHash {
            if lastWrittenSnapshot == nil {
                lastWrittenSnapshot = snapshot
            }
            return
        }

        let previousSnapshot = lastWrittenSnapshot
        let resolvedKinds: [String]? = {
            if force {
                return affectedKinds
            }
            guard let previousSnapshot else {
                return affectedKinds
            }
            guard let diffed = Self.changedWidgetKinds(from: previousSnapshot, to: snapshot) else {
                return affectedKinds
            }
            if let affectedKinds {
                let intersected = diffed.filter { affectedKinds.contains($0) }
                return intersected.isEmpty ? diffed : intersected
            }
            return diffed
        }()

        let canonicalURL = WidgetAppGroup.appSupportSnapshotURL
        let payload: Data
        do {
            payload = try await Task.detached(priority: .utility) { () throws -> Data in
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let encoded = try encoder.encode(snapshot)
                if let canonicalURL {
                    try FileManager.default.createDirectory(
                        at: canonicalURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try encoded.write(to: canonicalURL, options: [.atomic])
                }
                return encoded
            }.value
        } catch {
            snapshotWriterLogger.error("Failed to encode or write widget snapshot: \(error.localizedDescription, privacy: .public)")
            return
        }

        do {
            lastContentHash = contentHash
            lastWrittenSnapshot = snapshot

            if !AppEnvironment.isRunningTests {
                await WidgetLoopbackServer.shared.updateCachedPayload(payload, generation: expectedGeneration)
                _ = await WidgetLoopbackServer.shared.waitUntilListening(timeout: 2.0)
            }
            onReloadTimelines(resolvedKinds)
        } catch {
            snapshotWriterLogger.error("Failed to write widget snapshot: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Computes which widget kinds actually changed between two snapshots.
    /// Returns `nil` when `previous` is absent or `theme` changed (all kinds affected).
    static func changedWidgetKinds(
        from previous: WidgetSnapshot?,
        to next: WidgetSnapshot
    ) -> [String]? {
        guard let previous else { return nil }
        if previous.theme != next.theme {
            return nil
        }
        var kinds: [String] = []
        if previous.currentlyReading != next.currentlyReading {
            kinds.append(WidgetKindID.currentlyReading)
        }
        if previous.today != next.today {
            kinds.append(WidgetKindID.dailyReading)
            kinds.append(WidgetKindID.readingInsights)
        } else if previous.insights != next.insights {
            kinds.append(WidgetKindID.readingInsights)
        }
        if previous.sentences != next.sentences {
            kinds.append(WidgetKindID.plainSentence)
        }
        if previous.readLaterPool != next.readLaterPool
            || previous.anniversaryWorksByMonthDay != next.anniversaryWorksByMonthDay {
            kinds.append(WidgetKindID.readLater)
            kinds.append(WidgetKindID.randomBook)
        }
        if previous.freeformTags != next.freeformTags {
            kinds.append(WidgetKindID.randomTag)
        }
        return kinds.isEmpty ? nil : kinds
    }

    // MARK: - Snapshot Builder

    private func buildSnapshot(session: LibrarySession) async -> WidgetSnapshot? {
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

    private func buildFreeformTags(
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

    private func buildThemeSnapshot() -> WidgetThemeSnapshot {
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

    private static func collapseWhitespace(_ raw: String) -> String {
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

    private static func clipAtSentenceBoundary(_ text: String, maxChars: Int) -> String {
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

    private struct SentencePoolContext {
        let libraryHash: String
        let excludedIDs: Set<Int>
        let ratingCeiling: Int
    }

    private func buildSentencePool(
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

    private static func formatWidgetMonthYear(isoDate: String?, fallbackDate: Date?) -> String? {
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

    private func computeStreakDays(history: [ReadingHistoryEntry], calendar: Calendar, now: Date) -> Int {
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
