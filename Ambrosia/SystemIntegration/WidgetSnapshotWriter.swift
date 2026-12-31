// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import AppKit
import CryptoKit
import Combine
import Foundation
import os

let snapshotWriterLogger = Logger(subsystem: "com.kyrielie.ambrosia", category: "widget-snapshot")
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

    let debounceNanoseconds: UInt64
    let styleDebounceNanoseconds: UInt64
    let onReloadTimelines: ([String]?) -> Void
    var debounceTask: Task<Void, Never>?
    var pendingKinds: Set<String> = []
    var reloadAllPending = false
    var styleDebounceTask: Task<Void, Never>?
    var pendingStyleKinds: Set<String> = []
    var reloadAllStylePending = false
    var lastContentHash: String?
    private(set) var lastWrittenSnapshot: WidgetSnapshot?
    var writeGeneration: UInt64 = 0

    let hashEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    let writeEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    let readDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    var observerTokens: [NSObjectProtocol] = []
    var cancellables = Set<AnyCancellable>()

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

    func loadCanonicalSnapshotFromDisk() -> WidgetSnapshot? {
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

    func persistPerLibrarySnapshot(_ snapshot: WidgetSnapshot) {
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

    func pruneRemovedLibraryCaches() {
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

    func loadCachedLibrarySnapshot(hash: String) -> WidgetSnapshot? {
        guard let url = WidgetAppGroup.perLibrarySnapshotURL(for: hash),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? readDecoder.decode(WidgetSnapshot.self, from: data)
    }

    func resolveMergedSnapshot(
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

    func writeCanonicalSnapshot(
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

}
