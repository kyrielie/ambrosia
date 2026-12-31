# Overview and stack

Scope: the one-paragraph product shape and the concrete framework/package
list an engineer needs before touching anything else. Every other doc in
this index assumes you've read this one. For user-facing feature
description and build/install instructions, see `README.md` at the repo
root instead — this doc is the engineer-facing complement, not a
replacement.

---

## Product Shape

Ambrosia is a native macOS EPUB reader for AO3-heavy Calibre libraries.

- Target: macOS 15.0+ (standardized in `project.yml`).
- Calibre is the source of truth for book metadata and EPUB files.
- Calibre `metadata.db` is opened read-only for normal browsing and querying, while explicit user-initiated import/trash flows (`CalibreImportManager` / `CalibreTrashManager`) mutate it.
- Calibre `full-text-search.db` is opened read-write for indexing, compaction, and clearing because it is regenerable from local EPUBs.
- Modal dialogs and utility sheets are presented window-modally via `WindowSheetPresenter` rather than blocking the app event loop with `NSApplication.runModal()`.
- App-owned state is stored outside the Calibre library.
- Publisher CSS/scripts are stripped; reader styling is app/user controlled.
- Reader is custom `WKWebView` plus injected JavaScript. No Readium.
- No sandboxing or cloud sync. Optional LAN OPDS/Atom feed serving is provided by `LocalFeedServer` / `OPDSCatalogHandler` when explicitly enabled by the user.


---

## Stack

- App lifecycle/windowing: SwiftUI `App` plus AppKit `NSApplicationDelegate`, `NSWindowController`, and `NSViewController`.
- UI: AppKit shell with SwiftUI content hosted through `NSHostingView`/`NSHostingController`.
- Calibre DB: SQLite.swift 0.16.0, read-only.
- Per-library app DB: `AmbrosiaMetaDB` actor, writable SQLite (WAL mode), under `~/Library/Application Support/Ambrosia/libraries/<hash>/ambrosia_meta.db`. Stores collections, annotations, AO3 metadata, reading history, and unified `BookState`/`ReadingGoal` (legacy SwiftData store was completely eliminated in Phase 1).
- EPUB parsing: ZIPFoundation 0.9.20, `NSXMLParser`, and single-pass `SwiftSoup` DOM transformation (Phase 3).
- AO3 HTML parsing: SwiftSoup 2.13.6.
- Rendering: `WKWebView`.
- Networking: FlyingFox 0.27.0 for `LocalFeedServer` and `WidgetLoopbackServer`.
- Widget loopback trust boundary (D10): `WidgetLoopbackServer` binds strictly to `127.0.0.1:41927` and exposes `GET /widget-snapshot.json` and a whitelisted `POST /widget-action` endpoint (`toggleLike` / `toggleReadLater` on `(libraryHash, calibreID)`, `Cache-Control: no-store`) with no authentication by design so sandboxed WidgetKit extensions can fetch snapshots and toggle Like/Read Later without triggering macOS 15+ App Group TCC prompts. It never binds to non-loopback interfaces and is reachable only by same-host local processes.
- Packages: SQLite.swift 0.16.0, ZIPFoundation 0.9.20, SwiftSoup 2.13.6, FlyingFox 0.27.0.

---

## Repo-wide engineering rules

12. Force-unwraps are prohibited in any code path reachable from database read results. Use `guard let` with a logged fallback, or propagate the error. Enforced by `.swiftlint.yml`'s `force_unwrapping` rule (not disabled) and CI's `swiftlint lint --strict` step. Fixed known instance: `LibrarySession.extractOneBook`'s `indexedRecord!` (see `swiftdata-store.md`/`LibrarySession.swift`) now uses `guard let` with a diagnostic-logged failure outcome. This does not apply to implicitly-unwrapped `NSView`/`NSViewController` properties set up in `loadView`/`viewDidLoad` (e.g. `ReaderViewController.webView: ReaderMenuWebView!`, `EmailSidebarViewController.tableView: NSTableView!`) — that is standard AppKit view-lifecycle practice, not a DB-read-reachable force-unwrap, and is an accepted, intentional exception to this rule.

13. All diagnostic `print` calls must be wrapped in `#if DEBUG` or removed before shipping. `Thread.callStackSymbols` must never be called outside `#if DEBUG` blocks.

14. Do not hand-edit `Package.resolved`; manage package requirements in `project.yml`, then run `xcodegen generate`.

15. `.swiftlint.yml` caps `file_length` and `type_body_length` at `warning: 1200` / `error: 1500` (ratcheted down from `2000/3000` and `1600/2500`) with zero `file_length`/`type_body_length` disables across production code; all Swift files stay under 1200 lines.

---

## Pass 7 Remediation Notes (Widgets, Networking & Helper Consolidation)

- `WidgetLoopbackServer` validates `POST /widget-action` requests against cross-origin `Origin` headers, non-loopback `Host` headers, non-`application/json` `Content-Type`, and payloads over 4 KB (`maxActionBodyBytes = 4096`), tracks `lastBindError`, and guards `updateCachedPayload(_:generation:)` with a monotonic generation token so stale `clearSnapshot()` calls cannot overwrite newer snapshots.
- `WidgetRatingCeilingPreference` and `WidgetDefaultStylePreference` live alongside `WidgetPreferences` in `Ambrosia/SystemIntegration/WidgetPreferences.swift`.
- `String.nilIfEmpty` and `String.firstRegexCapture(in:pattern:)` are consolidated in `Ambrosia/Utilities/String+Utilities.swift`.

## Architecture Guardrails (Phases A to C)

- Cross-window and app-shell navigation outside `Ambrosia/App/` routes through `LibraryRouter` (`Ambrosia/App/LibraryRouter.swift`) and `ReaderHostContext` (`Ambrosia/Reader/ReaderHostContext.swift`), with zero `AppDelegate.shared` reach-throughs in `LibraryUI/`, `Reader/`, `Preferences/`, `Networking/`, `Database/`, or `Utilities/`.
- `Ambrosia/Database/Stores/MetaDomainStores.swift` exposes narrow `Sendable` domain store facades (`AnnotationStore`, `AO3MetadataStore`, `ReadingHistoryStore`, `VisibilityRuleStore`, `LibraryMaintenanceStore`) over `AmbrosiaMetaDB` and `AmbrosiaMetaDBReader`.
- `LibraryPreferences` (`Ambrosia/Preferences/LibraryPreferences.swift`) and `ReaderPreferenceTypes` (`Ambrosia/Preferences/ReaderPreferenceTypes.swift`) separate library/feed/search preferences from reader typography and layout settings.
- Pure engines (`DateFormatters`, `VectorMath`, `ReadingGoalCalculator`, `WordCountFormatting`, `TypoDistance`) live in `Modules/AmbrosiaShared` and are tested hostless in `AmbrosiaLogicTests`.
- `scripts/check-architecture.sh` (run automatically by `test.sh`) verifies zero `AppDelegate.shared` escapes, zero `SwiftUI` imports in `Ambrosia/Database/`, zero `AppKit` imports in `Ambrosia/Database/MetaDB/` or `Ambrosia/Database/Stores/`, and zero `file_length`/`type_body_length` SwiftLint disables.
