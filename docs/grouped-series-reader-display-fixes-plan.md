# Grouped Series and Reader Display Fixes

**Status:** Implemented; awaiting user review  
**Scope:** EPUB chapter rendering, grouped series presentation, Afterword visibility, and reader summary styling.

## Findings

### Sample EPUB and Chapter 2

The supplied `every morning the maple leaves.` EPUB is a Calibre-converted EPUB 2 package with five spine items. Its NCX maps Chapter 2 to `every_morning_the_maple_split_003.xhtml`, spine index 3. That XHTML contains the Chapter 2 heading, chapter summary and notes, the story body, and chapter end notes. The following item, `split_004.xhtml`, is a separate Afterword page with AO3's standard invitation to comment. So the source file contains Chapter 2 text; it is not omitted from the OPF spine or NCX.

Ambrosia's title-page replacement detector was the cause: for every non-first spine item it searched document-wide for any `div.byline` and first `h1`/`h2`. This chapter uses a `div.byline` as a scene break and has an `h2` Chapter 2 heading, so the renderer replaced the whole body with an empty synthetic title page. Detection now requires a title and byline inside the explicit `#preface` container, matching Calibre's title-page structure and excluding story chapters. A regression fixture covers this structure.

### Grouped presentation and endmatter

- `ReaderViewController.buildScrollHTML()` currently inserts a visible `Work N: title` heading before each series member.
- `EPUBParser.buildAO3Endmatter()` appends links after each work's final spine item, currently with an `<hr>`, a read/comments row, and a series-part link.
- Reader CSS adds a top border to that endmatter. The next grouped work begins immediately after its endmatter, which can create consecutive separators and poor visual hierarchy.
- The supplied EPUB's final item is a source Afterword page. It is separate from Ambrosia-generated endmatter, so hiding generated links alone will not make that repeated AO3 Afterword toggleable.
- Summary/notes callouts use the theme preface background. The requested treatment is a transparent background while keeping the inset/border styling.

### Table of contents fallback

The sample has a usable NCX: it lists Preface, Chapter 1, Chapter 2, and Afterword, while omitting the second-spine title card. The fallback path previously generated one row for every spine item, so a Calibre sequence of preface, title card, chapter 1, chapter 2, afterword shifted chapter labels and treated the title card as a chapter. The fallback now detects title cards by their `#preface` H1/byline structure, skips them, uses content headings, numbers actual chapters sequentially, and recognizes a final Afterword/end-notes page. Nav/NCX entries that target a detected title card are also filtered.

## Delivered fixes

### 1. Confirm and fix Chapter 2 visibility

1. The supplied EPUB's NCX/spine mapping was inspected directly; Chapter 2 resolves to zero-based spine index 3.
2. Added a sanitizer regression fixture for a chapter with an `h2`, story text, and a `.byline` scene-break element. It verifies text before and after the scene break survives.
3. Fixed the confirmed loss in sanitized body generation. Scroll mode uses the shared body extractor and paginated mode uses the shared sanitizer, so both now avoid treating story scene breaks as a title-page byline.

### 2. Make standard AO3 Afterwords optional

1. Added persisted Reader Content preference **Show standard AO3 Afterword**, default off. It is structural and triggers the existing reload path.
2. The DOM filter removes only a paragraph/message inside `#afterword` whose normalized text matches AO3's standard invitation. The Afterword container and its end notes remain. With the preference off, the generic Afterword heading is removed; uncertain or custom content remains visible.
3. End-note headings are enlarged to Afterword heading size, and end-note blockquotes inside `#afterword` have no vertical accent bar. Enabling the preference keeps the standard invitation. Ambrosia's work-level **Read on AO3**, **Comment On AO3**, and series listing links remain independent.

### 3. Simplify grouped work transitions

1. Removed the visible `Work N: title` banner. Work titles remain available in the series TOC.
2. Added one rule before each subsequent grouped work; removed both competing rules from per-work endmatter.
3. Kept the work and series links and changed the comment link label to **Comment On AO3**.

### 4. Refine summary styling

1. Removed the tinted background from the replacement title-page summary and shared `blockquote`, `.summary`, and `.notes` callouts.
2. Kept the inset padding and leading accent border.

## Verification

- Sanitizer regression confirms Chapter 2 body text survives the title-page detection path; the sample EPUB's NCX mapping was inspected directly.
- Afterword tests cover stock boilerplate, custom content, preservation of end notes, heading removal, and end-note-heading styling.
- TOC regression covers a Preface/title-card/Chapter 1/Afterword spine sequence and verifies labels and local spine indexes after the title card is omitted.
- Full `./test.sh`: SwiftLint passed with 0 violations; 1,051 tests passed, 3 skipped, 0 failures.
- Manual visual review in the app remains for the user: grouped transition layout and light/dark summary styling.

## Implemented changes

Visible grouped headings are removed, the comment link is relabeled, duplicate endmatter rules are removed, a separator precedes subsequent works, and summary callout backgrounds are transparent. The Reader Content preference **Show standard AO3 Afterword** defaults off and removes only the exact stock invitation paragraph in `#afterword`; the rest of the Afterword, including end notes, is retained. Chapter 2 title-page misclassification is fixed as described above.
