import AmbrosiaShared
import CryptoKit
import Foundation
import SQLite

extension AmbrosiaMetaDB {
    static func runMigrations(db: Connection) throws {
        try db.execute("PRAGMA foreign_keys = ON")
        try createCollections(db: db)
        try createAnnotations(db: db)
        try createReadingHistory(db: db)
        try createAO3Metadata(db: db)
        try createBookIndex(db: db)
        try createBookAuthors(db: db)
        try createBookTags(db: db)
        try createErrorLog(db: db)
        try createBookState(db: db)
        try createReadingGoals(db: db)
        try createVisibilityRules(db: db)
        try createSchemaMigrations(db: db)
        try createLibraryState(db: db)
        try createMaintenanceDismissals(db: db)
        try createActivityEvents(db: db)
        try migrateUnifiedActivityAndSessions(db: db)
        try bootstrapSystemCollections(db: db)
        pruneStaleDiagnostics(db: db)
    }

    // MARK: - Migration tracking
    //
    // `schema_migrations` tracks applied schema migrations.
    // Legacy SwiftData, AO3 author column, and tag seed purge migrations have been retired.

    static func createSchemaMigrations(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS schema_migrations (
            name        TEXT PRIMARY KEY,
            applied_at  TEXT NOT NULL
        );
        """)
    }

    /// Small key/value table for derived "what have we already scanned" markers
    /// (see `LibraryFingerprint`). Additive and idempotent, so it uses
    /// `CREATE TABLE IF NOT EXISTS` rather than a `schema_migrations` entry.
    /// Safe to delete: a missing marker only means the next launch rescans.
    static func createLibraryState(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS library_state (
            key    TEXT PRIMARY KEY,
            value  TEXT NOT NULL
        );
        """)
    }

    static func createMaintenanceDismissals(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS maintenance_dismissals (
            kind         TEXT NOT NULL,
            target_key   TEXT NOT NULL,
            dismissed_at TEXT NOT NULL,
            PRIMARY KEY (kind, target_key)
        );
        """)
    }

    static func hasAppliedMigration(_ name: String, db: Connection) throws -> Bool {
        let count = try db.scalar("SELECT COUNT(*) FROM schema_migrations WHERE name = ?", name) as? Int64 ?? 0
        return count > 0
    }

    static func markMigrationApplied(_ name: String, db: Connection) throws {
        try db.run(
            "INSERT OR IGNORE INTO schema_migrations (name, applied_at) VALUES (?, ?)",
            name, Date.ISO8601FormatStyle().format(Date())
        )
    }

    static func createCollections(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS collections (
            id          TEXT    PRIMARY KEY,
            name        TEXT    NOT NULL,
            kind        TEXT    NOT NULL DEFAULT 'manual',
            is_system   INTEGER NOT NULL DEFAULT 0,
            created_at  TEXT    NOT NULL,
            sort_order  INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS collection_members (
            collection_id  TEXT    NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
            calibre_id     INTEGER NOT NULL,
            added_at       TEXT    NOT NULL,
            PRIMARY KEY (collection_id, calibre_id)
        );

        CREATE INDEX IF NOT EXISTS idx_collection_members_calibre
            ON collection_members(calibre_id);
        """)
    }

    static func createAnnotations(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS annotations (
            id            TEXT    PRIMARY KEY,
            calibre_id    INTEGER NOT NULL,
            spine_index   INTEGER NOT NULL,
            start_char    INTEGER NOT NULL,
            end_char      INTEGER NOT NULL,
            selected_text TEXT    NOT NULL DEFAULT '',
            note          TEXT,
            color_hex     TEXT,
            color_key     TEXT    NOT NULL DEFAULT 'yellow',
            created_at    TEXT    NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_annotations_calibre
            ON annotations(calibre_id);

        CREATE INDEX IF NOT EXISTS idx_annotations_position
            ON annotations(calibre_id, spine_index, start_char);
        """)

        if try !columnExists("annotations", "color_key", db: db) {
            try db.transaction {
                try db.execute("ALTER TABLE annotations ADD COLUMN color_key TEXT NOT NULL DEFAULT 'yellow'")
                try db.execute("""
                UPDATE annotations
                SET color_key = CASE UPPER(COALESCE(color_hex, ''))
                    WHEN '#FFD60A' THEN 'yellow'
                    WHEN '#FFCC00' THEN 'yellow'
                    WHEN '#FF453A' THEN 'red'
                    WHEN '#FF3B30' THEN 'red'
                    WHEN '#30D158' THEN 'green'
                    WHEN '#34C759' THEN 'green'
                    WHEN '#0A84FF' THEN 'blue'
                    WHEN '#007AFF' THEN 'blue'
                    WHEN '#BF5AF2' THEN 'purple'
                    WHEN '#AF52DE' THEN 'purple'
                    ELSE 'yellow'
                END
                """)
            }
        }

        let newColumns: [(String, String)] = [
            ("spine_href", "TEXT NOT NULL DEFAULT ''"),
            ("quote_prefix", "TEXT NOT NULL DEFAULT ''"),
            ("quote_suffix", "TEXT NOT NULL DEFAULT ''"),
            ("chapter_title", "TEXT"),
            ("needs_reanchor", "INTEGER NOT NULL DEFAULT 0"),
            ("last_reanchored_at", "TEXT"),
            ("orphaned_at", "TEXT"),
            ("has_highlight", "INTEGER NOT NULL DEFAULT 1"),
            ("original_text", "TEXT"),
            ("replacement_text", "TEXT"),
            ("updated_at", "TEXT NOT NULL DEFAULT ''")
        ]
        let missingColumns = try newColumns.filter { try !columnExists("annotations", $0.0, db: db) }
        if !missingColumns.isEmpty {
            try db.transaction {
                var addedUpdatedAt = false
                for (column, definition) in missingColumns {
                    try db.execute("ALTER TABLE annotations ADD COLUMN \(column) \(definition)")
                    if column == "updated_at" {
                        addedUpdatedAt = true
                    }
                }
                if addedUpdatedAt {
                    try db.execute("UPDATE annotations SET updated_at = created_at WHERE updated_at = ''")
                }
            }
        }

        let ftsExists = try db.scalar(
            "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'annotations_fts'"
        ) as? Int64 ?? 0
        if ftsExists == 0 {
            try db.transaction {
                try db.execute("""
                CREATE VIRTUAL TABLE IF NOT EXISTS annotations_fts USING fts5(
                    selected_text,
                    note,
                    original_text,
                    replacement_text,
                    content='annotations',
                    content_rowid='rowid',
                    tokenize='unicode61 remove_diacritics 2'
                );

                CREATE TRIGGER IF NOT EXISTS annotations_ai AFTER INSERT ON annotations BEGIN
                    INSERT INTO annotations_fts(rowid, selected_text, note, original_text, replacement_text)
                    VALUES (new.rowid, new.selected_text, new.note, new.original_text, new.replacement_text);
                END;

                CREATE TRIGGER IF NOT EXISTS annotations_ad AFTER DELETE ON annotations BEGIN
                    INSERT INTO annotations_fts(annotations_fts, rowid, selected_text, note, original_text, replacement_text)
                    VALUES ('delete', old.rowid, old.selected_text, old.note, old.original_text, old.replacement_text);
                END;

                CREATE TRIGGER IF NOT EXISTS annotations_au AFTER UPDATE ON annotations BEGIN
                    INSERT INTO annotations_fts(annotations_fts, rowid, selected_text, note, original_text, replacement_text)
                    VALUES ('delete', old.rowid, old.selected_text, old.note, old.original_text, old.replacement_text);
                    INSERT INTO annotations_fts(rowid, selected_text, note, original_text, replacement_text)
                    VALUES (new.rowid, new.selected_text, new.note, new.original_text, new.replacement_text);
                END;

                INSERT INTO annotations_fts(annotations_fts) VALUES('rebuild');
                """)
            }
        }
    }

    static func createReadingHistory(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS reading_history (
            id             INTEGER PRIMARY KEY AUTOINCREMENT,
            calibre_id     INTEGER NOT NULL,
            session_start  REAL    NOT NULL,
            session_end    REAL    NOT NULL,
            last_active_at REAL    NOT NULL,
            words_read     INTEGER NOT NULL DEFAULT 0,
            percent_start  REAL,
            percent_end    REAL
        );

        CREATE INDEX IF NOT EXISTS idx_reading_history_calibre
            ON reading_history(calibre_id);

        CREATE INDEX IF NOT EXISTS idx_reading_history_start
            ON reading_history(session_start);
        """)
    }

    static func createActivityEvents(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS activity_events (
            id           INTEGER PRIMARY KEY AUTOINCREMENT,
            kind         TEXT    NOT NULL,
            occurred_at  REAL    NOT NULL,
            calibre_id   INTEGER,
            entity_id    TEXT,
            payload_json TEXT    NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_activity_events_time
            ON activity_events(occurred_at DESC, id DESC);

        CREATE INDEX IF NOT EXISTS idx_activity_events_kind_time
            ON activity_events(kind, occurred_at DESC, id DESC);

        CREATE INDEX IF NOT EXISTS idx_activity_events_calibre
            ON activity_events(calibre_id);

        CREATE INDEX IF NOT EXISTS idx_activity_events_kind_entity
            ON activity_events(kind, entity_id);
        """)
    }

    static func migrateUnifiedActivityAndSessions(db: Connection) throws {
        let migrationName = "v2_unified_activity_and_sessions"
        guard try !hasAppliedMigration(migrationName, db: db) else { return }

        let fractionalISO = ISO8601DateFormatter()
        fractionalISO.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standardISO = ISO8601DateFormatter()
        standardISO.formatOptions = [.withInternetDateTime]

        func parseEpoch(_ value: Binding?) -> Double? {
            if let num = value as? Double { return num }
            if let num = value as? Int64 { return Double(num) }
            if let str = value as? String {
                if let parsed = fractionalISO.date(from: str) ?? standardISO.date(from: str) {
                    return parsed.timeIntervalSince1970
                }
            }
            return nil
        }

        try db.transaction {
            try db.execute("DROP TABLE IF EXISTS book_opens")

            let hasLastActive = try columnExists("reading_history", "last_active_at", db: db)
            if !hasLastActive {
                var legacyRows: [(calibreID: Int64, start: Double, end: Double, words: Int64, pStart: Double?, pEnd: Double?)] = []
                var quarantineRows: [(rawCalibreID: String, rawStart: String, rawEnd: String)] = []
                do {
                    let stmt = try db.prepare(
                        "SELECT calibre_id, session_start, session_end, words_read, percent_start, percent_end FROM reading_history"
                    )
                    defer { stmt.reset() }
                    while let row = try stmt.failableNext() {
                        guard let calibreID = row[0] as? Int64,
                              let startEpoch = parseEpoch(row[1]),
                              let endEpoch = parseEpoch(row[2]) else {
                            quarantineRows.append((
                                rawCalibreID: String(describing: row[0]),
                                rawStart: String(describing: row[1]),
                                rawEnd: String(describing: row[2])
                            ))
                            continue
                        }
                        let words = max(0, (row[3] as? Int64) ?? 0)
                        let pStart = row[4] as? Double
                        let pEnd = row[5] as? Double
                        legacyRows.append((calibreID, startEpoch, max(startEpoch, endEpoch), words, pStart, pEnd))
                    }
                }

                if !quarantineRows.isEmpty {
                    try db.execute("""
                        CREATE TABLE IF NOT EXISTS reading_history_quarantine (
                            id INTEGER PRIMARY KEY AUTOINCREMENT,
                            raw_calibre_id TEXT,
                            raw_session_start TEXT,
                            raw_session_end TEXT,
                            quarantined_at REAL NOT NULL
                        )
                        """)
                    let now = Date().timeIntervalSince1970
                    for item in quarantineRows {
                        try db.run(
                            "INSERT INTO reading_history_quarantine (raw_calibre_id, raw_session_start, raw_session_end, quarantined_at) VALUES (?, ?, ?, ?)",
                            item.rawCalibreID, item.rawStart, item.rawEnd, now
                        )
                    }
                }

                try db.execute("DROP TABLE reading_history")
                try createReadingHistory(db: db)

                for item in legacyRows {
                    try db.run(
                        """
                        INSERT INTO reading_history
                        (calibre_id, session_start, session_end, last_active_at, words_read, percent_start, percent_end)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                        item.calibreID,
                        item.start,
                        item.end,
                        item.end,
                        item.words,
                        item.pStart,
                        item.pEnd
                    )
                }
            }

            try markMigrationApplied(migrationName, db: db)
        }
    }

    static func bootstrapSystemCollections(db: Connection) throws {
        let now = Date.ISO8601FormatStyle().format(Date())
        let sql = """
        INSERT OR IGNORE INTO collections (id, name, kind, is_system, created_at, sort_order)
        VALUES (?, ?, ?, 1, ?, ?)
        """
        for row in SystemCollectionID.bootstrapRows {
            try db.run(sql, row.id, row.name, row.kind, now, row.sortOrder)
        }
    }

    /// Checks whether `column` already exists on `table`, so additive
    /// migrations can be made idempotent instead of relying on `try?` to
    /// swallow the "duplicate column name" error on every launch.
    static func columnExists(_ table: String, _ column: String, db: Connection) throws -> Bool {
        let rows = try db.prepare("PRAGMA table_info(\(table))").map { $0 }
        return rows.contains { ($0[1] as? String) == column }
    }

    static func createAO3Metadata(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS ao3_metadata (
            calibre_id INTEGER PRIMARY KEY,
            story_url TEXT,
            ao3_work_id TEXT,
            authors_json TEXT,
            author_names_json TEXT,
            kudos_count INTEGER,
            word_count INTEGER,
            chapter_current INTEGER,
            chapter_total INTEGER,
            is_complete INTEGER NOT NULL DEFAULT 0,
            language TEXT,
            published_date TEXT,
            updated_date TEXT,
            fandoms_json TEXT,
            relationships_json TEXT,
            characters_json TEXT,
            additional_tags_json TEXT,
            category_json TEXT,
            ao3_collections_json TEXT,
            series_json TEXT,
            rating TEXT,
            warnings_json TEXT,
            extracted_at TEXT NOT NULL,
            is_restricted INTEGER,
            remote_chapter_current INTEGER,
            remote_chapter_total INTEGER,
            remote_word_count INTEGER,
            remote_is_complete INTEGER,
            remote_updated_date TEXT,
            remote_checked_at REAL,
            remote_source TEXT
        );
        """)
        if try !columnExists("ao3_metadata", "is_restricted", db: db) {
            try db.run("ALTER TABLE ao3_metadata ADD COLUMN is_restricted INTEGER")
        }
        // Additive columns for libraries whose ao3_metadata table predates rating/
        // warnings extraction. CREATE TABLE IF NOT EXISTS above only applies to
        // brand-new tables, so existing tables need these added explicitly.
        if try !columnExists("ao3_metadata", "rating", db: db) {
            try db.run("ALTER TABLE ao3_metadata ADD COLUMN rating TEXT")
        }
        if try !columnExists("ao3_metadata", "warnings_json", db: db) {
            try db.run("ALTER TABLE ao3_metadata ADD COLUMN warnings_json TEXT")
        }
        if try !columnExists("ao3_metadata", "authors_json", db: db) {
            try db.run("ALTER TABLE ao3_metadata ADD COLUMN authors_json TEXT")
        }
        // author_names_json is a flat [String] of display names (pseud, falling
        // back to username), kept alongside the structured authors_json. The
        // generic facet aggregation (AmbrosiaMetaDB.topFacets/
        // topFacetsUnconstrained) runs `json_each` expecting a scalar-string
        // array, same shape as fandoms_json/warnings_json/etc. — authors_json's
        // array-of-objects shape isn't that, so AO3FacetField.author points at
        // this denormalized column instead. authors_json remains the source of
        // truth for anything that needs the structured entry (profile URL,
        // pseud/username, source tier).
        if try !columnExists("ao3_metadata", "author_names_json", db: db) {
            try db.run("ALTER TABLE ao3_metadata ADD COLUMN author_names_json TEXT")
        }
        // Remote AO3 status columns populated by Nectar metadata-only imports so
        // Ambrosia can detect outdated local EPUBs without overwriting local baselines.
        let remoteColumns: [(String, String)] = [
            ("remote_chapter_current", "INTEGER"),
            ("remote_chapter_total", "INTEGER"),
            ("remote_word_count", "INTEGER"),
            ("remote_is_complete", "INTEGER"),
            ("remote_updated_date", "TEXT"),
            ("remote_checked_at", "REAL"),
            ("remote_source", "TEXT")
        ]
        for (colName, colType) in remoteColumns where try !columnExists("ao3_metadata", colName, db: db) {
            try db.run("ALTER TABLE ao3_metadata ADD COLUMN \(colName) \(colType)")
        }
        try db.execute("""
        CREATE TABLE IF NOT EXISTS series (
            series_id INTEGER PRIMARY KEY AUTOINCREMENT,
            series_key TEXT NOT NULL,
            name TEXT NOT NULL,
            ao3_series_id TEXT,
            calibre_series_id INTEGER,
            name_key TEXT,
            created_at TEXT NOT NULL,
            CHECK (ao3_series_id IS NULL OR ao3_series_id <> ''),
            CHECK (ao3_series_id IS NOT NULL OR calibre_series_id IS NOT NULL OR name_key IS NOT NULL)
        );
        CREATE UNIQUE INDEX IF NOT EXISTS idx_series_key ON series(series_key);
        CREATE UNIQUE INDEX IF NOT EXISTS idx_series_ao3 ON series(ao3_series_id) WHERE ao3_series_id IS NOT NULL;
        CREATE UNIQUE INDEX IF NOT EXISTS idx_series_calibre ON series(calibre_series_id) WHERE calibre_series_id IS NOT NULL;
        CREATE UNIQUE INDEX IF NOT EXISTS idx_series_name ON series(name_key) WHERE name_key IS NOT NULL;

        CREATE TABLE IF NOT EXISTS series_cache (
            calibre_id INTEGER NOT NULL,
            series_id INTEGER NOT NULL REFERENCES series(series_id),
            series_index INTEGER NOT NULL,
            is_anthology INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (calibre_id, series_id)
        );
        CREATE INDEX IF NOT EXISTS idx_series_cache_series ON series_cache(series_id, series_index);

        CREATE TABLE IF NOT EXISTS series_collection_members (
            collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
            series_id INTEGER NOT NULL REFERENCES series(series_id) ON DELETE CASCADE,
            added_at TEXT NOT NULL,
            PRIMARY KEY (collection_id, series_id)
        );
        CREATE TABLE IF NOT EXISTS series_collection_exclusions (
            collection_id TEXT NOT NULL,
            series_id INTEGER NOT NULL,
            calibre_id INTEGER NOT NULL,
            PRIMARY KEY (collection_id, series_id, calibre_id),
            FOREIGN KEY (collection_id, series_id)
                REFERENCES series_collection_members(collection_id, series_id) ON DELETE CASCADE
        );
        DROP VIEW IF EXISTS effective_collection_members;
        CREATE VIEW effective_collection_members AS
        SELECT collection_id, calibre_id, added_at FROM collection_members
        UNION ALL
        SELECT f.collection_id, m.calibre_id, f.added_at
        FROM series_collection_members f
        JOIN series_cache m ON m.series_id = f.series_id
        WHERE NOT EXISTS (
            SELECT 1 FROM series_collection_exclusions x
            WHERE x.collection_id = f.collection_id
              AND x.series_id = f.series_id
              AND x.calibre_id = m.calibre_id
        );

        CREATE TABLE IF NOT EXISTS series_placeholders (
            series_name TEXT NOT NULL,
            series_key TEXT NOT NULL,
            part_index INTEGER NOT NULL,
            note TEXT,
            PRIMARY KEY (series_key, part_index)
        );

        CREATE TABLE IF NOT EXISTS ao3_extraction_diagnostics (
            calibre_id INTEGER PRIMARY KEY,
            status TEXT NOT NULL,
            reason TEXT NOT NULL,
            epub_path TEXT,
            epub_filename TEXT,
            spine_items_checked INTEGER,
            attempted_at TEXT NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_ao3_extraction_diagnostics_status
            ON ao3_extraction_diagnostics(status);

        """)
    }

    /// Resolves stable identity inside the database actor. Existing rows keep
    /// their creation-time key when the display name changes.
    func resolveSeriesID(name: String, ao3ID: String?, calibreSeriesID: Int?) throws -> Int {
        let cleanedAO3ID = ao3ID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedAO3ID = cleanedAO3ID?.isEmpty == false ? cleanedAO3ID : nil
        let nameKey = NormalizedSeriesName.key(name)
        let identityColumn: String
        let identityValue: Binding
        let key: String
        let normalizedName: String?
        if let normalizedAO3ID {
            identityColumn = "ao3_series_id"
            identityValue = normalizedAO3ID
            key = "ao3:\(normalizedAO3ID)"
            normalizedName = nil
        } else if let calibreSeriesID {
            identityColumn = "calibre_series_id"
            identityValue = calibreSeriesID
            key = "calibre:\(calibreSeriesID)"
            normalizedName = nil
        } else {
            identityColumn = "name_key"
            identityValue = nameKey
            key = "calibre-name:\(name.trimmingCharacters(in: .whitespacesAndNewlines))"
            normalizedName = nameKey
        }
        if let row = try db.prepare("SELECT series_id FROM series WHERE \(identityColumn) = ?", [identityValue]).map({ $0 }).first,
           let id = row.int(at: 0) {
            try db.run("UPDATE series SET name = ? WHERE series_id = ?", [name, id])
            return id
        }
        try run("""
            INSERT INTO series (series_key, name, ao3_series_id, calibre_series_id, name_key, created_at)
            VALUES (?, ?, ?, ?, ?, ?)
            """, [key, name, normalizedAO3ID, calibreSeriesID, normalizedName,
                  isoFormatter.string(from: Date())])
        // Read the inserted row ID from the same write connection. The
        // read-only connection cannot see an uncommitted insert in this
        // transaction.
        guard let id = (try db.scalar("SELECT last_insert_rowid()") as? Int64).map(Int.init) else {
            throw NSError(domain: "AmbrosiaMetaDB", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to resolve series identity for \(name)"])
        }
        return id
    }

    /// One-time data repair: prior to the `insertCalibreSeriesFallback` fix
    /// above, a book could accumulate both a real AO3-derived `series_cache`
    /// row and a spurious Calibre-fallback row under an unrelated series_key.
    /// The spurious row pulls the book into whatever Calibre series shares
    /// that name across the whole library, which can be a huge, meaningless
    /// group. This deletes any Calibre-fallback row (`ao3_series_id IS NULL`)
    /// for a `calibre_id` that also has a genuine AO3 row (`ao3_series_id IS
    /// NOT NULL`), leaving only the genuine AO3 series membership. Gated on
    /// `PRAGMA user_version` per Invariant 11 so it runs exactly once.
    /// One-time schema migration: `ao3_author_username` was a dead scalar
    /// column — the old extractor never populated it (always nil in every
    /// extracted record). `AO3MetadataRecord.authors` replaces it with a
    /// structured, potentially multi-author array stored as `authors_json`
    /// (added additively in `createAO3Metadata` above, mirroring
    /// §7.1 (Phase 6): universal per-book index. Every book for which
    /// `EPUBParser.parse()` succeeds gets a row here, AO3 or not — see
    /// LibrarySession.extractOneBook's `.indexed` outcome. `title`/`description`
    /// are captured but intentionally not wired into any filter/sort surface;
    /// title/comment filtering stays Calibre-backed per §7's opening decision.
    static func createBookIndex(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS book_index (
            calibre_id   INTEGER PRIMARY KEY,
            title        TEXT,
            description  TEXT,
            word_count   INTEGER,
            pub_date     TEXT,
            publisher    TEXT,
            subject      TEXT,
            indexed_at   TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_book_index_wordcount ON book_index(word_count);
        """)
    }

    /// §4.1 (Phase 3): normalizes AO3-sourced author data out of Calibre's
    /// `authors`/`books_authors_link` and into Ambrosia's own table, scoped
    /// to books that reach `.success` in `extractOneBook` -- mirrors
    /// `ao3_metadata`'s own scope, not universal like `book_index` (see
    /// `writeBookAuthors`, called from `insertBatch`). `sort_order` preserves
    /// multi-author ordering; composite primary key on (calibre_id,
    /// sort_order) rather than a surrogate key, following this codebase's
    /// other additive-table convention (`series_cache`, `book_tags`-shaped
    /// tables). No migration needed beyond `CREATE TABLE IF NOT EXISTS`
    /// itself -- brand-new table, not a destructive change (Invariant 11).
    static func createBookAuthors(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS book_authors (
            calibre_id  INTEGER NOT NULL,
            name        TEXT    NOT NULL,
            source      TEXT    NOT NULL,
            sort_order  INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (calibre_id, sort_order)
        );
        CREATE INDEX IF NOT EXISTS idx_book_authors_name ON book_authors(name);
        CREATE INDEX IF NOT EXISTS idx_book_authors_name_lower ON book_authors(LOWER(name));
        CREATE INDEX IF NOT EXISTS idx_book_authors_calibre ON book_authors(calibre_id);
        """)
    }

    /// Phase 4 (§5.2): normalized AO3 tag membership, one row per (book, tag,
    /// type). Sourced from ao3_metadata's already-typed JSON columns at write
    /// time (§5.3): `tag_type` uses AO3FacetField's granularity (fandom/
    /// relationship/character/freeform/rating/warning/category), not the
    /// coarser FilterField.tag "any type" bucket a rule searches against.
    /// Composite primary key on (calibre_id, tag_name, tag_type) rather than
    /// tag_name alone: a freeform tag and a fandom tag could collide on the
    /// exact same string in principle (AO3 doesn't prevent it), and the type
    /// is part of the identity here, not just a label.
    static func createBookTags(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS book_tags (
            calibre_id  INTEGER NOT NULL,
            tag_name    TEXT    NOT NULL,
            tag_type    TEXT    NOT NULL,
            PRIMARY KEY (calibre_id, tag_name, tag_type)
        );

        CREATE INDEX IF NOT EXISTS idx_book_tags_name ON book_tags(tag_name);
        CREATE INDEX IF NOT EXISTS idx_book_tags_name_lower ON book_tags(LOWER(tag_name));
        CREATE INDEX IF NOT EXISTS idx_book_tags_calibre ON book_tags(calibre_id);
        CREATE INDEX IF NOT EXISTS idx_book_tags_type ON book_tags(tag_type, tag_name);
        CREATE INDEX IF NOT EXISTS idx_book_tags_type_lower ON book_tags(tag_type, LOWER(tag_name));

        CREATE TABLE IF NOT EXISTS tag_canonical_map (
            tag_name        TEXT NOT NULL PRIMARY KEY,
            canonical_name  TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_tag_canonical_map_name ON tag_canonical_map(canonical_name);
        """)
    }

    /// `error_log` is the durable counterpart to the `#if DEBUG print`
    /// statements used elsewhere in the app: those are fine for development
    /// but leave no trail once a release build is running in the field. This
    /// gives failures in AO3 extraction, EPUB parsing, and `LocalFeedServer`
    /// routes (none of which had any durable diagnostic trail before this) a
    /// queryable, prunable record, viewable via `ErrorLogView`. Scoped-per-
    /// subsystem diagnostics that already exist (`ao3_extraction_diagnostics`)
    /// are unaffected -- this is a general-purpose complement, not a
    /// replacement. Additive-only (`CREATE TABLE IF NOT EXISTS`), so no
    /// `schema_migrations` gating is needed -- see the migration note in
    /// `docs/metadb-and-migrations.md`.
    static func createErrorLog(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS error_log (
            id           INTEGER PRIMARY KEY AUTOINCREMENT,
            occurred_at  TEXT    NOT NULL,
            subsystem    TEXT    NOT NULL,
            operation    TEXT    NOT NULL,
            message      TEXT    NOT NULL,
            file         TEXT,
            line         INTEGER,
            calibre_id   INTEGER
        );

        CREATE INDEX IF NOT EXISTS idx_error_log_occurred_at ON error_log(occurred_at);
        CREATE INDEX IF NOT EXISTS idx_error_log_calibre ON error_log(calibre_id);
        """)
    }

    static func createBookState(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS book_state (
            calibre_id                  INTEGER PRIMARY KEY NOT NULL,
            last_opened_date            REAL NOT NULL DEFAULT 0,
            total_read_percent          REAL NOT NULL DEFAULT 0.0,
            total_reading_time_seconds  REAL NOT NULL DEFAULT 0.0,
            last_spine_index            INTEGER NOT NULL DEFAULT 0,
            last_character_offset       INTEGER NOT NULL DEFAULT 0,
            last_scroll_offset          REAL NOT NULL DEFAULT 0.0,
            elo_score                   REAL NOT NULL DEFAULT 1000.0,
            elo_match_count             INTEGER NOT NULL DEFAULT 0,
            updated_at                  REAL NOT NULL DEFAULT (strftime('%s', 'now'))
        );

        CREATE INDEX IF NOT EXISTS idx_book_state_opened ON book_state(last_opened_date DESC);
        CREATE INDEX IF NOT EXISTS idx_book_state_percent ON book_state(total_read_percent);
        """)
    }

    static func createReadingGoals(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS reading_goals (
            id                  INTEGER PRIMARY KEY AUTOINCREMENT,
            target_books_count  INTEGER NOT NULL,
            period_start        REAL NOT NULL,
            period_end          REAL NOT NULL,
            created_at          REAL NOT NULL DEFAULT (strftime('%s', 'now'))
        );

        CREATE INDEX IF NOT EXISTS idx_reading_goals_period ON reading_goals(period_start, period_end);
        """)
    }

    static func createVisibilityRules(db: Connection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS visibility_rules (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            rule_type   TEXT    NOT NULL,
            field       TEXT    NOT NULL,
            value       TEXT    NOT NULL,
            match_mode  TEXT    NOT NULL DEFAULT 'exact',
            created_at  REAL    NOT NULL DEFAULT (strftime('%s', 'now')),
            enabled     INTEGER NOT NULL DEFAULT 1
        );

        CREATE INDEX IF NOT EXISTS idx_visibility_rules_enabled ON visibility_rules(enabled, rule_type);
        """)
    }

    /// Maximum number of error log records retained during open-time pruning.
    static let errorLogRetention = 1000

    static func pruneStaleDiagnostics(db: Connection) {
        _ = try? db.run("""
            DELETE FROM ao3_extraction_diagnostics
            WHERE calibre_id IN (SELECT calibre_id FROM ao3_metadata);
            """)
    }
}
