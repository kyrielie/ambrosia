# Session model

Scope: `LibrarySession`, the top-level `@Observable` singleton that owns the
open library's connections and caches, plus registry/preferences state that
exists before a library is opened. For the caches it maintains during
search/filter, see `caching.md`.

---

### Registry and Preferences

`LibraryRegistry` stores known library paths and the active path in `UserDefaults`; it is available immediately on launch.

`ReaderPreferences` is an `@Observable` singleton backed by `UserDefaults` (migrated from Combine `ObservableObject` in Phase 4). It controls reader typography, themes, layout order, spacing, colors, preferred reader app, library appearance, reader window sizing, and context-menu preferences. CSS template generation is extracted into `ReaderPreferences+CSS.swift`, and preset/bundle JSON export & import are handled via `Codable` snapshot structs in `Ambrosia/Preferences/SettingsSnapshot.swift` (`ReaderPresetSnapshot`, `AppearancePresetSnapshot`, `LibraryVisibilitySnapshot`, `AmbrosiaSettingsBundle`). To protect host machine preferences from test pollution or resets, `ReaderPreferences`, `AO3TagSeedDatabaseConfig`, and `LibraryRegistry` accept an injectable `UserDefaults` instance and automatically route to isolated test suites (e.g. `com.ambrosia.test-reader-preferences`) when `AppEnvironment.isRunningTests` is true.

The Preferences window (Reader, Library, Appearance, Data, RSS, Shortcuts, Docs tabs) is the UI for reader defaults, library appearance and theme palettes, AO3 extraction, RSS options, keyboard shortcuts, and tag seed configuration — i.e. the front end for `ReaderPreferences` plus AO3 tag seed import described in `ao3-metadata-extraction.md`.

---


## Session Model

`LibrarySession` is an `@Observable @MainActor` singleton injected into the SwiftUI environment.

It owns:

- `library: CalibreLibrary?`
- `ftsLibrary: CalibreFTSLibrary?`
- `passageDB: PassageDatabase?`
- `metaDB: AmbrosiaMetaDB?`
- `collectionStore: CollectionStore?`
- `extractionProgress`
- active path, total count, collection membership caches, filter result LRU cache, FTS LRU cache
- `hasPassageIndex` and `reloadPassageDB()` for managing connection state to `ambrosia_semantic_passages.db`
- `hasSemanticIndex` verifying on-disk presence of `semantic_vectors.bin` for active library before enabling semantic suggestions

On library open it:

1. Clears `snapshotsReady` (before `library` is assigned, because `isOpen` turning true is what schedules the list's first load).
2. Opens `metadata.db` read-only.
3. Opens/creates per-library `ambrosia_meta.db`.
4. Opens optional `full-text-search.db` (`CalibreFTSLibrary`, native or `likeFallback` mode; see `calibre-fts.md`) and optional `ambrosia_semantic_passages.db` (`PassageDatabase`, 2GB `mmap_size`, Accelerate SIMD vector scoring).
5. Registers the library path and index record, loads search history, repoints feed prefs and the feed server.
6. **Hydrates snapshots** (`hydrateSnapshots`): bulk-loads the five AO3 maps from `AmbrosiaMetaDB` and pushes them into `CalibreLibrary` (which recomputes the duplicate-loser set from them), then runs `refreshCollectionSnapshots()` to load the persisted Series or Merged, skipped, anthology, publisher, liked and read-later sets. Order matters because duplicate losers derive from the AO3 caches.
7. Sets `snapshotsReady = true` and posts `.librarySnapshotsDidBecomeReady`. `LibraryRootView` and `EmailLibraryViewController` hold their first `loadPage` until then, then seed their local sets from the session and load once.
8. Starts the background work (`startBackgroundWork`): AO3 tag seed import, AO3 extraction, and the Calibre series seed. These start after hydration so they cannot queue ahead of the first page on the `AmbrosiaMetaDB` and `CalibreLibrary` actors.

The Series or Merged sync is gated only by the series seed (`SeriesSyncCoordinator`, `awaiting: 1`). Extraction follows it: if extraction flushed any data it runs one more sync when it finishes, otherwise it never triggers one. Re-extract (`reextractAO3Metadata`) still awaits both seed and extraction. The sync reads the persisted members, computes a `MembershipDelta` against the freshly computed set and writes only the difference (`CollectionStore.applyMemberDelta`). `.seriesOrMergedCollectionDidChange` is posted only when the delta is non-empty, because the surfaces already loaded with the persisted sets. If `open` fails, `snapshotsReady` is restored to whether a previous library is still open.

`fulltext:` resolution: `resolveFulltextIDs(for:)` builds an `FTSQuery`, returns a cached result if there is one, otherwise calls `beginSearch()` on the FTS backend and awaits `searchBooks` inside `withTaskCancellationHandler`, so cancelling the calling task interrupts the running statement. After a `Task.isCancelled` check it compares the result's index stamp with the last one seen (clearing the cache on a change), then stores the ids. Failures and cancellations return `[]` and are never cached; failures set `lastFulltextError`. `fulltextSearcherOverride` is a test seam (`FulltextSearching`). See `caching.md` and `calibre-fts.md`.

Collection membership sets (`explicitLikedIDs`, `effectiveLikedIDs`, `cachedSkippedIDs`, `cachedSeriesOrMergedIDs`, `cachedAO3PublisherIDs`, `explicitReadLaterIDs`, and `effectiveReadLaterIDs`) are cleared on open and on close. Effective Liked and Read Later sets come from `CollectionStore`'s effective membership view when any series flags exist; explicit work rows remain separate. Per-collection series flags and exclusions are loaded into the session for optimistic row and reader updates. `visibilityVersion` tracks visibility-set changes; `collectionVersion` tracks Like, Read Later, and collection assignments. The list pins both the collection version and membership map when applying a query so membership changes update state indicators without moving the current results. See `caching.md` for the cache-key contract.

---


## Launch signposts

`Ambrosia/Utilities/LaunchSignposts.swift` wraps `OSSignposter` (subsystem "Ambrosia", category "Launch") so launch and page-load timing can be measured in a **Release** build, where `LibraryFilterDebug.log` is compiled out. Open Instruments with the os_signpost instrument and filter on category "Launch".

Intervals: `LibrarySession.open`, `refreshCollectionSnapshots`, `refreshAO3MetaCaches.bulkLoads`, `refreshAO3MetaCaches.pushToLibrary`, `extraction.scan`, `importAO3TagSeeds`, `seed.allCalibreSeriesEntries`, `seed.insertCalibreSeriesFallback`, `syncSeriesOrMerged`, `syncSeriesOrMerged.readCurrent`, `syncSeriesOrMerged.applyDelta`, `hydrateSnapshots`, `groupAwareTitleSortedPage.compute`, `loadPage`, `page.query`, and `page.rebuildMetadata`. Page cache hits and effective-view versus explicit-row collection reads have separate signposts. Events: `membershipVersionBump` (logs both visibility and collection versions plus the caller) and `firstListRebuild`.

Rules: pair `begin` and `end` with the same literal name; do not use a `defer` inside a closure that goes on to run unrelated work after the measured step (it would inflate the interval); keep signposts out of per-row loops.


### Fingerprint-gated background scans

On open, the series seed and the extraction scan each read `CalibreLibrary.libraryFingerprint()` (`metadata.db` mtime and size, book count, max book id, max `last_modified`) and compare it with the marker stored in `library_state` (see `metadb-and-migrations.md`). Unchanged means skip: the seed still completes its coordinated-sync slot, and the extraction scan reports finished without fetching ids or the three exclusion sets. `forceAll` re-extraction always scans. The seed computes the fingerprint before scanning and stores it only after a clean pass with no series-rewriting write in between. When it does run, the seed walks book-id windows of 5,000 (`calibreSeriesEntries(bookIDsAfter:through:)`) with a `Task.yield()` between windows, so page fetches queued on the `CalibreLibrary` actor run between windows instead of after the whole scan.

### New works without a restart

`LibrarySession` observes `NSApplication.didBecomeActiveNotification` (installed once, on the first `open`) and calls `checkForLibraryChanges()`. It does nothing until `snapshotsReady`, skips a check within 2 seconds of the previous one, and allows one check at a time. Steps: `CalibreLibrary.reopenIfFileReplaced()` (see `calibre-library.md`), then `libraryFingerprint()`, then `LibraryChange.classify(known:current:)` against the fingerprint this session last saw. The baseline is filled by the open-time series seed (or adopted silently by the first check); `none` also covers "no baseline yet", because the launch scans compare with the persisted markers themselves.

- `none`: nothing happens and nothing is posted.
- `fileOnly` (mtime or size moved, book count, max id and max `last_modified` did not): caches are dropped and both scans re-run, but no reload is requested.
- `content` (count, max id or max `last_modified` moved, or the file was replaced): additionally posts `.libraryContentsDidChange`.

On any change the session clears `filterResultCache` and `ruleMatchCache`, calls `CalibreLibrary.clearQueryCaches()` (`pageCache`, `countCache`, `groupAwareCountCache`, `sortedIDsCache`), refreshes `totalCount`, then starts a new coordinated sync generation and re-runs extraction and the series seed exactly as `startBackgroundWork` does (both are fingerprint-gated and the stored markers now differ, so both scan). A run already in progress is superseded; extraction recomputes its missing set, so nothing is lost. The check and each scan compute the fingerprint separately, so a change costs three `MAX(last_modified)` passes; measure before optimizing.

Unverified: which Calibre edits bump `books.last_modified` (an edit that changes only a series assignment may not), and `MAX(last_modified)` is probably an unindexed pass over `books`; time `fingerprint.compute` in a Release build.

## Collaborator File Split

`LibrarySession` (`Ambrosia/Database/LibrarySession.swift`) acts as the `@Observable @MainActor` lifecycle facade and delegates cohesive subsystems across:
- `Ambrosia/Database/LibraryCacheCoordinator.swift`: collection snapshots, visibility blocklist recomputation, filter result LRU cache, memory-pressure cache trimming, and cached health summary.
- `Ambrosia/Database/LibraryExternalChangeMonitor.swift`: activation-time `metadata.db` change detection and removable volume disconnect/reconnect handling.
- `Ambrosia/Database/LibraryFTSResolver.swift`: full-text search (`full-text-search.db`), passage DB, and semantic engine resolution.
- `Ambrosia/Database/FeedServerLifecycleController.swift`: optional LAN `LocalFeedServer` lifecycle and per-library auto-restart state.
- `Ambrosia/Database/LibraryAO3ExtractionCoordinator.swift`: background AO3 metadata extraction, tag seed import, and series sync.
