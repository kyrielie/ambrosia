# Calibre library (`metadata.db`)

Scope: how Ambrosia opens, reads, and never modifies Calibre's own
`metadata.db`. For the separate Ambrosia-owned database, see
`metadb-and-migrations.md`. For search/filter query generation against this
database, see `search-and-filter.md`.

---

### Calibre `metadata.db`

`CalibreLibrary` owns a read-only SQLite connection to a selected library root. It is created by `LibrarySession.open(url:)` and replaced wholesale on library switch.

Important schema facts:

- `books` has no `series` column. Series requires `books_series_link -> series`.
- Authors/tags/publishers are normalized through link tables.
- Comments/descriptions live in `comments`.
- Word counts and kudos are sourced from `ambrosia_meta.db` (`ao3_metadata` and `book_index`).
- Every `db.prepare(sql, args)` call must use `[Binding?]`.

`CalibreLibrary.books(...)` fetches a page of rows, then bulk-loads authors, tags, and comments with page-level JOIN queries. The `comments` join on the main fetch is omitted unless a filter rule references the comment field (performance optimization: comment blobs are large).

### Book Hydration Contracts

- `CalibreLibrary.orderedBooks(for ids: [Int]) -> [CalibreBook]`: Hydrates books while strictly preserving the sequence of `ids`. Duplicate IDs produce only the first occurrence; missing IDs are dropped silently. Used by all sorted page functions (`wordCountSortedPage`, `kudosSortedPage`, `relevanceSortedPage`, `randomSortedPage`, `groupAwareTitleSortedPage`) so intra-page display order matches the computed sort sequence exactly.
- `CalibreLibrary.booksForIDs(_ ids: [Int]) -> [CalibreBook]`: Historical hydrator that delegates to `hydratedBooks(for:)` and returns rows in SQL title order (`ORDER BY b.title ASC`). Retained for non-page callers that index results by ID or rely on title ordering.

**Fixed.** `CalibreLibrary` no longer holds its own `Connection` to `ambrosia_meta.db`. `ao3WordCounts(ids:)`, `ao3Dates(ids:)`, and `crossoverBookIDs()` now read from in-memory caches (`ao3WordCountCache`, `ao3DateCache`, `crossoverIDCache`) populated by `CalibreLibrary.updateAO3MetaCaches(...)`, which `LibrarySession.refreshAO3MetaCaches()` calls after bulk-fetching from `AmbrosiaMetaDB` on open and after each AO3 extraction batch. `AmbrosiaMetaDB` remains the sole connection owner; `CalibreLibrary` only ever sees pushed-in results.


---

## Full-text search

Optional search through Calibre's `full-text-search.db`, via `CalibreFTSLibrary`, for explicit `fulltext:` queries only (plain terms never reach it; see `search-and-filter.md`). The file is opened read-only and never written. Two modes, chosen when the file is opened:

- `native`: a real FTS5 `MATCH` against `books_fts`. `books_fts` is declared with Calibre's `calibre` tokenizer, so Ambrosia registers a Swift/C port of that tokenizer on its own connection first. Ids only, unranked, `DISTINCT book`, no result cap, no format filter by default. Details, schema and gate results are in `calibre-fts.md`.
- `likeFallback`: a `LIKE` scan over `books_text.searchable_text` with the user's text escaped and matched literally (ASCII case-insensitive, substring, not token-based). Used only when tokenizer registration fails or the file's `PRAGMA user_version` is not 1.

If `books_text` lacks `id, book, format, searchable_text`, `CalibreFTSLibrary.init?` returns nil and `fulltext:` finds nothing. A failed query returns no matches for that call and is never cached.

## Key invariants

1. Calibre DB connections are read-only. Never issue DDL, DML, or file-modifying PRAGMAs (`journal_mode`, `wal_checkpoint`, `user_version`). Session-scoped performance PRAGMAs (`cache_size`, `temp_store`) are safe and permitted.

2. `books.series` does not exist. Always join through `books_series_link -> series`.

3. SQLite.swift SQL bindings always use `[Binding?]`.

See `overview.md`'s Invariant 12 for the repo-wide force-unwrap ban. (`ReadingTarget.primaryBook`'s `series.works.first!` -- previously flagged here as a known crash site -- was already fixed; it now uses `precondition` plus indexed access, not a force-unwrap.)


### Reopen on file replacement

`CalibreLibrary.db` is a `var`, settable only inside `CalibreLibrary.swift`. `reopenIfFileReplaced()` compares `(st_dev, st_ino)` of `metadata.db` (read before opening, so a replacement racing the open is caught next time) with the identity recorded at open, the same approach as `CalibreFTSLibrary`. On a mismatch it opens a new read-only connection with the same session PRAGMAs, clears the query caches and returns true. If the new open fails it keeps the old connection and returns false so the next call retries. In-place writes by Calibre need no reopen, since each new read transaction sees them; that holds for a rollback journal and is not verified for WAL.

### Library fingerprint and chunked series scan

`CalibreLibrary.libraryFingerprint()` runs `SELECT COUNT(*), MAX(id), MAX(last_modified) FROM books` and reads `metadata.db`'s mtime and size. Whether Calibre bumps `last_modified` on every kind of edit is an assumption, not verified. `calibreSeriesEntries(bookIDsAfter:through:)` is the windowed form of `allCalibreSeriesEntries()`, ordered by book id, series name, then series index.

### Query Pipeline & Hydration Contracts (Passes 1–3)

- **Hydration Methods**:
  - `orderedBooks(for ids: [Int]) -> [CalibreBook]`: Preserves the exact sequence of input `ids` via dictionary mapping and deduplication (`skipSort: true` in SQLite). All 5 sorted-page methods (`wordCountSortedPage`, `kudosSortedPage`, `groupAwareTitleSortedPage`, `randomSortedPage`, `relevanceSortedPage`) hydrate pages through this method.
  - `booksForIDs(_ ids: [Int]) -> [CalibreBook]`: Retains historical SQL alphabetical title order (`skipSort: false`). Used by non-page callers that build title-ordered indexes.
- **Cold-Path Optimization (`fetchAllMatchingIDs`)**:
  - Drops redundant outer joins on `books_authors_link`, `authors`, `books_series_link`, and `series` (`whereClause` uses targeted `EXISTS` subqueries, never outer aliases).
  - Joins `comments` only when a filter rule explicitly targets the comment field.
  - Emits `GROUP BY b.id` only when the comments join is present; otherwise executes a pure table scan with zero joins.
  - Enforces deterministic ordering: `ORDER BY b.title ASC, b.id ASC`.
- **Page Query Join Elision (`fetchBooksInternal`)**:
  - Joins `books_authors_link` / `authors` only when sorting by author (`sort == .author`). Series and publisher joins are retained because they are projected columns.
- **D4 Numeric Sort Contract**:
  - Numeric sorts (`.wordCount`, `.kudos`) sort by value with nil values placed last in both ascending and descending directions.
  - Ties (both among equal non-nil values and among nil values) break deterministically by title NOCASE ASC, then `calibre_id` ASC.

---

## Standalone EPUB folder support & in-place indexing

When opening a directory that does not contain a pre-existing Calibre library (`metadata.db`), Ambrosia scans the folder for loose `.epub` files via `EPUBFolderScanner`. If EPUB files are found:
1. The user is prompted with an alert to initialize the folder as an Ambrosia-compatible Calibre library.
2. `CalibreLibraryCreator` initializes a standard Calibre `user_version = 26` `metadata.db` with triggers, views, and custom functions (`title_sort`, `uuid4`).
3. `CalibreLibraryWriter` ingests EPUB metadata (`EPUBParser`), extracts AO3 metadata/tags (`AO3MetadataExtractor`), writes extracted covers to `.covers/<book_id>.jpg`, and tracks relative file paths directly in `books.path` (**in-place zero mutation — EPUB files are never moved, renamed, or reorganized**).
4. `CalibreFTSWriter` indexes book chapter text into `full-text-search.db` (`user_version = 1`) with the `calibre` tokenizer.
5. Path resolution (`CalibreBook.epubURL` and `CalibreLibrary.epubURL`) checks if `books.path` is an existing `.epub` file directly before falling back to Calibre's standard `<Author>/<Title>` directory scanning.
   - Because standalone mode stores direct `.epub` file paths in `books.path` rather than Calibre's `<Author>/<Title> (<id>)/` directory layout, standalone libraries are Ambrosia-managed and should not be opened directly in the Calibre desktop app.
6. **Detecting new books**:
   - **Calibre-managed libraries**: Additions/edits made through Calibre (GUI or `calibredb`) are detected automatically on app activation via `LibrarySession.checkForLibraryChanges()` (see `session-model.md`). Loose `.epub` files copied manually into a library folder are not watched automatically.
   - **Manual rescan**: **File ▸ Scan Library for New Books…** (`⌘⇧R`) runs `AppDelegate.scanLibraryForNewBooks()`, which diffs `EPUBFolderScanner` relative file paths against `SELECT path FROM books` and ingests unmatched EPUBs via `CalibreLibraryWriter`. On a Calibre-managed library, `books.path` stores the *directory* (`Author/Title (123)`) rather than the `.epub` file path, and direct SQLite writes bypass Calibre's in-memory cache if Calibre is running; therefore, Calibre-managed libraries should continue adding books via Calibre / `calibredb`.

---

## Safe Import, Pre-Triage & Reversible Trashing

- **Three-Tier Mutation Engine (`CalibreCLIBridge`, `CalibreImportManager`, `CalibreTrashManager`)**:
  - **Tier 1 (`calibredb` CLI, optional)**: Auto-detected at `/Applications/calibre.app/Contents/MacOS/calibredb` or `$PATH` (with optional `calibredbCustomPath` override) for Calibre-managed libraries when Calibre desktop GUI (`net.kovidgoyal.calibre`) is closed. Uses `calibredb add`, `calibredb add_format --replace`, and `calibredb remove` (moves to Calibre's `.caltrash`).
  - **Tier 2 (Standalone Mode)**: Detected via `.covers/` or direct `.epub` `books.path` entries. Uses `CalibreLibraryWriter` + incremental `CalibreFTSWriter` for additions, atomic file replacement + `metadata.db` updates for updates, and trash-first SQLite cleanup for deletions.
  - **Tier 3 (Guarded SQLite Fallback)**: Used on Calibre-managed libraries when `calibredb` is absent and Calibre is closed. Enforces `PRAGMA foreign_keys = ON;`, `CalibreFunctions.register(on:)`, Trash-first (`FileManager.default.trashItem`) rollback, and `AmbrosiaMetaDB.transferBookState` / `cleanupDeletedBooks` / `invalidateAO3Metadata`.
- **In-Memory Pre-Triage (`EPUBImportTriageEngine`)**: Classifies dropped or selected `.epub` files (and folders) into `.newBook`, `.exactDuplicate`, `.newerRevision`, `.olderRevision`, `.conflict`, or `.anthology` using AO3 ID / normalized title+author matching, preface-first stats, and `DuplicateVerificationService` hashes before mutating the library.

## Trash FTS Cleanup & Writer Integrity

- `CalibreTrashManager.trashViaDirectSQLite` prunes deleted book IDs from `full-text-search.db` (`books_text`) when present and surfaces restore failures.
- `CalibreLibraryWriter.importEPUBs` propagates child-table insert errors inside transactions and does not alter `PRAGMA journal_mode` on existing libraries.

## Compact AO3 Metadata Caches

- `CalibreLibrary` stores standard `YYYY-MM-DD` AO3 published and updated dates as packed 8-byte `CompactAO3DatePair` (`Int32` values) in `ao3CompactDateCache`, falling back to `ao3DateOverflowCache` only for non-YMD timestamps. `ao3Dates(ids:)` unpacks dates on demand for the requested page IDs.
- Numeric AO3 work IDs are stored as `Int64` in `ao3NumericWorkIDCache` (with `ao3WorkIDOverflowCache` for non-numeric strings). `DeepLinkRouter` queries `ao3WorkIDEntries(matching:)` instead of copying the full work-ID dictionary across actor boundaries.
