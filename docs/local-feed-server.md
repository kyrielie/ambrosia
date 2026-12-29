# Local feed server

Scope: `LocalFeedServer`, the off-by-default local-network RSS/OPML server
built on FlyingFox, and the `RSSPublishView` sheet that drives it. This is
the one system in Ambrosia most directly analogous to what Nectar
*consumes* — Ambrosia serves feeds; Nectar/NetNewsWire-style clients read
them.

---

- Local feed server via FlyingFox (`LocalFeedServer`), off by default; when running, always binds `.inet` (all interfaces) so other devices on the local network can connect — there is no loopback-only mode and no authentication.
- Serves:
  - `GET /`: HTML index of available feeds.
  - `GET /feed/collection/<id>.xml`, `GET /feed/search.xml`, `GET /feed/random-daily.xml`: RSS 2.0 XML feeds with CDATA content embedding and AO3 custom metadata extensions.
  - `GET /feed/collection/<id>.json`, `GET /feed/search.json`, `GET /feed/random-daily.json`: JSON Feed v1.1 serialization (`_ambrosia` includes `ao3_language`, `collections`, `kudos`, `additional_tags`, and `is_restricted`).
  - `GET /feed/collection/<id>.sqlite`, `GET /feed/search.sqlite`, `GET /feed/random-daily.sqlite`: Gzipped/LZFSE SQLite transfer databases built on-the-fly for large library sync via `TransferDatabaseBuilder` (defaults to `wire_version=1` / `PRAGMA user_version = 1`; pass `?wire_version=2` for `PRAGMA user_version = 2` with `ao3_language`, `collections_json`, `kudos`, `additional_tags_json`, `is_restricted`).
  - `GET /feeds.opml`: OPML 2.0 export of collection and special feeds.
- Deconstructed architecture (Phase 6):
  - `LocalFeedServer.swift`: Lean HTTP socket server lifecycle, routing dispatch, and port binding.
  - `RSSFeedBuilder.swift`: RSS 2.0 XML document building.
  - `JSONFeedBuilder.swift`: JSON Feed v1.1 serialization.
  - `OPMLFeedBuilder.swift`: OPML 2.0 subscription export.
  - `TransferDatabaseBuilder.swift`: SQLite transfer container generation (`manifest` and `books` tables) with gzip streaming.
  - `FeedBuilderTypes.swift`: Domain models (`FeedBookPair`, `FeedDisplayUnit`, `FeedDateFormatter`). XML escaping (`xmlEscape`) lives in `Utilities/MarkupEscaping.swift`, shared with the reader, series gap report and EPUB builders.
- `RSSPublishView` is the SwiftUI publish sheet (searchable collection list, target selection, Publish / Copy Feed URL / Export OPML actions) presented as a sheet from `LibraryWindowController`. All routes are GET-only and read-only; there is no write-back path from a feed reader into Ambrosia yet (see Invariant 26 below on the server's auth posture).

---

## Key invariant

26. `LocalFeedServer` always binds `.inet(port:)` in `restartServerTask()` — there is no loopback-only mode or config flag for it. All routes are unauthenticated; the per-library shared-secret token that used to gate them (`FeedServerAuthToken`, `isAuthorized(_:)`) has been removed, so anyone on the local network who knows or guesses a feed URL can read it. Do not reintroduce a `bindLoopbackOnly`-style toggle without also adding real authentication; a network-scope toggle with no auth behind it is security theater, not a control. `localNetworkURLSync`'s LAN URL is always accurate under this invariant since there is only one bind mode.

## Pass 7 Remediation Notes (Transfer Memory & Collection URL Encoding)

- `LocalFeedServer.sqliteResponse` wraps reading and LZFSE-compressing the temporary `.sqlite` file in `autoreleasepool` so the uncompressed buffer releases immediately after compression.
- `LocalFeedServer.handleCollectionFeed` percent-encodes `collectionID` in both `.json` and `.sqlite` `feedURL` strings, matching `handleIndex()`.

## Three-Job Networking Architecture (Current)

`LocalFeedServer` is modularized into focused handlers under `Ambrosia/Networking/`:
- `LocalFeedServer.swift`: FlyingFox lifecycle, `.inet(port:)` binding, shared `EPUBParseGovernor`, and `_opds._tcp` Bonjour discovery.
- `FeedCatalogHandler.swift`: Individual-work feeds (`/feed/collection/<id>.{xml,json}`, `/feed/search.{xml,json}`, `/feed/random-daily.{xml,json}`, `/feeds.opml`) supporting `?mode=summary` (zero EPUB parsing, `_ambrosia` v3 `calibre_id`/`content_url`/`content_hash`, optional `?include_content_url=false`) and `?mode=full` (default, 30-book + 6 MB per-page byte budget, semantic-HTML bloat stripping). Server-side series omnibus bundling has been retired.
- `BookContentHandler.swift`: On-demand `GET /book/<calibreID>.html` with `ETag`/`304`, `X-Ambrosia-*` provenance headers, visibility checks (`404`/`410`/`503`), and single-flight EPUB parsing.
- `OPDSCatalogHandler.swift`: OPDS 1.2 Atom XML catalog (`/opds`, navigation/acquisition feeds, OpenSearch `/opds/search.xml`, front-loaded AO3 stats in `<summary>`, `<category>` chips, cover thumbnails, and zero-parse raw `.epub` streaming via `GET /opds/book/<calibreID>.epub`).
- `NectarBackupExporter.swift` & `NectarBackupImporter.swift`: Job 3 bulk offline transfer via Nectar's native Backup `.zip` format (`GET /export/nectar-backup.zip`, LZFSE-compressed `workContent.contentHTML`) and Nectar-to-Ambrosia back-import. Legacy paginated `.sqlite` walk routes and `TransferDatabaseBuilder.swift` have been retired.

## Nectar Backup Interop (Export & Metadata-Only Import)

- **Ambrosia -> Nectar export (`GET /export/nectar-backup.zip`)**: Handled by `NectarBackupExporter.swift`. Packages selected collections into Nectar's native Backup `.zip` (`manifest.json`, `Accounts/OnMyMac/Subscriptions.opml`, `Accounts/OnMyMac/DB.sqlite3` with LZFSE-compressed `workContent.contentHTML`, `bookKey` matching Nectar's `ParsedItem.bookKey` precedence, and `NOT NULL` defaults for `workState.scrollPosition`, `annotations.quotePrefix`, `annotations.quoteSuffix`, and `annotations.color`).
- **Nectar -> Ambrosia import (`Settings > Data > AO3 Metadata`)**: Driven by `NectarBackupImporter.inspectBackupMetadataOnly(zipURL:)` and `NectarMetadataImportSheet.swift`. Strictly scoped to backfilling missing AO3 metadata fields (`ao3_work_id`, `story_url`, `rating`, `warnings`, `fandoms`, `relationships`, `characters`, `additional_tags`, `categories`, `ao3_collections`, `series`, `language`, `published_date`, `kudos_count`, `is_restricted`) and recording remote AO3 state in `ao3_metadata.remote_*` columns so Ambrosia can flag outdated local EPUBs and copy their AO3 URLs for re-downloading. EPUB files, reading progress, and annotations are never modified by this import.
