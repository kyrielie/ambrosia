# Reader Quality, Energy, Memory & Progress Improvements (Proposed)

## Goal

Resolve the reported reader issues across typography, reading-mode scope,
progress, annotation appearance, energy use, and memory. Keep reading behavior
consistent across EPUBs while preserving correct handling of ordinary EPUBs,
default AO3 EPUBs, and multi-work series.

This is an investigation-first plan. The current source identifies plausible
costs, but no live process sample was available during the review, so none is
yet confirmed as the cause of the reported energy impact or ~0.5 GB footprint.

## Verified source behavior and candidates

### Reader lifecycle and memory

- Email selection replaces the right-pane `ReaderViewController`; it removes
  the previous split-view item and detaches the previous controller from its
  parent. The controller's `viewWillDisappear` invalidates its save timer,
  removes event/window observers, closes reader panels and popovers, and
  flushes progress. Message handlers use a weak proxy, avoiding the common
  `WKWebView` handler retain cycle.
- The Email path therefore does not visibly keep a list of past controllers.
  There is, however, an in-flight load retention path described below; verify
  deallocation and WebKit process memory after cancellation is fixed before
  concluding that repeated selection is leak-free.
- `ReaderViewController.viewDidLoad()` starts EPUB parsing/image extraction in
  an untracked `Task.detached(priority: .userInitiated)`. The task upgrades a
  weak controller reference to a strong one and keeps it through `loadEPUB()`;
  `viewWillDisappear()` does not cancel it. Rapid Email selection changes or
  closing a reader while a large EPUB/series is loading can therefore leave
  old EPUB parse and image extraction work running offscreen, retaining its
  controller, parsers, and WebView until the task completes. This is a
  confirmed cancellation gap and a plausible source of CPU/memory bursts.
- Each reader retains its parsed work data and a `currentHTML` string while
  WebKit holds the rendered DOM. For a series, Ambrosia parses all works and
  merges their content for the reader. This duplication is a credible peak
  memory cost, amplified by multiple open reader windows.
- `PassageDatabase` opens with `mmap_size = 2 GB`, a 64 MB SQLite page cache,
  and in-memory temp storage. The mmap limit is not itself evidence of 2 GB
  resident memory, but memory mapping and actual resident pages should be
  measured. Semantic search may add other costs and should be profiled as a
  separate feature-on/off comparison.
- `ReaderViewController.startAutoSave()` is called after each document load
  and installs a repeating five-second timer. Each loaded reader therefore
  periodically calls `flushPosition()`, even when the user is idle. The timer
  is invalidated in `viewWillDisappear`. Measure how often that flush reaches
  the database and whether it creates measurable wakeups or energy use.
- Each `flushPosition()` currently snapshots every cached work state, writes
  every state to `ambrosia_meta.db`, posts `.bookStateDidChange` for every
  work, and calls `onReadingProgressChanged`, even if no position changed.
  This is repeated work every five seconds for each loaded reader and is a
  concrete priority to eliminate or gate on dirty state. For a series, one
  timer tick can write and notify for multiple works.
- Opening a library eagerly creates `SemanticSearchEngine`, requests Apple's
  English `NLEmbedding`, and starts `load(from:)` regardless of whether the
  semantic-search preference is enabled. `VectorStore.read` maps the vector
  file and then copies every float into a new `[Float]`; a large index can
  therefore add substantial resident memory and a load-time CPU/memory burst.
  This is a stronger source-level memory candidate than the mmap limit alone.
- The passage-query CoreML model is loaded lazily on first query, but the
  semantic vector matrix above is loaded on every library open when present.
  Compare both components independently and avoid conflating them.
- Library open also schedules AO3 metadata extraction, Calibre series seeding,
  suggestion snapshot construction, and database pruning. These are finite,
  fingerprint-gated/background jobs, but measure their CPU windows and make
  sure they complete, cancel on library switch/close, and stay at utility or
  background priority.
- `DatabaseMaintenanceCoordinator` holds a process activity assertion with
  `.userInitiated` and `.idleSystemSleepDisabled` while any maintenance token
  is active. Current callers use `withMaintenance`/`defer`, so normal
  completion releases it; still include active-operation age and assertion
  ownership in diagnostics. A stuck task can keep the app from sleeping and
  make otherwise low-priority work more visible while the app is inactive.
- Scroll updates use `requestAnimationFrame` and a JS message handler. Confirm
  updates are event-driven and throttled, and that no callback loop remains
  active while the reader is idle or hidden.

### Local app comparison and WebKit assessment

- The local `swiftreference/swiftepub/epub-reader-light` reference creates and
  owns a `WKWebView` in a long-lived `WebManager`; its reader source has no
  repeating save timer or polling loop. `swiftreference/swiftepub/Rede` also
  uses `WKWebView` for EPUB rendering and exposes a process-termination
  recovery delegate. These references support treating WebKit as an acceptable
  rendering engine while paying attention to view lifetime and injected work.
- `swiftreference/swiftepub/readest` uses a Tauri webview/Chromium-based
  desktop architecture, so it is not a like-for-like CPU baseline for a native
  macOS WKWebView reader. It is useful only as an architectural comparison.
- These source comparisons cannot establish relative runtime energy. Ambrosia
  renders long, locally merged EPUB DOMs, runs pagination and annotation
  scripts, and currently replaces the Email reader controller on every
  selection. Compare process CPU, wakeups, and memory under equivalent
  idle/selection scenarios before attributing the difference to WebKit.
- WebKit renders web content out of process. Apple's documentation says a
  web view may get its own content process until an implementation-defined
  limit, after which views can share a process; therefore include WebKit
  helper process count and aggregate footprint in reader-window scaling
  captures. Do not assume one `WKWebView` equals one fixed process, or try to
  force process sharing as a first-line optimization.
- Calibre's main EPUB viewer uses Qt WebEngine (`QWebEngineView`), a Chromium
  embedding. Switching engines would not remove the cost of a full browser
  engine and would be a large reader rewrite. Keep WebKit unless profiling
  identifies a specific WebKit workload or lifecycle issue that can be
  reduced without losing reader behavior.

### AO3 story-spine progress

- Paginated progress currently treats all spine items in a work as equal
  weight: `(localSpineIndex + withinSpineFraction) / spineCount`.
- TOC synthesis already recognizes preface/title-card and afterword/end-note
  clues, but this is presentation-oriented classification, not a reusable
  content-spine policy. EPUB navigation entries can omit some spine items.
- `SeriesSpineMap` already maps global indexes to `(workIndex, localIndex)`.
  Any content-spine mask must be built per work and then applied through that
  mapping. Do not treat a series as one flat EPUB: every included work has its
  own preface and afterword boundaries.
- Use structural AO3 evidence to identify the default AO3 EPUB layout (for
  example the AO3 `#preface` metadata structure/title card plus expected
  first/last spine roles). For a confirmed default AO3 EPUB, the user's rule
  is explicit: first and last spine items are preface and afterword. For
  non-default or uncertain EPUBs, keep all spines in the progress denominator
  unless there is reliable semantic evidence to exclude a spine. Handle
  single-spine and two-spine works without producing division by zero or
  silently excluding all content.

### Paragraph layout and reader-mode scope

- Ambrosia currently has no paragraph-spacing preference. Regular paragraph
  margins come from the EPUB, so books can have visibly different paragraph
  gaps even when blank spacer paragraphs are collapsed.
- The spacer toggle tags blank `<p>` nodes and collapses them to zero height;
  it does not normalize ordinary paragraph margins. Define paragraph spacing
  as a reader preference and ensure publisher CSS cannot override it. Keep
  spacer collapse independently configurable, while documenting that when it
  is enabled the configured paragraph spacing becomes the primary prose gap.
- `defaultReadingMode` is a persisted startup default. A live mode switch only
  changes the current `ReaderViewController`, leaving other open readers and
  the startup default unchanged. Make scope explicit and adopt global
  behavior for the reader-mode toggle: update the persisted default and apply
  the selected mode to all open reader controllers, including the Email inline
  reader. New windows then inherit the same mode. Avoid reloads when a
  controller is already in that mode.

### Annotation appearance

- Edit-only annotations currently receive a dotted bottom border, which
  renders as an underline. Remove that decoration so text edits do not add an
  underline to the reading text.
- Creating a text edit currently starts with `hasHighlight == true`. Make the
  keep-highlight control default off for a newly created edit. Preserve the
  saved value when reopening/editing an existing annotation; changing the
  default must not silently rewrite older annotations.
- Ambrosia and Nectar should share the same semantic highlight palette and
  rendering behavior. Audit Nectar's current source of truth for palette
  colors, opacity, overlap treatment, corner radius, multi-line fragment
  behavior, dark appearance, and edit-only styling. Compare all palette
  values and states against Ambrosia, then align Ambrosia to Nectar rather
  than maintaining independently drifting sets. Reuse shared definitions if
  repository boundaries support it; otherwise add parity tests/fixtures.
- Mirror Nectar's overlap behavior for overlapping highlights. Any overlap
  decoration applies only to overlapping highlights, never edit-only spans.

## Plan

### Phase 1 — Capture a repeatable runtime baseline

1. Add a documented profiling recipe for a Release build using Instruments:
   Time Profiler, Allocations, VM Tracker, and Energy Log. Capture Ambrosia,
   `com.apple.WebKit.WebContent`, and WebKit networking/helper processes as a
   group; Activity Monitor's Ambrosia row alone can undercount WebKit work.
2. Record CPU, wakeups, energy impact, physical footprint, dirty memory, and
   WebKit process memory at these checkpoints: launch idle; library open and
   background indexing complete; idle with no reader; one Email reader open;
   Email selection changed 20 times; reader closed; paginated single book;
   series reader; semantic search enabled and disabled.
3. Add temporary DEBUG signposts/counters for reader construction/deinit,
   `WKWebView` construction/deinit, EPUB parse duration/bytes, HTML byte count,
   image extraction bytes/count, active save timers, and outstanding progress
   writes. Keep diagnostics opt-in or DEBUG-only and remove noisy per-event
   logging after diagnosis.
4. Classify energy by stack and process before optimizing. If CPU is quiet but
   footprint is high, prioritize VM/retention evidence. If CPU/wakeups persist
   while idle, identify the repeating stack and its owner first.
5. Compare the same sampling window with a minimal `swiftreference` WKWebView
   EPUB reader and Ambrosia open and idle, with matching window visibility
   where possible. Include WebKit child processes. Treat this as directional
   evidence only because the reference apps render different content and may
   not have equivalent functionality.

### Phase 2 — Prove teardown and bound reader memory

1. Add lifecycle verification for Email selection replacement and reader
   window close: old controller and WebView should deallocate after pending
   save work completes; timers, KVO/notification observers, event monitors,
   popovers, and JS callbacks must not survive.
2. Store the EPUB-load task handle and cancel it when a reader disappears,
   is replaced, or is deinitialized. Thread cancellation through per-work
   parsing and image extraction loops; check cancellation between archive
   entries and before publishing results to the controller. Use utility
   priority for speculative Email-pane loads and user-initiated priority only
   for an explicitly opened reader. Do not cancel a load that is still owned
   by a visible reader.
3. If WebKit retains pages after controller teardown, explicitly stop loading,
   clear delegates/handlers where safe, and navigate to an empty document or
   otherwise release the WebView at the ownership boundary. Confirm this
   reduces WebKit resident memory without breaking progress persistence.
4. Measure the retained object graph for parsed EPUB data and merged HTML. If
   both source fragments and merged strings are retained, release raw/parser
   data after document construction where no later feature needs it. For
   series, assess lazy parsing/loading of the active work as a later
   architectural option; do not trade this in until navigation and global
   annotation offsets are accounted for.
5. Profile semantic-index opening and querying. If mmap residency, copied
   vectors, or SQLite cache contributes materially while idle, make index
   access lazy or reduce cache sizing based on measured query performance and
   memory pressure. Load `SemanticSearchEngine`, its `NLEmbedding`, and the
   vector matrix only when semantic search is enabled and needed. If vector
   copying is a major cost, use a mapped/owned storage design that avoids the
   full mapped-file-to-heap copy; retain an explicit memory budget and measure
   search latency after changes.
6. Measure the active five-second AutoSave timer and its database writes.
   Track whether a work's position changed since its last successful save.
   Persist and post progress notifications only for dirty work states, and
   invoke the UI callback only when displayed progress changed. Prefer
   save-on-position-change with a debounce plus save-on-disappear; retain a
   periodic fallback only if runtime evidence shows it is needed. Ensure
   there is at most one timer per visible reader and no timer in a hidden
   Email reader.
7. Include `DatabaseMaintenanceCoordinator.shared.activeOperations` and the
   acquired `ProcessInfo` activity assertion in diagnostics. Verify every
   maintenance path releases its token on success, failure, cancellation, and
   library close; log/report unusually old active tokens so App Nap suppression
   cannot silently outlive the work.

### Phase 3 — Identify AO3 story spines and compute progress

1. Introduce a per-work `ReadingContentSpines`/equivalent value that records
   eligible local spine indexes, classification source, and confidence. Keep
   classification separate from TOC labels.
2. Classify confirmed default AO3 EPUBs using structural evidence from the
   EPUB (AO3 preface/title-card structure and standard first/last positions).
   For these works, exclude local index `0` and `count - 1` from the progress
   denominator, as requested.
3. For non-default EPUBs, exclude a spine only when reliable structural or
   semantic metadata identifies it as preface/title page or afterword/end
   notes. Otherwise count it as content. Keep current all-spine behavior as
   the safe fallback.
4. Define edge cases explicitly: one spine remains eligible; two-spine
   confirmed AO3 books need a safe fallback (include both, since excluding
   both would have no story spine); empty spine is zero progress. Consider
   excluded boundary-spine positions as 0% before story and 100% after story
   only when that mapping is coherent with resume behavior; otherwise clamp
   reported progress to the story interval.
5. In series, build the classification independently for each work and use
   `SeriesSpineMap` to resolve the active global index. Persist each work's
   own progress using only that work's eligible spine count. Do not let one
   work's boundaries exclude an adjacent work's first/last spine.
6. Keep chapter/page navigation unchanged. Progress classification should
   affect only percentage estimation and any UI explicitly labeled as story
   percentage, not TOC entries, navigation availability, saved local spine
   index, or annotation offsets.

### Phase 4 — Validate and document

1. Add focused tests for AO3 default detection, uncertain/non-AO3 fallback,
   title cards, afterword headings, missing nav entries, 1/2/3+ spine works,
   and series with multiple independently classified works.
2. Compare stored and displayed percentages before/after for boundary,
   mid-story, and completed positions, including resume between scroll and
   paginated modes.
3. Repeat Phase 1 captures. Report energy and memory deltas with machine/build
   details; require that idle CPU/wakeups settle and repeated Email selections
   do not produce monotonic retained-memory growth.
4. Update `docs/reader.md`, `docs/session-model.md`, and `docs/testing.md` for
   the shipped lifecycle, progress contract, profiling recipe, and tests.

### Phase 5 — Normalize paragraph spacing and mode scope

1. Add a persisted `paragraphSpacing` reader preference with a bounded range
   and a neutral default consistent with current Ambrosia typography. Apply it
   as a CSS variable to prose paragraphs with enough precedence over
   publisher CSS. Keep headings, lists, quotations, preface cards, and other
   semantic blocks intentionally styled rather than applying prose spacing
   indiscriminately to every `<p>`.
2. Keep `collapseSpacerParagraphs` as a separate structural setting. Verify
   whitespace-only, `<br>`-only, non-breaking-space, childless, and mixed
   content paragraphs; do not collapse a paragraph containing meaningful
   text or inline content.
3. Route spacing updates through the cosmetic CSS path where possible. If a
   new preference requires a rule whose presence is conditional, extend the
   existing CSS rule-gate/reload behavior. Verify paginated layout reflows and
   recomputes its column count after a spacing change.
4. Route reader mode changes through one shared mode coordinator. Update the
   persisted default and notify all open standalone/series reader windows and
   the Email inline reader. Save each reader's position before switching and
   use existing restore logic; guard against duplicate notifications/reloads.

### Phase 6 — Align annotations with Nectar

1. Audit Nectar's current highlight palette and rendering implementation,
   including light/dark colors, opacity, fragment decoration, overlaps, and
   edit-only annotations. Record the source files and exact parity contract
   in `docs/annotations.md`.
2. Make a newly created edit default to no retained highlight. Ensure a
   normal highlight remains enabled by default, and existing annotations
   initialize the control from their persisted `hasHighlight` value.
3. Remove the dotted border from `.ambrosia-edit-only`; edit-only spans must
   not underline or otherwise alter text styling. Mirror Nectar's intended
   neutral edit appearance.
4. Align Ambrosia highlight palette values and overlap rendering with Nectar.
   Add parity checks for each palette in light/dark appearance and for
   overlapping versus edit-only annotations. Retain existing annotation
   colors and migration behavior unless an explicit migration is required.

### Phase 7 — Validate all reported reader issues

1. Verify paragraph spacing and collapsed-spacer combinations in scroll and
   paginated mode across representative AO3, non-AO3, and publisher-styled
   EPUBs. Verify spacing applies to every open reader.
2. Verify a mode change updates all open reader surfaces and persists across
   relaunch, without losing position or causing repeated structural reloads.
3. Verify Nectar/Ambrosia annotation appearance parity for every palette,
   light/dark mode, overlap cases, creation defaults, and existing edits.
4. Update `docs/reader.md`, `docs/annotations.md`, `docs/session-model.md`,
   and `docs/testing.md` for shipped behavior, profiling, preference scope,
   progress contract, and verification coverage.

## Acceptance criteria

- After startup/background tasks settle with no active user work, Ambrosia has
  no unexplained recurring CPU activity or high-frequency wakeups.
- Repeated Email work selection does not cause a monotonic increase in live
  reader controllers/WebViews or retained memory after settling.
- Memory reductions are measured in both Ambrosia and WebKit processes, not
  inferred from controller deallocation alone.
- Confirmed default AO3 EPUBs exclude the first and last spine from story
  progress for single works and independently for each work in a series.
- Uncertain and non-default EPUBs do not lose presumed story content; all
  degenerate spine counts have defined progress behavior.
- Navigation, reading-position resume, annotations, and scroll-mode progress
  remain correct.
- Paragraph spacing is user-adjustable, consistent across EPUB publisher CSS,
  and compatible with the independent collapsed-spacer setting.
- A reader-mode change updates every open Ambrosia reader surface and the
  persisted default used by future reader windows.
- New text edits default to no highlight and have no underline; existing
  annotations retain their stored choices.
- Ambrosia highlight colors and rendering states match Nectar's documented
  parity contract.

## Relevant implementation points

- `Ambrosia/Reader/ReaderViewController.swift`
- `Ambrosia/Reader/ReaderWindowController.swift`
- `Ambrosia/Reader/EPUBParser.swift`
- `Ambrosia/Reader/EPUBParser+ImagesAndTOC.swift`
- `Ambrosia/Reader/SeriesSpineMap.swift`
- `Ambrosia/LibraryUI/Email/EmailLibraryViewController.swift`
- `Ambrosia/Database/Passages/PassageDatabase.swift`
- `Ambrosia/Database/LibrarySession.swift`
- `Ambrosia/Reader/ReaderPreferences.swift`
- `Ambrosia/Reader/AnnotationPopover.swift`
- `Ambrosia/Reader/AnnotationEngineJS.swift`
- `Ambrosia/Reader/HighlightPalette.swift`
- Nectar annotation palette and rendering sources
- `docs/reader.md`, `docs/annotations.md`, `docs/session-model.md`,
  `docs/testing.md`
