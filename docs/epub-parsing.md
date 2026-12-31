# EPUB parsing

Scope: `EPUBParser` — opening the EPUB zip, parsing the OPF manifest/spine,
and producing merged HTML plus offset-addressable plain text. For the
AO3-specific preface metadata extracted from this HTML, see
`ao3-metadata-extraction.md`. For how the merged HTML is loaded and
rendered, see `reader.md`.

---


`EPUBParser`:

1. Opens the EPUB zip.
2. Reads `META-INF/container.xml`.
3. Parses OPF manifest/spine/title via SAX.
4. Produces stripped, merged HTML with injected user CSS:
   - Modernized in Phase 3 to execute a unified, single-pass DOM walk using `SwiftSoup` (stripping publisher CSS, style blocks, inline style attributes, and active scripts/event handlers in one pass, with regex fallback for severely malformed markup).
   - Multi-chapter spine extraction in `mergedHTML` is parallelized across CPU cores using `DispatchQueue.concurrentPerform`, cutting load times significantly on multi-chapter works.
   - Tags blank spacer paragraphs (when `collapseSpacerParagraphs` is on) using a single-walk short-circuiting block-descendant check and strips AO3 preface headings, following Honeycrisp patterns.
   - Rewrites image references using a fast-path check and precompiled static regular expressions.
5. Provides plain text for offset arithmetic.
6. Extracts images to `/tmp/ambrosia/<calibreID>/` with a `.ambrosia-images-complete` sentinel to skip re-extraction on reopen.
7. Builds `toc: [TOCEntry]` via `parseTOC` (in `EPUBParser+ImagesAndTOC.swift`) using an O(T+S) decoded-href index map.

TOC resolution order: EPUB3 nav document, then EPUB2 NCX, then a synthesized one-entry-per-spine-item list titled "Chapter N". An entry whose href does not match any spine item is dropped rather than defaulted to index 0. Each `TOCEntry` carries a spine-local `spineIndex`; `ReaderViewController.globalTOC` converts these to global indices (see `reader.md`).

Offset contract everywhere: UTF-16 code units, text-node content only, no HTML tags.


---

## Key invariant

5. Character offsets are UTF-16 code units in text nodes only. This contract must be consistent across `EPUBParser`, `PaginationJS`, `HighlightBridge`, and any JS that reads or writes offsets.

15. Image temp directory lifetime is the app session; clean up on app termination.

## Rendered Plain-Text & Fallback Parity

- `EPUBParser.plainText(for:options:)` accepts optional `DOMTransformOptions` so callers computing UTF-16 highlight offsets can align with rendered DOM transforms (Invariant 5).
- Rendering and sanitization are split into `EPUBMergedDocumentBuilder.swift` (merged HTML assembly, chapter header and spacer transforms, AO3 endmatter) and `EPUBDocumentSanitizer.swift` (single-pass SwiftSoup DOM sanitization, link/image rewriting, and fail-closed `fallbackSanitise`).
- `fallbackSanitise` in `EPUBDocumentSanitizer.swift` is fail-closed: on SwiftSoup parse failure it discards the raw XHTML and renders a static error notice rather than running regex HTML recovery.
- `BaseStyles.css` has been removed; `ReaderPreferences+CSS.swift` is the single runtime reader stylesheet.
