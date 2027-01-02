import AppKit
import Foundation
import Observation
import os

extension Notification.Name {
    static let seriesOrMergedCollectionDidChange = Notification.Name("Ambrosia.seriesOrMergedCollectionDidChange")
    /// Posted once per `LibrarySession.open` after persisted membership and the
    /// AO3 bulk caches have been loaded into the session (`snapshotsReady`).
    /// List surfaces hold their first load until this arrives.
    static let librarySnapshotsDidBecomeReady = Notification.Name("Ambrosia.librarySnapshotsDidBecomeReady")
    /// Posted when a check on app activation finds that Calibre added, removed
    /// or edited books (book count, max id or max `last_modified` moved) or
    /// replaced `metadata.db`. The session has already cleared its query and
    /// filter caches; list surfaces revalidate the current view without
    /// resetting scroll or selection. Not posted for a file-only change.
    static let libraryContentsDidChange = Notification.Name("Ambrosia.libraryContentsDidChange")
    static let libraryVolumeDidDisconnect = Notification.Name("Ambrosia.libraryVolumeDidDisconnect")
    static let libraryVolumeDidReconnect = Notification.Name("Ambrosia.libraryVolumeDidReconnect")
    static let bookStateDidChange = Notification.Name("Ambrosia.bookStateDidChange")
    static let collectionsDidChange = Notification.Name("Ambrosia.collectionsDidChange")
    static let visibilityRulesDidChange = Notification.Name("Ambrosia.visibilityRulesDidChange")
    static let annotationsDidChange = Notification.Name("Ambrosia.annotationsDidChange")
    static let readingGoalDidChange = Notification.Name("Ambrosia.readingGoalDidChange")
    static let libraryDidClose = Notification.Name("Ambrosia.libraryDidClose")
}

/// Holds the active CalibreLibrary connection for the current session.
/// Opened when the user picks a folder or on launch if a path was saved.
/// Replaced wholesale when the user switches libraries — no import, no sync.
///
/// Injected into the SwiftUI environment so all views share one instance.
@Observable
@MainActor
final class LibrarySession {

    nonisolated static let logger = Logger(subsystem: "com.kyrielie.ambrosia", category: "LibrarySession")

    /// Optional UI hook invoked before switching to a different library path.
    @ObservationIgnored var onBeforeLibrarySwitch: (@MainActor () -> Void)?

    /// The open library connection. Nil until the user picks a folder.
    var library: CalibreLibrary?

    /// True while a library open or startup reopen is in flight, preventing
    /// the UI from flashing the empty "No Library Open" state.
    private(set) var isOpening: Bool = false
    @ObservationIgnored var openGeneration: UInt64 = 0

    /// State flags for removable volume disconnects and relocated libraries
    var isVolumeDisconnected: Bool = false
    var disconnectedVolumeName: String?
    var isLibraryMissing: Bool = false
    var missingLibraryName: String?

    /// Optional full-text-search connection. Nil if full-text-search.db doesn't exist.
    var ftsLibrary: CalibreFTSLibrary?

    /// Optional semantic passage search database connection. Nil if ambrosia_semantic_passages.db doesn't exist.
    var passageDB: PassageDatabase?

    /// On-device semantic search engine using Apple NaturalLanguage embeddings and SIMD.
    var semanticEngine: SemanticSearchEngine?

    /// Per-library app-owned SQLite database for collections and annotations.
    var metaDB: AmbrosiaMetaDB?

    let extractionProgress = ExtractionProgress()

    /// Typed collection operations for the active library.
    var collectionStore: CollectionStore?
    var annotationStore: AnnotationStore? { metaDB?.annotationStore }
    var ao3MetadataStore: AO3MetadataStore? { metaDB?.ao3MetadataStore }
    var readingHistoryStore: ReadingHistoryStore? { metaDB?.readingHistoryStore }
    var visibilityRuleStore: VisibilityRuleStore? { metaDB?.visibilityRuleStore }
    var maintenanceStore: LibraryMaintenanceStore? { metaDB?.maintenanceStore }
    var facetQueryStore: FacetQueryStore? { metaDB?.facetQueryStore }

    // §4: Local RSS feed server. nil when disabled in Preferences (off by default).
    let feedServerController = FeedServerLifecycleController()
    var feedServer: LocalFeedServer? { feedServerController.feedServer }

    /// Cached total book count from metadata.db. Refreshed on library open
    /// and on search input (debounced). Never recomputed on page turns.
    var totalCount: Int = 0

    /// Whether this library has kudos data (via custom column or AO3 metadata cache).
    var hasKudosData: Bool = false

    // MARK: - Collection membership cache
    //
    // Survives view mode switches (list ↔ email ↔ history). The library view
    // initialises its local @State directly from these so the first render
    // uses correct membership data and no flash occurs. Written back by the
    // view after each async refresh. Cleared on library open/close.
    var explicitLikedIDs: Set<Int> = []
    var cachedSkippedIDs: Set<Int> = []
    var cachedSeriesOrMergedIDs: Set<Int> = []
    var cachedAO3PublisherIDs: Set<Int> = []
    var explicitReadLaterIDs: Set<Int> = []
    var cachedAnthologyIDs: Set<Int> = []

    /// Non-winning calibre IDs of any AO3-work duplicate group (see
    /// `DuplicateBookDetector`). Computed inside `CalibreLibrary` whenever
    /// `refreshAO3MetaCaches()` runs (library open, after AO3 extraction
    /// batches); mirrored into `refreshCollectionSnapshots()` below so it
    /// participates in the same "did visibility change" diff as the other
    /// five sets.
    var cachedDuplicateLoserIDs: Set<Int> = []
    var cachedBlockedIDs: Set<Int> = []
    var cachedBlockedProtectedCount: Int = 0
    var cachedVisibilityRules: [VisibilityRule] = []
    var cachedHealthSummary: LibraryHealthSummary?
    var isHealthSummaryOutdated: Bool = false

    /// Work-level membership currently equals explicit state. These accessors
    /// give query and presentation code the effective-state vocabulary needed
    /// before series-level inheritance is introduced.
    var effectiveLikedIDs: Set<Int> = []
    var effectiveReadLaterIDs: Set<Int> = []
    var likedSeriesFlags: [Int: SeriesCollectionFlag] = [:]
    var readLaterSeriesFlags: [Int: SeriesCollectionFlag] = [:]

    /// The path of the currently open library.
    var activePath: String?

    var activeURL: URL? {
        activePath.map { URL(fileURLWithPath: $0) }
    }

    /// Name-keyed collection membership, mirroring what each view used to
    /// build itself from `collectionStore.collections()` +
    /// `membershipByCollectionID()`. Populated by `refreshCollectionSnapshots()`.
    var collectionMembershipByName: [String: Set<Int>] = [:]

    /// `cachedVisibilityRules` and current explicit interactions (D5: uses
    /// `explicitLikedIDs` / `explicitReadLaterIDs` only, never `effective*`).
    struct VisibilityRecomputeSignature: Equatable {
        let enabledRules: [VisibilityRule]
        let protectedIDs: Set<Int>
        let keepInteracted: Bool
        let visibilityInputsRevision: Int
        let libraryContentRevision: Int
    }

    struct RawVisibilitySignature: Equatable {
        let enabledRules: [VisibilityRule]
        let visibilityInputsRevision: Int
        let libraryContentRevision: Int
    }

    struct PersistedRawBlockedCache: Codable {
        let rules: [VisibilityRule]
        let visibilityInputsRevision: Int
        let tagCanonicalSeedIdentity: String
        let fileModified: Int
        let fileSize: Int
        let bookCount: Int
        let maxBookID: Int
        let maxLastModified: String
        let blockedIDs: [Int]
    }

    static let rawBlockedCacheStateKey = "visibility_raw_blocked_cache_v1"

    var libraryContentRevision: Int = 0
    var lastVisibilityRecomputeSignature: VisibilityRecomputeSignature?
    var lastRawVisibilitySignature: RawVisibilitySignature?
    var cachedRawBlockedIDs: Set<Int> = []

    /// True while a library is open and ready to query.
    var isOpen: Bool { library != nil }

    /// False from the start of `open` until the persisted membership sets
    /// (Series or Merged, skipped, anthology, publisher, duplicate losers) and
    /// the AO3 bulk caches have been loaded. A list surface that loads before
    /// this is true would page with empty visibility sets and then have to
    /// reload, so `LibraryRootView` and `EmailLibraryViewController` hold their
    /// first `loadPage` until `.librarySnapshotsDidBecomeReady` is posted.
    var snapshotsReady = false

    /// Last view (sort, direction, filter) read and validated during `open`,
    /// before `snapshotsReady` flips, so the list applies it before its first
    /// load instead of loading the default view and then the restored one.
    /// Consumed once by `takeRestoredLastView()`.
    @ObservationIgnored private var restoredLastView: LastViewState?

    /// Hash used to key per-library persisted view state. Same derivation as
    /// the search history and feed prefs.
    var activeLibraryHash: String? {
        activePath.map { Ambrosia.libraryHash(for: URL(fileURLWithPath: $0)) }
    }

    /// Returns the pending restored view once, then clears it, so switching
    /// list and email surfaces never re-applies it over the user's changes.
    func takeRestoredLastView() -> LastViewState? {
        defer { restoredLastView = nil }
        return restoredLastView
    }

    private func loadLastView(url: URL) async -> LastViewState? {
        guard LastViewStore.restoreLastView else { return nil }
        let names: Set<String>?
        if !collectionMembershipByName.isEmpty {
            names = Set(collectionMembershipByName.keys)
        } else if let collectionStore, let rows = try? await collectionStore.collections() {
            names = Set(rows.map(\.name))
        } else {
            names = nil
        }
        guard let restored = LastViewStore().restore(libraryHash: Ambrosia.libraryHash(for: url),
                                                     collectionNames: names) else { return nil }
        #if DEBUG
        if !restored.dropped.isEmpty {
            AmbrosiaLog.debug("[LibrarySession] Dropped from restored view: \(restored.dropped.joined(separator: ", "))")
        }
        #endif
        return restored.state
    }

    /// Error from the last open attempt, shown in the UI if non-nil.
    private(set) var lastError: String?

    /// §6.2: pulls `CalibreLibrary.lastSearchError` (set on a `bookCount` query
    /// failure) into `lastError` so it's observable in the UI. Cross-actor by
    /// necessity: `CalibreLibrary` is a separate actor and cannot mutate this
    /// `@MainActor` property directly, so the caller (a search/count call site)
    /// awaits this after the count call rather than `CalibreLibrary` reaching
    /// out on its own. Search errors live in `lastSearchError`, separate from
    /// the library-open `lastError`, so neither overwrites the other.
    func refreshLastSearchError() async {
        guard let library else { return }
        lastSearchError = await library.lastSearchError
    }

    /// Latest search/count failure reported by `CalibreLibrary`, nil after a
    /// successful query. Kept apart from `lastError` (library open).
    var lastSearchError: String?

    var extractionTask: Task<Void, Never>?
    private var backgroundTasks: [UUID: Task<Void, Never>] = [:]
    var resolvedFulltextCache = LRUCache<String, [Int]>(limit: 12)
    let failedFulltextKeysLimit = 64

    func trackBackgroundTask(_ task: Task<Void, Never>) {
        let id = UUID()
        backgroundTasks[id] = task
        Task { @MainActor [weak self] in
            _ = await task.value
            self?.backgroundTasks.removeValue(forKey: id)
        }
    }

    func cancelBackgroundTasks() {
        extractionTask?.cancel()
        extractionTask = nil
        for task in backgroundTasks.values {
            task.cancel()
        }
        backgroundTasks.removeAll()
    }

    func closeAndDrain() async {
        let tasks = [extractionTask].compactMap { $0 } + Array(backgroundTasks.values)
        close()
        for task in tasks {
            _ = await task.value
        }
    }

    /// Message from the most recent failed `fulltext:` search, nil after a success, a
    /// cancellation, or a library open/close. Failures are never cached (D13).
    var lastFulltextError: String?

    /// Phrase cache key to failure message. A failed phrase is not searched again
    /// until `retryFulltext(for:)`, an open/close, or an index-stamp change, so the
    /// UI cannot loop on a failing search. Never cleared by a page load.
    var failedFulltextKeys: [String: String] = [:]

    static let noFulltextIndexMessage = "This library has no full-text index."

    /// Index state (file identity plus `PRAGMA data_version`) the cached results were read
    /// from. A different stamp on a later search clears the cache (D13, D19).
    @ObservationIgnored var fulltextIndexStamp: FTSIndexStamp?

    /// Test seam: when set, replaces `ftsLibrary` as the full-text backend.
    var fulltextSearcherOverride: (any FulltextSearching)?
    /// Tracks whether `full-text-search.db` exists on disk so UI surfaces can show
    /// FTS controls without eagerly opening the multi-GB SQLite file at launch.
    var hasFulltextIndexOnDisk: Bool = false
    var fulltextSearcher: (any FulltextSearching)? { fulltextSearcherOverride ?? ftsLibrary }
    var hasFulltextIndex: Bool { fulltextSearcher != nil || hasFulltextIndexOnDisk }

    /// Whether this library has an active local semantic vector database.
    var hasSemanticIndex: Bool {
        guard let path = activePath else { return false }
        let binPath = URL(fileURLWithPath: path).appendingPathComponent("semantic_vectors.bin").path
        return FileManager.default.fileExists(atPath: binPath)
    }

    /// Whether this library has an active or on-disk semantic passage database.
    var hasPassageIndex: Bool {
        if passageDB != nil { return true }
        guard let url = activeURL else { return false }
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("ambrosia_semantic_passages.db").path)
    }

    // §7: True LRU cache for FilterResult (limit 8).
    var filterResultCache = LRUCache<FilterResultCacheKey, FilterResult>(limit: 8)
    /// Global per-rule tag match sets shared across `matchingIDs` calls (plan PR J).
    /// Cleared together with `filterResultCache`. Only unrestricted sets are stored.
    let ruleMatchCache = RuleMatchCache()
    /// Mirrors `AmbrosiaMetaDB.bookTagsRevision`, bumped after every successful
    /// AO3 extraction flush (the only writer of `book_tags`). Part of the filter
    /// result key. Evaluations capture it before they start and store under that
    /// captured value, so a result computed from pre-flush data can never be
    /// filed under the post-flush revision.
    var bookTagsRevision: Int = 0

    /// Changes that affect which works are visible in the current result set.
    var visibilityVersion: Int = 0
    /// Library-scoped whole-library facet caches for AO3FilterFacetController (F-08).
    var wholeLibraryFacetCache: [AO3FacetField: (version: Int, seedIdentity: String, bookTagsRevision: Int, entries: [(name: String, count: Int)])] = [:]
    var wholeLibraryRatingCache: (version: Int, seedIdentity: String, bookTagsRevision: Int, entries: [(name: String, count: Int)])?
    /// Live collection membership state. Display controllers pin this version
    /// when a query is applied.
    var collectionVersion: Int = 0
    /// Invalidates membership reads that began before an optimistic update or
    /// its persistence completed. This is separate from query cache versions.
    var collectionSnapshotRevision: Int = 0

    // §7: Insertion-order tracker for correct LRU eviction of the fulltext cache.
    // The old implementation used .keys.first which picks an arbitrary hash bucket.

    // startAO3Extraction() and seedCalibreSeriesCache() each independently used
    // to call syncSeriesOrMergedCollection() on completion. Since open() and
    // reextractAO3Metadata() kick both off concurrently, that meant the
    // "Series or Merged" membership sync — and the reload/scroll-reset it
    // triggers in LibraryRootView/EmailLibraryViewController via
    // .seriesOrMergedCollectionDidChange — ran twice per library open. These
    // two properties coordinate so only the last of a batch of expected
    // completions actually performs the sync.
    @ObservationIgnored var seriesSyncCoordinator = SeriesSyncCoordinator()

    /// Call once, on MainActor, before kicking off `count` background tasks
    /// that will each eventually want `syncSeriesOrMergedCollection()` to run.
    /// Returns a generation token to pass to `completeCoordinatedSeriesSync`.
    func beginCoordinatedSeriesSync(awaiting count: Int) -> Int {
        seriesSyncCoordinator.begin(awaiting: count)
    }

    /// Call from each of the `count` tasks on completion. Only the call that
    /// brings the pending count to zero actually runs the sync. A generation
    /// mismatch means a newer open()/reextractAO3Metadata() superseded this
    /// batch — in that case this completion is stale and does nothing.
    func completeCoordinatedSeriesSync(generation: Int) async {
        guard seriesSyncCoordinator.complete(generation: generation) else { return }
        await syncSeriesOrMergedCollection()
        try? await metaDB?.collectUnreferencedSeries()
    }

    // MARK: - External change detection

    /// Fingerprint this session last saw. Set by the open-time series seed (which
    /// computes it anyway) or, failing that, adopted silently by the first
    /// check. Compared on app activation to pick up Calibre edits.
    @ObservationIgnored var knownFingerprint: LibraryFingerprint?
    @ObservationIgnored var isCheckingLibrary = false
    @ObservationIgnored var lastLibraryCheckAt: Date?
    @ObservationIgnored let activationObserverBag = AppKitObserverBag()
    /// Rapid focus toggles inside this window do not repeat the aggregate query.
    static let libraryCheckMinimumInterval: TimeInterval = 2

    deinit {
        if let token = cacheRegistryToken {
            Task { @MainActor in
                CacheRegistry.shared.unregister(token)
            }
        }
    }

    // MARK: - Opening / closing

    /// Synchronously marks `isOpening` before `showWindow(nil)` when a saved library
    /// path will be reopened on launch, preventing a flash of the empty library screen.
    func prepareReopenIfNeeded() {
        guard library == nil,
              let path = LibraryRegistry.shared.activePath,
              !path.isEmpty else { return }
        isOpening = true
    }

    /// Open a Calibre library at the given URL.
    func open(url: URL) async {
        let openSignpost = LaunchSignposts.begin("LibrarySession.open")
        openGeneration &+= 1
        let myOpenGeneration = openGeneration
        isOpening = true
        defer {
            if openGeneration == myOpenGeneration {
                isOpening = false
            }
            LaunchSignposts.end("LibrarySession.open", openSignpost)
        }
        if let prevPath = activePath, prevPath != url.path {
            if let onBeforeLibrarySwitch {
                onBeforeLibrarySwitch()
            } else {
                ReaderWindowController.closeAllWindows()
                LibraryRouter.shared.libraryWindowController?.libraryViewController?.activeEmailVC?.clearSelectionForLibrarySwitch()
            }
            await CollectionAssignment.flushAndResetAndWait(for: self)
            SearchActivityLog.shared.resetDeduplicationState()
            cancelBackgroundTasks()
            await detachFTSLibrary()
            await detachPassageDB()
            guard openGeneration == myOpenGeneration else { return }
        }
        lastError = nil
        isVolumeDisconnected = false
        disconnectedVolumeName = nil
        isLibraryMissing = false
        missingLibraryName = nil
        // Must flip before `library` is assigned below: `isOpen` becoming true is
        // what makes the list schedule its first load, and that load has to see
        // `snapshotsReady == false` and wait.
        snapshotsReady = false
        restoredLastView = nil
        knownFingerprint = nil
        lastLibraryCheckAt = nil
        libraryContentRevision &+= 1
        lastVisibilityRecomputeSignature = nil
        installActivationObserverIfNeeded()
        do {
            let (newLibrary, newMetaDB) = try await Task.detached(priority: .userInitiated) {
                let cal = try CalibreLibrary(root: url)
                let meta = try AmbrosiaMetaDB(libraryURL: url)
                return (cal, meta)
            }.value
            guard openGeneration == myOpenGeneration else { return }
            await newMetaDB.setMutationHandler { mutation in
                switch mutation {
                case .annotationsDidChange:
                    NotificationCenter.default.post(name: .annotationsDidChange, object: nil)
                case .readingGoalDidChange:
                    NotificationCenter.default.post(name: .readingGoalDidChange, object: nil)
                }
            }
            library    = newLibrary
            metaDB = newMetaDB
            collectionStore = CollectionStore(db: newMetaDB)
            activePath = url.path
            totalCount = await newLibrary.bookCount()
            guard openGeneration == myOpenGeneration else { return }
            cancelBackgroundTasks()
            await detachFTSLibrary()
            await detachPassageDB()
            guard openGeneration == myOpenGeneration else { return }
            ftsLibrary = nil
            hasFulltextIndexOnDisk = FileManager.default.fileExists(
                atPath: url.appendingPathComponent("full-text-search.db").path
            )
            passageDB = nil
            semanticEngine = nil
            registerCachePressureHandlerIfNeeded()
            resolvedFulltextCache.removeAll()
            fulltextIndexStamp = nil
            lastFulltextError = nil
            failedFulltextKeys.removeAll()
            lastSearchError = nil
            filterResultCache.removeAll()                    // §7
            ruleMatchCache.removeAll()
            wholeLibraryFacetCache.removeAll()
            wholeLibraryRatingCache = nil
            bookTagsRevision = 0
            visibilityVersion = 0
            collectionVersion = 0
            explicitLikedIDs = []
            effectiveLikedIDs = []
            likedSeriesFlags = [:]
            cachedSkippedIDs = []
            cachedSeriesOrMergedIDs = []
            cachedAO3PublisherIDs = []
            explicitReadLaterIDs = []
            effectiveReadLaterIDs = []
            readLaterSeriesFlags = [:]
            cachedAnthologyIDs = []
            cachedDuplicateLoserIDs = []
            cachedBlockedIDs = []
            cachedBlockedProtectedCount = 0
            cachedVisibilityRules = []
            cachedHealthSummary = nil
            isHealthSummaryOutdated = false
            collectionMembershipByName = [:]
            LibraryRegistry.shared.register(url)
            LibraryIndexManager.shared.record(url: url)
            // Background scans (tag seed import, extraction, series seed) start
            // after hydration below so they cannot queue ahead of the work the
            // first page is waiting for on the `AmbrosiaMetaDB` / `CalibreLibrary` actors.
            // Reset search deduplication state and remove any retired search_activity.json sidecar.
            SearchActivityLog.shared.resetDeduplicationState()
            if let dir = try? AmbrosiaMetaDB.databaseDirectory(for: Ambrosia.libraryHash(for: url)) {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent("search_activity.json"))
            }
            // Re-point the per-library feed prefs (excluded collections, daily
            // story toggle) at this library before anything reads them.
            ReaderPreferences.shared.reloadFeedPrefs(forLibraryHash: Ambrosia.libraryHash(for: url))
            if let server = feedServer, let cs = collectionStore {
                // Server object already exists (survived a library switch,
                // not a relaunch) — just repoint it at the new library.
                Task { await server.updateLibrary(newLibrary, metaDB: newMetaDB, collectionStore: cs) }
            } else {
                // No server running yet this session — if one was running for
                // *this* library when the app last quit, and the user opted
                // into auto-restart, bring it back now.
                autoRestartFeedServerIfNeeded(path: url.path)
            }
            await hydrateSnapshots(library: newLibrary, metaDB: newMetaDB)
            // A newer open() or a close() superseded this one while hydrating.
            guard openGeneration == myOpenGeneration, library === newLibrary else { return }
            // Read before the ready flip so the list sees it with the real sets.
            restoredLastView = await loadLastView(url: url)
            guard openGeneration == myOpenGeneration, library === newLibrary else { return }
            snapshotsReady = true
            NotificationCenter.default.post(name: .librarySnapshotsDidBecomeReady, object: nil)
            startBackgroundWork()
            #if DEBUG
            AmbrosiaLog.debug("[LibrarySession] Opened \(url.lastPathComponent) — \(totalCount) books")
            #endif
        } catch {
            // The previous library (if any) is still the live one; do not leave it
            // permanently gated because `open` cleared the flag on entry.
            snapshotsReady = library != nil
            lastError = "Could not open library: \(error.localizedDescription)"
            #if DEBUG
            AmbrosiaLog.debug("[LibrarySession] Open failed: \(error)")
            #endif
        }
    }

    /// Bulk-refreshes `CalibreLibrary`'s AO3 word-count/date/crossover caches
    /// from `AmbrosiaMetaDB`. Called on open and after AO3 extraction
    /// completes. `AmbrosiaMetaDB` remains the sole owner of reads against
    /// ambrosia_meta.db (Invariant 10); `CalibreLibrary` only ever sees the
    /// results pushed in here.
    func refreshAO3MetaCaches() {
        guard let library, let metaDB else { return }
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.loadAO3MetaCaches(library: library, metaDB: metaDB)
            guard !Task.isCancelled, self.library === library else { return }
            // `duplicateLoserIDCache` was just recomputed inside the actor from
            // the freshly-fetched work IDs/dates, so mirror it into
            // `cachedDuplicateLoserIDs` now rather than waiting for the next
            // unrelated `refreshCollectionSnapshots()` call (e.g. after a
            // like/skip toggle) to happen to pick it up.
            await self.refreshCollectionSnapshots()
        }
        trackBackgroundTask(task)
    }

    /// Bulk-loads the five AO3 maps from `AmbrosiaMetaDB` and pushes them into
    /// `CalibreLibrary`, which also recomputes its duplicate-loser set from
    /// them. Split out of `refreshAO3MetaCaches` so `open` can await it
    /// before the first list load.
    func loadAO3MetaCaches(library: CalibreLibrary, metaDB: AmbrosiaMetaDB) async {
        let bulkSignpost = LaunchSignposts.begin("refreshAO3MetaCaches.bulkLoads")
        let snapshot = await metaDB.allAO3MetaCacheSnapshot()
        LaunchSignposts.end("refreshAO3MetaCaches.bulkLoads", bulkSignpost)
        guard self.library === library else { return }
        let pushSignpost = LaunchSignposts.begin("refreshAO3MetaCaches.pushToLibrary")
        self.hasKudosData = !snapshot.kudos.isEmpty
        await library.updateAO3MetaCaches(
            wordCounts: snapshot.wordCounts,
            kudos: snapshot.kudos,
            dates: snapshot.dates,
            crossoverIDs: snapshot.crossoverIDs,
            workIDs: snapshot.workIDs
        )
        LaunchSignposts.end("refreshAO3MetaCaches.pushToLibrary", pushSignpost)
    }

    /// Loads everything the first page needs to be correct: the AO3 bulk caches
    /// (which feed the duplicate-loser set) and then the persisted membership
    /// sets. Order matters: `duplicateLoserBookIDs` is derived from the AO3
    /// caches, so the snapshot refresh must come second.
    private func hydrateSnapshots(library: CalibreLibrary, metaDB: AmbrosiaMetaDB) async {
        let hydrateSignpost = LaunchSignposts.begin("hydrateSnapshots")
        defer { LaunchSignposts.end("hydrateSnapshots", hydrateSignpost) }
        await loadAO3MetaCaches(library: library, metaDB: metaDB)
        guard self.library === library else { return }
        await refreshCollectionSnapshots()
    }

    /// Starts the per-launch scans. Only the series seed gates the first
    /// Series or Merged sync; extraction follows it and re-syncs only if it
    /// wrote data that can change membership (see `startAO3Extraction`).
    private func startBackgroundWork() {
        importAO3TagSeeds()
        let seriesSyncGen = beginCoordinatedSeriesSync(awaiting: 1)
        startAO3Extraction(seriesSyncGeneration: seriesSyncGen, followsSeedSync: true)
        seedCalibreSeriesCache(seriesSyncGeneration: seriesSyncGen)
        let pruneTask = Task(priority: .utility) { [weak metaDB] in
            guard !Task.isCancelled else { return }
            try? await metaDB?.pruneErrorLog(keeping: AmbrosiaMetaDB.errorLogRetention)
            guard !Task.isCancelled else { return }
            try? await metaDB?.pruneResolvedDiagnostics()
        }
        trackBackgroundTask(pruneTask)
    }

    private var isWarmingSuggestions = false
    private var warmSuggestionsToken = UUID()

    /// Lazily builds suggestion snapshots only when autocomplete/search is first used.
    func ensureSuggestionSnapshotsLoaded() {
        guard let library, library.suggestionStore.tagSnapshot == nil, !isWarmingSuggestions else { return }
        warmSuggestionSnapshots()
    }

    /// Builds fast in-memory suggestion snapshots for tags, authors, and series off-actor.
    func warmSuggestionSnapshots() {
        guard let library, let metaDB else { return }
        let token = UUID()
        warmSuggestionsToken = token
        isWarmingSuggestions = true
        let calibreRoot = library.root
        let generation = library.suggestionStore.currentGeneration
        let task = Task.detached(priority: .utility) { [weak self, weak library, weak metaDB] in
            defer {
                Task { @MainActor [weak self] in
                    guard let self, self.warmSuggestionsToken == token else { return }
                    self.isWarmingSuggestions = false
                }
            }
            guard let library, let metaDB, !Task.isCancelled else { return }
            let tagTypes = await metaDB.allTagTypes()
            guard !Task.isCancelled, library.suggestionStore.currentGeneration == generation else { return }
            do {
                let snapshots = try SuggestionSnapshotBuilder.buildSnapshots(
                    calibreRoot: calibreRoot,
                    tagTypes: tagTypes
                )
                library.suggestionStore.publish(
                    tags: snapshots.tags,
                    authors: snapshots.authors,
                    series: snapshots.series,
                    generation: generation
                )
            } catch {
                #if DEBUG
                AmbrosiaLog.debug("[LibrarySession] Failed to build suggestion snapshots: \(error)")
                #endif
            }
        }
        trackBackgroundTask(task)
    }

    func close() {
        openGeneration &+= 1
        CollectionAssignment.flushAndReset(for: self)
        snapshotsReady = false
        restoredLastView = nil
        knownFingerprint = nil
        lastLibraryCheckAt = nil
        libraryContentRevision &+= 1
        lastVisibilityRecomputeSignature = nil
        cancelBackgroundTasks()
        extractionProgress.isRunning = false
        extractionProgress.completed = 0
        extractionProgress.total = 0
        isVolumeDisconnected = false
        disconnectedVolumeName = nil
        isLibraryMissing = false
        missingLibraryName = nil
        let oldFTS = ftsLibrary
        let oldPassage = passageDB
        oldFTS?.control.swap(handle: nil)
        library    = nil
        ftsLibrary = nil
        hasFulltextIndexOnDisk = false
        passageDB  = nil
        if oldFTS != nil || oldPassage != nil {
            Task {
                await oldFTS?.close()
                await oldPassage?.close()
            }
        }
        semanticEngine = nil
        metaDB = nil
        collectionStore = nil
        totalCount = 0
        hasKudosData = false
        SearchActivityLog.shared.resetDeduplicationState()
        activePath = nil
        ReaderPreferences.shared.reloadFeedPrefs(forLibraryHash: nil)
        clearInMemoryCachesForTeardown()
        stopFeedServer()                                     // §4
        NotificationCenter.default.post(name: .libraryDidClose, object: nil)
    }

    /// Cancels the AO3 extraction task without the rest of close()'s teardown
    /// (library/metaDB/caches). Task cancellation is a cheap, synchronous flag
    /// set — safe to call from applicationWillTerminate, unlike close() as a
    /// whole. Does not flush pendingSuccess/pendingFailure/pendingIndexed; any
    /// work not yet flushed to the DB is simply re-attempted on next launch,
    /// since `missing` in startAO3Extraction is always recomputed from what's
    /// actually stored.
    func cancelExtractionTaskIfRunning() {
        extractionTask?.cancel()
    }

    @ObservationIgnored nonisolated(unsafe) var cacheRegistryToken: UUID?
    @ObservationIgnored var ao3RehydrateTask: Task<Void, Never>?

    // MARK: - Feed server lifecycle (delegated to FeedServerLifecycleController)

    func startFeedServer(port: UInt16 = 8765) {
        feedServerController.start(
            library: library,
            metaDB: metaDB,
            collectionStore: collectionStore,
            activePath: activePath,
            port: port
        )
    }

    @discardableResult
    func startFeedServerAndWaitUntilListening(port: UInt16 = 8765, timeout: TimeInterval = 5) async -> Bool {
        await feedServerController.startAndWaitUntilListening(
            library: library,
            metaDB: metaDB,
            collectionStore: collectionStore,
            activePath: activePath,
            port: port,
            timeout: timeout
        )
    }

    func stopFeedServer() {
        feedServerController.stop(activePath: activePath)
    }

    func autoRestartFeedServerIfNeeded(path: String) {
        feedServerController.autoRestartIfNeeded(
            path: path,
            library: library,
            metaDB: metaDB,
            collectionStore: collectionStore
        )
    }

    // MARK: - Re-open saved library on launch

    func reopenIfNeeded() async {
        guard library == nil,
              let path = LibraryRegistry.shared.activePath,
              !path.isEmpty else {
            isOpening = false
            return
        }
        isOpening = true
        let url = URL(fileURLWithPath: path)
        if LibraryRegistry.shared.isValid(path) {
            await open(url: url)
            return
        }

        // Try resolving via persistent URL bookmark in index.json
        let entries = LibraryIndexManager.shared.entries()
        if let entry = entries.first(where: { $0.lastKnownPath == path || $0.hash == Ambrosia.libraryHash(for: url) }),
           let resolved = LibraryIndexManager.shared.resolveURL(for: entry) {
            LibraryRegistry.shared.register(resolved)
            await open(url: resolved)
            return
        }

        // Path is not valid; check if on a disconnected volume
        let comps = path.components(separatedBy: "/")
        if comps.count > 2 && comps[1] == "Volumes" {
            let volName = comps[2]
            let volURL = URL(fileURLWithPath: "/Volumes/\(volName)")
            if !FileManager.default.fileExists(atPath: volURL.path) {
                isOpening = false
                isVolumeDisconnected = true
                disconnectedVolumeName = volName
                return
            }
        }

        isOpening = false
        isLibraryMissing = true
        missingLibraryName = url.lastPathComponent
    }

    #if DEBUG
    func setActivePathForTesting(_ path: String?) {
        activePath = path
    }
    #endif

}
