# UI Usability & Apple HIG Remediation Plan

**Status:** Implemented ✅  
**Scope:** Menu Bar, Toolbars, Library Views, Filter Surfaces, Modals/Sheets, Preferences, and Reader Panels/Popovers  
**Related Topic Docs:** [docs/library-ui.md](../../library-ui.md) · [docs/reader.md](../../reader.md) · [docs/overview.md](../../overview.md)

---

## Overview

This plan captures usability and Apple Human Interface Guidelines (HIG) findings from a full review of Ambrosia's SwiftUI and AppKit UI layers. Work is organized into five focused, independently shippable milestones ordered by user-facing impact and risk.

---

## Milestone 1: Menu Bar Cleanup & State Synchronization

**Targets:** `Ambrosia/App/AmbrosiaApp.swift`, `Ambrosia/App/AppDelegate.swift`

1. **Remove duplicate `Search Library Body Text…` (`⇧⌘F`) in Edit menu**
   - `AmbrosiaApp.swift` currently defines `Search Library Body Text…` with `.keyboardShortcut("f", modifiers: [.command, .shift])` both directly in `CommandGroup(after: .pasteboard)` and again inside `Menu("Find")`.
   - **Action:** Keep the item only inside `Menu("Find")`.
2. **Consolidate overlapping `Edit` / `Window` / `Reader` commands**
   - `Find Next` (`⌘G`) and `Find Previous` (`⇧⌘G`) appear in both `Edit ▸ Find` and `Reader`. Keep them in `Edit ▸ Find` (standard macOS placement) or ensure consistent shortcut display if retained in `Reader`.
   - `Window` exposes `Contents Panel`, `Annotations Panel`, and `Info Panel` without shortcuts, while `Reader` exposes `Show Table of Contents`, `Show Annotations`, and `Get Info…` (`⌘I`). Standardize on one canonical home and toggle phrasing (e.g., `Show/Hide Table of Contents`).
3. **Align `Ranking View` → `Activity` terminology & add active-mode checkmarks**
   - Since the old Ranking view was replaced by `ActivityFeedView`, rename `View ▸ View Mode ▸ Ranking View` (`AmbrosiaApp.swift`) to `Activity` (or `Activity Feed`) to match `ActivityFeedView`'s `"Activity"` header, and display a checkmark next to the active `View Mode` item (matching `Appearance` and `Reader Text & Themes`).
4. **Dynamic labels & proper disabling for Library/Reader actions**
   - Update `Reader ▸ Like This Work` and `Add to Read Later` to reflect current state (`Unlike This Work` / `Remove from Read Later`), matching the existing series items.
   - Disable `File ▸ Open in External Reader` (`⇧⌘O`) and `Reveal in Finder` (`⌥⌘R`) when `session.activePath == nil`.
   - In `AppDelegate.openCurrentOrSelectedInExternalReader()`, remove the silent fallback to `allIDs.first` when no book is selected in List mode; disable the command instead when there is no selection/active book.
5. **Unify `Preferences` vs. `Settings` naming**
   - Standardize on `"Settings…"` (`⌘,`) in `AmbrosiaApp.swift` and `"Settings"` as `PreferencesWindowController`'s window title (macOS 13+ HIG), or keep `"Preferences"` consistently across docs and UI.

---

## Milestone 2: Toolbar Feedback, Grouping & Shortcut Consistency

**Targets:** `Ambrosia/LibraryUI/LibraryWindowController.swift`, `Ambrosia/Reader/ReaderWindowController.swift`

1. **Add active-state visual feedback to toggle toolbar items**
   - `LibraryWindowController`: reflect active state on `.libraryFilter` (e.g., `line.3.horizontal.decrease.circle.fill` / tint when `hasActiveFilter`) and `.librarySidebarToggle` (when `showAO3FilterSidebar` or email sidebar is visible).
   - `ReaderWindowController`: reflect open/closed state on `.readerTOC` and `.readerSearch`.
2. **Untangle the `Export` toolbar menu**
   - `makeExportMenuItem` (`arrow.up.doc`) currently mixes exports (`Export CSV…`, `Export EPUBs…`, `Export Annotations…`), `RSS Feed Server…`, `Error Log…`, and `Manage Duplicate Works…`.
   - **Action:** Move diagnostics/maintenance items (`Error Log…`, `Manage Duplicate Works…`) out of the Export menu into a dedicated Tools/More menu or keep them in the main menu bar (`File` / `View` / `Window`).
3. **Align `View Mode` Activity icon & fix search bar focus dismissal**
   - Replace `list.number` on the third segment of `makeViewModeItem` with an activity-appropriate SF Symbol (e.g., `clock` or `waveform.path.ecg`) and accessibility description `"Activity"`.
   - *(Keep `libraryTitle` / `updateCountLabel` progress-bar behavior as-is.)*
   - **Search bar dehighlighting on outside clicks:** Clicking away from the toolbar `NSSearchField` (`searchToolbarItem`) does not consistently resign first responder / clear its focus ring. Add a window-level mouse-down monitor (or coordinate with `suggestionMouseMonitor` / `LibraryWindowController`) so clicking outside the search field and suggestion panel reliably calls `window.makeFirstResponder(nil)` when appropriate.
4. **Better access to AO3-style filter as a floating modal/window**
   - Replace the in-window shifting sidebar (`AO3FilterSidebarView`) as the primary entry point with a dedicated toolbar button/menu affordance that opens `AO3FilterPopupWindowController` directly as a floating panel/window without shifting the library list layout.
   - Update `triggerSidebarToggle` / `View ▸ Toggle AO3 Style Filter` (`⌥⌘F`) so List/Activity modes open/toggle the floating AO3 filter window directly (while Email mode continues to toggle its split-view sidebar).
5. **Reader toolbar polish**
   - Fix `prevButton` / `nextButton` tooltips in `makeNavigationItem` to match the bound menu shortcuts (`⌘←` / `⌘→` rather than plain `Left Arrow`).
   - Use standard bordered `NSToolbarItem`s (or `.toolbar` bezel style) instead of `isBordered = false` `.accessoryBarAction` buttons so items get native macOS hover capsules and work cleanly in `iconAndLabel` display mode.
   - Add an **Annotations** (`⌘B`) toolbar item to `ReaderWindowController` (optional in default set or available in `toolbarAllowedItemIdentifiers`) for parity with Table of Contents (`⌘T`), Search (`⌘F`), Info (`⌘I`), and Appearance (`Aa`).

---

## Milestone 3: Library Views, Filter Surfaces & Unified Sheet Ownership

**Targets:** `Ambrosia/LibraryUI/LibraryRootView.swift`, `Ambrosia/LibraryUI/LibraryWindowController.swift`, `Ambrosia/LibraryUI/LibraryViewController.swift`, `Ambrosia/LibraryUI/FilterDrawer/FilterDrawerView.swift`, `Ambrosia/LibraryUI/FilterPopup/AO3FilterSidebarView.swift`

1. **Centralize `DuplicateWorksManagerView` sheet presentation**
   - `DuplicateWorksManagerView` is currently attached via `.sheet` inside `LibraryRootView.swift` (List mode only). Triggering `Manage Duplicate AO3 Works…` (`⇧⌘D`) while in Email or Activity mode can fail to present because `LibraryRootView` is hidden.
   - **Action:** Move presentation to `LibraryWindowController.beginSheet` (matching `CollectionsView`, `ReadingGoalView`, `ErrorLogView`, and `RSSPublishView`) or to `LibraryViewController`'s shared sheet host.
2. **Standardize modal sheet dismissal & button hierarchy**
   - In `FilterDrawerView.swift`, style `Cancel` with `.bordered` + `.keyboardShortcut(.cancelAction)` instead of `.buttonStyle(.plain)`.
   - In `CollectionsView.swift`, `ReadingGoalView.swift`, `ErrorLogView.swift`, and `DuplicateWorksManagerView.swift`:
     - Support `Esc` dismissal (`.onExitCommand` or `.keyboardShortcut(.cancelAction)` on `Done`) even when presented via `NSWindow.beginSheet`.
     - Prefer bottom-right primary/dismissal action bars over top-right header `"Done"` buttons where appropriate, or ensure consistent placement across all library sheets.
   - In `ErrorLogView.swift`, style `Clear` with `role: .destructive` and add a confirmation dialog before deleting all error log entries.
3. **List footer & filter chip polish**
   - Replace `"← Previous"` / `"Next →"` text arrows in `LibraryRootView.footer` with SF Symbols (`chevron.left` / `chevron.right`) and consider keyboard shortcuts for page navigation.
   - Remove `.scaleEffect(0.6)` on `ProgressView().controlSize(.mini)` in `activeFilterChip` so the filtering spinner remains crisp and legible.

---

## Milestone 4: Reader Panels, Popovers & Search HUD

**Targets:** `Ambrosia/Reader/ReaderViewController.swift`, `Ambrosia/Reader/AnnotationSidebarView.swift`, `Ambrosia/Reader/ReaderAppearancePopoverView.swift`, `Ambrosia/Reader/SearchBarViewController.swift`

1. **Clamp floating `NSPanel`s (`Contents` & `Annotations`) to screen bounds & unify behavior**
   - `openTOCSidebar()` (`screenRect.minX - panelWidth`) and `openAnnotationSidebar()` (`screenRect.maxX`) can position panels partially or fully off-screen when the reader window is near a display edge. Clamp origins to `screen.visibleFrame`.
   - Give `sidebarPanel` (Annotations) `.resizable` in `styleMask` and match `tocPanel`'s `280pt` default width (or persist user-resized widths) so both side panels behave identically.
   - Unify `close`/`orderOut` cleanup between `toggleTOCSidebar()` and `toggleAnnotationSidebar()` so neither leaves stale panel references or observers when closed via the window's red close button.
2. **`AnnotationSidebarView` usability**
   - Add a live search/filter bar (matching `TOCSidebarView`) to filter annotations by selected text or note.
   - Replace the hardcoded `"Press ⌘D to bookmark."` empty-state hint with the live `ReaderPreferences.shared.keyBindings[.addAnnotation]?.displayString` so it stays accurate when rebound.
3. **`ReaderAppearancePopoverView` & `Preferences` parity**
   - Align `Line Spacing` slider range (`1.2...2.2` in popover vs. `1.0...3.0` in Preferences) and consider exposing a compact margin/width control or a `"More Typography Settings…"` link to `PreferencesWindowController`.
   - Decouple per-window reading mode toggling from mutating `prefs.defaultReadingMode` (or make the global default intent explicit) so switching one book to Scroll doesn't silently alter the default for all future books.
4. **`SearchBarViewController` (Reader Search HUD)**
   - Relax `resultLabel`'s `widthAnchor.constraint(lessThanOrEqualToConstant: 68)` so `"250+ found"` never truncates at larger system font sizes, and include `⇧⌘G` / `⌘G` in the previous/next button tooltips.

---

## Milestone 5: Preferences Window Sizing & Polish

**Targets:** `Ambrosia/Preferences/PreferencesWindowController.swift`

1. **Dynamic per-tab height**
   - Instead of forcing `setContentSize(NSSize(width: 720, height: 680))` and `.frame(width: 720)` uniformly, allow `NSTabViewController` to size smoothly to each tab's natural height (or preserve per-tab preferred heights) per macOS Settings conventions.
2. **Safe session guard**
   - Replace `fatalError` in `PreferencesWindowController.init()` with a graceful fallback or non-crashing assertion if `AppDelegate.shared?.session` is unavailable.

---

## Verification Plan

- **Build & Lint:** `xcodegen generate` (if files change), `xcodebuild build`, and `swiftlint lint --strict`.
- **Manual Smoke Checks on macOS:**
  - Verify `Edit ▸ Find` has no duplicate `Search Library Body Text…` entry and `⌘F` / `⇧⌘F` / `⌘G` / `⇧⌘G` route cleanly in List, Email, and standalone Reader windows.
  - Verify `⇧⌘D` opens Duplicate Works Manager in List, Email, and Activity modes.
  - Verify `Contents` (`⌘T`) and `Annotations` (`⌘B`) panels stay within `visibleFrame` when the Reader window is snapped to the left/right edges of the screen, and cleanly re-open after closing with `×`.
  - Verify `Esc` and `Return` behavior on every modal sheet (`FilterDrawerView`, `CollectionsView`, `ReadingGoalView`, `ErrorLogView`, `DuplicateWorksManagerView`, `BookInfoViewController`).
