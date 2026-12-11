# Testing conventions

Scope: how `AmbrosiaTests/` is organized and what belongs in it. See
`docs/metadb-and-migrations.md` for `AmbrosiaMetaDB`-specific migration test
conventions (already established by `AmbrosiaMetaDBMigrationTests.swift`)
rather than duplicating them here.

## Wiring a new test file into the build

`Ambrosia.xcodeproj` is generated from `project.yml` via `xcodegen generate`
(see `CLAUDE.md`'s "Keeping this current" section). `project.yml`'s
`AmbrosiaTests` target uses a folder-based `sources: - path: AmbrosiaTests`,
so any `.swift` file physically present under `AmbrosiaTests/` is picked up
automatically the next time someone runs `xcodegen generate` — there is no
per-file list to remember to update. Adding a test file therefore means:

1. Add the file under `AmbrosiaTests/`.
2. Run `xcodegen generate` (regenerates `Ambrosia.xcodeproj`, which is
   gitignored — do not hand-edit `project.pbxproj`).
3. Run `./test.sh` and confirm the new file's test class actually appears
   in the output, not just that the suite as a whole passed.

For fast, non-hosted pure-Swift unit tests (no `Ambrosia.app` host launch),
`project.yml` also defines the `AmbrosiaLogicTests` target/scheme (`AmbrosiaLogicTests/`),
which runs in ~1–2 seconds via `xcodebuild test -project Ambrosia.xcodeproj -scheme AmbrosiaLogicTests`.

Step 3 matters: this is exactly how 8 of 11 `AmbrosiaTests/` files went
unnoticed for a period — the suite reported green because the 3 files that
were wired in passed, while the other 8 silently never compiled. A green
`./test.sh` run only tells you the wired-in tests passed, not that every
file on disk is wired in.

## What to unit test directly vs. what needs a fixture

Two patterns already exist in this codebase; extend the matching one rather
than inventing a third:

- **Pure logic, no actor/AppKit/WebKit dependency** — drive it directly, no
  fixture needed. `PagingOffsetStateNavigationIntentTests.swift` is the
  template: its own header comment notes `PagingOffsetState` "has no
  SwiftUI/actor dependency, so these tests drive it directly rather than
  standing up `LibraryRootView`." `KeyBinding.swift`'s `validate(_:for:against:)`
  makes the same claim explicitly in its doc comment ("Pure, UI/NSEvent-free
  so it's unit-testable alongside `LibraryVisibilityPolicyTests`") — that
  claim didn't have a test file to back it up until this pass; see
  `KeyBindingValidationTests.swift`.
- **Needs a real `AmbrosiaMetaDB`/`CalibreLibrary`** — use
  `CalibreTestFixture.swift`'s pattern: a real actor instance against a
  disposable temp-directory library path, exercised through the actor
  rather than mocked, since the actor boundary and the SQL are usually
  exactly what's under test. `CollectionStoreTests.swift` and
  `ErrorLogTests.swift` both follow this.

Views (`LibraryRootView`, `ReaderViewController`, etc.) and anything that
needs a live `WKWebView` (`PaginationEngine`, `HighlightBridge`) are out of
scope for unit tests here — no test infrastructure in this repo stands up a
window or a web view, and adding one is a bigger decision than a single test
file. If a bug lives in one of those, look for a pure sub-piece that can be
pulled out and tested the way `SeriesSpineMap` and `PagingOffsetState`
already were.

## UserDefaults and Host Environment Test Isolation

Because `AmbrosiaTests` runs hosted inside `Ambrosia.app` (`TEST_HOST`), unmanaged access to `UserDefaults.standard` resolves directly to the developer's live `com.kyrielie.ambrosia` preferences domain (`~/Library/Preferences/com.kyrielie.ambrosia.plist`).

To protect host settings from being modified, reset, or polluted during testing:
- **`ReaderPreferences`**, **`AO3TagSeedDatabaseConfig`**, **`LibraryRegistry`**, **`CalibreCLIBridge`**, and **`WidgetSnapshotStore`** (cursor helpers) accept an injectable `UserDefaults` instance (`userDefaults: UserDefaults? = nil`), and **`WidgetPreferences`**, **`WidgetRatingCeilingPreference`**, **`WidgetDefaultStylePreference`**, **`LocalFeedServer`**, **`CurrentSearchSnapshot`**, and **`AO3FilterPopupWindowController`** resolve their defaults through test-isolated suites.
- When running under tests (`AppEnvironment.isRunningTests`, or `XCTestConfigurationFilePath` inside `WidgetSnapshotStore` which is shared with `AmbrosiaWidgets`), they automatically route to isolated test suites (`com.ambrosia.test-reader-preferences`, `com.ambrosia.test-seed-config`, `com.ambrosia.test-registry`, `com.ambrosia.test-widget-preferences`, `com.ambrosia.test-widget-cursor`, `com.ambrosia.test-feed-server`, `com.ambrosia.test-filter-popup`, `com.ambrosia.test-calibre-cli`).
- Modals and error alerts in production code (such as `AnnotationPersistence.presentErrorAlert`) must guard on `!AppEnvironment.isRunningTests` so synthetic test errors never display modal `NSAlert` dialogs during test execution.

## Coverage map

Verified 2026-12-11 by scanning `AmbrosiaTests/` and `AmbrosiaLogicTests/`
against production Swift files under `Ambrosia/` and `AmbrosiaWidgets/`. This
is a name-based heuristic, not line coverage: a type defined in a differently
named file can be undercounted, and a reference in a test does not mean the
type is well covered. Real line coverage is collected in CI
(`-enableCodeCoverage YES`) but is not reported anywhere yet.

Current size: 164 test files (159 in `AmbrosiaTests/`, 5 in
`AmbrosiaLogicTests/`; 162 `XCTestCase` classes with 1,245 `test*` methods, 3
Swift Testing suites with 13 `@Test` functions, and 2 shared fixture files),
against 244 production Swift files (226 in `Ambrosia/`, 18 in
`AmbrosiaWidgets/`).

### Covered by a dedicated test file

| Source | Test file(s) |
| --- | --- |
| `SearchQueryParser` | `SearchQueryParserTests` |
| `AO3MetadataExtractor`, `+Authors` | `AO3MetadataExtractorTests`, `AO3MetadataExtractorAuthorsTests`, `AO3RatingHighestTests`, `ExternalAO3MetadataExtractorTests` |
| `LRUCache` (`CacheTypes.swift`) | `LRUCacheTests`, `SortedIDsCacheKeyTests` (`get` recency) |
| `SortedIDsCacheKey` and its relation to `PageCacheKey` | `SortedIDsCacheKeyTests` |
| `GroupAwareSorter` ordering | `GroupAwareSortOrderTests` |
| `LibraryFingerprint` comparison and encoding | `LibraryFingerprintTests` |
| `LastViewState`, `LastViewValidator`, `LastViewStore` | `LastViewStateTests` |
| `library_state` table, series-seed marker rules | `LibraryStateTests` |
| Windowed series scan equals whole-library scan, fingerprint of a real library | `CalibreSeriesChunkTests` |
| `LibraryChange.classify` (none, file-only, content) | `LibraryFingerprintTests` |
| `reopenIfFileReplaced`, in-place write seen without reopen | `CalibreLibraryReopenTests` (in `CalibreSeriesChunkTests.swift`) |
| Cache key shaping (`tagExpansionsDigest`, `FilterResultCacheKey`) and visibility-pref sensitivity of `PageCacheKey`/`FilterResultCacheKey` | `CacheTypesKeyShapeTests` (in `LRUCacheTests.swift`), `CacheKeyTests` |
| `TagExpansionResolver` | `TagExpansionResolverTests` |
| `MatchingSubqueryBuilder` (`FilterBuilder.swift`) | `MatchingSubqueryBuilderTests` |
| `GzipEncoder` | `GzipEncoderTests` |
| `HTMLStripper` | `HTMLStripperTests` |
| `RowDescriptionLimit` (`BookListRow.swift`) | `RowDescriptionLimitTests` |
| `RowClickPolicy` (`BookListRow.swift`) | `RowClickPolicyTests` |
| `TagPillDisplay.capped` (`BookListRow.swift`) | `TagPillCapTests` |
| `SeriesSpineMap` | `SeriesSpineMapTests` |
| `SeriesMatchExpansion`, `SeriesGroupBuilder` | `SeriesMatchExpansionTests`, `SeriesGroupBuilderTests` (plus `SeriesHelpersTests`) |
| `DebounceTimer` | `DebounceTimerTests` |
| `LibraryIndexManager` | `LibraryIndexManagerTests` |
| `AO3TagSeedDatabaseConfig` | `AO3TagSeedDatabaseConfigValidationTests`, `AO3TagSeedDatabaseConfigInstanceTests` |
| `ExtractionProgress` | `ExtractionProgressTests` |
| `EPUBWordCounter` | `EPUBWordCounterTests` |
| `xmlEscape`, `xmlEscapeIncludingApostrophe` (`Utilities/MarkupEscaping.swift`) | `MarkupEscapingTests` |
| `WordCountFormatting` | `WordCountFormattingTests` |
| `SQLiteFileMaintenance` (file size, checkpoint and vacuum) | `SQLiteFileMaintenanceTests` |
| Extraction raw-read path (`rawXHTML`, `parse(skipTOC:)`, `Document` overloads) | `ExtractionRawReadTests` |
| `AnnotationPersistence` (optimistic rollback, error logging, alerts) | `AnnotationPersistenceTests` |
| `AmbrosiaMetaDB` annotation CRUD and isolation | `AnnotationMetaDBCRUDTests` |
| `TransferDatabaseBuilder` transfer DB generation | `TransferDatabaseBuilderTests` |
| `ReadingGoal` math and progress calculation | `ReadingGoalMathTests` |
| `TypographyValueFormat` formatters and steppers | `TypographyValueFormatTests` |
| `LibraryQueryHelpers`, `LibraryVisibilityPolicy`, `DuplicateBookDetector` | `LibraryQueryHelpersTests`, `LibraryVisibilityPolicyTests`, `DuplicateBookDetectorTests` |
| `DuplicateVerificationService`, `maintenance_dismissals` | `DuplicateVerificationServiceTests` |
| `KeyBinding.validate` | `KeyBindingValidationTests` |
| `CollectionStore`, `ErrorLogEntry` storage | `CollectionStoreTests`, `ErrorLogTests` |
| `MembershipDelta`, `CollectionStore.applyMemberDelta` | `MembershipDeltaTests`, `CollectionStoreDeltaTests` |
| `SeriesSyncCoordinator` | `SeriesSyncCoordinatorTests` |
| `AnnotationExportManager` | `AnnotationExportManagerTests` |
| `CalibreLibrary` search | `CalibreLibrarySearchTests` |
| EPUB image reference rewriting | `EPUBImageReferenceRewriteTests` |
| `PagingOffsetState` | `PagingOffsetStateNavigationIntentTests`, `PagingOffsetStateTests` (idempotent `commitNewPage`) |
| `ExportManager.exportScope(for:)` | `ExportScopeTests` |
| `LibraryQueryHelpers.indexed` (duplicate keys do not trap) | `IndexedHelperTests` |
| Tag coverage hoisting and the `uncovered` fallback restriction (`FilterBuilder`) | `TagCoverageTests` |
| `TagRuleStrategy`, `AndGroupOrdering`, candidate-restricted tag rules | `TagRuleStrategyTests`, `TagCandidateRestrictionTests` |
| `IncrementalFilterPlanner`, `LibrarySession.narrowingBase`, narrowed vs full-compute equivalence | `IncrementalFilterPlannerTests`, `NarrowingBaseTests`, `IncrementalEquivalenceTests` |
| `RuleMatchCache` | `RuleMatchCacheTests` |
| `LibraryFilterDebug` | `LibraryFilterDebugSummaryTests` |
| `AmbrosiaMetaDB` migrations | `AmbrosiaMetaDBMigrationTests` |
| Normalized name-only series identity | `NormalizedSeriesNameTests` |
| `LocalFeedServer` walk cache | `LocalFeedServerWalkCacheTests` |
| `LibraryQueryHelpers` full-text cache key and `fulltextMap` | `FulltextCacheKeyTests` |
| `FTSQuery` normalization, cache key, sanitized expression | `FTSQueryTests` |
| `SearchControl` generation and cancel semantics | `SearchControlTests` |
| `SQLIDList` single-binding id sets (40,000 ids) | `SQLIDListTests` |
| `CalibreFTSLibrary` against a Calibre-shaped fixture | `CalibreFTSLibraryTests` |
| `FTSOccurrenceExtractor` and `CalibreFTSLibrary.multiSnippets` | `FTSMultiSnippetTests` |
| `LibrarySession` fulltext cache rules, via the `FulltextSearching` seam | `LibrarySessionFulltextTests` |
| Real-library FTS timings (skipped unless `AMBROSIA_FTS_BENCH_LIBRARY` is set to a library folder) | `CalibreFTSBenchmarkTests` |
| `CalibreTokenizer` (C port of Calibre's FTS5 tokenizer, `Database/CalibreFTS`) | `CalibreTokenizerTests`; the golden-corpus test skips until `calibre_tokenizer_golden.json` is generated via `scripts/gen_calibre_tokenizer_golden.py` and added to the test bundle (see `calibre-fts.md`) |
| `CalibreTokenizerRegistration` against a Calibre-shaped fixture (`FTSTestFixture`, `calibre_fts_schema.sql`) | `CalibreTokenizerRegistrationTests` |
| `TagPillDisplay.isFirstListed` and deduplication | `TagPillDisplayTests` |
| `RelevanceOrdering` pure comparator (text relevance vs tag position) | `RelevanceOrderingTests` |
| Relevance ranking planning, branch selection, and expansion merge | `RelevanceRankingPlannerTests` |
| First-listed tag positions via `AmbrosiaMetaDB.firstListedPositions` | `TagOrderRelevanceTests` |
| First-listed position filters, coverage, and Decision 4 exclusion semantics | `ListedPositionFilterTests` |
| Level 1 tag variant normalization and equivalence key generation | `TagVariantKeyTests` |
| Rule conversion, variant toggling, and operator escaping helpers | `LibraryQueryHelpersTests` |
| `TagRelevanceTargets.make` tag extraction and filtering rules | `TagRelevanceTargetsTests` |
| `HybridSearchCoordinator.fuse(lexicalIsRanked:)` Reciprocal Rank Fusion | `HybridSearchCoordinatorTests` |
| Relevance sort integration across `PageQuery`, filters, and `ao3_metadata` | `RelevancePageQueryIntegrationTests` |
| Facet aggregation, scoping, rating facets, and canonicalize defects | `FacetCharacterizationTests` |
| Canonical-deduped facets, `tag_canonical_map` sync, zero-inflation deduplication | `CanonicalFacetTests` |
| `AO3EPUB3ExportManager` EPUB 3 modernization | `AO3EPUB3ExportTests` |
| `AO3OmnibusBuilder` multi-work omnibus compilation | `AO3OmnibusTests` |
| `BookState` persistence in `AmbrosiaMetaDB` | `BookStateMetaDBTests` |
| Calibre database query benchmark harness | `CalibreQueryBenchmarkTests` |
| `CollectionAssignment` optimistic state and persistence | `CollectionAssignmentTests` |
| `DatabaseMaintenanceCoordinator` vacuum, integrity, wal checkpoint | `DatabaseMaintenanceCoordinatorTests` |
| `DuplicateManager` duplicate detection and consolidation | `DuplicateManagerTests` |
| `EPUBParser` HTML sanitization and entity escaping | `EPUBParserSanitizationTests` |
| `FTSTypographicCardView` formatting and passage presentation | `FTSTypographicCardTests` |
| `FeedBuilder` RSS/JSON-feed serialization | `FeedBuilderTests` |
| `LibraryDisplayController` selection, sort, and page state | `LibraryDisplayControllerTests` |
| `LibraryStorageCalculator` disk usage and cache accounting | `LibraryStorageCalculatorTests` |
| `OrderedHydration` book row batching and hydration order | `OrderedHydrationTests` |
| `PassageDatabase` FP16 vector storage and passage retrieval | `PassageDatabaseTests` |
| Precision search exact and prefix matching rules | `PrecisionSearchTests` |
| `ReaderPreferences` defaults and persistence | `ReaderPreferencesTests` |
| `RelationshipQuery` constituent parsing and entity normalization | `RelationshipQueryTests` |
| `SearchQueryParser` multi-token prefix and quoted parsing | `SearchQueryParserMultiTokenTests` |
| `SemanticVectorEngine` embeddings dot product and cosine scoring | `SemanticVectorEngineTests` |
| `SeriesGapManifest` missing sequence detection | `SeriesGapManifestTests` |
| `SeriesIdentity` normalized identity and flags | `SeriesIdentityTests` |
| `SeriesPressPlanner` series publication and batch planning | `SeriesPressPlannerTests` |
| `SortedIDsCache` ordering and cache invalidation | `SortedIDsCacheTests` |
| Standalone Calibre-free library creation and scanning | `StandaloneCalibreTests` |
| `SuggestionNormalizer` Unicode folding and tokenization | `SuggestionNormalizerTests` |
| `SuggestionScorer` scoring tiers and tie-breaking | `SuggestionScorerTests` |
| `AmbrosiaMetaDB.searchTags` autocomplete and prefix matching | `TagAutocompleteTests` |
| `TypoDistance` OSA/Damerau-Levenshtein edit distance | `TypoDistanceTests` |
| `VolumeMonitor` disk mount/unmount and volume tracking | `VolumeMonitorTests` |
| `AO3FilterPopupDigest` toolbar state digest | `AO3FilterPopupDigestTests` |
| `SearchActivityLog` ring buffer and deduplication | `SearchActivityLogTests` |
| `ActivityFeedFilter`, `SearchActivityEntry`, `ActivityFeedEntry` | `ActivityFeedModelTests` |
| `ReaderMenuState` defaults and updates | `ReaderMenuStateTests` |
| `ExportManager.csvEscape` and `ExportManager.csvRow` | `ExportCSVTests` |
| `EPUBFolderScanner` cancellation, `ReaderWindowController.tooltip`, `ImportProgressWindowController` | `Phase8KeyboardAccessibilityPolishTests` |
| `UserDefaults` test-suite isolation (`WidgetPreferences`, `WidgetSnapshotStore`, `LocalFeedServer`, `CurrentSearchSnapshot`, `AO3FilterPopupWindowController`, `CalibreCLIBridge`) | `UserDefaultsIsolationTests` |
| `WordCountFormatting.compact`, `NSColor.sRGBHexString`, `Color(hex:)`, `Color(widgetHex:)` | `UtilityFormattingAndColorTests` (`AmbrosiaLogicTests`) |
| `LibraryHealthViewModel` (WIP age buckets, duplicate tiers, stale WIP, series gaps, sequel checks) | `LibraryHealthViewModelTests` |
| `JSONFeedBuilder` (JSON Feed 1.1 serialization, `_ambrosia` extensions, minimal non-AO3 items) | `JSONFeedBuilderTests` |
| `EPUBParser+Rendering` (missing-`<head>` sanitization, unsafe URL stripping, spacer collapsing, AO3 afterword toggle) | `EPUBParserRenderingTests` |

Note on `LRUCache`: eviction is insertion-order, not access-order. Reading a
key via the `subscript` getter does not move it to the back of `order`; only
`set(_:for:)` does. `LRUCacheTests` is the place that behavior is pinned. `get(_:)` does refresh recency and is what `sortedIDsCache` uses; `SortedIDsCacheKeyTests` pins it.

### Thin relative to size (logic worth testing)

Lines are source LOC. "Tests" is what exists today.

| Source | LOC | Tests today |
| --- | --- | --- |
| `AmbrosiaMetaDB.swift` | 2482 | migrations, `BookStateMetaDBTests`, `AnnotationMetaDBCRUDTests`, and `CollectionStore`; tag queries indirectly through `TagCoverageTests` and `TagCandidateRestrictionTests` |
| `LocalFeedServer.swift` | 2543 | walk cache (`LocalFeedServerWalkCacheTests`), JSON Feed 1.1 (`JSONFeedBuilderTests`), and isolated defaults (`UserDefaultsIsolationTests`); HTTP routing, RSS XML, and OPML output remain thin |
| `LibrarySession.swift` | 1058 | full-text cache and failure rules (`LibrarySessionFulltextTests`), filter cache keys and `narrowingBase` (`CacheKeyTests`, `NarrowingBaseTests`, `RuleMatchCacheTests`); open/close lifecycle and collection snapshots untested |
| `EPUBParser` and extensions (spine, OPF, merged HTML, offsets, `parseTOC`) | about 900 | image reference rewrite (`EPUBImageReferenceRewriteTests`), sanitization (`EPUBParserSanitizationTests`), and rendering helpers (`EPUBParserRenderingTests`); spine/OPF/TOC parsing remain thin |
| `ExportManager.swift` | 543 | `exportScope(for:)` only (`ExportScopeTests`); CSV row building and the export panels untested (`AnnotationExportManagerTests` covers a different type) |
| `CalibreFTSLibrary.swift` | about 380 | `CalibreFTSLibraryTests` (modes, phase 1 and 2, cancellation, busy, file replacement, error mapping) |

### Out of scope for unit tests (UI and web view)

No file below has a test, and per the rule above none is expected to until a
pure piece is extracted from it: `ReaderViewController`,
`PreferencesWindowController`, `LibraryWindowController`,
`EmailLibraryViewController`, `EmailSidebarViewController`, `LibraryRootView`,
`BookListRow`, `FilterDrawerView`, `AO3FilterPopupView`, `ActivityFeedView`,
`PaginationJS`/`PaginationEngine` and `HighlightBridge` (both need a live
`WKWebView`).

### Keeping this table current

When you add a test file, add or update its row here in the same change.
When a "thin" entry gains meaningful tests, move it up a section.

## Fixture HTML and local-only references

Tests that need AO3 preface HTML must use synthetic fixtures written for this
repo. `docs/ao3_epub_html_reference.md` is gitignored because it contains
non-open-source material (see `CLAUDE.md`, "Local-only files"), so it is not
available in CI or fresh clones and its text must not be copied into test
files. `AO3MetadataExtractorTests.swift` currently cites that file in its
header comment and states its fixture HTML was built from that file's
templates and example tables. The fixtures are inline in the test file and are
tracked in git, so the maintainer should confirm they contain no material from
the reference that the exclusion was meant to keep out.

## Local and CI test-completeness guard

Locally, full unfiltered runs of `./test.sh` now parse the captured
`xcodebuild` log for each target (`AmbrosiaLogicTests` and `AmbrosiaTests`)
and fail if any `XCTestCase` subclass with `test*` methods on disk did not
execute (for example, when a new test file was added without regenerating
`Ambrosia.xcodeproj` via `xcodegen generate`). Filtered runs (`--filter`) and
`--lint-only` skip this check.

In GitHub Actions, the manually dispatched `macos-tests` job
(`.github/workflows/tests.yml`, no push/PR trigger) still relies on its
file-count sanity check rather than parsing the `.xcresult` bundle.

## Release Automation and Packaging

Releases are built, signed, packaged, and published **directly on the local Apple Silicon machine** (the product is universal, see invariant 30 in `concurrency-invariants.md`) using [`scripts/release-local.sh`](../scripts/release-local.sh) or the release helper (`~/.gemini/config/skills/macos-app-release/scripts/release.sh local <version>`).

```bash
# Full local release: test -> version bump -> build -> codesign -> DMG -> GitHub release -> Homebrew dispatch
./scripts/release-local.sh 0.2.0

# Dry-run validation (builds DMG and checksum without pushing or publishing):
./scripts/release-local.sh 0.2.0 --dry-run
```

`.github/workflows/tests.yml` is `workflow_dispatch` only (no push/PR trigger) due to macOS runner queue capacity constraints and runner timeouts, so pushing to `main` never queues a macOS job. `build-dmg.yml` and `build-release.yml` are manual fallbacks that also need a macOS runner; the normal release path does not use GitHub runners. The local release script provides instant execution (~40s), builds a universal (arm64 + x86_64) binary and verifies both slices with `lipo`, ad-hoc signs for Gatekeeper, generates compressed UDZO DMGs, publishes to GitHub Releases, and dispatches the cask update event to `kyrielie/homebrew-yggdrasil`.

The script writes the full `xcodebuild` output to `${TMPDIR:-/tmp}/ambrosia-release-logs/xcodebuild-<tag>.log` and prints the unique `error:` lines on failure. It commits and pushes the version bump only after the build and DMG packaging succeed (just before `gh release`), so a failed build never leaves a release commit on `origin/main`; the local `project.yml`/`Info.plist` bump is left uncommitted and can be reverted with `git checkout`.

## Local git hooks

A pre-commit hook (SwiftLint only, not the full suite — see the file's own
comment for why) lives at `scripts/git-hooks/pre-commit` but is not wired in
by default. Opt in once per clone:

```
git config core.hooksPath scripts/git-hooks
```

### Recently Added Test Suites

- `AmbrosiaTests/EPUBImportAndTrashTests.swift`: Covers `CalibreCLIBridge.detectMutationMode`, `EPUBImportTriageEngine.collectEPUBURLs` / `inspectAndTriage` classifications (`.newBook`, `.exactDuplicate`, `.newerRevision`, `.olderRevision`), and `CalibreTrashManager.trashBooks` state migration + cleanup.
- `AmbrosiaTests/Phase8KeyboardAccessibilityPolishTests.swift`: Covers `EPUBFolderScanner.scan` early cancellation, dynamic `ReaderWindowController.tooltip(_:action:)` keybinding sync, and `ImportProgressWindowController` cancellation state.
- `AmbrosiaTests/UserDefaultsIsolationTests.swift`: Covers isolated test-suite `UserDefaults` routing for `WidgetPreferences`, `WidgetRatingCeilingPreference`, `WidgetDefaultStylePreference`, `WidgetSnapshotStore.cursorDefaults`, `LocalFeedServer.preferencesDefaults`, `CurrentSearchSnapshot`, `AO3FilterPopupWindowController`, and `CalibreCLIBridge`.
- `AmbrosiaLogicTests/UtilityFormattingAndColorTests.swift`: Covers `WordCountFormatting.compact`/`label` (including 1M+ works), `NSColor.sRGBHexString` rounding, `Color(hex:)` parsing, and `Color(widgetHex:)` 3/6-digit parsing plus black fallback on invalid input.
- `AmbrosiaTests/LibraryHealthViewModelTests.swift`: Covers `WIPAgeFilter` buckets, duplicate cluster tier filtering and reclaimable byte counts, stale WIP filtering, series gap filters, and sequel check filtering.
- `AmbrosiaTests/JSONFeedBuilderTests.swift`: Covers `JSONFeedBuilder` item construction, `_ambrosia` extension fields, minimal non-AO3 books, and JSON Feed 1.1 empty-feed serialization.
- `AmbrosiaTests/EPUBParserRenderingTests.swift`: Covers missing-`<head>` sanitization, unsafe URL scheme stripping, spacer paragraph collapsing, and AO3 afterword toggle behavior.
