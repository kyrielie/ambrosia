# Calibre full-text search (FTS5) integration

Status: Full-text search (FTS5) is implemented. Its test coverage includes
`FTSMultiSnippetTests`, `FTSTypographicCardTests`, `CalibreTokenizerTests`, and `CalibreFTSLibraryTests`.
Ambrosia includes a dedicated full-text search window (⌘⇧F), typographic search cards with AO3 badges,
multi-snippet extraction (up to 5 occurrences per book with reading percentages), and in-reader passage jumping.

## Modes (D7)

`CalibreFTSLibrary` picks one mode when it opens `full-text-search.db` (and again whenever
it reopens the file, see "Working alongside Calibre"):

- `native`: tokenizer registered, `PRAGMA user_version == 1`, and `SELECT 1 FROM books_fts
  WHERE books_fts MATCH 'a' LIMIT 1` steps without error.
- `likeFallback`: `books_text` is usable but native mode could not be established. A
  literal substring `LIKE` scan over `searchable_text` (escaped, `ESCAPE '\'`).
- No library object (`init?` returns nil): the file is missing, cannot be opened
  read-only, or `books_text` lacks `id, book, format, searchable_text`.

The DEBUG log prints `mode=native|likeFallback reason=...` on every open.

## Query path

Phase 1, `searchBooks(_:token:)`: ids only, unranked, `SELECT DISTINCT bt.book FROM
books_fts JOIN books_text bt ON bt.id = books_fts.rowid WHERE books_fts MATCH ?`. No
`LIMIT` (D8), no format filter unless `FTSQuery.formats` is set (D9), no `ORDER BY` (D11).
Returned IDs are unranked, so callers must not treat their order as a ranking (relevance sort treats FTS-only results as a single tie class ordered by tag position, then title).

- The query is `FTSQuery`: trimmed and NFKC-normalized (Calibre NFKC-normalizes queries;
  document text is never normalized by the tokenizer).
- The raw text is tried as FTS5 syntax first. On a syntax error it is retried once with
  `sanitizedMatchExpression`, an AND of quoted pieces (D10), and the result reports
  `usedSanitizedFallback`. Classification of "syntax error" is by message
  (`CalibreFTSLibrary.isFTSSyntaxMessage`): `fts5:` prefix, `unterminated string`,
  `no such column`, `malformed MATCH expression`, all result code 1.
- Error mapping (`mapError`): `SQLITE_INTERRUPT` or a stale token gives `.cancelled`;
  `SQLITE_BUSY` and `SQLITE_LOCKED` give `.busy`; extended codes are reduced to their
  primary code first; anything else is `.sqlite(code:message:)`, read-only failures
  included (D21).
- `stemmed: true` queries throw `.tokenizerUnavailable` until stemming exists (M6).

Phase 2, `snippets(bookID:query:token:snippetTokens:)` and
`multiSnippets(bookID:query:token:maxSnippets:snippetTokens:)`:
- `snippets`: one query per book, SQLite FTS5 `snippet()` with `\u{1D}` as highlight markers,
  returning at most one snippet per matching format document ordered by `rank`.
- `multiSnippets`: extracts up to `maxSnippets` (default 5) occurrence snippets across the
  entire book using `FTSOccurrenceExtractor` over `searchable_text`, calculating approximate
  reading percentages and reporting the true total match count across the book.
Native mode only. `FTSSnippet.textRowID` and `FTSMultiSnippetResult.textRowID` are
`books_text.id` and are session-local (D22).

## Query syntax & Matching Semantics

The search box runs against SQLite FTS5 using Calibre's custom tokenization engine:

- **Not Regex**: FTS5 is an inverted-index token search engine, not regular expression matching.
- **Case Insensitive**: Queries undergo Unicode/ICU case folding at index and query time. Searching `Magic`, `magic`, or `MAGIC` matches the exact same passages.
- **Diacritics**: Accents are stripped by default during tokenization; `resume` matches documents containing either `resume` or `résumé`.
- **Implicit AND**: Multi-word input without operators (e.g. `dark stormy night`) searches for documents containing all words anywhere in the body text.
- **Exact Phrases via Quotes (`"..."`)**: Wrapping words in double quotes (e.g. `"dark and stormy night"`) forces exact adjacent word matching in that specific sequence. Special characters inside quotes are treated as literal text.
- **Boolean Operators**: Supports uppercase `AND`, `OR`, and `NOT` (e.g. `dragon OR wyvern NOT smaug`).
- **Prefix Wildcards (`*`)**: A trailing asterisk matches token prefixes (e.g. `run*` matches `running`, `runner`, `runs`).
- **Proximity Search (`NEAR`)**: Matches words within N tokens of each other (e.g. `NEAR(wand spell, 5)`).
- **Syntax Error Sanitization**: If the user enters invalid FTS syntax (e.g. dangling quotes or invalid operators), Ambrosia automatically falls back to `sanitizedMatchExpression`, quoting each term and joining them with implicit AND.

## UI Surfaces & In-Reader Passage Jumping

1. **Dedicated FTS Search Surface (`FTSSearchResultsWindowController`, `FTSSearchResultsView`)**:
   - Shortcut `⇧⌘F` opens the dedicated Calibre Full-Text Search panel.
   - Also accessible via **Edit ▸ Search Library Body Text…**, **Edit ▸ Find ▸ Search Library Body Text…**, and the dedicated toolbar button (`doc.text.magnifyingglass`).
   - **Default Scope**: Defaults to **Current Filter**, scoping results to active drawer filters, sidebar facets, or search queries, with toggle to **All Books**.
   - Two-phase asynchronous execution: Phase 1 rapidly resolves matching book IDs, displays typographic cards immediately;
     Phase 2 asynchronously streams multi-snippets into each card with total occurrence counts.
2. **Typographic Search Cards (`FTSTypographicCardView`)**:
   - Pure typographic card layout prioritizing reading room.
   - Single-line header: `Title (Series) by Author` with the total match count badge on the right.
   - High-signal AO3 badges row: Rating pill (`Explicit`, `Mature`, `Teen And Up`, `General Audiences`, `Not Rated`) inline with primary fandom (first 1–2), primary ship (italicized), word count, and completion status.
   - Enclosed snippet boxes: Each passage occurrence is enclosed in its own distinct bordered card box with clear boundaries, bold term highlights, and an individual `Jump ↗` button.
   - Double-click to open: Double-clicking anywhere on a card opens the book in the Reader.
   - Clean card footer (action buttons like Open Reader, Select in Library, and Copy Excerpts are hidden from UI to reduce clutter, but their handler methods are preserved in code for future use).
3. **In-Reader Jump Handover (`ReaderViewController.jumpToSnippet`)**:
   - Opens reader directly at the selected passage.
   - Paginated mode: translates reading percentage into spine chapter index, scrolls, and highlights the term.
   - Continuous mode: scrolls to vertical fraction and focuses search match.
   - FindBar handover: activates reader's find bar with the matching query term.

`indexProgress()` counts `books_text` and `dirtied_formats`. Ambrosia's own derivation:
Calibre keeps its counters in memory.

## Cancellation (Invariant 24)

`beginSearch()` bumps a generation in `SearchControl` and calls `sqlite3_interrupt` on the
current handle. The actor re-checks the token at entry, every 256 rows, and at the end of
each statement. `LibrarySession.resolveFulltextIDs` wraps the call in
`withTaskCancellationHandler`, so cancelling the calling `Task` cancels the search. A
search that goes stale mid-flight is superseded by whoever called `beginSearch()` next, so
two overlapping `fulltext:` resolutions cancel each other; the later one wins.
SQLite documents that an interrupt with no running statement has no effect, which is what
keeps a late `begin()` from aborting the next search; that is documented behavior, not
something this repo has observed.

## Working alongside Calibre (D14, D19 to D21, D24)

- Connection: read-only, `busyTimeout = 10` s (Calibre uses 10 s). Calibre sets no
  `journal_mode`, so the mode is whatever the file already has; under a rollback journal
  a committing writer waits for readers (G9 measures this on a real library).
- Lock discipline: every statement is drained into an array and reset before anything
  else happens, with no `await` in between; no `BEGIN`, ever.
- File replacement: Calibre's re-index deletes `full-text-search.db` and recreates it.
  Every call stats the path and compares `(st_dev, st_ino)` with the value taken before
  the connection was opened; a mismatch reopens (full open sequence). A missing file
  throws `.sqlite` and is not cached. The index stamp is `(device, inode, data_version)`.
- Hot journals (D21): when an interrupted write leaves a hot rollback journal (`-journal`) or WAL, SQLite refuses read-only connections (`attempt to write a readonly database`). Because `full-text-search.db` is regenerable, `CalibreFTSLibrary.openConnection` performs a one-shot read-write open when the file is writable, closes that recovery handle completely, and then reopens the database `readonly: true`. If the file is not writable or reopening still fails, the error surfaces as `.sqlite` and opening the library in Calibre once clears it.
- Network or cloud-synced library folders: SQLite locking is unreliable there. Documented
  limitation, no code (D24).
- Vacuum: Calibre's `VACUUM fts_db` is user-initiated only (found by reading its source,
  not an exhaustive proof) and holds an exclusive lock while it runs; expect `.busy`.
- Disabling FTS in Calibre leaves the file in place, so a present file can be stale.

## Id-set binding (D18)

`SQLIDList` binds a whole id set as one JSON array: `col IN (SELECT value FROM
json_each(?))`. Converted sites: `CalibreLibrarySearch.whereClause`, both `restrictIDs`
sites, `bulkTitles`, `bulkCustomColumnInts`, `bookCount(ids:)` (all in `CalibreLibrary`),
and `AmbrosiaMetaDB.expandedSeriesMemberIDs` and `qualifyingSeriesNames`, which receive
the whole matched set. Audited and left alone: the `chunk` loops in `CalibreLibrary`
(900 per chunk) and the `AmbrosiaMetaDB` fetchers behind the id caches
(`fetchAO3Metadata`, `fetchAO3ExtractionDiagnostics`, `fetchSeriesEntries`,
`fetchSingletonNonLeadingSeriesEntries`), which are called with page-sized id lists
by their callers as far as this change could tell; the callers were not traced
exhaustively. Gate G7 decides the mechanism: if Apple's SQLite lacks `json_each`, change
only `SQLIDList.swift`.

## What exists

| Piece | Path |
| --- | --- |
| C tokenizer (ICU C API, no SQLite dependency) | `Database/CalibreFTS/C/calibre_tokenizer.c` and `.h` |
| Hand-written ICU C API declarations (the SDK has no `unicode/` headers) | `Database/CalibreFTS/C/ambrosia_icu_decls.h` |
| Swift face of the tokenizer | `Database/CalibreFTS/CalibreTokenizer.swift` |
| FTS5 registration (`SELECT fts5(?1)` pointer pattern) | `Database/CalibreFTS/C/calibre_fts5_register.c` and `.h` |
| FTS5 struct declarations (used only when the SDK header lacks them) | `Database/CalibreFTS/C/ambrosia_fts5.h` |
| `register(on:)` for a SQLite.swift `Connection` | `Database/CalibreFTS/CalibreTokenizerRegistration.swift` |
| Models: `SearchToken`, `FTSIndexStamp`, `FTSBookSet`, `FTSSnippet`, `FTSIndexProgress`, `FTSSearchError` | `Database/CalibreFTS/FTSModels.swift` |
| `FTSQuery` (pure: normalization, cache key, match expressions) | `Database/CalibreFTS/FTSQuery.swift` |
| `SearchControl` (generation plus interrupt handle) | `Database/CalibreFTS/SearchControl.swift` |
| `FulltextSearching` (test seam used by `LibrarySession`) | `Database/CalibreFTS/FulltextSearching.swift` |
| The actor | `Database/CalibreFTSLibrary.swift` |
| `SQLIDList` | `Database/SQLIDList.swift` |
| Fixture that builds a Calibre-shaped file | `AmbrosiaTests/FTSTestFixture.swift`, `AmbrosiaTests/calibre_fts_schema.sql` |
| Golden-corpus generator (needs Calibre; not run) | `scripts/gen_calibre_tokenizer_golden.py` |

`project.yml` links `libicucore.tbd` and sets `SWIFT_OBJC_BRIDGING_HEADER`. Run
`xcodegen generate` after pulling; the new Swift files and tests are picked up from the
folders automatically.

## Tokenizer behavior (read from Calibre's `sqlite_extension.cpp`)

- Input is decoded to UTF-16 with a byte offset per UTF-16 unit. Invalid bytes are
  dropped by the same DFA decoder Calibre uses, so offsets after a dropped run start at
  the first dropped byte.
- Text is split into script blocks by iterator language (Thai and Lao, Khmer, Myanmar,
  kana, Hangul, Han each get their own; everything else shares the root locale). Each
  block gets an ICU word break iterator.
- A segment is a token only if it holds a letter, digit, currency symbol, other symbol or
  private-use code point. The emitted token is the default case fold of the segment.
- At index time only (flags without QUERY or AUX), when `remove_diacritics` is on, a second
  colocated token is emitted if the diacritic-stripped, folded segment differs.
  Consequence: query `resume` matches documents containing `resume` or `r\u00E9sum\u00E9`;
  query `r\u00E9sum\u00E9` matches only documents containing the accented form.
- Document text is never NFKC-normalized by the tokenizer; Calibre normalizes queries to
  NFKC before binding them (D13 uses the same normalization for cache keys).
- Diacritics are removed with NFD, dropping Mn, Mc and Me, then NFC (D4). This is the rule
  of Calibre's transliterator `NFD; [:M:] Remove; NFC`, implemented without ICU's
  transliterator data.
- Stemming (the `porter` name) is not implemented; the options struct reserves the fields.

## Verification log

Confirmed means observed by running code in the environment named. Nothing below was run
on macOS, against Apple's `libsqlite3` or `libicucore`, or against a real Calibre library.

| Item | Result | Environment |
| --- | --- | --- |
| Calibre's six `test_fts_tokenize` cases reproduced exactly (text, byte offsets, colocated flag) | confirmed | C port built with gcc against ICU 74, Linux |
| Query mode emits no colocated token; Han splits from Latin with correct offsets; empty and whitespace-only input yields no tokens; 1 MB input tokenizes | confirmed | same |
| Registration through `SELECT fts5(?1)` works on a read-only connection, twice in a row, against a file built with Calibre's verbatim `fts_sqlite.sql` and triggers | confirmed | C harness with libsqlite3 3.45.1 (Ubuntu build), Linux |
| Without registration, `MATCH` fails with `no such tokenizer: calibre` | confirmed | same |
| Semantics: `resume` finds both spellings, `r\u00E9sum\u00E9` only the accented one, `cat` does not match `category` or `cats`, `\u4F60` alone matches a document where it is its own token, `\u4F60\u597D` matches `\u4F60\u597D\u4E16\u754C`, OR, `^`, `NEAR`, prefix and implicit AND all behave as FTS5 documents | confirmed | same |
| `EXPLAIN QUERY PLAN` for the phase-1 join shows `SCAN books_fts VIRTUAL TABLE INDEX 0:M1` then a rowid lookup on `books_text` | confirmed | same |
| Error texts for raw queries: `fts5: syntax error near "+"` (for `C++` and bare `AND`), `unterminated string` (for `a "b`), `no such column: foo` (for `foo:bar`), all with result code 1. Quoted punctuation-only phrases (`"--"`, `""`, `"C++"`) return zero rows with no error. A classifier keyed only on the `fts5:` prefix would miss two of these | confirmed | same |
| `fts5.h` upstream (current master) has the struct layout and flag values restated in `ambrosia_fts5.h` | confirmed by reading the header | not Apple's SQLite version |
| Ubuntu's `sqlite3.h` already embeds the FTS5 declarations under `_FTS5_H` | confirmed | whether Apple's SDK header does is unknown |
| SQLite.swift 0.16.0 (read from upstream source at tag 0.16.0): `Result` has `.error(message:code:statement:)` and `.extendedError(message:extendedCode:statement:)`; iterating a `Statement` with `for` uses a `try!`-based `next()`, while `failableNext()` and `step()` throw; `Connection.busyTimeout` is in seconds; `Connection.handle` is public | confirmed by reading | upstream source at tag 0.16.0, the version `THIRD_PARTY.md` lists; the revision resolved in the project was not compared |
| `SELECT ... WHERE id IN (SELECT value FROM json_each(?))` with a 40,000-element JSON array returns exactly the matching rows; empty array returns 0; duplicates and absent ids are handled | confirmed | Python `sqlite3`, SQLite 3.45.1, Linux. Apple's SQLite not tested (G7) |
| The sanitized expressions used by `FTSQuery` (`"C++"`, `"a" """b"`, `"--"`) parse without error; raw `C++` and `a "b` fail with the messages listed above; `^one`, `NEAR(one four)`, `moose OR one` and bare multi-word AND behave as described | confirmed | same SQLite, stock `unicode61` tokenizer, not the `calibre` tokenizer |
| Swift sources and XCTest files (wrapper, fixture, `FTSQuery`, `SearchControl`, `SQLIDList`, the actor, session changes, all new tests) compile and pass | NOT confirmed | no Swift toolchain was available; the only checks were brace and parenthesis balance and reading the SQLite.swift sources |
| `xcodebuild` build for `arch=x86_64` with the C sources (D25) | NOT run | |
| `xcodegen generate` accepts `sdk: libicucore.tbd` and the bridging header setting | NOT confirmed | |
| G1 Apple SQLite has FTS5 | NOT confirmed | |
| G2 ICU C headers in the macOS SDK | NOT available: Xcode reported `'unicode/ubrk.h' file not found` when compiling `calibre_tokenizer.c` | owner's Xcode build. Outcome pre-decided by the plan: prototypes and constants are declared in `ambrosia_icu_decls.h` |
| G2 ICU symbols exported unsuffixed by `libicucore.tbd` (`ubrk_open`, `u_strFoldCase`, `unorm2_normalize`, `uscript_getScript`, ...) | NOT confirmed | a link error naming one of these functions in the next build is the signal. `ambrosia_icu_decls.h` constants were written from ICU's public headers by memory of their values, not checked against a header in the sandbox (`syntax-only` gcc compile of the C file passes) |
| G3 `fts5.h` shipped, `fts5(?)` pointer lookup | NOT confirmed | |
| G4 stub tokenizer makes a real `full-text-search.db` queryable | NOT confirmed | needs an owner library copy |
| G6 golden corpus against Calibre's ICU | NOT run | needs `calibre-debug` to generate the JSON |
| G5 `data_version` changes on a read-only connection | NOT run | test exists (`testDataVersionChangesWhenAnotherConnectionCommits`), needs macOS |
| G7 Apple SQLite variable limit, `json_each`, temp tables on a read-only connection | NOT run | needs macOS; `SQLIDList` is the single seam if `json_each` is missing |
| G8 Apple's ICU and Unicode versions versus Calibre's 78.1 | NOT run | needs macOS |
| G9 to G13 | NOT run | need macOS and the owner's library |
| M7 benchmark numbers | NOT run | `CalibreFTSBenchmarkTests` is written and skipped without `AMBROSIA_FTS_BENCH_LIBRARY`; the 400 ms decision rule (D16) is undecided |

## UI behavior on failure

A failed `fulltext:` search is shown, not cached, and not retried until the user acts.

- `LibrarySession.fulltextState(for:)` reports `.unknown`, `.resolved(ids)` or `.failed(message)`. Only `.unknown` starts a search.
- Failures (busy, syntax, SQLite error, missing searcher) are recorded in `failedFulltextKeys` by phrase cache key. A missing searcher records "This library has no full-text index." once.
- `queryWithCachedFullText` maps `.failed` to `ftsMatchedIDs: []`, so `loadPage` renders the empty state instead of starting another search.
- A phrase `FTSQuery` cannot build is treated as resolved-empty.
- Cleared by `retryFulltext(for:)` (Retry button, or editing the search text), by library open/close, and by an index-stamp change. A page load never clears it.
- Cancellations are not failures and are not recorded.
- The list shows a banner with Retry. Email applies the same loop fix but does not yet show a banner.
- Search and count failures from `CalibreLibrary` live in `LibrarySession.lastSearchError`, separate from the library-open `lastError`.

---

## Standalone library FTS index generation (`CalibreFTSWriter`)

For arbitrary folders of EPUBs indexed directly in-place without Calibre Desktop:
- `CalibreFTSWriter` initializes `full-text-search.db` (`PRAGMA user_version = 1`).
- Registers the native `calibre` tokenizer on the writable connection before creating tables and triggers.
- Extracts spine HTML items via `EPUBParser`, converts to plain text with `HTMLStripper`, and writes to `books_text (book, format, searchable_text, ...)`.
- Triggers `books_fts_insert_trg` automatically populate the FTS5 tables (`books_fts` and `books_fts_stemmed`).
- Supports incremental indexing: only unindexed books in `metadata.db` are processed.

---

## Index Maintenance & Storage Footprint (`CalibreFTSWriter`)

Full-text search databases in Calibre libraries store uncompressed plain text for every spine document in `books_text`, alongside dual FTS5 virtual tables (`books_fts` and `books_fts_stemmed`). Because of this, `full-text-search.db` typically consumes 2–3× the disk space of compressed EPUBs.

To help users manage disk consumption and database health, Ambrosia provides three primary actions under **Settings ▸ Data ▸ Storage Footprint**:

### 1. "Index Unindexed Works"
- **Behavior**: Scans `metadata.db` for EPUB files whose text has not yet been extracted into `books_text`, and indexes them sequentially in batches of 10 inside background tasks.
- **Calibre Compatibility**: Identical to Calibre's own full-text indexing behavior. Newly indexed works immediately become searchable via `⇧⌘F`.
- **Post-Indexing Optimization**: Automatically merges FTS5 segment trees (`INSERT INTO books_fts(books_fts) VALUES('optimize')`) and truncates the WAL log (`PRAGMA wal_checkpoint(TRUNCATE)`).

### 2. "Compact & Vacuum"
- **Behavior**:
  1. Issues `INSERT INTO books_fts(books_fts) VALUES('optimize')` and `INSERT INTO books_fts_stemmed(books_fts_stemmed) VALUES('optimize')`, which tells SQLite's FTS5 engine to merge fragmented B-tree segment tiers into a single monolithic segment tree.
  2. Runs `PRAGMA wal_checkpoint(TRUNCATE)` to flush and truncate SQLite write-ahead log (`-wal`) files down to zero bytes.
  3. Executes `VACUUM` on `full-text-search.db` and `ambrosia_meta.db` to defragment pages and return unallocated disk space to the macOS filesystem.
- **Safe & Non-Destructive**: Does not modify book text, tokens, or indexes; simply optimizes internal layout.
- **Quit & Sleep Protection**: Coordinated through `DatabaseMaintenanceCoordinator`. While compaction, vacuuming, or indexing is in progress, Ambrosia holds an `NSProcessInfo` activity (`[.userInitiated, .idleSystemSleepDisabled]`) to prevent macOS App Nap or system sleep. If the user attempts to quit (`⌘Q` or shutdown), an `NSAlert` modal warns that maintenance is active and that interrupting it may leave incomplete temporary files (such as multi-gigabyte rollback journals) on disk, allowing the user to continue waiting or choose to quit anyway. UI buttons in Preferences show live spinner indicators and are disabled to prevent duplicate concurrent runs.

### 3. "Clear Search Index"
- **Behavior**: Permanently removes `full-text-search.db`, `full-text-search.db-wal`, and `full-text-search.db-shm` from the Calibre library directory.
- **Why use it**: Full-text search databases can take multiple gigabytes of storage on large libraries. If a user needs to reclaim disk space immediately or wants to reset search indexing from scratch, clearing the index frees up that disk space immediately.
- **Safety**: Safe and non-destructive. Ambrosia and Calibre treat `full-text-search.db` as a derived cache. The source of truth for books is `metadata.db` and the EPUB files, which are untouched.
- **Rebuilding**: Full-text search can be rebuilt at any time simply by clicking **"Index Unindexed Works"** in Settings or running Calibre's indexer.

---

## Full-Text Semantic Search Extension

For full-text semantic/passage vector search over body text, see:
- Architectural Plan: [`docs/plans/fulltext-semantic-search-and-external-ingestion-plan.md`](plans/fulltext-semantic-search-and-external-ingestion-plan.md)
- External Headless Ingestion Walkthrough: [`docs/guides/external-semantic-indexing-walkthrough.md`](guides/external-semantic-indexing-walkthrough.md)
- Ingestion CLI Script: [`scripts/ambrosia_embed_cli.py`](../scripts/ambrosia_embed_cli.py)

## Lazy opening and idle detachment

`LibrarySession.open(url:)` records `hasFulltextIndexOnDisk` via a file-existence check on `full-text-search.db` instead of eagerly opening `CalibreFTSLibrary` at launch. `LibrarySession.ensureFTSLibraryLoaded()` opens the handle on first `fulltext:` search or filter evaluation. During `.backgroundIdle` and `.critical` trimming, `LibrarySession.trimCaches(level:)` calls `detachFTSLibrary(preserveAvailabilityFlag: true)` to close the SQLite handle while keeping toolbar FTS controls visible; `.warning` runs `CalibreFTSLibrary.shrinkMemory()`.
