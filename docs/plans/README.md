# Ambrosia Engineering Plans & Reference Index

Plans are lightweight, disposable design and implementation notes for AI
engineers. Keep a plan when it may help with related future work; it does not
need to be updated when implementation ships and may no longer match the code.
Use the current system docs and source code to establish what Ambrosia does
now. `finished/` is an archive for closed plans, not a required step in a
plan lifecycle.

## Documentation map

```
[roadmap.md] ─────────────────── Strategic direction and planned capabilities
       │
       ├─► [plans/] ───────────── Disposable implementation notes and proposals
       ├─► [plans/finished/] ──── Older plans kept for reference
       ├─► [docs/*.md] ───────── Current system behavior and contracts
       └─► [docs/guides/] ────── Procedures and reference material
```

The roadmap and feature-gap register are planning snapshots, not authoritative
descriptions of the shipped app. Topic docs are the current behavior reference;
guides explain procedures and supporting tools. Plans may be proposed,
partially implemented, completed, or stale without being revised solely to
reflect implementation progress.

---

## Plan Index

### Active & Proposed Plans (`docs/plans/`)

| Plan File | Roadmap Phase & Scope | Target Subsystem | Related Topic Doc |
| :--- | :--- | :--- | :--- |
| [`ambrosia-nectar-features-port-plan.md`](ambrosia-nectar-features-port-plan.md) | **Nectar ↔ Ambrosia Parity & Interop (Proposed 📋)**<br/>Rule-driven text replacement, Saved Searches, `#workskin` toggle, Scroll Back, single-work series nav, `AnnotationInterchangeFormat`, EPUB export annotations toggle | `Ambrosia/Reader/` &bull; `Ambrosia/Utilities/` | [docs/reader.md](../reader.md) &bull; [docs/annotations.md](../annotations.md) |
| [`reader-content-settings-plan.md`](reader-content-settings-plan.md) | **Reader Content Settings & Popover Parity (Proposed 📋)**<br/>Theme vs. custom color mode, `--ambrosia-link` token wiring, internal vs. external link handling, Settings ↔ popover parity, live preview | `Ambrosia/Reader/` &bull; `Ambrosia/Preferences/` | [docs/reader.md](../reader.md) |
| [`reader-cpu-and-mode-switch-diagnosis.md`](reader-cpu-and-mode-switch-diagnosis.md) | **Reader CPU & Mode-Switch Diagnosis (Partially fixed)**<br/>Paginated infinite loop fixed (`4450ce1`); secondary JS/scroll-tracker CPU hotspots and mode-switch progress preservation remain open | `Ambrosia/Reader/` &bull; `Ambrosia/Resources/Reader/js/` | [docs/reader.md](../reader.md) |
| [`library-keyboard-controls-plan.md`](library-keyboard-controls-plan.md) | **Library Keyboard Controls & Multi-Key Bindings (Proposed 📋)**<br/>WASD / Vim (`j`/`k`) row navigation schemes in `LibraryItemTable`, `[KeyBinding]` multi-binding support, optional `⌘K` Command Palette | `Ambrosia/LibraryUI/` &bull; `Ambrosia/Reader/` &bull; `Ambrosia/Preferences/` | [docs/library-ui.md](../library-ui.md) |
| [`fanfiction-writing-studio-plan.md`](fanfiction-writing-studio-plan.md) | **Fanfiction Writing Studio (Proposed 📋)**<br/>AO3-native multi-chapter TextKit 2 prose/Markdown editor, library-connected research/tag autocomplete, AO3 HTML copy, and live `AO3EPUB3Builder` reader preview (workskin/text-bubble tooling out of scope) | `Ambrosia/Writer/` &bull; `Ambrosia/Database/` &bull; `Ambrosia/Utilities/` | [docs/epub-export.md](../epub-export.md) |
| [`macos-integrations-plan.md`](macos-integrations-plan.md) | **macOS System Integrations (Tentative / Proposed 📋)**<br/>URL scheme (`ambrosia://`), Document Types, App Group + inside-out `.appex` signing, `WidgetKit`, Spotlight, App Intents | `Ambrosia/SystemIntegration/` &bull; `AmbrosiaWidgets/` | [docs/session-model.md](../session-model.md) &bull; [docs/plans/roadmap.md](roadmap.md) |
| [`quicklook-extension-plan.md`](quicklook-extension-plan.md) | **Finder Quick Look Extension (Moved to Honeycrisp ➡️)**<br/>Moved to Honeycrisp (file-level reader, R15 unparked for EPUB/AZW3/MOBI) to avoid Quick Look UTI conflicts across the suite | `AmbrosiaQuickLook/` &bull; `scripts/release-local.sh` | [docs/epub-parsing.md](../epub-parsing.md) &bull; [docs/ao3-metadata-extraction.md](../ao3-metadata-extraction.md) |

### Undecided / Deferred Plans (`docs/plans/undecided/`)

| Plan File | Roadmap Phase & Scope | Target Subsystem | Related Topic Doc |
| :--- | :--- | :--- | :--- |
| [`fulltext-semantic-search-and-external-ingestion-plan.md`](undecided/fulltext-semantic-search-and-external-ingestion-plan.md) | **Phase 12 Extension (Partially implemented 📋)**<br/>Shipped: `PassageDatabase`, `PassageQueryEmbedder`, `FTSSearchResultsView` Semantic picker, `ambrosia_embed_cli.py`. Remaining: `NarrativeChunker`, `ModelManager` | `Ambrosia/Database/Passages/` &bull; `scripts/` | [docs/calibre-fts.md](../calibre-fts.md) |
| [`phase7-ao3-lifecycle-deduplication-epub3-omnibus-plan.md`](undecided/phase7-ao3-lifecycle-deduplication-epub3-omnibus-plan.md) | **Phase 7 (Partially implemented)**<br/>Milestones 1–3, `AO3OmnibusBuilder`, and Milestone 5 import/trashing shipped; user-selectable omnibus policy UI remains | `Ambrosia/Utilities/` &bull; `Ambrosia/Database/` | [docs/ao3-metadata-extraction.md](../ao3-metadata-extraction.md) |
| [`phase8-reader-experience-series-navigation-plan.md`](undecided/phase8-reader-experience-series-navigation-plan.md) | **Phase 8 (Partially implemented)**<br/>`paragraphSpacing` and fake-indent trimming shipped; chapter comments, series nav, preface presets, and drop-caps remain | `Ambrosia/Reader/` | [docs/reader.md](../reader.md) |
| [`search-suggestions-fuzzy-and-relationship-overhaul-plan.md`](undecided/search-suggestions-fuzzy-and-relationship-overhaul-plan.md) | **Search & Suggestions Overhaul (Phase 1 shipped; remaining work proposed)**<br/>Shipped: Calibre-backed CSR suggestion snapshot, typo tolerance, relationship matching. Remaining: `memmem`/fuzzy bucketing, typed-vocabulary freshness, AO3 popup routing | `Ambrosia/Database/` &bull; `Ambrosia/LibraryUI/` | [docs/search-and-filter.md](../search-and-filter.md) &bull; [docs/calibre-library.md](../calibre-library.md) |
| [`series-identity-flags-and-preload-plan.md`](undecided/series-identity-flags-and-preload-plan.md) | **Series Identity Flags & Preload (Core shipped; preload remaining)**<br/>Shipped: `series_collection_flags`, `series_collection_exclusions`, `CollectionStore` series flags. Remaining: reader series control & adjacent-page preload | `Ambrosia/Database/` &bull; `Ambrosia/LibraryUI/` | [docs/session-model.md](../session-model.md) |
| [`random-sort-and-ao3-filter-persistence-plan.md`](undecided/random-sort-and-ao3-filter-persistence-plan.md) | **Random Sort & AO3 Filter Persistence (Partially implemented)**<br/>Per-library `randomSeed` persistence & `cachedAO3FilterPopupState` shipped; `splitmix64` stateless sort, `passthroughGroups`, `hydrate(from:tagRoles:)` remain | `Ambrosia/Database/` &bull; `Ambrosia/LibraryUI/` | [docs/search-and-filter.md](../search-and-filter.md) |
| [`reader-energy-memory-and-progress-plan.md`](undecided/reader-energy-memory-and-progress-plan.md) | **Reader Quality, Energy, Memory & Progress (Partially implemented)**<br/>`paragraphSpacing`, spacer DOM, global `readingModeDidChange`, highlight defaults, `dirtyWorkIDs`, Email teardown shipped; offscreen EPUB cancellation & grouped preface/afterword progress exclusion remain | `Ambrosia/Reader/` &bull; `Ambrosia/LibraryUI/Email/` &bull; `Ambrosia/Database/` | [docs/reader.md](../reader.md) &bull; [docs/annotations.md](../annotations.md) &bull; [docs/session-model.md](../session-model.md) |
| [`nectar-ambrosia-formatting-unification-plan.md`](undecided/nectar-ambrosia-formatting-unification-plan.md) | **Formatting & OTWArchive Cascade Unification (Partially implemented)**<br/>Preface border/spacing tokens and spacer/indent helpers shipped; CSS `@layer base, userstyle, workstyle, annotations;` cascade & `a.footnote` pill styling remain | `Ambrosia/Reader/` | [docs/reader.md](../reader.md) |
| [`nectar-feature-adoption-plan.md`](undecided/nectar-feature-adoption-plan.md) | **Nectar & Honeycrisp Feature Adoption (Partially implemented)**<br/>Live CSS var updates, `ThemePaletteStore`, `AnnotationBackupManager`, FTS snippets shipped; theme sample preview, CSS authoring guide, theme bundles, `SavedSearch` remain | `Ambrosia/Reader/` &bull; `Ambrosia/Preferences/` | [docs/reader.md](../reader.md) |
| [`fanfiction-archive-export-plan.md`](undecided/fanfiction-archive-export-plan.md) | **Fanfiction Archive Export (Active)**<br/>Spreadsheet catalog & structured EPUB directory/ZIP archive export | `Ambrosia/Utilities/` &bull; `Ambrosia/Database/` | [docs/epub-export.md](../epub-export.md) |
| [`settings-modernization-and-profiles-plan.md`](undecided/settings-modernization-and-profiles-plan.md) | **Settings Modernization & Profiles (Proposed)**<br/>Domain-grouped `Codable` preferences, `SettingsStorage` abstraction, schema migration, preset export/import, cascading per-work overrides | `Ambrosia/Reader/` &bull; `Ambrosia/Database/` | [docs/session-model.md](../session-model.md) &bull; [docs/testing.md](../testing.md) |
| [`reader-search-hardening-and-ergonomics-plan.md`](undecided/reader-search-hardening-and-ergonomics-plan.md) | **In-Reader Search Hardening & Ergonomics (Proposed 📋)**<br/>Hit contrast `!important`, zero-width regex guard, inline-markup snippets, `SearchIterator`, jump list, Float on Top | `Ambrosia/Reader/` &bull; `Ambrosia/Database/CalibreFTS/` | [docs/reader.md](../reader.md) &bull; [docs/calibre-fts.md](../calibre-fts.md) |
| [`fts-resilience-and-icloud-safety-plan.md`](undecided/fts-resilience-and-icloud-safety-plan.md) | **Index Self-Healing, Temp Cleanup & iCloud Safety (Proposed 📋)**<br/>Orphaned temp extraction cleanup, derived-index `SQLITE_CORRUPT` auto-reset, `NSFileCoordinator` / `.icloud` eviction-aware scanning | `Ambrosia/App/` &bull; `Ambrosia/Database/` | [docs/calibre-fts.md](../calibre-fts.md) &bull; [docs/metadb-and-migrations.md](../metadb-and-migrations.md) |
| [`obsidian-markdown-vault-export-plan.md`](undecided/obsidian-markdown-vault-export-plan.md) | **Idempotent Obsidian & Markdown Vault Export (Proposed 📋)**<br/>Phase 10 refinement: `NSOpenPanel` vault bookmark, YAML frontmatter, canonical wikilinks, non-destructive marker blocks | `Ambrosia/Utilities/` &bull; `Ambrosia/Annotations/` | [docs/annotations.md](../annotations.md) &bull; [docs/plans/roadmap.md](roadmap.md) |
| [`usb-ereader-sync-and-azw3-plan.md`](undecided/usb-ereader-sync-and-azw3-plan.md) | **USB E-Reader Sync & Pure-Swift AZW3 (Proposed 📋)**<br/>Direct Kindle MTP (`IOUSBHost`) & Kobo USB sync, pure-Swift EPUB 3 -> AZW3 conversion, manifest diffing | `Ambrosia/DeviceSync/` &bull; `Ambrosia/Utilities/` | [docs/epub-export.md](../epub-export.md) &bull; [docs/plans/roadmap.md](roadmap.md) |
| [`macos-system-integration-spotlight-intents-quicklook-plan.md`](undecided/macos-system-integration-spotlight-intents-quicklook-plan.md) | **macOS System Integration (Proposed 📋)**<br/>Core Spotlight metadata indexing, Book/Collection App Entities & Intents, Finder Quick Look EPUB extension | `Ambrosia/SystemIntegration/` &bull; `AmbrosiaQuickLook/` | [docs/session-model.md](../session-model.md) &bull; [docs/plans/roadmap.md](roadmap.md) |
| [`on-device-ai-reading-aids-plan.md`](undecided/on-device-ai-reading-aids-plan.md) | **On-Device Apple Intelligence Reading Aids (Proposed 📋)**<br/>macOS 26+ isolated `AIAssistantService`, WIP Chapter Recap, bounded passage Explain/Summarize with explicit save | `Ambrosia/Intelligence/` &bull; `Ambrosia/Reader/` | [docs/reader.md](../reader.md) &bull; [docs/guides/local-dev-references.md](../guides/local-dev-references.md) |
| [`ambrosia-nectar-library-seeding-plan.md`](undecided/ambrosia-nectar-library-seeding-plan.md) | **Ambrosia to Nectar Library Seeding (Proposed)**<br/>Filtered subset seeding (up to 70k works / ~30 GB) into Nectar | Cross-app | [docs/local-feed-server.md](../local-feed-server.md) |
| [`ambrosia-nectar-synced-architecture-plan.md`](undecided/ambrosia-nectar-synced-architecture-plan.md) | **Ambrosia ↔ Nectar Synced Architecture (Draft)**<br/>Shared `AO3Core` module and bidirectional metadata/state sync | Cross-app | [docs/guides/three-app-suite-framework.md](../guides/three-app-suite-framework.md) |

## Planning Registers and Guides

- [Architectural roadmap](roadmap.md): phases, dependencies, and strategic direction.
- [Not-yet-built register](not-yet-built.md): planned and intentionally unbuilt capabilities.
- [Xcode reader profiling guide](../guides/xcode-reader-performance-profiling.md): repeatable CPU, energy, WebKit, and memory profiling workflow.
- [Nectar and Honeycrisp suite guide](../guides/three-app-suite-framework.md): product boundaries and cross-app principles.
- [Local reference code index](../guides/local-dev-references.md): companion and reference repositories available in the maintainer's workspace.

---

## Finished Plan Archive (`docs/plans/finished/`)

### Recently closed plans

- [`new_ambrosia_implementation_plan.md`](finished/new_ambrosia_implementation_plan.md): P1–P3 remediation fixes (C FTS5 tokenizer buffer shrink, `LibraryIndexManager.relink` same-URL guard, `PassageDatabase` non-destructive open, `LocalFeedServer` null `ifa_addr` guard, `HTMLStripper`/UI/theme/EPUB export fixes, and regression tests).
- [`ambrosia_unified_implementation_plan.md`](finished/ambrosia_unified_implementation_plan.md), [`ui-unification-plan.md`](finished/ui-unification-plan.md), [`ui-conventions-proposal.md`](finished/ui-conventions-proposal.md), & [`fts-search-window-redesign-plan.md`](finished/fts-search-window-redesign-plan.md): `splitmix64` random sort, `AO3TagRole`, `ToolWindowController`, `WorkResultCardComponents`, "Search Book Text" FTS window redesign, `SettingsSnapshot` presets, and `ReaderPreferences+CSS`.
- [`ambrosia_blacklist_annotations_browser_filter_ribbon_plan.md`](finished/ambrosia_blacklist_annotations_browser_filter_ribbon_plan.md): Blacklist/whitelist `VisibilityRulesWindowController` + `LibraryVisibilityPolicy`, Annotations Browser deep-link jump, and `showFilterRibbon` toggle.
- [`ambrosia_phase_0_phase_1_implementation_plan.md`](finished/ambrosia_phase_0_phase_1_implementation_plan.md): Test hardening, `CustomColumnConfig` removal, `book_index.word_count` merge into `allAO3WordCounts()`, and filter evaluation contract fixes.
- [`ambrosia_metadb_collectionstore_audit_remediation_plan.md`](finished/ambrosia_metadb_collectionstore_audit_remediation_plan.md), [`ambrosia_additional_bugs_remediation_plan.md`](finished/ambrosia_additional_bugs_remediation_plan.md), & [`ambrosia_issues_remediation_plan.md`](finished/ambrosia_issues_remediation_plan.md): MetaDB/CollectionStore audit fixes, reader/search/library edge-case fixes, paragraph spacing, Nectar highlight parity, and clean-quit flushing.
- [`ambrosia_comprehensive_architecture_performance_review(1).md`](finished/ambrosia_comprehensive_architecture_performance_review(1).md) & [`ambrosia_performance_bug_fix_roadmap.md`](finished/ambrosia_performance_bug_fix_roadmap.md): PRs 1–13 and P0–P3 / F-01..F-61 architecture, safety, memory (`CacheRegistry`), and performance passes.
- [`library-row-scroll-optimization-plan.md`](finished/library-row-scroll-optimization-plan.md): Precomputed row display models, hoisted row popovers, and `LibraryItemTable` (`NSTableView`).
- [`ambrosia-annotations-nectar-parity-plan.md`](finished/ambrosia-annotations-nectar-parity-plan.md), [`nectar-ambrosia-highlight-unification-plan.md`](finished/nectar-ambrosia-highlight-unification-plan.md), & [`annotation-engine-and-browser-plan.md`](finished/annotation-engine-and-browser-plan.md): Hybrid W3C anchors, `annotations_fts`, `AnnotationsBrowserWindowController`, non-destructive text edits, `HighlightPalette`, and `AnnotationBackupManager`.
- [`ambrosia-transfer-gaps-fix-plan.md`](finished/ambrosia-transfer-gaps-fix-plan.md): `isRestricted`, `wire_version=2`, `additional_tags_json`, and `NectarEPUBParser`.
- [`epub-import-and-safe-trashing-plan.md`](finished/epub-import-and-safe-trashing-plan.md): `EPUBImportTriageEngine`, `CalibreImportManager`, and `CalibreTrashManager`.
- [`ui-theming-and-palettes-plan.md`](finished/ui-theming-and-palettes-plan.md) & [`theme-centralization-plan.md`](finished/theme-centralization-plan.md): `ThemePaletteStore`, `Theme`, `AppAppearance`, `AppAccentPalette`, `SurfacePalette`, `BadgeColorPalette`, and `HighlightPalette`.
- [`grouped-series-reader-display-fixes-plan.md`](finished/grouped-series-reader-display-fixes-plan.md): Chapter 2 title-page detection fix, optional standard AO3 afterword, grouped transitions, and transparent summary callouts.
- [`plan-canonical-facet-counts.md`](finished/plan-canonical-facet-counts.md): Canonical-deduped facet counts via `tag_canonical_map`.
- [`first-listed-position-filters-plan.md`](finished/first-listed-position-filters-plan.md): `firstRelationship`, `firstCharacter`, `relationshipCount`, and Level 1 variant normalizer.
- [`vibe-review-remediation-plan.md`](finished/vibe-review-remediation-plan.md), [`codebase-cleanup-plan.md`](finished/codebase-cleanup-plan.md), & [`test-gap-closure-plan.md`](finished/test-gap-closure-plan.md): CI, dead code removal, test gap closure, and docs hygiene.

- [`database-performance-and-query-pipeline-plan.md`](finished/database-performance-and-query-pipeline-plan.md): Database performance, universal paging cache, and AO3 decoupling.
- [`epub-repair-and-archival-normalization-plan.md`](finished/epub-repair-and-archival-normalization-plan.md): EPUB repair, archival normalization, and Calibre zero-corruption architecture.
- [`library-descriptions-series-membership-and-paging-plan.md`](finished/library-descriptions-series-membership-and-paging-plan.md): Description previews, series-scoped Like/Save for Later, stable result snapshots, and paging.

- [`ao3-metadata-extraction-consolidation-plan.md`](finished/ao3-metadata-extraction-consolidation-plan.md): Consolidated `parseWorkID`, shared `absoluteAO3URL`, and unified `findBylineAuthors` scanning across native AO3, external frontmatter engines, and library writers.
- [`ambrosia_formatting_prompt_future.md`](finished/ambrosia_formatting_prompt_future.md): Superseded design brief based on older reader and preference assumptions.
- [`ao3-epub3-export-modernization-plan.md`](finished/ao3-epub3-export-modernization-plan.md): EPUB 3 normalization is implemented and wired into export.
- [`incremental-filter-evaluation-plan.md`](finished/incremental-filter-evaluation-plan.md): Implemented behind the release gate documented in `docs/search-and-filter.md`.
- [`library-gui-stability-plan.md`](finished/library-gui-stability-plan.md): Historical audit; its central correctness fixes are now represented by the current UI and concurrency invariants.
- [`library-list-hosted-nstableview-plan.md`](finished/library-list-hosted-nstableview-plan.md): Superseded; list mode now uses a `ScrollView`/`VStack`, not the `List` assumed by this plan.
- [`phase12-local-semantic-hybrid-and-precision-search-plan.md`](finished/phase12-local-semantic-hybrid-and-precision-search-plan.md): Core semantic, hybrid, and precision search shipped; remaining UI embellishments were not part of the completed core.
- [`filter-ribbon-toolbar-and-tag-order-narrative-plan.md`](finished/filter-ribbon-toolbar-and-tag-order-narrative-plan.md): Shipped Tracks A, C, and B1; the deferred B2 work has its own current plan.
- [`tag-order-relevance-fixes-plan.md`](finished/tag-order-relevance-fixes-plan.md): Shipped tag-position relevance fixes and integration corrections.
- [`ui-hig-and-usability-remediation-plan.md`](finished/ui-hig-and-usability-remediation-plan.md): Implemented library and reader usability changes.

### 1. Core Architecture & Project Foundations
- [`project-ambrosia-origin-plan.md`](finished/project-ambrosia-origin-plan.md): Initial project architecture plan (Native macOS EPUB reader for Calibre fanfiction).
- [`documentation-architecture-plan.md`](finished/documentation-architecture-plan.md): Deconstructing the monolithic architecture doc into topic docs under `docs/`.
- [`quality-remediation-and-xcodegen-plan.md`](finished/quality-remediation-and-xcodegen-plan.md): Adopting XcodeGen (`project.yml`), SwiftFormat, and CI test pipeline.
- [`untested-modules-test-plan.md`](finished/untested-modules-test-plan.md): Adding unit tests for pure-logic modules (`MatchingSubqueryBuilder`, `LibraryFilterDebug`, `SeriesSpineMap`, `HTMLStripper`).
- [`homebrew-tap-plan.md`](finished/homebrew-tap-plan.md): Distribution and packaging via Homebrew Cask.
- [`ambrosia-implementation-plan.md`](finished/ambrosia-implementation-plan.md): Historical milestone implementation plan.
- [`ambrosia_cleanup_plan.md`](finished/ambrosia_cleanup_plan.md) & [`ambrosia_cleanup_plan2.md`](finished/ambrosia_cleanup_plan2.md): Codebase cleanup passes.

### 2. Database, State & Storage Consolidation
- [`phase1-database-consolidation-plan.md`](finished/phase1-database-consolidation-plan.md): **Roadmap Phase 1** &mdash; Eliminating SwiftData, moving `BookState` to `AmbrosiaMetaDB`, busy timeouts.
- [`calibre-dependency-reduction-plan.md`](finished/calibre-dependency-reduction-plan.md): Dual-database isolation (`metadata.db` read-only vs `ambrosia_meta.db` read/write).
- [`standalone-epub-folder-plan.md`](finished/standalone-epub-folder-plan.md): Standalone reading mode without Calibre dependency.
- [`library-storage-diagnostics-and-relocation-plan.md`](finished/library-storage-diagnostics-and-relocation-plan.md): Library path diagnostics, missing file repair, and relocation.
- [`phase4-state-concurrency-plan.md`](finished/phase4-state-concurrency-plan.md): **Roadmap Phase 4** &mdash; `@Observable` migration and Swift 6 strict concurrency.

### 3. UI Presentation, Layout & Collections
- [`phase2-presentation-unification-plan.md`](finished/phase2-presentation-unification-plan.md): **Roadmap Phase 2** &mdash; `LibraryDisplayController` unification across List and Email views.
- [`library-row-performance-fix-plan.md`](finished/library-row-performance-fix-plan.md): Clamped description height, static tag layout, and image decode bounds.
- [`collections-management-plan.md`](finished/collections-management-plan.md): Dynamic collections, sidebar UI, and selection tracking.
- [`phase6-app-lifecycle-monolith-deconstruction-plan.md`](finished/phase6-app-lifecycle-monolith-deconstruction-plan.md): **Roadmap Phase 6** &mdash; Ghost window elimination and AppKit lifecycle refactoring.
- [`ambrosia-bug-remediation-plan.md`](finished/ambrosia-bug-remediation-plan.md): Resolution blueprint for 10 UI/lifecycle tickets.

### 4. Search, Filtering & Caching
- [`phase5-search-facet-scalability-plan.md`](finished/phase5-search-facet-scalability-plan.md): **Roadmap Phase 5** &mdash; Facet debouncing, JSON ID sets (`SQLIDList`), and multi-token search parsing.
- [`calibre-native-fts-plan.md`](finished/calibre-native-fts-plan.md): Native Calibre FTS5 integration (`CalibreFTSLibrary`).
- [`search-and-filter-engine-plan.md`](finished/search-and-filter-engine-plan.md): Search query compiler, filter drawer expressions, and pill syntax.
- [`library-load-performance-and-caching-plan.md`](finished/library-load-performance-and-caching-plan.md) & [`ambrosia_caching_plan.md`](finished/ambrosia_caching_plan.md): Multi-tier LRU caching (`filterResultCache`, `pageCache`, `countCache`).
- [`filter-system-modernization-plan.md`](finished/filter-system-modernization-plan.md) & [`filter-system-modernization-and-sidebar-plan.md`](finished/filter-system-modernization-and-sidebar-plan.md): Normalizing tags into `book_tags` and sidebar integration.

### 5. Reader Engine, Formats & Feeds
- [`phase3-epub-reader-performance-plan.md`](finished/phase3-epub-reader-performance-plan.md): **Roadmap Phase 3** &mdash; Single-pass SwiftSoup sanitization, parallel chapter extraction, CSS variables.
- [`ambrosia_reader_fix_plan.md`](finished/ambrosia_reader_fix_plan.md): Reader layout, font-size adjustments, and WebKit integration fixes.
- [`ambrosia_series_fix_plan.md`](finished/ambrosia_series_fix_plan.md): Multi-work series spine mapping and cross-work reading continuity.
- [`external-fanfiction-metadata-extraction-plan.md`](finished/external-fanfiction-metadata-extraction-plan.md): Metadata parsers for FanFicFare, FicLab, and FicHub EPUBs.
- [`ambrosia-feed-transfer-phase0-findings.md`](finished/ambrosia-feed-transfer-phase0-findings.md): Large-collection transfer protocol via SQLite.
