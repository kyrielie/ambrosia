# Reader

Scope: `ReaderWindowController`/`ReaderViewController`, the `WKWebView`-based
reading surface, scroll and paginated modes, and the CSS preference
pipeline. For the source HTML this loads, see `epub-parsing.md`. For
highlight/annotation capture inside the webview, see `annotations.md`.

---

## Reader

### Reader Host Boundary (`ReaderHostContext` & Pure-Swift Coordination)
The reader subsystem is separated internally into a pure EPUB/rendering core (`EPUBParser`, `EPUBMergedDocumentBuilder`, `EPUBDocumentSanitizer`, `PaginationJS`, `HighlightBridge`), pure-Swift L4 state and coordination (`ReaderSessionState`, `ReaderCoordinator`, `ReaderSurfaceCommandPort`, `NamedTaskSlotRegistry`), and a host/WebKit adapter layer (`ReaderWindowController`, `ReaderToolbarController`, `ReaderViewController`, `ReaderWebViewDelegateProxy`, `WebViewSurfaceCommandPort`, `ReaderAnnotationCoordinator`, `AnnotationPersistence`, `BookInfoViewController`). Host-layer types receive an explicit `ReaderHostContext` (injecting `ReaderPreferences`, `ThemePaletteStore`, `AnnotationBackupManager`, and `activeLibraryPath`) rather than reaching into app-level `.shared` singletons, enforced by Check 8 in `scripts/check-architecture.sh`.

### Reader Application Routing
`AppDelegate.openReaderWindow(book:)` and `openReaderWindow(target:)` inspect `ReaderPreferences.shared.preferredReader` (`PreferredReaderOption`):
- `.inbuilt` (default): Uses `ReaderWindowController.open(...)`. Deduplicates one reader window per Calibre book ID, updates `BookState.lastOpenedDate` on open, and tracks `totalReadingTimeSeconds` on close.
- `.systemDefault`: Opens the book's EPUB file via `NSWorkspace.shared.open(epubURL)` with the macOS system default EPUB application (e.g. Apple Books or Honeycrisp).
- `.customApp`: Opens the EPUB file via `NSWorkspace.shared.open([epubURL], withApplicationAt: appURL, ...)` with a custom `.app` chosen by the user in Preferences (falling back to system default if the app was moved or deleted).
Regardless of whether an internal or external reader is used, `AmbrosiaMetaDB.markBookOpened(calibreID:)` is triggered so reading history and last-opened dates remain current.

### Inbuilt AO3 Reader Tailoring
The inbuilt Ambrosia reader is explicitly tailored for AO3 fanfiction EPUBs:
- **AO3 Preface Card (Reversi-styled)**: `#preface` metadata is formatted as a boxed card using simple stylings from Nectar's Reversi theme (`border`, `border-radius: 6px`, subtle shadow, and background tint driven by `--ao3-preface-*` CSS variables). The metadata block (`dl.tags`) formats `<dt>` and `<dd>` with `wide` classes on long tag lists (Fandoms, Relationships, Characters, Additional Tags, Archive Warnings), letting them span full width while short metadata rows (Rating, Category, Language, Stats) flow inline.
- **Replacement AO3 Title Page**: AO3 EPUB exports place a raw Calibre-generated title page on the second spine item (`split_001.xhtml`). Ambrosia detects this spine and replaces it with a cleanly-structured `.ao3-title-page` layout matching Nectar/Reversi typography: centered work title (`.ao3-work-title`), author byline (`.ao3-work-byline`), an elegant section divider, and inset Summary and Notes modules without a tinted background or left accent bar.
- **Summaries and Author Notes**: `.summary`, `blockquote`, and `.notes` render with inset padding and a 3px accent border on the leading edge. Their background is transparent so the reader page remains visually calm while the inset still marks the section.
- **Optional Stock AO3 Afterword**: Reader Content includes **Show standard AO3 Afterword** (off by default). With it off, Ambrosia removes the generic Afterword heading and AO3's standalone invitation-to-comment paragraph inside `#afterword`; other Afterword text and end notes remain visible. End-note headings use the Afterword heading size, and end-note blockquotes in that section have no accent bar. The preference changes the built HTML and triggers a structural reader reload.
- **Calibre Style Overrides**: `body[class]` and `!important` rules override Calibre's hardcoded `.calibre` and `margin: 0 5pt` rules, ensuring user margins and max-widths take precedence.
- **AO3 Endmatter**: `EPUBParser.buildAO3Endmatter` generates "Read on AO3", "Comments on AO3", and series index links at the conclusion of the story.
- **Curated Dual-Mode Themes**: Built-in selectable presets (`ReaderTheme.selectableCases`) include Match Library (`.matchLibrary`, derived live from the OKLCH Surface & Accent Wheel via `ThemePaletteStore`), Paper, Parchment, Sepia, Slate, and OLED. Legacy stored `"night"` and `"dark"` values map cleanly to `.paper`. Each theme defines separate light and dark color sets (`ThemeColorSet`) that adapt to the macOS appearance or explicit user choice (`AppearanceMode`: `.system`, `.light`, `.dark`).
- **Typography, Justify & Indent**: Reader preferences support Honeycrisp-style text alignment (`ThemeTextAlignment`: `.book`, `.left`, `.justify`) and configurable first-line paragraph indentation (`paragraphIndent: Double?` in ems), styling paragraphs with clean text-justify and text-indent rules without conflicting with publisher styles.
- **AO3 Work Presentation / Layout Order**: Configurable via `ReaderPreferences.shared.ao3WorkLayoutOrder` (`AO3WorkLayoutOrder`) in Ambrosia Settings -> Reader:
  - `.ao3Web` (Default): Tags block before title (matching AO3 website experience); strips title and "posted originally" link from the top of the tag block, followed by the replacement title page.
  - `.titleFirst`: Renders title and author byline first at the top of the preface card, followed by the tag block, followed by summary and notes.
  - `.ao3EPUB`: Preserves AO3's standard EPUB layout order (title, "posted originally" link, tag block, followed by title page with title, author link, summary, notes).

### Reader Toolbar & Navigation Chrome
`ReaderWindowController` delegates its unified toolbar (`NSToolbar`, identifier `ReaderWindowToolbar`) to `ReaderToolbarController` with user customization enabled (`allowsUserCustomization = true`, `autosavesConfiguration = true`):
- **Table of Contents (`.readerTOC`)**: Opens/toggles a separate floating utility window titled "Contents" (`NSPanel`), 280pt wide, resizable, clamped to `screen.visibleFrame`, and anchored to the left edge of the reader window (mirroring the Annotations panel on the right). Features real-time search filtering, collapsible per-work dropdowns (`DisclosureGroup`) for series/grouped works, current-chapter indicator dot, and immediate single-click chapter navigation. Suppresses initial focus rings on open.
- **Annotations (`.readerAnnotations`)**: Opens/toggles the floating "Annotations" `NSPanel` (`⌘B`), 280pt wide, resizable, and clamped to `screen.visibleFrame` on the right edge of the reader window. Includes live text/note filtering and dynamic shortcut hints.
- **Search in Work (`.readerSearch`)**: Opens `SearchBarViewController`, a floating HUD overlay (12pt corner radius, blurred material background) inspired by Honeycrisp. Horizontally centered over the reader window viewport. Provides instant search query execution across all spine items, match counting ("X of Y"), next/previous match cycling (`⌘G` / `⇧⌘G`), and an expandable results drawer showing chapter titles and contextual snippets. In paginated mode, jumps smoothly scroll and column-snap (`snapFoundSelectionToColumn`).
- **Paginated Navigation (`.readerNavigation`)**: Previous page button (`chevron.backward`), dynamic page counter text (`"p. 12 of 84"` or progress percentage), and Next page button (`chevron.forward`). Works in both paginated mode (column turns) and continuous scroll mode (page scrolling). Synchronizes reading progress continuously on column-snap and arrow turns.
- **Book Info (`.readerInfo`)**: Opens the modal "Get Info" sheet (`BookInfoViewController`), presenting comprehensive preface metadata, interactive AO3 tag links, source URL button, "Show in Finder", and the macOS native share sheet.
- **Like Toggle (`.readerLike`)**: Direct Nectar-style quick marking toggle with heart icon (`heart` / `heart.fill` in pink tint) reflecting active work like state.
- **Read Later Toggle (`.readerReadLater`)**: Direct quick marking toggle with bookmark icon (`bookmark` / `bookmark.fill` in orange tint) reflecting Read Later membership.
- **Appearance Popover (`.readerAppearance`)**: `Aa` toolbar item presenting `ReaderAppearancePopoverView` in a native `NSPopover`, featuring Appearance Mode toggle (System, Light, Dark), dual-mode theme swatches, continuous typography sliders (font size, line height, margins) with reset, font family selector, text alignment picker (Left, Justify, Default), paragraph indent controls, column options, and a live typography preview pinned below the controls.
- **Standardized Toolbar Glyph Sizing**: All icons in both the main library window and reader window are standardized to 13pt symbol configurations for a balanced, native macOS appearance.

### Preface and Afterword Chapter Classification
`EPUBParser` classifies spine elements when building the Table of Contents:
- Frontmatter / Preface pages (`split_000`, `preface`, `titlepage`) are explicitly identified as `Preface` rather than misattributed as "Chapter 1".
- Story endmatter and notes (`afterword`, `notes`) are classified as `Afterword` rather than trailing numbered chapters, ensuring chapter numbering accurately matches the author's work layout.
- TOC resolution prefers EPUB3 navigation, then EPUB2 NCX, then a synthesized fallback. Calibre AO3 title cards are omitted from navigation when they have an H1 and byline under `#preface`; fallback numbering counts story chapters rather than raw spine positions and uses the actual content heading when available.

### "Get Info" Modal Sheet (`BookInfoViewController`)
Triggered via `⌘I`, the Reader toolbar info button, or the Library context menu:
- Displays an authentic AO3-styled preface card with full metadata (`dl.tags` styling).
- Interactive tag chips and URLs link directly to canonical AO3 tag pages (`https://archiveofourown.org/tags/...`).
- "Open Story on AO3" button opens the work in default web browser.
- "Show in Finder" reveals the underlying EPUB file in macOS Finder.
- Native macOS Share sheet button (`NSSharingServicePicker`) allows sharing the EPUB file via AirDrop, Messages, Mail, or other system share targets.

### Reader content toggles
Preferences -> Reader Content has two toggles that change the built HTML (both structural):
- `removeParagraphIndents` (labelled "Trim leading whitespace used as indents"): strips a leading run of space, tab, NBSP, en space, em space and ideographic space at the start of paragraph-like elements (`EPUBParser.stripLeadingIndentWhitespaceDOM`). ASCII space and tab are already collapsed by HTML at line start, so the non-ASCII characters are what make it visible. Blank elements are skipped. This deletes text, so it shifts character offsets: highlights saved with the toggle in one state can misalign in the other.
- `collapseSpacerParagraphs`: adds the class `ambrosia-spacer` to every `<p>` whose children are only whitespace text (including `&nbsp;`) or `<br>` (`EPUBParser.markSpacerParagraphsDOM`). `ReaderPreferences.css` collapses `p.ambrosia-spacer` to zero height. No text changes, so offsets are identical with the toggle on or off. A childless `<p>` is not tagged. The SwiftSoup-failure fallback path and the feed server (`LocalFeedServer`) do not apply it.

### Menu Bar Integration
The `Reader` menu in `AmbrosiaApp` provides comprehensive keyboard shortcuts:
- **Navigation**: Next Page (`⌘→` / `Space`), Previous Page (`⌘←` / `⇧Space`), Next Chapter (`⌘]`), Previous Chapter (`⌘[`).
- **Appearance**: Increase Font Size (`⌘=`), Decrease Font Size (`⌘-`), Reset Font Size (`⌘0`), Themes submenu, Columns submenu.
- **Work Actions**: Like This Work, Add to Read Later.
- **Find in Work**: Toggle Find Bar (`⌘F`), Find Next (`⌘G`), Find Previous (`⇧⌘G`).

`ReaderViewController`:

- Builds `WKWebViewConfiguration` before `WKWebView` creation.
- Registers message handlers at construction: `positionUpdate`, `pageAction`, `highlightAdded`, `highlightTapped`, `consoleLog`.
- Loads merged EPUB HTML from the active library path.
- Starts in `ReaderPreferences.shared.defaultReadingMode`.
- Reloads full HTML on any `ReaderPreferences.objectWillChange` event via a Combine sink.
- Auto-saves position periodically and on disappearance.

Scroll mode loads merged HTML normally and restores scroll offset.

Paginated mode uses one visible `WKWebView` with CSS multi-column layout. One column is one page; page turns set horizontal scroll. `PaginationJS` is registered once as a `WKUserScript` on the `WKWebViewConfiguration`, and `viewDidLayout` guards repagination behind a rounded viewport size check plus resize debounce. `ReaderPreferences.paginatedColumnCSS` places columns on `:root` (`html`) with zero horizontal padding (`padding-left: 0px`, `padding-right: 0px`) and full-viewport column pitches (`colWidth = vw, colGap = 0` in 1-column mode; `colGap = vw % colsPerScreen` in multi-column mode), while `body` carries the horizontal reading margin (`padding: 0 marginHInt`) with `box-sizing: border-box` and breaking rules scoped to media/block elements rather than universal `*`. Keeping horizontal padding off `html` avoids WebKit's overflowing `scrollWidth` trailing-padding drop so `window.scrollX` reaches every column with zero shortfall.

**Table of contents panel:** `ReaderViewController.toggleTOCSidebar()` (menu action `showTOCSidebar(_:)`, sent from `AmbrosiaApp.swift`) opens or closes a floating `NSPanel` titled "Contents", 280pt wide and anchored to the left edge of the reader window. The panel hosts `TOCSidebarView` in an `NSHostingView` with `sizingOptions = []` (see `swiftui-appkit-bridging.md`) and follows the reader window on move and resize. It can be open at the same time as the annotation panel on the right. `globalTOC` flattens every work's `EPUBParser.toc` into `TOCPanelEntry` values whose `spineIndex` is already global, resolved through `SeriesSpineMap`. For a series target each entry carries its work's title, and the view groups entries under per-work section headers; for a single book `workTitle` is nil and the list is flat. `jumpToTOCEntry(_:)` navigates using that global index. In email mode, `EmailReaderSidebarView` renders the same `TOCSidebarView` inside the split-view sidebar (`showTOCInEmailSidebar`), fed by `globalTOCEntries`. `RebindableAction.showTOCSidebar` defaults to `⌘T` (matching Honeycrisp and standard document TOCs). For how the entries are produced, see `epub-parsing.md`.

**CSS pipeline:** `ReaderPreferences.css(paginated:)` builds the user stylesheet, which `EPUBParser` injects into every document (`mergedHTML` in scroll mode, `sanitise` in paginated mode). Style preferences are CSS custom properties (`--ambrosia-*`) declared in `:root` by `ReaderPreferences.cssVariableDeclarations`. `ReaderPreferences.preferenceChangeKind` classifies each change:

- `.cosmetic` (fonts, colors, spacing including `paragraphSpacing`, theme, alignment, paragraph indent): `ReaderViewController.applyCosmeticCSSUpdate()` rewrites a `<style id="ambrosia-vars">` element with the current `:root` declarations. No reload.
- `.structural` (columns, AO3 layout order, and the content toggles `removeParagraphIndents` and `collapseSpacerParagraphs`, which change the built HTML): debounced `reloadHTML()`.
- Reading mode (`defaultReadingMode`): `ReaderPreferences.readingModeDidChange` broadcasts mode changes globally to all open `ReaderViewController` instances via `applyReadingModeLocally(_:)`.

Two rules are emitted only when the preference is non-default at build time: `p { text-align }` (`textAlignment != .book`) and `p { text-indent }` (`paragraphIndent != nil`). The live path can change the variables they read but cannot create a rule that was never built. `ReaderPreferences.CSSRuleGate` records which of the two rules a document was built with; `ReaderViewController.builtCSSRuleGate` stores it at each build, and the cosmetic sink schedules a reload when the current gate differs. Moving between two non-default values (indent 1.5em to 2em, Left to Justified) stays live.

Known limitation (paginated mode): `paginatedColumnCSS` bakes `paddingH`, `paddingV` and `maxWidth` into literal values, so those three preferences, although classified `.cosmetic`, have no visible effect on an already-loaded paginated document until it reloads. Font size and line height apply live via debounced `applyCosmeticCSSUpdate()` and refresh the cached column count via `window.ambrosiaRefreshColumnCount()`.

---


**Passage & FTS Snippet Navigation:** `ReaderViewController` supports deep-linking into specific book text locations:
- `jumpToSnippet(_:query:)`: Jumps to a lexical full-text search match, scrolling to the approximate percentage in the book and triggering `window.find()` or `window.ambrosiaNavigateToOffset`.
- `jumpToPassage(_:)`: Jumps to a semantic passage match (`SemanticPassageMatch`). In paginated mode, switches to the exact `spineIndex` if needed, navigates to the exact UTF-16 `charOffset` via `window.ambrosiaNavigateToOffset`, and triggers `window.ambrosiaGlowPassage(offset, length, anchorPhrase)`. This inserts a transient glowing accent highlight that fades out cleanly after 3.5 seconds without mutating persistent DOM state. In continuous scroll mode, scrolls directly to `charOffset` and highlights the passage.

---

### AO3 Link Routing & Inline Series Navigation

- **Centralized AO3 Link Parsing (`AO3LinkParser` & `DeepLinkRouter.routeAO3Link`)**: In-reader AO3 links route to owned local copies (preferring non-duplicate-loser `calibreID`s via `preferredLocalCalibreID`), pass through to the external browser for links targeting the currently open work or explicit comment URLs (`/comments`, `#comments`, `#add_comment`, `show_comments=true`), and verify at least one local library match exists before opening a `.tag`, `.author`, or `.series` filter (falling back to the external browser on zero local matches). Holding `Option` forces external browser open.
- **Per-Series Inline Navigation (`AO3SeriesNavigationResolver`)**: For single-work reading, `ReaderViewController+Loading` resolves each series membership independently from `AmbrosiaMetaDB.seriesEntries` (skipping anthologies and duplicate losers) and renders `Previous / Part N of Series / Next` navigation rows via `AO3PrefaceCardBuilder.buildSeriesNavigationHTML` in both the synthetic AO3 Preface Card and `EPUBParser.buildAO3Endmatter`. Clicking an `ambrosia://book/<id>` link opens the adjacent local work in place inside Email Split View (when `onRequestOpenLocalBook` is set) or in a reader window otherwise.

## Key invariants

6. `WKWebViewConfiguration` message handlers must be registered before `WKWebView` is initialized.

7. Full HTML reload (`reloadHTML`) is required for reading mode switches, DOM structural changes, and any change to `ReaderPreferences.cssRuleGate`. It is not required for other style-only preference changes; those go through `applyCosmeticCSSUpdate()`.

8. All Reader `evaluateJavaScript` calls route through `ReaderWebBridge` (`Ambrosia/Reader/ReaderWebBridge.swift`), which enforces `!isTornDown` and `generation` checks in one place and drops stale completions automatically after navigation or teardown. Callbacks that capture the controller should still use `[weak self]`.

## Floating TOC & Annotations Panels

- The Reader Table of Contents and Annotations sidebars remain floating `NSPanel` child windows so toggling them never shrinks the `WKWebView` width or forces CSS multi-column re-pagination. Both panels sync their `NSAppearance` to `ReaderPreferences.shared.resolvedReaderNSAppearance`.
