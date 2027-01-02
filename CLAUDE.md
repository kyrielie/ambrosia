# Ambrosia docs index

Ambrosia is a native macOS EPUB reader for AO3-heavy Calibre libraries.
Use this file as a routing index: **read only the doc(s) relevant to your
task**, not the whole documentation set cover-to-cover.

## Read this first if you're fixing something in...

- **Anything — start here if you're new to the codebase** → `docs/overview.md` (product shape and stack; every other doc assumes you've read it)
- **Calibre's `metadata.db` (schema, read-only access, book/author/series/tag queries)** → `docs/calibre-library.md`
- **`ambrosia_meta.db` (collections, annotations, AO3 metadata, tag tables), or any migration** → `docs/metadb-and-migrations.md`
- **`BookState`/`ReadingGoal` (current persistence)** → `docs/metadb-and-migrations.md`; **historical SwiftData migration** → `docs/guides/swiftdata-migration-history.md`
- **`LibrarySession` (library open/close, registry, `ReaderPreferences`)** → `docs/session-model.md`
- **Full-text search (`fulltext:`), `CalibreFTSLibrary`, the Calibre-compatible FTS5 tokenizer in `Database/CalibreFTS`** → `docs/calibre-fts.md`
- **Search-bar parsing (`SearchQueryParser`), the filter drawer, or the AO3-style filter popup** → `docs/search-and-filter.md`
- **Filter system summary, architecture, and query pipelines** → `docs/filter-system-summary.md`
- **LRU caches (`filterResultCache`/`pageCache`/`countCache`), or list-vs-email reload coordination** → `docs/caching.md`
- **The library window shell, list/email/ranking modes, or collections** → `docs/library-ui.md`
- **Library/email selection behavior** → `docs/library-ui.md`
- **AO3 preface metadata extraction, tag canonicalization/synonyms** → `docs/ao3-metadata-extraction.md` (and see `docs/ao3_epub_html_reference.md` for the raw HTML shape this extractor parses; that file is local-only, see "Local-only files" below)
- **`EPUBParser` (zip/OPF/spine parsing, merged HTML, offset contract)** → `docs/epub-parsing.md`
- **EPUB export & modernization (EPUB 3 normalization, Calibre series handling, credits)** → `docs/epub-export.md`
- **`ReaderViewController`/`ReaderWindowController`, scroll vs. paginated mode, the CSS preference pipeline** → `docs/reader.md`
- **Highlights, point annotations, `HighlightBridge`** → `docs/annotations.md`
- **`LocalFeedServer`, `RSSPublishView`, the served RSS/JSON-feed/OPML routes** → `docs/local-feed-server.md` (and see historical `docs/plans/finished/ambrosia-feed-transfer-phase0-findings.md` for the `.sqlite`/large-collection transfer route)
- **`NSHostingView` inside AppKit, or an `async` closure that won't compile where you expect** → `docs/swiftui-appkit-bridging.md`
- **Any Swift 6 actor/`Task`/`async let` compile error, or "why is this cached value stale"** → `docs/concurrency-invariants.md`
- **"Does feature X exist yet?" or planned capabilities** → `docs/plans/not-yet-built.md` and `docs/plans/roadmap.md`
- **Implementation plans and historical design notes** → `docs/plans/README.md`; check plans against current code because they may be stale
- **Three-app suite framework (Honeycrisp, Ambrosia, Nectar)** → `docs/guides/three-app-suite-framework.md`
- **Nectar and Honeycrisp feature adoption strategy** → `docs/plans/undecided/nectar-feature-adoption-plan.md` (and `docs/plans/ambrosia-nectar-features-port-plan.md`)
- **Local Swift reference implementations (swiftreference, companion reader architectures)** → `docs/guides/local-dev-references.md`
- **Adding a test file, or "why didn't my new test run"** → `docs/testing.md`
- **Releases, packaging, DMG creation, and Homebrew tap dispatch** → `docs/testing.md` and `scripts/release-local.sh`
- **Profiling reader CPU, energy, WebKit, or memory in Xcode/Instruments** → `docs/guides/xcode-reader-performance-profiling.md`

If nothing above fits, grep the codebase before assuming it's
undocumented. See "Keeping this current" below.

## Conventions every doc here follows

- **Separate current behavior from design history.** Topic docs describe
  verified shipped behavior. Plans are disposable design context and may
  describe proposals, partial work, or an older implementation; verify them
  against current code before relying on them.
- **Cross-references by filename**, e.g. `see caching.md`, not "see
  above/below" — these docs are meant to be read individually, not as
  chapters of one long file.
- **Numbered invariants are cited, not restated, outside their home doc.**
  Each invariant lives in exactly one doc (its most specific applicable
  system doc, or `docs/concurrency-invariants.md` for repo-wide
  concurrency/build rules); other docs reference it by number and filename
  instead of copying its text, so a future edit only has one place to land.

## Keeping this current

**Project file:** `Ambrosia.xcodeproj` is generated from `project.yml` via
`xcodegen generate`. Add or remove a `.swift` file under `Ambrosia/` or
`AmbrosiaTests/`, then regenerate the project; do not hand-edit
`project.pbxproj`.

When changing a system below, update its topic doc in the same change if
the documented behavior or architecture changes:

| If your change touches... | Update... |
| --- | --- |
| `CalibreLibrary`'s schema assumptions, read-only connection handling, or bulk-fetch queries | `docs/calibre-library.md` |
| `AmbrosiaMetaDB` schema, `runMigrations`, `CollectionStore`, system collection bootstrapping | `docs/metadb-and-migrations.md` |
| `BookState`, `ReadingGoal`, or reading progress persistence | `docs/metadb-and-migrations.md` |
| `LibrarySession`'s open/close lifecycle, `LibraryRegistry`, `ReaderPreferences` | `docs/session-model.md` |
| `CalibreFTSLibrary`, anything under `Ambrosia/Database/CalibreFTS/` (tokenizer, registration, FTS query layer) | `docs/calibre-fts.md` |
| `SearchQueryParser`, `FilterBuilder`, `FilterExpression`/`FilterRule`, the AO3 filter popup, `TagExpansionResolver` | `docs/search-and-filter.md` |
| `filterResultCache`/`pageCache`/`countCache`/`groupAwareCountCache`, `LibraryFilterDebug`, `suppressNextReloadToken` | `docs/caching.md` |
| `LibraryWindowController`, `LibraryRootView`, `EmailLibraryViewController`, `BookListRow`/`SeriesListRow`/`FlowLayout`, collections UI | `docs/library-ui.md` |
| `AO3MetadataExtractor`, `AO3MetadataRecord`, `canonical_tags`/`tag_synonyms`/`tag_parent_links` | `docs/ao3-metadata-extraction.md` |
| `EPUBParser` and its extensions (including `parseTOC`), the UTF-16 offset contract | `docs/epub-parsing.md` |
| `ReaderViewController`, `ReaderWindowController`, `PaginationEngine`/`PaginationJS`, `ReaderPreferences.css`, `TOCSidebarView`/`TOCPanelEntry` | `docs/reader.md` |
| `Annotation`, `AnnotationSidebarView`, `AnnotationPopover`, `HighlightBridge`, `AnnotationExportManager` | `docs/annotations.md` |
| `LocalFeedServer`, `RSSPublishView`, `GzipEncoder`, `NectarBackupExporter`, `NectarBackupImporter`, `NectarMetadataImportSheet` | `docs/local-feed-server.md` |
| `NSHostingView` usage, `sizingOptions`, any new async-closure-at-call-site pattern | `docs/swiftui-appkit-bridging.md` |
| Changes to actor/task lifecycle or repo-wide concurrency/build invariants | `docs/concurrency-invariants.md` |
| Shipping something listed as not-yet-built | Update the owning system doc; updating the planning register is optional |
| `.swiftlint.yml` rules (adding/disabling a rule, changing thresholds), or a new accepted force-unwrap exception | `docs/overview.md`'s "Repo-wide engineering rules" (Invariant 12) |
| Adding an `AmbrosiaTests/` file, or changing what CI verifies about test-file wiring | `docs/testing.md` |
| Packaging, local release pipeline, DMG creation, or Homebrew tap dispatch | `docs/testing.md` and `scripts/release-local.sh` |
| Xcode/Instruments profiling workflow for CPU, energy, WebKit, or memory | `docs/guides/xcode-reader-performance-profiling.md` |
| Local reference repositories, architectural models from companion apps | `docs/guides/local-dev-references.md` |
| Strategic direction or implementation design | `docs/plans/roadmap.md`, `docs/plans/README.md`, and any relevant plan for context; update current behavior in its topic doc |

For a new system or cross-cutting concern, add or update an appropriate
topic doc and add it to the routing list above and this table. Keep
cross-references current when they become inaccurate. Before relying on a
plan or citing it in a code comment, confirm it exists and verify its relevant
assumptions against current code. Plans are references, not current contracts.

## Structural boundaries

Ambrosia follows a 5-layer unidirectional architecture: App Shell (`Ambrosia/App/`, `LibraryRouter`) -> Presentation Surfaces (`LibraryUI/`, `Reader/`, `Preferences/`, `AmbrosiaWidgets/`) -> Domain Coordinators (`LibrarySession`, `LibraryDisplayController`, `ReaderProgressTracker`, `ReaderSearchCoordinator`) -> Storage Actors & Domain Stores (`CalibreLibrary`, `AmbrosiaMetaDB`, `AmbrosiaMetaDBReader`, `Ambrosia/Database/Stores/`) -> Pure Shared Packages (`Modules/AmbrosiaShared`, `Modules/AmbrosiaQuery`, `Modules/AO3EPUBKit` including `EPUBParser`, sanitizer, merged-document builder, preface builder, normalizer, omnibus builder, and `AO3LinkParser`).

- Do not add new feature state or orchestration directly into large coordinator types (`LibrarySession`, `CalibreLibrary`, `LibraryDisplayController`, `LibraryWindowController`, `ReaderViewController`, `DataSettingsTab`, `WidgetSnapshot`, `WidgetSnapshotWriter`). Extract a dedicated collaborator type, `@Observable` view model, or domain store facade with explicit inputs instead of adding `+Extension.swift` files that share mutable state.
- Do not reference `AppDelegate.shared` outside `Ambrosia/App/`; use `LibraryRouter` (or `ReaderHostContext` inside `Ambrosia/Reader/`).
- Keep pure math, formatting, and non-UI engines in `Modules/AmbrosiaShared` so they run hostless in `AmbrosiaLogicTests`.
- `.swiftlint.yml` enforces `file_length` and `type_body_length` at `warning: 1200` / `error: 1500` with zero `file_length`/`type_body_length` disables across production code. `scripts/check-architecture.sh` (invoked by `test.sh`) enforces these boundary rules automatically.
- Keep List mode (`LibraryRootView`) and Email/Split mode (`EmailLibraryViewController` + `EmailSidebarViewController`) at full feature parity by adding new row actions, context menu items, and keyboard commands once in `LibraryDisplayController+RowActions.swift`, `LibraryContextMenuBuilder.swift`, and `LibraryCommandHandler.swift` instead of duplicating logic per mode.
- Keep WebKit navigation/message handling, toolbar construction, session state/coordination, scroll HTML assembly, cosmetic CSS updates, and floating panel layout inside `ReaderWebViewDelegateProxy`/`ReaderWebViewBridge`, `ReaderToolbarController`, `ReaderSessionState`/`ReaderCoordinator`/`ReaderSurfaceCommandPort`, `NamedTaskSlotRegistry`, `ReaderDocumentLoader`, `ReaderStyleInjector`, and `ReaderPanelCoordinator` instead of growing `ReaderViewController` or `ReaderWindowController`. Prefer typed per-domain store files under `Ambrosia/Database/Stores/` (`AnnotationStore`, `AO3MetadataStore`, `ReadingHistoryStore`, `VisibilityRuleStore`, `LibraryMaintenanceStore`) over raw `metaDB` calls in `LibraryUI/`.

## Local-only files

`docs/ao3_epub_html_reference.md` is listed in `.gitignore` on purpose: it
contains material that is not open source and must not be committed or
published. It exists in the maintainer's working tree and is included by
`pack_repo.sh`, but it will be absent from a fresh clone and from CI.
Consequences for anyone (human or AI) working here:

- Do not rely on it being present. If it is missing, derive fixture HTML from
  the extractor code in `AO3MetadataExtractor.swift` and the existing tests.
- Do not copy its text into a tracked doc, a test fixture, or a code comment.
  Tests must use synthetic fixture HTML written for this repo.
- Docs that mention it (this file, `docs/testing.md`,
  `docs/ao3-metadata-extraction.md`) should say it is local-only.

`AGENTS.md` is also gitignored (local tooling instructions only).
