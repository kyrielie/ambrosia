// swiftlint:disable file_length type_body_length
import AppKit
import Foundation
import Observation
import os
import SwiftSoup
import ZIPFoundation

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

    private nonisolated static let logger = Logger(subsystem: "com.kyrielie.ambrosia", category: "LibrarySession")

    /// Optional UI hook invoked before switching to a different library path.
    @ObservationIgnored var onBeforeLibrarySwitch: (@MainActor () -> Void)?

    /// The open library connection. Nil until the user picks a folder.
    private(set) var library: CalibreLibrary?

    /// True while a library open or startup reopen is in flight, preventing
    /// the UI from flashing the empty "No Library Open" state.
    private(set) var isOpening: Bool = false
    @ObservationIgnored private var openGeneration: UInt64 = 0

    /// State flags for removable volume disconnects and relocated libraries
    private(set) var isVolumeDisconnected: Bool = false
    private(set) var disconnectedVolumeName: String?
    private(set) var isLibraryMissing: Bool = false
    private(set) var missingLibraryName: String?

    /// Optional full-text-search connection. Nil if full-text-search.db doesn't exist.
    private(set) var ftsLibrary: CalibreFTSLibrary?

    /// Optional semantic passage search database connection. Nil if ambrosia_semantic_passages.db doesn't exist.
    private(set) var passageDB: PassageDatabase?

    /// On-device semantic search engine using Apple NaturalLanguage embeddings and SIMD.
    private(set) var semanticEngine: SemanticSearchEngine?

    /// Per-library app-owned SQLite database for collections and annotations.
    private(set) var metaDB: AmbrosiaMetaDB?

    let extractionProgress = ExtractionProgress()

    /// Typed collection operations for the active library.
    private(set) var collectionStore: CollectionStore?

    // §4: Local RSS feed server. nil when disabled in Preferences (off by default).
    private(set) var feedServer: LocalFeedServer?

    /// Cached total book count from metadata.db. Refreshed on library open
    /// and on search input (debounced). Never recomputed on page turns.
    private(set) var totalCount: Int = 0

    /// Whether this library has kudos data (via custom column or AO3 metadata cache).
    private(set) var hasKudosData: Bool = false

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
    private(set) var activePath: String?

    var activeURL: URL? {
        activePath.map { URL(fileURLWithPath: $0) }
    }

    /// Name-keyed collection membership, mirroring what each view used to
    /// build itself from `collectionStore.collections()` +
    /// `membershipByCollectionID()`. Populated by `refreshCollectionSnapshots()`.
    var collectionMembershipByName: [String: Set<Int>] = [:]

    /// Captures the collection membership inputs used to evaluate the visible
    /// result snapshot. System Like collections are sourced from the session
    /// sets so a pending optimistic update is pinned consistently too.
    func pinnableCollectionMembership() -> [String: Set<Int>] {
        var membership = collectionMembershipByName
        membership["Liked"] = effectiveLikedIDs
        membership["Read Later"] = effectiveReadLaterIDs
        return membership
    }

    /// §Phase1: Single source of truth for the six visibility ID sets.
    /// Replaces the two independent per-surface refresh functions previously
    /// duplicated in LibraryRootView (`refreshBookStates()`) and
    /// EmailLibraryViewController (`refreshCollectionSnapshots()`), of which
    /// only the former reliably wrote all six `cachedX` sets back here — the
    /// latter only wrote `cachedAnthologyIDs`. Visibility sets and collection
    /// membership are versioned separately so a Like press does not invalidate
    /// the current result snapshot.
    func refreshCollectionSnapshots() async {
        let snapshotSignpost = LaunchSignposts.begin("refreshCollectionSnapshots")
        defer { LaunchSignposts.end("refreshCollectionSnapshots", snapshotSignpost) }
        let snapshotRevisionAtStart = collectionSnapshotRevision
        let expectedLibrary = library
        guard let collectionStore else { return }
        let collections: [CollectionRow]
        let membershipByID: [String: Set<Int>]
        let currentLiked: Set<Int>
        let currentReadLater: Set<Int>
        let currentExplicitLiked: Set<Int>
        let currentExplicitReadLater: Set<Int>
        var resolvedLikedSeriesFlags: [Int: SeriesCollectionFlag]
        var resolvedReadLaterSeriesFlags: [Int: SeriesCollectionFlag]
        do {
            let bundle = try await collectionStore.snapshotBundle()
            collections = bundle.collections
            membershipByID = bundle.membershipByID
            currentLiked = bundle.likedIDs
            currentReadLater = bundle.readLaterIDs
            currentExplicitLiked = bundle.explicitLikedIDs
            currentExplicitReadLater = bundle.explicitReadLaterIDs
            resolvedLikedSeriesFlags = bundle.likedSeriesFlags
            resolvedReadLaterSeriesFlags = bundle.readLaterSeriesFlags
        } catch {
            // Preserve last known good snapshots on transient SQLite errors instead of blanking UI state.
            #if DEBUG
            print("[LibrarySession] refreshCollectionSnapshots aborted due to DB error: \(error)")
            #endif
            return
        }
        let currentSkipped = membershipByID[SystemCollectionID.skipped] ?? []
        let currentSeriesOrMerged = membershipByID[SystemCollectionID.seriesOrMerged] ?? []
        let currentAO3PublisherIDs = await library?.ao3PublisherBookIDs() ?? []
        let currentAnthologyIDs = await library?.anthologyBookIDs() ?? []
        let currentDuplicateLoserIDs = await library?.duplicateLoserBookIDs() ?? []
        let currentVisibilityRules = (await metaDB?.allVisibilityRules()) ?? []

        guard self.library === expectedLibrary else { return }

        let collectionSnapshotIsCurrent = snapshotRevisionAtStart == collectionSnapshotRevision
        var resolvedLiked = collectionSnapshotIsCurrent ? currentLiked : effectiveLikedIDs
        var resolvedReadLater = collectionSnapshotIsCurrent ? currentReadLater : effectiveReadLaterIDs
        var resolvedExplicitLiked = collectionSnapshotIsCurrent ? currentExplicitLiked : explicitLikedIDs
        var resolvedExplicitReadLater = collectionSnapshotIsCurrent ? currentExplicitReadLater : explicitReadLaterIDs
        let inFlightLikedSeries = CollectionAssignment.inFlightSeriesIDs(collectionID: SystemCollectionID.liked)
        let inFlightReadLaterSeries = CollectionAssignment.inFlightSeriesIDs(collectionID: SystemCollectionID.readLater)
        for seriesID in inFlightLikedSeries { resolvedLikedSeriesFlags[seriesID] = likedSeriesFlags[seriesID] }
        for seriesID in inFlightReadLaterSeries { resolvedReadLaterSeriesFlags[seriesID] = readLaterSeriesFlags[seriesID] }
        if collectionSnapshotIsCurrent {
            for pendingID in CollectionAssignment.inFlightLikedIDs {
                if explicitLikedIDs.contains(pendingID) {
                    resolvedExplicitLiked.insert(pendingID)
                } else {
                    resolvedExplicitLiked.remove(pendingID)
                }
                if effectiveLikedIDs.contains(pendingID) {
                    resolvedLiked.insert(pendingID)
                } else {
                    resolvedLiked.remove(pendingID)
                }
            }
            for pendingID in CollectionAssignment.inFlightReadLaterIDs {
                if explicitReadLaterIDs.contains(pendingID) {
                    resolvedExplicitReadLater.insert(pendingID)
                } else {
                    resolvedExplicitReadLater.remove(pendingID)
                }
                if effectiveReadLaterIDs.contains(pendingID) {
                    resolvedReadLater.insert(pendingID)
                } else {
                    resolvedReadLater.remove(pendingID)
                }
            }
            var resolvedLikedState = (resolvedExplicit: resolvedExplicitLiked, effective: resolvedLiked)
            Self.reconcileOptimisticSeriesMembership(
                seriesIDs: inFlightLikedSeries, flags: resolvedLikedSeriesFlags,
                previousFlags: likedSeriesFlags, explicitIDs: explicitLikedIDs,
                state: &resolvedLikedState
            )
            var resolvedReadLaterState = (resolvedExplicit: resolvedExplicitReadLater, effective: resolvedReadLater)
            Self.reconcileOptimisticSeriesMembership(
                seriesIDs: inFlightReadLaterSeries, flags: resolvedReadLaterSeriesFlags,
                previousFlags: readLaterSeriesFlags, explicitIDs: explicitReadLaterIDs,
                state: &resolvedReadLaterState
            )
            resolvedExplicitLiked = resolvedLikedState.resolvedExplicit
            resolvedLiked = resolvedLikedState.effective
            resolvedExplicitReadLater = resolvedReadLaterState.resolvedExplicit
            resolvedReadLater = resolvedReadLaterState.effective
        }

        let visibilityChanged = cachedSkippedIDs != currentSkipped
            || cachedSeriesOrMergedIDs != currentSeriesOrMerged
            || cachedAO3PublisherIDs != currentAO3PublisherIDs
            || cachedAnthologyIDs != currentAnthologyIDs
            || cachedDuplicateLoserIDs != currentDuplicateLoserIDs
        let newMembershipByName = LibraryQueryHelpers.indexed(collections.map { collection in
            (collection.name, membershipByID[collection.id] ?? [])
        })
        // Custom-collection edits made through a path that forgets to call
        // `bumpCollectionVersion()` are still detected here. The live version
        // moves; the pinned version used by the visible results does not.
        let collectionChanged = explicitLikedIDs != resolvedExplicitLiked
            || explicitReadLaterIDs != resolvedExplicitReadLater
            || effectiveLikedIDs != resolvedLiked
            || effectiveReadLaterIDs != resolvedReadLater
            || likedSeriesFlags != resolvedLikedSeriesFlags
            || readLaterSeriesFlags != resolvedReadLaterSeriesFlags
            || collectionMembershipByName != newMembershipByName

        explicitLikedIDs = resolvedExplicitLiked
        explicitReadLaterIDs = resolvedExplicitReadLater
        effectiveLikedIDs = resolvedLiked
        effectiveReadLaterIDs = resolvedReadLater
        likedSeriesFlags = resolvedLikedSeriesFlags
        readLaterSeriesFlags = resolvedReadLaterSeriesFlags
        cachedSkippedIDs = currentSkipped
        cachedSeriesOrMergedIDs = currentSeriesOrMerged
        cachedAO3PublisherIDs = currentAO3PublisherIDs
        cachedAnthologyIDs = currentAnthologyIDs
        cachedDuplicateLoserIDs = currentDuplicateLoserIDs
        cachedVisibilityRules = currentVisibilityRules

        collectionMembershipByName = newMembershipByName

        let blocklistChanged = await recomputeBlockedIDs(
            explicitProtectedIDs: resolvedExplicitLiked.union(resolvedExplicitReadLater)
        )

        guard self.library === expectedLibrary else { return }

        if visibilityChanged || blocklistChanged { bumpVisibilityVersion() }
        if collectionChanged { bumpCollectionVersion() }
    }

    /// Recomputes `cachedBlockedIDs` and `cachedBlockedProtectedCount` from
    /// `cachedVisibilityRules` and current explicit interactions (D5: uses
    /// `explicitLikedIDs` / `explicitReadLaterIDs` only, never `effective*`).
    private struct VisibilityRecomputeSignature: Equatable {
        let enabledRules: [VisibilityRule]
        let protectedIDs: Set<Int>
        let keepInteracted: Bool
        let visibilityInputsRevision: Int
        let libraryContentRevision: Int
    }

    private struct RawVisibilitySignature: Equatable {
        let enabledRules: [VisibilityRule]
        let visibilityInputsRevision: Int
        let libraryContentRevision: Int
    }

    private struct PersistedRawBlockedCache: Codable {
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

    private static let rawBlockedCacheStateKey = "visibility_raw_blocked_cache_v1"

    private var libraryContentRevision: Int = 0
    private var lastVisibilityRecomputeSignature: VisibilityRecomputeSignature?
    private var lastRawVisibilitySignature: RawVisibilitySignature?
    private var cachedRawBlockedIDs: Set<Int> = []

    @discardableResult
    func recomputeBlockedIDs(explicitProtectedIDs: Set<Int>? = nil) async -> Bool {
        let signpost = LaunchSignposts.begin("recomputeBlockedIDs")
        defer { LaunchSignposts.end("recomputeBlockedIDs", signpost) }
        #if DEBUG
        let startTime = CFAbsoluteTimeGetCurrent()
        #endif

        let expectedLibrary = library
        let protectedIDs = explicitProtectedIDs ?? explicitLikedIDs.union(explicitReadLaterIDs)
        let keepInteracted = ReaderPreferences.shared.keepInteractedWorksVisible
        let rules = cachedVisibilityRules
        let enabledRules = rules.filter(\.enabled)
        let enabledBlockRules = enabledRules.filter { $0.ruleType == .block }
        let metaRevision = await metaDB?.visibilityInputsRevision ?? 0

        guard self.library === expectedLibrary else { return false }

        let signature = VisibilityRecomputeSignature(
            enabledRules: enabledRules,
            protectedIDs: protectedIDs,
            keepInteracted: keepInteracted,
            visibilityInputsRevision: metaRevision,
            libraryContentRevision: libraryContentRevision
        )

        if enabledBlockRules.isEmpty && cachedBlockedIDs.isEmpty {
            lastVisibilityRecomputeSignature = signature
            cachedBlockedProtectedCount = 0
            return false
        }

        if signature == lastVisibilityRecomputeSignature {
            return false
        }

        let rawSignature = RawVisibilitySignature(
            enabledRules: enabledRules,
            visibilityInputsRevision: metaRevision,
            libraryContentRevision: libraryContentRevision
        )

        let newResult: (blockedIDs: Set<Int>, protectedCount: Int)
        if enabledBlockRules.isEmpty || library == nil {
            cachedRawBlockedIDs = []
            lastRawVisibilitySignature = rawSignature
            newResult = ([], 0)
        } else if rawSignature == lastRawVisibilitySignature {
            let protectedMatches = keepInteracted ? cachedRawBlockedIDs.intersection(protectedIDs) : []
            let effectiveBlocked = keepInteracted ? cachedRawBlockedIDs.subtracting(protectedIDs) : cachedRawBlockedIDs
            newResult = (effectiveBlocked, protectedMatches.count)
        } else {
            let fingerprint = await expectedLibrary?.libraryFingerprint()
            let currentSeedIdentity = await metaDB?.libraryState(LibraryStateKey.tagCanonicalSeedIdentity) ?? ""
            let cachedPersistedRaw: Set<Int>? = await {
                guard let fingerprint,
                      let rawJSON = await metaDB?.libraryState(Self.rawBlockedCacheStateKey),
                      let data = rawJSON.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode(PersistedRawBlockedCache.self, from: data),
                      decoded.visibilityInputsRevision == metaRevision,
                      decoded.tagCanonicalSeedIdentity == currentSeedIdentity,
                      decoded.fileModified == fingerprint.fileModified,
                      decoded.fileSize == fingerprint.fileSize,
                      decoded.bookCount == fingerprint.bookCount,
                      decoded.maxBookID == fingerprint.maxBookID,
                      decoded.maxLastModified == fingerprint.maxLastModified,
                      decoded.rules == enabledRules else {
                    return nil
                }
                return Set(decoded.blockedIDs)
            }()

            let rawBlocked: Set<Int>
            if let cachedPersistedRaw {
                rawBlocked = cachedPersistedRaw
            } else {
                let inputs = await visibilityWorkInputs()
                let tagExpansions = await TagExpansionResolver.visibilityTagExpansions(for: rules, metaDB: metaDB)
                rawBlocked = await Task.detached(priority: .userInitiated) {
                    VisibilityRuleEngine.evaluateBlockedIDs(
                        works: inputs,
                        rules: rules,
                        protectedIDs: [],
                        keepInteractedWorksVisible: false,
                        tagExpansions: tagExpansions
                    ).blockedIDs
                }.value

                if let fingerprint, let metaDB = self.metaDB, self.library === expectedLibrary {
                    let payload = PersistedRawBlockedCache(
                        rules: enabledRules,
                        visibilityInputsRevision: metaRevision,
                        tagCanonicalSeedIdentity: currentSeedIdentity,
                        fileModified: fingerprint.fileModified,
                        fileSize: fingerprint.fileSize,
                        bookCount: fingerprint.bookCount,
                        maxBookID: fingerprint.maxBookID,
                        maxLastModified: fingerprint.maxLastModified,
                        blockedIDs: Array(rawBlocked)
                    )
                    if let data = try? JSONEncoder().encode(payload),
                       let text = String(data: data, encoding: .utf8) {
                        try? await metaDB.setLibraryState(Self.rawBlockedCacheStateKey, text)
                    }
                }
            }

            guard self.library === expectedLibrary,
                  self.cachedVisibilityRules == rules,
                  ReaderPreferences.shared.keepInteractedWorksVisible == keepInteracted else {
                return false
            }

            cachedRawBlockedIDs = rawBlocked
            lastRawVisibilitySignature = rawSignature
            let protectedMatches = keepInteracted ? rawBlocked.intersection(protectedIDs) : []
            let effectiveBlocked = keepInteracted ? rawBlocked.subtracting(protectedIDs) : rawBlocked
            newResult = (effectiveBlocked, protectedMatches.count)
        }

        let changed = cachedBlockedIDs != newResult.blockedIDs
        cachedBlockedIDs = newResult.blockedIDs
        cachedBlockedProtectedCount = newResult.protectedCount
        lastVisibilityRecomputeSignature = signature
        #if DEBUG
        let elapsedMS = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
        print(String(format: "[Visibility] recomputeBlockedIDs: %.1f ms (blocked=%d)", elapsedMS, newResult.blockedIDs.count))
        #endif
        return changed
    }

    /// Reloads visibility rules from `AmbrosiaMetaDB`, recomputes `cachedBlockedIDs`,
    /// and bumps `visibilityVersion` if the hidden set changed.
    func visibilityWorkInputs() async -> [VisibilityRuleEngine.WorkInput] {
        guard let expectedLibrary = library else { return [] }
        let bookInputs = await expectedLibrary.allVisibilityBookInputs()
        let metaProjection = await metaDB?.allVisibilityMetadata()
        let ao3ByID = metaProjection?.ao3ByID ?? [:]
        let seriesByID = metaProjection?.seriesByID ?? [:]

        return await Task.detached(priority: .userInitiated) {
            bookInputs.map { book -> VisibilityRuleEngine.WorkInput in
                let ao3 = ao3ByID[book.id]
                var seriesNames = seriesByID[book.id] ?? []
                seriesNames.append(contentsOf: book.series)

                var warnings = ao3?.warnings ?? []
                for tag in book.tags {
                    if case .warning = AO3TagKind.classify(tag) {
                        warnings.append(tag)
                    }
                }

                var allTags = book.tags
                if let ao3 {
                    allTags.append(contentsOf: ao3.fandoms)
                    allTags.append(contentsOf: ao3.relationships)
                    allTags.append(contentsOf: ao3.characters)
                    allTags.append(contentsOf: ao3.additionalTags)
                    allTags.append(contentsOf: ao3.categories)
                }

                var allAuthors = book.authors
                if let ao3Authors = ao3?.authors {
                    for entry in ao3Authors {
                        allAuthors.append(entry.username)
                        if let pseud = entry.pseud {
                            allAuthors.append(pseud)
                        }
                    }
                }

                let rating = ao3?.rating ?? AO3Rating.highest(among: book.tags)?.rawValue
                return VisibilityRuleEngine.WorkInput(
                    calibreID: book.id,
                    tags: Array(Set(allTags)),
                    authors: Array(Set(allAuthors)),
                    seriesNames: Array(Set(seriesNames)),
                    workID: ao3?.workID,
                    rating: rating,
                    warnings: Array(Set(warnings)),
                    title: book.title
                )
            }
        }.value
    }

    func refreshVisibilityRules() async {
        cachedVisibilityRules = (await metaDB?.allVisibilityRules()) ?? []
        if await recomputeBlockedIDs() {
            bumpVisibilityVersion()
        }
    }

    private static func reconcileOptimisticSeriesMembership(
        seriesIDs: Set<Int>,
        flags: [Int: SeriesCollectionFlag],
        previousFlags: [Int: SeriesCollectionFlag],
        explicitIDs: Set<Int>,
        state: inout (resolvedExplicit: Set<Int>, effective: Set<Int>)
    ) {
        let affected = seriesIDs.reduce(into: Set<Int>()) { result, seriesID in
            result.formUnion(flags[seriesID]?.memberIDs ?? [])
            result.formUnion(previousFlags[seriesID]?.memberIDs ?? [])
        }
        for calibreID in affected {
            if explicitIDs.contains(calibreID) {
                state.resolvedExplicit.insert(calibreID)
            } else {
                state.resolvedExplicit.remove(calibreID)
            }
            let covered = flags.values.contains { $0.memberIDs.contains(calibreID) && !$0.exclusions.contains(calibreID) }
            if state.resolvedExplicit.contains(calibreID) || covered {
                state.effective.insert(calibreID)
            } else {
                state.effective.remove(calibreID)
            }
        }
    }

    func seriesLikeState(for series: SeriesGroup, collectionID: String) -> SeriesLikeState {
        let flags = collectionID == SystemCollectionID.readLater ? readLaterSeriesFlags : likedSeriesFlags
        let effective = collectionID == SystemCollectionID.readLater ? effectiveReadLaterIDs : effectiveLikedIDs
        let memberIDs = Set(series.works.map(\.id))
        if let seriesID = series.seriesID, let flag = flags[seriesID] {
            return SeriesPressPlanner.state(flagIsSet: true, exclusions: flag.exclusions,
                                            memberIDs: memberIDs, effectiveIDs: effective)
        }
        return SeriesPressPlanner.state(flagIsSet: false, exclusions: [],
                                        memberIDs: memberIDs, effectiveIDs: effective)
    }

    func recomputeEffectiveFlags(collectionID: String, calibreIDs: Set<Int>) {
        let flags = collectionID == SystemCollectionID.readLater ? readLaterSeriesFlags : likedSeriesFlags
        let explicit = collectionID == SystemCollectionID.readLater ? explicitReadLaterIDs : explicitLikedIDs
        for id in calibreIDs {
            let covered = flags.values.contains { $0.memberIDs.contains(id) && !$0.exclusions.contains(id) }
            let effective = explicit.contains(id) || covered
            if collectionID == SystemCollectionID.readLater {
                if effective { effectiveReadLaterIDs.insert(id) } else { effectiveReadLaterIDs.remove(id) }
            } else {
                if effective { effectiveLikedIDs.insert(id) } else { effectiveLikedIDs.remove(id) }
            }
        }
    }

    /// True while a library is open and ready to query.
    var isOpen: Bool { library != nil }

    /// False from the start of `open` until the persisted membership sets
    /// (Series or Merged, skipped, anthology, publisher, duplicate losers) and
    /// the AO3 bulk caches have been loaded. A list surface that loads before
    /// this is true would page with empty visibility sets and then have to
    /// reload, so `LibraryRootView` and `EmailLibraryViewController` hold their
    /// first `loadPage` until `.librarySnapshotsDidBecomeReady` is posted.
    private(set) var snapshotsReady = false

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
            print("[LibrarySession] Dropped from restored view: \(restored.dropped.joined(separator: ", "))")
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
    private(set) var lastSearchError: String?

    private var extractionTask: Task<Void, Never>?
    private var backgroundTasks: [UUID: Task<Void, Never>] = [:]
    private var resolvedFulltextCache = LRUCache<String, [Int]>(limit: 12)
    private let failedFulltextKeysLimit = 64

    private func trackBackgroundTask(_ task: Task<Void, Never>) {
        let id = UUID()
        backgroundTasks[id] = task
        Task { @MainActor [weak self] in
            _ = await task.value
            self?.backgroundTasks.removeValue(forKey: id)
        }
    }

    private func cancelBackgroundTasks() {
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

    private func recordFailedFulltext(key: String, message: String) {
        if failedFulltextKeys[key] == nil && failedFulltextKeys.count >= failedFulltextKeysLimit,
           let firstKey = failedFulltextKeys.keys.first {
            failedFulltextKeys.removeValue(forKey: firstKey)
        }
        failedFulltextKeys[key] = message
    }

    /// Message from the most recent failed `fulltext:` search, nil after a success, a
    /// cancellation, or a library open/close. Failures are never cached (D13).
    private(set) var lastFulltextError: String?

    /// Phrase cache key to failure message. A failed phrase is not searched again
    /// until `retryFulltext(for:)`, an open/close, or an index-stamp change, so the
    /// UI cannot loop on a failing search. Never cleared by a page load.
    private(set) var failedFulltextKeys: [String: String] = [:]

    static let noFulltextIndexMessage = "This library has no full-text index."

    /// Index state (file identity plus `PRAGMA data_version`) the cached results were read
    /// from. A different stamp on a later search clears the cache (D13, D19).
    @ObservationIgnored private var fulltextIndexStamp: FTSIndexStamp?

    /// Test seam: when set, replaces `ftsLibrary` as the full-text backend.
    var fulltextSearcherOverride: (any FulltextSearching)?
    private var fulltextSearcher: (any FulltextSearching)? { fulltextSearcherOverride ?? ftsLibrary }
    var hasFulltextIndex: Bool { fulltextSearcher != nil }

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

    /// Detaches and closes `ftsLibrary` before deleting or vacuuming `full-text-search.db`.
    func detachFTSLibrary() async {
        let fts = ftsLibrary
        ftsLibrary = nil
        await fts?.close()
    }

    /// Reconnects `ftsLibrary` for the active library.
    func reloadFTSLibrary() {
        guard let url = activeURL else {
            ftsLibrary = nil
            return
        }
        ftsLibrary = CalibreFTSLibrary(libraryURL: url)
    }

    /// Detaches and closes `passageDB` before deleting or vacuuming `ambrosia_semantic_passages.db`.
    func detachPassageDB() async {
        let db = passageDB
        passageDB = nil
        await db?.close()
    }

    /// Re-evaluates presence of `ambrosia_semantic_passages.db` and reconnects `passageDB`.
    func reloadPassageDB() {
        guard let url = activeURL else {
            passageDB = nil
            return
        }
        let passageURL = url.appendingPathComponent("ambrosia_semantic_passages.db")
        if FileManager.default.fileExists(atPath: passageURL.path) {
            passageDB = PassageDatabase(databaseURL: passageURL)
        } else {
            passageDB = nil
        }
    }

    /// Lazily opens `passageDB` when semantic search is enabled and queried.
    func ensurePassageDBLoaded() -> PassageDatabase? {
        if let passageDB { return passageDB }
        reloadPassageDB()
        return passageDB
    }

    /// Lazily creates and loads `semanticEngine` when semantic search is enabled and queried.
    func ensureSemanticEngineLoaded() async -> SemanticSearchEngine? {
        if let semanticEngine { return semanticEngine }
        guard let url = activeURL else { return nil }
        let engine = SemanticSearchEngine(storageURL: url)
        _ = await engine.load(from: url)
        guard activeURL == url else { return nil }
        semanticEngine = engine
        return engine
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
    private(set) var bookTagsRevision: Int = 0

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
    private var collectionSnapshotRevision: Int = 0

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
    @ObservationIgnored private var seriesSyncCoordinator = SeriesSyncCoordinator()

    /// Call once, on MainActor, before kicking off `count` background tasks
    /// that will each eventually want `syncSeriesOrMergedCollection()` to run.
    /// Returns a generation token to pass to `completeCoordinatedSeriesSync`.
    private func beginCoordinatedSeriesSync(awaiting count: Int) -> Int {
        seriesSyncCoordinator.begin(awaiting: count)
    }

    /// Call from each of the `count` tasks on completion. Only the call that
    /// brings the pending count to zero actually runs the sync. A generation
    /// mismatch means a newer open()/reextractAO3Metadata() superseded this
    /// batch — in that case this completion is stale and does nothing.
    private func completeCoordinatedSeriesSync(generation: Int) async {
        guard seriesSyncCoordinator.complete(generation: generation) else { return }
        await syncSeriesOrMergedCollection()
        try? await metaDB?.collectUnreferencedSeries()
    }

    // MARK: - External change detection

    /// Fingerprint this session last saw. Set by the open-time series seed (which
    /// computes it anyway) or, failing that, adopted silently by the first
    /// check. Compared on app activation to pick up Calibre edits.
    @ObservationIgnored private var knownFingerprint: LibraryFingerprint?
    @ObservationIgnored private var isCheckingLibrary = false
    @ObservationIgnored private var lastLibraryCheckAt: Date?
    @ObservationIgnored nonisolated(unsafe) private var activationObserver: NSObjectProtocol?
    /// Rapid focus toggles inside this window do not repeat the aggregate query.
    private static let libraryCheckMinimumInterval: TimeInterval = 2

    deinit {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
        if let token = cacheRegistryToken {
            Task { @MainActor in
                CacheRegistry.shared.unregister(token)
            }
        }
    }

    private func installActivationObserverIfNeeded() {
        guard activationObserver == nil else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.checkForLibraryChanges() }
        }
    }

    /// Called by the series seed with the fingerprint it computed for this
    /// open. Only fills an empty baseline, so it never overwrites a newer value
    /// a check already recorded.
    private func adoptFingerprintIfUnknown(_ fingerprint: LibraryFingerprint, library: CalibreLibrary) {
        guard self.library === library, knownFingerprint == nil else { return }
        knownFingerprint = fingerprint
        updateHealthSummaryOutdatedFlag()
    }

    /// Picks up works added or edited in Calibre while the app runs. Runs on
    /// app activation. Reopens `metadata.db` if the file was replaced, then
    /// recomputes the fingerprint. On a change it drops the query and filter
    /// caches, refreshes the total, re-runs the fingerprint-gated series seed
    /// and extraction scan (the stored markers differ, so both run), and, for a
    /// content change, posts `.libraryContentsDidChange` so the surfaces
    /// revalidate. An unchanged fingerprint does nothing and posts nothing.
    func checkForLibraryChanges(force: Bool = false) async {
        guard snapshotsReady, !isCheckingLibrary, let library, metaDB != nil else { return }
        if !force, let last = lastLibraryCheckAt, Date().timeIntervalSince(last) < Self.libraryCheckMinimumInterval { return }
        isCheckingLibrary = true
        defer { isCheckingLibrary = false }
        let checkSignpost = LaunchSignposts.begin("libraryChange.check")
        let reopened = await library.reopenIfFileReplaced()
        let fingerprint = await library.libraryFingerprint()
        LaunchSignposts.end("libraryChange.check", checkSignpost)
        guard self.library === library, let current = fingerprint else { return }
        lastLibraryCheckAt = Date()
        var change = LibraryChange.classify(known: knownFingerprint, current: current)
        // A replaced file has unknown contents even if the aggregates match.
        if reopened { change = .content }
        knownFingerprint = current
        updateHealthSummaryOutdatedFlag()
        guard change != .none else { return }
        LaunchSignposts.event("libraryChange.detected")
        libraryContentRevision &+= 1

        filterResultCache.removeAll()
        ruleMatchCache.removeAll()
        wholeLibraryFacetCache.removeAll()
        wholeLibraryRatingCache = nil
        resolvedFulltextCache.removeAll()
        failedFulltextKeys.removeAll()
        await library.clearQueryCaches()
        library.suggestionStore.invalidate()
        warmSuggestionSnapshots()
        let newCount = await library.bookCount()
        guard self.library === library else { return }
        totalCount = newCount

        // Both scans compare the new fingerprint with their stored marker and so
        // run. The seed alone gates the Series or Merged sync, as on open.
        let seriesSyncGen = beginCoordinatedSeriesSync(awaiting: 1)
        startAO3Extraction(seriesSyncGeneration: seriesSyncGen, followsSeedSync: true)
        seedCalibreSeriesCache(seriesSyncGeneration: seriesSyncGen)

        if change == .content {
            NotificationCenter.default.post(name: .libraryContentsDidChange, object: nil)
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
                AppDelegate.shared?.libraryWindowController?.libraryViewController?.activeEmailVC?.clearSelectionForLibrarySwitch()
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
            ftsLibrary = CalibreFTSLibrary(libraryURL: url)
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
            print("[LibrarySession] Opened \(url.lastPathComponent) — \(totalCount) books")
            #endif
        } catch {
            // The previous library (if any) is still the live one; do not leave it
            // permanently gated because `open` cleared the flag on entry.
            snapshotsReady = library != nil
            lastError = "Could not open library: \(error.localizedDescription)"
            #if DEBUG
            print("[LibrarySession] Open failed: \(error)")
            #endif
        }
    }

    /// Bulk-refreshes `CalibreLibrary`'s AO3 word-count/date/crossover caches
    /// from `AmbrosiaMetaDB`. Called on open and after AO3 extraction
    /// completes. `AmbrosiaMetaDB` remains the sole owner of reads against
    /// ambrosia_meta.db (Invariant 10); `CalibreLibrary` only ever sees the
    /// results pushed in here.
    private func refreshAO3MetaCaches() {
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
    private func loadAO3MetaCaches(library: CalibreLibrary, metaDB: AmbrosiaMetaDB) async {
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
                print("[LibrarySession] Failed to build suggestion snapshots: \(error)")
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

    // MARK: - FTS resolution

    func cachedFulltextIDs(for phrase: String) -> [Int]? {
        guard let key = FTSQuery.make(phrase)?.cacheKey else { return nil }
        return resolvedFulltextCache.get(key)
    }

    /// Three-state view of a phrase. A phrase `FTSQuery` cannot build is reported as
    /// resolved-empty: it can never match, and `.unknown` would make callers search forever.
    func fulltextState(for phrase: String) -> FulltextState {
        guard let key = FTSQuery.make(phrase)?.cacheKey else { return .resolved([]) }
        if let ids = resolvedFulltextCache.get(key) { return .resolved(ids) }
        if let message = failedFulltextKeys[key] { return .failed(message) }
        return .unknown
    }

    /// Forgets a recorded failure so the next `fulltextState` is `.unknown`.
    func retryFulltext(for phrase: String) {
        guard let key = FTSQuery.make(phrase)?.cacheKey else { return }
        failedFulltextKeys.removeValue(forKey: key)
    }

    /// Resolves a `fulltext:` phrase to Calibre book ids.
    ///
    /// Only a successful search is cached, including a successful empty one. A failure
    /// (busy, syntax, missing file, cancellation) returns `[]` for this call, records
    /// `lastFulltextError` unless it was a cancellation, and caches nothing (D13).
    func resolveFulltextIDs(for phrase: String) async -> [Int] {
        guard let query = FTSQuery.make(phrase) else { return [] }
        if let hit = resolvedFulltextCache.get(query.cacheKey) { return hit }
        if failedFulltextKeys[query.cacheKey] != nil { return [] }
        guard ReaderPreferences.shared.enableFullTextSearch else {
            let disabledMessage = "Full-text search is disabled in Preferences."
            recordFailedFulltext(key: query.cacheKey, message: disabledMessage)
            lastFulltextError = disabledMessage
            return []
        }
        guard let fts = fulltextSearcher else {
            #if DEBUG
            print("[LibrarySession] fulltext search unavailable for phrase=\"\(query.normalized)\"")
            #endif
            recordFailedFulltext(key: query.cacheKey, message: Self.noFulltextIndexMessage)
            lastFulltextError = Self.noFulltextIndexMessage
            return []
        }
        let expectedLibrary = library
        let token = fts.beginSearch()
        do {
            let set = try await withTaskCancellationHandler {
                try await fts.searchBooks(query, token: token)
            } onCancel: {
                fts.cancel(token)
            }
            // Invariant 23: every write below happens only after this check.
            guard !Task.isCancelled, self.library === expectedLibrary else { return [] }
            if let previous = fulltextIndexStamp, previous != set.stamp {
                resolvedFulltextCache.removeAll()
                failedFulltextKeys.removeAll()
            }
            fulltextIndexStamp = set.stamp
            lastFulltextError = nil
            rememberResolvedFulltext(ids: set.bookIDs, key: query.cacheKey)
            return set.bookIDs
        } catch FTSSearchError.cancelled {
            return []
        } catch {
            guard !Task.isCancelled, self.library === expectedLibrary else { return [] }
            lastFulltextError = String(describing: error)
            recordFailedFulltext(key: query.cacheKey, message: String(describing: error))
            #if DEBUG
            print("[LibrarySession] fulltext search failed (not cached) for phrase=\"\(query.normalized)\": \(error)")
            #endif
            return []
        }
    }

    /// Searches the local semantic index for works matching the given natural language query.
    func semanticSearch(query: String, minSimilarity: Double = 0.2, topK: Int = 100) async -> [(id: Int, score: Double)] {
        let isEnabled = ReaderPreferences.shared.enableSemanticSearch
        let expectedLibrary = library
        guard isEnabled, let engine = await ensureSemanticEngineLoaded() else { return [] }
        guard !Task.isCancelled, self.library === expectedLibrary else { return [] }
        let results = await engine.search(query: query, isEnabled: isEnabled, minSimilarity: minSimilarity, topK: topK)
        guard !Task.isCancelled, self.library === expectedLibrary else { return [] }
        return results
    }

    @ObservationIgnored nonisolated(unsafe) private var cacheRegistryToken: UUID?

    private func registerCachePressureHandlerIfNeeded() {
        guard cacheRegistryToken == nil else { return }
        cacheRegistryToken = CacheRegistry.shared.register(name: "LibrarySession") { [weak self] level in
            await self?.trimCaches(level: level)
        }
    }

    func trimCaches(level: CacheRegistry.MemoryPressureLevel) async {
        HTMLStripper.clearCache()
        await feedServer?.trimCaches(level: level)
        await library?.trimCaches(level: level)
        await metaDB?.trimCaches(aggressive: level == .critical)
        await passageDB?.shrinkMemory()
        if level == .critical {
            filterResultCache.removeAll()
            ruleMatchCache.removeAll()
            wholeLibraryFacetCache.removeAll()
            wholeLibraryRatingCache = nil
            resolvedFulltextCache.removeAll()
            await semanticEngine?.unloadInMemoryState()
        } else {
            ruleMatchCache.trim(toFraction: 0.5)
        }
    }

    private func rememberResolvedFulltext(ids: [Int], key: String) {
        resolvedFulltextCache.set(ids, for: key)
    }

    // MARK: - §7: Filter result cache

    /// Look up a cached FilterResult. Returns nil on cache miss.
    /// `visibilitySignature` is `LibraryVisibilityPolicy.signature(...)` for the four
    /// preferences that were applied to the cached ID list.
    func cachedFilterResult(for expression: FilterExpression, visibilitySignature: String,
                            pinnedCollectionVersion: Int? = nil) -> FilterResult? {
        let key = FilterResultCacheKey(expression: expression,
                                       visibilityVersion: visibilityVersion,
                                       pinnedCollectionVersion: pinnedCollectionVersion ?? collectionVersion,
                                       visibilitySignature: visibilitySignature,
                                       bookTagsRevision: bookTagsRevision)
        return filterResultCache.get(key)
    }

    /// Store a FilterResult in the LRU cache.
    /// `bookTagsRevision` is the value captured when the evaluation started; nil
    /// means the current one (for callers that did not span an await).
    func rememberFilterResult(_ result: FilterResult, for expression: FilterExpression,
                              visibilitySignature: String, pinnedCollectionVersion: Int? = nil,
                              bookTagsRevision: Int? = nil) {
        let key = FilterResultCacheKey(expression: expression,
                                       visibilityVersion: visibilityVersion,
                                       pinnedCollectionVersion: pinnedCollectionVersion ?? collectionVersion,
                                       visibilitySignature: visibilitySignature,
                                       bookTagsRevision: bookTagsRevision ?? self.bookTagsRevision)
        filterResultCache.set(result, for: key)
    }

    /// Finds a cached result that `expression` can be narrowed from (plan PR I).
    ///
    /// Tries every eligible split from `IncrementalFilterPlanner`, looks each base
    /// up under the same membership version and visibility signature, and returns
    /// the hit with the fewest IDs (the cheapest candidate set). Only complete
    /// explicit-ID results are ever stored in `filterResultCache`; the
    /// `isSQLBacked` check is a guard, not an expected case.
    func narrowingBase(for expression: FilterExpression,
                       visibilitySignature: String,
                       pinnedCollectionVersion: Int? = nil) -> (base: FilterResult, delta: FilterRule)? {
        var best: (base: FilterResult, delta: FilterRule)?
        for split in IncrementalFilterPlanner.splits(of: expression) {
            let key = FilterResultCacheKey(expression: split.base,
                                           visibilityVersion: visibilityVersion,
                                           pinnedCollectionVersion: pinnedCollectionVersion ?? collectionVersion,
                                           visibilitySignature: visibilitySignature,
                                           bookTagsRevision: bookTagsRevision)
            guard let hit = filterResultCache.get(key), !hit.isSQLBacked else { continue }
            if let current = best, current.base.calibreIDs.count <= hit.calibreIDs.count { continue }
            best = (hit, split.delta)
        }
        return best
    }

    /// Records the `book_tags` revision reported by `AmbrosiaMetaDB` after an extraction
    /// flush. Called from the background extraction task, hence a main-actor method
    /// rather than a direct write to the `private(set)` property.
    func adoptBookTagsRevision(_ revision: Int) {
        if revision != bookTagsRevision {
            bookTagsRevision = revision
            wholeLibraryFacetCache.removeAll()
            wholeLibraryRatingCache = nil
        }
    }

    /// Increment the visibility version, invalidating cached results that depend
    /// on visibility sets (Skipped, Series or Merged, AO3 publisher, anthology,
    /// duplicate losers). Call after: skip toggle, series sync, visibility
    /// preference changes. Liked, Read Later and custom-collection edits bump
    /// `collectionVersion` instead; an AO3 extraction flush advances
    /// `bookTagsRevision`.
    func bumpVisibilityVersion(caller: String = #function) {
        visibilityVersion &+= 1
        LaunchSignposts.membershipBump(
            caller: caller, visibilityVersion: visibilityVersion, collectionVersion: collectionVersion
        )
        NotificationCenter.default.post(name: .visibilityRulesDidChange, object: nil)
    }

    func bumpCollectionVersion(caller: String = #function) {
        collectionVersion &+= 1
        LaunchSignposts.membershipBump(
            caller: caller, visibilityVersion: visibilityVersion, collectionVersion: collectionVersion
        )
        NotificationCenter.default.post(name: .collectionsDidChange, object: nil)
    }

    func noteOptimisticCollectionMutation(caller: String = #function) {
        collectionSnapshotRevision &+= 1
        bumpCollectionVersion(caller: caller)
    }

    func noteCollectionMutationPersisted() {
        collectionSnapshotRevision &+= 1
    }

    // MARK: - §4: Feed server lifecycle
    //
    // Whether the server was running is persisted per-library
    // ("feedServer.enabled.<hash>") so it can be restarted automatically on
    // next launch — but only when the user has opted into
    // ReaderPreferences.feedServerAutoRestart (see `open(url:)`). Off by
    // default: a server that reappears on the LAN without a fresh
    // confirmation each launch would be a quiet posture change.

    private func feedServerEnabledKey(for path: String) -> String {
        "feedServer.enabled.\(libraryHash(for: URL(fileURLWithPath: path)))"
    }

    private func feedServerPortKey(for path: String) -> String {
        "feedServer.port.\(libraryHash(for: URL(fileURLWithPath: path)))"
    }

    private var feedServerDefaults: UserDefaults {
        if AppEnvironment.isRunningTests {
            return UserDefaults(suiteName: "com.kyrielie.ambrosia.tests.feedServer") ?? .standard
        }
        return .standard
    }

    private func persistFeedServerRunning(_ running: Bool, port: UInt16) {
        guard let path = activePath else { return }
        let ud = feedServerDefaults
        ud.set(running, forKey: feedServerEnabledKey(for: path))
        if running { ud.set(Int(port), forKey: feedServerPortKey(for: path)) }
    }

    func startFeedServer(port: UInt16 = 8765) {
        guard let library, let metaDB, let collectionStore else { return }
        if feedServer == nil { feedServer = LocalFeedServer() }
        guard let server = feedServer else { return }
        let config = LocalFeedServer.Config(port: port)
        persistFeedServerRunning(true, port: port)
        Task {
            await server.start(
                library: library,
                metaDB: metaDB,
                collectionStore: collectionStore,
                config: config
            )
        }
    }

    /// Starts the feed server and suspends until it's actually bound and
    /// listening, or `timeout` elapses. Prefer this over `startFeedServer`
    /// wherever the caller needs to reliably read `localNetworkURLSync`
    /// afterward (design-philosophy audit, Finding 4).
    @discardableResult
    func startFeedServerAndWaitUntilListening(port: UInt16 = 8765, timeout: TimeInterval = 5) async -> Bool {
        guard let library, let metaDB, let collectionStore else { return false }
        if feedServer == nil { feedServer = LocalFeedServer() }
        guard let server = feedServer else { return false }
        let config = LocalFeedServer.Config(port: port)
        let didStart = await server.startAndWaitUntilListening(
            library: library,
            metaDB: metaDB,
            collectionStore: collectionStore,
            config: config,
            timeout: timeout
        )
        if didStart { persistFeedServerRunning(true, port: port) }
        return didStart
    }

    func stopFeedServer() {
        let server = feedServer
        feedServer = nil
        persistFeedServerRunning(false, port: 8765)
        Task { await server?.stop() }
    }

    /// If the feed server was running for this library last time and the
    /// user has opted into auto-restart, start it again now. Called from
    /// `open(url:)` after the library/collectionStore are ready.
    private func autoRestartFeedServerIfNeeded(path: String) {
        guard ReaderPreferences.shared.feedServerAutoRestart else { return }
        let ud = feedServerDefaults
        guard ud.object(forKey: feedServerEnabledKey(for: path)) != nil,
              ud.bool(forKey: feedServerEnabledKey(for: path)) else { return }
        let savedPort = ud.object(forKey: feedServerPortKey(for: path)).flatMap { _ in ud.integer(forKey: feedServerPortKey(for: path)) }
        let port = savedPort.flatMap { UInt16(exactly: $0) } ?? 8765
        startFeedServer(port: port)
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

    func handleActiveVolumeDisconnected(volumeURL: URL) {
        guard let path = activePath, URL(fileURLWithPath: path).isInsideVolume(volumeURL) else { return }
        openGeneration &+= 1
        isVolumeDisconnected = true
        disconnectedVolumeName = volumeURL.lastPathComponent
        ReaderWindowController.closeAllWindows()
        CollectionAssignment.flushAndReset(for: self)
        cancelBackgroundTasks()
        let server = feedServer
        feedServer = nil
        Task { await server?.stop() }
        let oldFTS = ftsLibrary
        let oldPassage = passageDB
        oldFTS?.control.swap(handle: nil)
        library = nil
        ftsLibrary = nil
        passageDB = nil
        if oldFTS != nil || oldPassage != nil {
            Task {
                await oldFTS?.close()
                await oldPassage?.close()
            }
        }
        semanticEngine = nil
        collectionStore = nil
        metaDB = nil
        snapshotsReady = false
        clearInMemoryCachesForTeardown()
        NotificationCenter.default.post(name: .libraryVolumeDidDisconnect, object: nil)
    }

    private func clearInMemoryCachesForTeardown() {
        resolvedFulltextCache.removeAll()
        fulltextIndexStamp = nil
        lastFulltextError = nil
        failedFulltextKeys.removeAll()
        lastSearchError = nil
        filterResultCache.removeAll()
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
        explicitReadLaterIDs = []
        effectiveReadLaterIDs = []
        readLaterSeriesFlags = [:]
        cachedAO3PublisherIDs = []
        cachedAnthologyIDs = []
        cachedDuplicateLoserIDs = []
        cachedBlockedIDs = []
        cachedBlockedProtectedCount = 0
        cachedVisibilityRules = []
        collectionMembershipByName = [:]
    }

    func handleVolumeReconnected(libraryURL: URL) async {
        isVolumeDisconnected = false
        disconnectedVolumeName = nil
        isLibraryMissing = false
        missingLibraryName = nil
        await open(url: libraryURL)
        if library != nil {
            NotificationCenter.default.post(name: .libraryVolumeDidReconnect, object: nil)
        }
    }

    func reextractAO3Metadata() {
        guard let metaDB, let expectedLibrary = library else { return }
        extractionTask?.cancel()
        let task = Task {
            guard !Task.isCancelled, self.library === expectedLibrary else { return }
            do {
                try await metaDB.clearAO3Metadata()
                guard !Task.isCancelled, self.library === expectedLibrary else { return }
                await MainActor.run {
                    guard self.library === expectedLibrary else { return }
                    let gen = self.beginCoordinatedSeriesSync(awaiting: 2)
                    self.seedCalibreSeriesCache(seriesSyncGeneration: gen)
                    // The person is watching the progress bar, so run at user-initiated priority.
                    self.startAO3Extraction(forceAll: true, seriesSyncGeneration: gen, priority: .userInitiated)
                }
            } catch {
                #if DEBUG
                print("[LibrarySession] AO3 metadata reset failed: \(error)")
                #endif
            }
        }
        trackBackgroundTask(task)
    }

    /// `followsSeedSync`: true when the series seed owns the first sync for
    /// `seriesSyncGeneration` (library open). Extraction then does not count as a
    /// completion; it runs one extra sync after it finishes only if it wrote
    /// data. False keeps the old behavior where extraction's completion is one
    /// of the awaited completions (re-extract).
    private func startAO3Extraction(forceAll: Bool = false, seriesSyncGeneration: Int? = nil, // swiftlint:disable:this function_body_length
                                    followsSeedSync: Bool = false,
                                    priority: TaskPriority = .utility) {
        extractionTask?.cancel()
        let generation = seriesSyncGeneration ?? beginCoordinatedSeriesSync(awaiting: 1)
        guard let library, let metaDB else {
            Task { await self.extractionFinished(generation: generation, followsSeedSync: followsSeedSync,
                                                 wroteSeriesAffectingData: false) }
            return
        }

        extractionProgress.completed = 0
        extractionProgress.total = 0
        extractionProgress.isRunning = true

        extractionTask = Task(priority: priority) { [weak self, library, metaDB] in
            // Skip the scan when nothing changed since a run that finished with
            // nothing left to extract. `forceAll` (re-extract) always scans.
            let fingerprint = await library.libraryFingerprint()
            if !forceAll, let fingerprint {
                let stored = LibraryFingerprint.decode(await metaDB.libraryState(LibraryStateKey.extractionScanFingerprint))
                if LibraryFingerprint.isUnchanged(stored: stored, current: fingerprint) {
                    LaunchSignposts.event("extraction.scanSkippedUnchanged")
                    await MainActor.run { [weak self] in
                        self?.extractionProgress.total = 0
                        self?.extractionProgress.completed = 0
                        self?.extractionProgress.isRunning = false
                    }
                    await self?.extractionFinished(generation: generation, followsSeedSync: followsSeedSync,
                                                   wroteSeriesAffectingData: false)
                    return
                }
            }
            let scanSignpost = LaunchSignposts.begin("extraction.scan")
            let allIDs: [Int]
            do {
                allIDs = try await library.tryAllBookIDs()
            } catch {
                LaunchSignposts.end("extraction.scan", scanSignpost)
                Self.logger.error("Aborting AO3 extraction scan because allBookIDs failed: \(error.localizedDescription, privacy: .public)")
                await MainActor.run { [weak self] in
                    self?.extractionProgress.isRunning = false
                }
                await self?.extractionFinished(generation: generation, followsSeedSync: followsSeedSync,
                                               wroteSeriesAffectingData: false)
                return
            }
            let existing = (try? await metaDB.existingAO3MetadataIDs()) ?? []
            let attempted = (try? await metaDB.attemptedAO3ExtractionIDs()) ?? []
            // §7.3 (Phase 6): a book that reaches `.indexed` writes to neither
            // ao3_metadata nor ao3_extraction_diagnostics, so without this third
            // exclusion set every non-AO3 book would be fully re-decompressed and
            // re-parsed on every single library open, forever.
            let indexed = (try? await metaDB.existingBookIndexIDs()) ?? []
            let missing = forceAll ? allIDs : allIDs.filter {
                !existing.contains($0) && !attempted.contains($0) && !indexed.contains($0)
            }
            LaunchSignposts.end("extraction.scan", scanSignpost)

            await MainActor.run { [weak self] in
                self?.extractionProgress.total = missing.count
                self?.extractionProgress.completed = 0
                self?.extractionProgress.isRunning = !missing.isEmpty
            }

            guard !missing.isEmpty else {
                if let fingerprint {
                    do {
                        try await metaDB.setLibraryState(LibraryStateKey.extractionScanFingerprint, fingerprint.encoded())
                    } catch {
                        Self.logger.error("Failed to save extraction scan fingerprint: \(error.localizedDescription, privacy: .public)")
                    }
                }
                await self?.extractionFinished(generation: generation, followsSeedSync: followsSeedSync,
                                               wroteSeriesAffectingData: false)
                return
            }

            // Process in batches: parse EPUBs individually (CPU-bound, off-actor),
            // then flush accumulated results to the DB in one transaction per batch.
            // Yielding between batches lets higher-priority actor calls (e.g. filter
            // queries from the UI) cut in without waiting for the full extraction run.
            //
            // Quitting (applicationWillTerminate) does not cancel or flush this task —
            // that's deliberate, since flushing is async and not safe to force
            // synchronously during termination. Instead, batchSize and flushInterval
            // together bound how much already-completed work a quit can discard: at
            // most batchSize books, or flushInterval seconds' worth, whichever comes
            // first. Anything not flushed simply gets re-attempted on next launch,
            // since `missing` above is always recomputed from what's actually in the
            // DB — there is no separate "resume point" to track.
            let batchSize = ExtractionBatchPolicy.batchSize
            let flushInterval = ExtractionBatchPolicy.flushInterval
            var pendingSuccess: [(AO3MetadataRecord, Int)] = []
            var pendingFailure: [AO3ExtractionDiagnostic] = []
            var pendingIndexed: [(BookIndexRecord, Int)] = []
            var lastFlushAt = Date()
            var wroteSeriesAffectingData = false

            func flushPendingBatch(
                success: inout [(AO3MetadataRecord, Int)],
                failure: inout [AO3ExtractionDiagnostic],
                indexed: inout [(BookIndexRecord, Int)]
            ) async -> (wrote: Bool, revision: Int?) {
                guard !success.isEmpty || !failure.isEmpty || !indexed.isEmpty else { return (false, nil) }
                var wrote = false
                var revision: Int?
                do {
                    let wroteBookTags = !success.isEmpty
                    try await metaDB.insertBatch(success, diagnostics: failure, indexed: indexed)
                    if wroteBookTags { wrote = true; revision = await metaDB.bookTagsRevision }
                    success.removeAll(); failure.removeAll(); indexed.removeAll()
                } catch {
                    #if DEBUG
                    print("[LibrarySession] AO3 batch flush failed, will retry next flush: \(error)")
                    #endif
                }
                return (wrote, revision)
            }

            // A single book's parse + extract, factored out so it can run as an
            // independent task in the group below. Identical logic to the former
            // serial loop body — only the fan-out changed, not what each book does.
            enum ExtractionOutcome {
                // A nil `BookIndexRecord` means "keep the stored book_index row" (re-extract of an
                // already indexed book that has no AO3 stated word count).
                case success(AO3MetadataRecord, BookIndexRecord?, Int)
                case indexed(BookIndexRecord?, AO3ExtractionDiagnostic)     // parsed fine, no AO3 preface found
                case failure(AO3ExtractionDiagnostic)
            }

            // Concurrency is capped rather than unbounded: each task holds a parsed
            // EPUB DOM in memory for the duration of its parse, so fanning out to
            // every available core on a large library risks memory pressure rather
            // than a proportional speedup. 8 is a conservative starting cap.
            let concurrency = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))
            // Re-extract only: books that already have a book_index row are not recounted.
            // `clearAO3Metadata()` leaves book_index alone, so their stored word count stays valid.
            let reuseIndexIDs: Set<Int> = forceAll ? indexed : []
            var nextIndex = 0
            var completedCount = 0
            #if DEBUG
            let runStartedAt = Date()
            #endif

            @Sendable
            func extractOneBook(id: Int) async -> ExtractionOutcome {
                var failureReason: String?
                var failureStatus = "skipped"
                var diagnosticEPUB: URL?
                var spineItemsChecked: Int?
                var indexedRecord: BookIndexRecord?
                var bookParsed = false
                // epubURL is an actor-isolated (async) CalibreLibrary call now, and
                // autoreleasepool's closure is synchronous, so resolve it first —
                // the CPU-bound parse/extract work below never touches `library`.
                let urlSignpost = LaunchSignposts.begin("extraction.book.epubURL")
                let epub = await library.epubURL(calibreID: id)
                LaunchSignposts.end("extraction.book.epubURL", urlSignpost)
                let metadata: AO3MetadataRecord?
                if let epub {
                    diagnosticEPUB = epub
                    metadata = autoreleasepool { () -> AO3MetadataRecord? in
                        var parser = EPUBParser(epubURL: epub)
                        var archiveForCount: Archive?
                        var statedWords: Int?
                        // §7.3 (Phase 6): book_index gets a row for every book where parse()
                        // succeeds, AO3 or not. Decided once, on every exit path (AO3 hit, no
                        // preface, thrown error): AO3's stated word count when there is one,
                        // otherwise keep the stored row on re-extract, otherwise count the text.
                        defer {
                            if bookParsed {
                                if let statedWords {
                                    indexedRecord = makeBookIndexRecord(from: parser, wordCount: statedWords)
                                } else if reuseIndexIDs.contains(id) {
                                    indexedRecord = nil
                                } else {
                                    let words = LaunchSignposts.measure("extraction.book.wordCount") {
                                        archiveForCount.flatMap { countWords(in: parser, archive: $0) }
                                    }
                                    indexedRecord = makeBookIndexRecord(from: parser, wordCount: words)
                                }
                            }
                        }
                        do {
                            try LaunchSignposts.measure("extraction.book.parse") { try parser.parse(skipTOC: true) }
                            bookParsed = true
                            // One archive handle for the whole book; spine items are read raw
                            // (no reader sanitising) and each is parsed by SwiftSoup once.
                            let archive = try parser.openArchive()
                            archiveForCount = archive
                            // AO3 EPUBs always place the preface (dl.tags metadata block) in
                            // spine[0]. Try it first as the fast path; scan up to 8 items
                            // for external generators (FicLab, FicHub, FanFicFare) where title,
                            // cover, or TOC items precede the frontmatter summary.
                            var checked = 0
                            var detectedNonAO3Reason: String?
                            for item in parser.spine.prefix(8) {
                                checked += 1
                                let html = try parser.rawXHTML(for: item, archive: archive)
                                guard let doc = try? SwiftSoup.parse(html) else { continue }
                                let outcome = AO3MetadataExtractor.extractDetailed(from: doc)
                                if case .nonAO3Source(let source) = outcome {
                                    detectedNonAO3Reason = "non-AO3 source (\(source))"
                                }
                                if case .ao3(var metadata) = outcome {
                                    AO3MetadataExtractor.applyOPFFallbacks(to: &metadata, parser: parser)
                                    spineItemsChecked = checked
                                    let prefaceIndex = checked - 1

                                    // Byline is the very next spine item in every observed
                                    // case; scan a couple further only in case something
                                    // non-standard sits between preface and chapter 1. Do
                                    // NOT reuse the wide prefix(5) preface scan here — this
                                    // runs on ~70k books, and the covers/TOC pages that
                                    // justify a wide scan before the preface don't exist
                                    // after it (window: 2 preserves the 2-candidate scan).
                                    let bylineAuthors = AO3MetadataExtractor.findBylineAuthors(
                                        spineCount: parser.spine.count,
                                        after: prefaceIndex,
                                        window: 2
                                    ) { candidateIndex in
                                        try? parser.rawXHTML(for: parser.spine[candidateIndex], archive: archive)
                                    }
                                    if !bylineAuthors.isEmpty {
                                        metadata.authors = bylineAuthors
                                    }

                                    // Tier 2: EPUB's own dc:creator — free, already parsed,
                                    // no Calibre dependency. One dc:creator element may hold
                                    // a comma-joined name list (observed AO3 export shape).
                                    if metadata.authors.isEmpty {
                                        let names = parser.opfCreators
                                            .flatMap { $0.components(separatedBy: ", ") }
                                            .map { $0.trimmingCharacters(in: .whitespaces) }
                                            .filter { !$0.isEmpty }
                                        metadata.authors = names.map {
                                            AO3AuthorEntry(username: $0, pseud: nil, profileURL: nil, source: .opfCreator)
                                        }
                                    }
                                    statedWords = metadata.wordCount
                                    return metadata
                                }
                            }
                            spineItemsChecked = checked
                            failureReason = detectedNonAO3Reason ?? "no recognized AO3 preface metadata in first \(checked) spine items"
                            return nil
                        } catch {
                            failureStatus = "failed"
                            failureReason = error.localizedDescription
                            return nil
                        }
                    }
                } else {
                    failureReason = "no EPUB found"
                    metadata = nil
                }
                if var metadata {
                    // Tier 3: Calibre's own author field, last resort. Deliberately
                    // resolved here rather than inside the inner scan above — this is
                    // the one dependency we're trying to phase out (see 3.4), kept as
                    // a single, isolated, easy-to-delete-later call site.
                    if metadata.authors.isEmpty {
                        let calibreAuthors = await library.booksForIDs([id]).first?.authors ?? []
                        metadata.authors = calibreAuthors.map {
                            AO3AuthorEntry(username: $0, pseud: nil, profileURL: nil, source: .calibre)
                        }
                    }
                    // bookParsed is always true here: metadata is only non-nil when parse()
                    // succeeded above. Guarded rather than force-unwrapped per Invariant 12
                    // (overview.md): if that is ever broken by a future refactor, this book is
                    // skipped (logged) instead of crashing the whole extraction batch.
                    guard bookParsed else {
                        #if DEBUG
                        print("extractOneBook: bookParsed unexpectedly false for id \(id) despite non-nil metadata; skipping")
                        #endif
                        return .failure(AO3ExtractionDiagnostic(
                            calibreID: id,
                            status: "failed",
                            reason: "internal inconsistency: book not parsed despite extracted metadata",
                            epubPath: diagnosticEPUB?.path,
                            epubFilename: diagnosticEPUB?.lastPathComponent,
                            spineItemsChecked: spineItemsChecked,
                            attemptedAt: Date.ISO8601FormatStyle().format(Date())
                        ))
                    }
                    return .success(metadata, indexedRecord, id)
                } else {
                    let diagnostic = AO3ExtractionDiagnostic(
                        calibreID: id,
                        status: failureStatus,
                        reason: failureReason ?? "no dl.tags AO3 preface metadata found",
                        epubPath: diagnosticEPUB?.path,
                        epubFilename: diagnosticEPUB?.lastPathComponent,
                        spineItemsChecked: spineItemsChecked,
                        attemptedAt: Date.ISO8601FormatStyle().format(Date())
                    )
                    if bookParsed {
                        return .indexed(indexedRecord, diagnostic)
                    } else {
                        return .failure(diagnostic)
                    }
                }
            }

            await withTaskGroup(of: ExtractionOutcome.self) { group in
                func addNextTask() {
                    guard !Task.isCancelled, nextIndex < missing.count else { return }
                    let id = missing[nextIndex]
                    nextIndex += 1
                    group.addTask { await extractOneBook(id: id) }
                }

                for _ in 0..<concurrency { addNextTask() }

                while let result = await group.next() {
                    switch result {
                    case .success(let metadata, let indexRecord, let id):
                        pendingSuccess.append((metadata, id))
                        if let indexRecord { pendingIndexed.append((indexRecord, id)) }
                    case .indexed(let record, let diagnostic):
                        if let record { pendingIndexed.append((record, diagnostic.calibreID)) }
                        pendingFailure.append(diagnostic)
                    case .failure(let diagnostic):
                        pendingFailure.append(diagnostic)
                        if diagnostic.status == "failed" {
                            try? await metaDB.logError(
                                subsystem: "AO3MetadataExtractor",
                                operation: "extractOneBook",
                                message: "calibreID \(diagnostic.calibreID): \(diagnostic.reason)",
                                calibreID: diagnostic.calibreID
                            )
                        }
                        #if DEBUG
                        print("[LibrarySession] AO3 extraction skipped calibreID=\(diagnostic.calibreID): \(diagnostic.reason)")
                        #endif
                    }
                    completedCount += 1
                    if completedCount % 25 == 0 || completedCount == missing.count {
                        let snapshotCount = completedCount
                        await MainActor.run { [weak self] in
                            self?.extractionProgress.completed = snapshotCount
                        }
                    }
                    // Refill the slot before a possible flush so the group stays at
                    // `concurrency` books in flight while the transaction commits.
                    addNextTask()
                    // Flush and yield every batchSize books, or every flushInterval
                    // seconds if a batch of slow-parsing EPUBs takes longer than that,
                    // so read queries can cut in and a quit mid-run loses little.
                    if ExtractionBatchPolicy.shouldFlush(completedCount: completedCount,
                                                         secondsSinceLastFlush: Date().timeIntervalSince(lastFlushAt),
                                                         batchSize: batchSize, flushInterval: flushInterval) {
                        let flushed = await flushPendingBatch(success: &pendingSuccess, failure: &pendingFailure, indexed: &pendingIndexed)
                        if flushed.wrote { wroteSeriesAffectingData = true }
                        if let rev = flushed.revision { await self?.adoptBookTagsRevision(rev) }
                        lastFlushAt = Date()
                        await Task.yield()
                        #if DEBUG
                        let elapsed = Date().timeIntervalSince(runStartedAt)
                        if elapsed > 0 {
                            print(String(format: "[LibrarySession] extraction %d/%d books, %.1f books/s",
                                         completedCount, missing.count, Double(completedCount) / elapsed))
                        }
                        #endif
                    }
                }
            }
            // Flush any remaining records.
            let finalFlush = await flushPendingBatch(success: &pendingSuccess, failure: &pendingFailure, indexed: &pendingIndexed)
            if finalFlush.wrote { wroteSeriesAffectingData = true }
            if let rev = finalFlush.revision { await self?.adoptBookTagsRevision(rev) }
            lastFlushAt = Date()
            do {
                try await metaDB.pruneResolvedDiagnostics()
            } catch {
                Self.logger.error("Failed to prune resolved extraction diagnostics: \(error.localizedDescription, privacy: .public)")
            }
            // A run that was not cancelled and flushed everything leaves nothing
            // to extract for this fingerprint, so the next launch can skip the
            // scan. A cancelled or partially flushed run is not recorded.
            if let fingerprint, !Task.isCancelled,
               pendingSuccess.isEmpty, pendingFailure.isEmpty, pendingIndexed.isEmpty {
                do {
                    try await metaDB.setLibraryState(LibraryStateKey.extractionScanFingerprint, fingerprint.encoded())
                } catch {
                    Self.logger.error("Failed to save extraction scan fingerprint: \(error.localizedDescription, privacy: .public)")
                }
            }

            await MainActor.run { [weak self] in
                self?.extractionProgress.isRunning = false
            }
            await self?.extractionFinished(generation: generation, followsSeedSync: followsSeedSync,
                                           wroteSeriesAffectingData: wroteSeriesAffectingData)
            self?.refreshAO3MetaCaches()
        }
    }

    /// Extraction's completion hook. Standalone runs (re-extract) count as one of
    /// the awaited completions. A run that follows the series seed never gates the
    /// first sync; it only re-syncs when it actually wrote data, and only if its
    /// batch was not superseded.
    private func extractionFinished(generation: Int, followsSeedSync: Bool,
                                    wroteSeriesAffectingData: Bool) async {
        _ = try? await metaDB?.syncTagCanonicalMapIfNeeded()
        if followsSeedSync {
            guard wroteSeriesAffectingData, seriesSyncCoordinator.isCurrent(generation) else { return }
            await syncSeriesOrMergedCollection()
        } else {
            await completeCoordinatedSeriesSync(generation: generation)
        }
    }

    private func importAO3TagSeeds() {
        guard let metaDB else { return }
        let task = Task.detached(priority: .background) {
            guard !Task.isCancelled else { return }
            let seedSignpost = LaunchSignposts.begin("importAO3TagSeeds")
            defer { LaunchSignposts.end("importAO3TagSeeds", seedSignpost) }
            do {
                let isEnabled = await MainActor.run { AO3TagSeedDatabaseConfig.shared.isEnabled }
                guard isEnabled else { return }
                _ = try await metaDB.syncTagCanonicalMapIfNeeded()
                let counts = try await metaDB.ao3TagSeedCounts()
                #if DEBUG
                print("""
                [LibrarySession] AO3 tag seeds ready: \(counts.canonicalTags) canonical tags, \
                \(counts.synonyms) synonyms, \(counts.hierarchyEdges) hierarchy edges
                """)
                #endif
            } catch {
                #if DEBUG
                print("[LibrarySession] AO3 tag seed import failed: \(error)")
                #endif
            }
        }
        trackBackgroundTask(task)
    }
}

extension LibrarySession {
    private func seedCalibreSeriesCache(seriesSyncGeneration: Int? = nil) {
        let generation = seriesSyncGeneration ?? beginCoordinatedSeriesSync(awaiting: 1)
        guard let library, let metaDB else {
            Task { await self.completeCoordinatedSeriesSync(generation: generation) }
            return
        }
        let task = Task.detached(priority: .background) { [weak self, library, metaDB] in
            guard !Task.isCancelled else { return }
            // Fingerprint first, before any scan: if the library changes while
            // the seed runs, the stored value is older than the library and the
            // next launch re-seeds instead of wrongly skipping.
            let fingerprint = await library.libraryFingerprint()
            if let fingerprint {
                await self?.adoptFingerprintIfUnknown(fingerprint, library: library)
                let stored = LibraryFingerprint.decode(await metaDB.libraryState(LibraryStateKey.seriesSeedFingerprint))
                if LibraryFingerprint.isUnchanged(stored: stored, current: fingerprint) {
                    LaunchSignposts.event("seed.skippedUnchanged")
                    await self?.completeCoordinatedSeriesSync(generation: generation)
                    return
                }
            }
            let rewriteCount = await metaDB.seriesRewriteCount
            var succeeded = true
            // Walk book-id windows instead of one whole-library call. Each
            // `await library...` is a separate actor turn, so page fetches queued
            // behind the seed run between windows rather than after the whole scan.
            let windowSize = 5_000
            let maxID = fingerprint?.maxBookID ?? Int.max
            var lower = 0
            while lower < maxID {
                guard !Task.isCancelled else { return }
                let upper = fingerprint == nil ? nil : lower + windowSize
                let scanSignpost = LaunchSignposts.begin("seed.calibreSeriesEntries")
                let entries = await library.calibreSeriesEntries(bookIDsAfter: lower, through: upper)
                LaunchSignposts.end("seed.calibreSeriesEntries", scanSignpost)
                let insertSignpost = LaunchSignposts.begin("seed.insertCalibreSeriesFallback")
                do {
                    try await metaDB.insertCalibreSeriesFallback(entries)
                } catch {
                    succeeded = false
                    #if DEBUG
                    print("[LibrarySession] Calibre series cache seed failed: \(error)")
                    #endif
                }
                LaunchSignposts.end("seed.insertCalibreSeriesFallback", insertSignpost)
                guard let upper else { break }   // no fingerprint: one unbounded pass
                lower = upper
                await Task.yield()
            }
            // Record completion only for a clean pass over a known fingerprint,
            // and only if no extraction write rewrote series rows meanwhile.
            guard !Task.isCancelled else { return }
            if succeeded, let fingerprint {
                _ = try? await metaDB.markSeriesSeeded(fingerprint, ifRewriteCountIs: rewriteCount)
            }
            await self?.completeCoordinatedSeriesSync(generation: generation)
        }
        trackBackgroundTask(task)
    }

    func syncSeriesOrMergedCollection() async {
        guard let library, let metaDB, let collectionStore else { return }
        let syncSignpost = LaunchSignposts.begin("syncSeriesOrMerged")
        defer { LaunchSignposts.end("syncSeriesOrMerged", syncSignpost) }
        do {
            let neverLeadsIDs = try await metaDB.neverLeadsSeriesIDs()
            // CalibreLibrary is actor-isolated, so these calls serialize
            // automatically with any other in-flight query against it —
            // no MainActor hop needed.
            let anthologyIDs = await library.anthologyBookIDs()
            let totalLibraryBooks = await library.bookCount()
            var ids = neverLeadsIDs
            ids.formUnion(anthologyIDs)
            LibraryFilterDebug.log("syncSeriesOrMerged.compute", [
                "neverLeadsSeriesIDs": neverLeadsIDs.count,
                "anthologyBookIDs": anthologyIDs.count,
                "unionTotal": ids.count,
                "totalLibraryBooks": totalLibraryBooks,
                "fractionOfLibrary": totalLibraryBooks > 0
                    ? String(format: "%.1f%%", Double(ids.count) / Double(totalLibraryBooks) * 100)
                    : "n/a"
            ])
            let readSignpost = LaunchSignposts.begin("syncSeriesOrMerged.readCurrent")
            let currentMembers = Set(try await collectionStore.members(of: SystemCollectionID.seriesOrMerged))
            LaunchSignposts.end("syncSeriesOrMerged.readCurrent", readSignpost)
            let delta = MembershipDelta(current: currentMembers, computed: ids)
            let applySignpost = LaunchSignposts.begin("syncSeriesOrMerged.applyDelta")
            try await collectionStore.applyMemberDelta(
                of: SystemCollectionID.seriesOrMerged,
                adding: delta.toAdd,
                removing: delta.toRemove
            )
            LaunchSignposts.end("syncSeriesOrMerged.applyDelta", applySignpost)
            LibraryFilterDebug.log("syncSeriesOrMerged.persisted", [
                "added": delta.toAdd.count,
                "removed": delta.toRemove.count,
                "unchanged": ids.count - delta.toAdd.count
            ])
            // Nothing changed: the surfaces already loaded with these exact sets
            // (snapshots are hydrated before the first load), so a reload would
            // only repeat work.
            guard !delta.isEmpty else { return }
            await MainActor.run {
                NotificationCenter.default.post(name: .seriesOrMergedCollectionDidChange, object: nil)
            }
        } catch {
            #if DEBUG
            print("[LibrarySession] Series or Merged sync failed: \(error)")
            #endif
        }
    }
}

extension LibrarySession {
    /// Loads the persisted Library Health summary from `AmbrosiaMetaDB` and
    /// compares its stored fingerprint against the live library fingerprint.
    func refreshCachedHealthSummary() async {
        guard let metaDB else {
            cachedHealthSummary = nil
            isHealthSummaryOutdated = false
            return
        }
        let summary = await metaDB.savedLibraryHealthSummary()
        if knownFingerprint == nil, let library {
            if let fp = await library.libraryFingerprint(), self.library === library {
                knownFingerprint = fp
            }
        }
        cachedHealthSummary = summary
        updateHealthSummaryOutdatedFlag()
    }

    /// Updates in-memory cached health summary immediately after a completed scan.
    func applyHealthSummary(_ summary: LibraryHealthSummary, currentFingerprint: LibraryFingerprint?) {
        if let currentFingerprint {
            knownFingerprint = currentFingerprint
        }
        cachedHealthSummary = summary
        updateHealthSummaryOutdatedFlag()
    }

    fileprivate func updateHealthSummaryOutdatedFlag() {
        guard let summary = cachedHealthSummary else {
            isHealthSummaryOutdated = false
            return
        }
        if let known = knownFingerprint {
            isHealthSummaryOutdated = !summary.isUpToDate(for: known)
        } else {
            isHealthSummaryOutdated = false
        }
    }
}

/// §7.3 (Phase 6): builds a `BookIndexRecord` from an already-`parse()`d
/// `EPUBParser`. The OPF fields come from the parse pass; `wordCount` is supplied by
/// the caller (AO3's stated count, a text count from `countWords`, or nil).
private func makeBookIndexRecord(from parser: EPUBParser, wordCount: Int?) -> BookIndexRecord {
    let subject = parser.opfSubjects.isEmpty ? nil : parser.opfSubjects.joined(separator: ", ")
    return BookIndexRecord(
        title: parser.title.isEmpty ? nil : parser.title,
        description: parser.opfDescription,
        wordCount: wordCount,
        pubDate: parser.opfDate,
        publisher: parser.opfPublisher,
        subject: subject,
        indexedAt: Date.ISO8601FormatStyle().format(Date())
    )
}

/// Word count over the spine's markup using one already-open archive (no per-chapter
/// reopen, no regex). Per-item read failures are skipped; nil only if no item was readable.
private func countWords(in parser: EPUBParser, archive: Archive) -> Int? {
    var total = 0
    var anyRead = false
    for item in parser.spine {
        guard let entry = archive[item.href],
              let data = EPUBParser.extract(entry, from: archive) else { continue }
        anyRead = true
        total += EPUBWordCounter.wordCount(inMarkup: data)
    }
    return anyRead ? total : nil
}

/// Resolution state of a `fulltext:` phrase in `LibrarySession`.
enum FulltextState: Equatable {
    case unknown
    case resolved([Int])
    case failed(String)
}
