import CryptoKit
import Foundation
@preconcurrency import SQLite

extension AmbrosiaMetaDB {
    // MARK: - Error log

    /// Records one failure into `error_log`. `file`/`line` default to the
    /// call site via `#fileID`/`#line` -- callers normally omit both.
    func logError(
        subsystem: String,
        operation: String,
        message: String,
        calibreID: Int? = nil,
        file: String = #fileID,
        line: Int = #line
    ) throws {
        try run(
            """
            INSERT INTO error_log (occurred_at, subsystem, operation, message, file, line, calibre_id)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            [isoFormatter.string(from: Date()), subsystem, operation, message, file, line, calibreID]
        )
    }

    /// Returns up to `limit` error-log entries, newest first.
    func recentErrors(limit: Int = 200) throws -> [ErrorLogEntry] {
        let rows = try prepare(
            """
            SELECT id, occurred_at, subsystem, operation, message, file, line, calibre_id
            FROM error_log
            ORDER BY occurred_at DESC, id DESC
            LIMIT ?
            """,
            [limit]
        )
        let iso = isoFormatter
        return rows.compactMap { row in
            guard let id = row.int64(at: 0),
                  let occurredAtString = row[metaSafe: 1] as? String,
                  let occurredAt = iso.date(from: occurredAtString),
                  let subsystem = row[metaSafe: 2] as? String,
                  let operation = row[metaSafe: 3] as? String,
                  let message = row[metaSafe: 4] as? String else { return nil }
            return ErrorLogEntry(
                id: id,
                occurredAt: occurredAt,
                subsystem: subsystem,
                operation: operation,
                message: message,
                file: row[metaSafe: 5] as? String,
                line: row.int(at: 6),
                calibreID: row.int(at: 7)
            )
        }
    }

    /// Deletes every row except the `count` most recent, so the table can be
    /// pruned periodically instead of growing unbounded.
    func pruneErrorLog(keeping count: Int) throws {
        try run(
            """
            DELETE FROM error_log
            WHERE id NOT IN (
                SELECT id FROM error_log ORDER BY occurred_at DESC, id DESC LIMIT ?
            )
            """,
            [count]
        )
    }

    func clearErrorLog() throws {
        try run("DELETE FROM error_log")
    }
    // MARK: - Library Health & Maintenance Queries

    struct AO3HealthSnapshot: Sendable {
        let calibreID: Int
        let workID: String?
        let wordCount: Int?
        let chapterCurrent: Int?
        let chapterTotal: Int?
        let isComplete: Bool?
        let publishedDate: String?
        let updatedDate: String?
        let series: [AO3MetadataRecord.SeriesEntry]
        let extractedAt: String
    }

    nonisolated func allAO3HealthSnapshots() async -> [AO3HealthSnapshot] {
        await reader.withConnection { readDB in
            let sql = """
                SELECT calibre_id, ao3_work_id, word_count, chapter_current, chapter_total,
                       is_complete, published_date, updated_date, series_json, extracted_at
                FROM ao3_metadata
            """
            guard let rows = try? readDB.prepare(sql).map({ $0 }) else { return [] }
            let decoder = JSONDecoder()
            var snapshots: [AO3HealthSnapshot] = []
            for row in rows {
                guard let cid = row.int(at: 0) else { continue }
                let seriesJSON = row[8] as? String
                let series: [AO3MetadataRecord.SeriesEntry]
                if let rawJSON = seriesJSON, !rawJSON.isEmpty, rawJSON != "[]", let data = rawJSON.data(using: .utf8) {
                    series = (try? decoder.decode([AO3MetadataRecord.SeriesEntry].self, from: data)) ?? []
                } else {
                    series = []
                }
                let isComp: Bool? = row.int(at: 5).map { $0 != 0 }
                snapshots.append(AO3HealthSnapshot(
                    calibreID: cid,
                    workID: row[1] as? String,
                    wordCount: row.int(at: 2),
                    chapterCurrent: row.int(at: 3),
                    chapterTotal: row.int(at: 4),
                    isComplete: isComp,
                    publishedDate: row[6] as? String,
                    updatedDate: row[7] as? String,
                    series: series,
                    extractedAt: (row[9] as? String) ?? ""
                ))
            }
            return snapshots
        }
    }

    nonisolated func allAnthologyCacheIDs() async -> Set<Int> {
        await reader.withConnection { readDB in
            let sql = "SELECT DISTINCT calibre_id FROM series_cache WHERE is_anthology = 1"
            guard let rows = try? readDB.prepare(sql).map({ $0 }) else { return [] }
            var ids = Set<Int>()
            for row in rows {
                if let cid = row.int(at: 0) {
                    ids.insert(cid)
                }
            }
            return ids
        }
    }

    func allSeriesCacheEntries() -> [SeriesCacheEntry] {
        let sql = """
        SELECT m.calibre_id, s.name, m.series_index, s.ao3_series_id,
               m.is_anthology, s.calibre_series_id, s.series_id, s.series_key
        FROM series_cache m JOIN series s ON s.series_id = m.series_id
        ORDER BY s.name, m.series_index
        """
        guard let rows = try? prepare(sql, []) else { return [] }
        return rows.compactMap { row -> SeriesCacheEntry? in
            guard let calibreID = row.int(at: 0),
                  let seriesName = row[metaSafe: 1] as? String,
                  let seriesIndex = row.int(at: 2) else { return nil }
            return SeriesCacheEntry(
                seriesID: row.int(at: 6),
                calibreID: calibreID,
                seriesName: seriesName,
                seriesIndex: seriesIndex,
                ao3SeriesID: row[metaSafe: 3] as? String,
                isAnthology: (row.int(at: 4) ?? 0) != 0,
                calibreSeriesID: row.int(at: 5),
                seriesKey: row[metaSafe: 7] as? String
            )
        }
    }

    nonisolated func effectiveCollectionBookIDs(collectionID: String) async -> Set<Int> {
        await reader.withConnection { readDB in
            let sql = "SELECT calibre_id FROM effective_collection_members WHERE collection_id = ?"
            guard let rows = try? readDB.prepare(sql, collectionID).map({ $0 }) else { return [] }
            var ids = Set<Int>()
            for row in rows {
                if let cid = row.int(at: 0) {
                    ids.insert(cid)
                }
            }
            return ids
        }
    }

    func dismissMaintenanceItem(kind: String, targetKey: String) throws {
        let now = Date.ISO8601FormatStyle().format(Date())
        try db.run(
            """
            INSERT OR REPLACE INTO maintenance_dismissals (kind, target_key, dismissed_at)
            VALUES (?, ?, ?)
            """,
            kind, targetKey, now
        )
    }

    func undismissMaintenanceItem(kind: String, targetKey: String) throws {
        try db.run(
            "DELETE FROM maintenance_dismissals WHERE kind = ? AND target_key = ?",
            kind, targetKey
        )
    }

    nonisolated func dismissedMaintenanceKeys(kind: String) async -> Set<String> {
        await reader.withConnection { readDB in
            let sql = "SELECT target_key FROM maintenance_dismissals WHERE kind = ?"
            guard let rows = try? readDB.prepare(sql, kind).map({ $0 }) else { return [] }
            var keys = Set<String>()
            for row in rows {
                if let key = row[0] as? String {
                    keys.insert(key)
                }
            }
            return keys
        }
    }

    // MARK: - Persisted Library Health Summary

    func savedLibraryHealthSummary() -> LibraryHealthSummary? {
        LibraryHealthSummary.decode(libraryState(LibraryStateKey.libraryHealthSummary))
    }

    func saveLibraryHealthSummary(_ summary: LibraryHealthSummary) throws {
        let encoded = summary.encoded()
        guard !encoded.isEmpty else { return }
        try setLibraryState(LibraryStateKey.libraryHealthSummary, encoded)
    }

    func clearLibraryHealthSummary() throws {
        try removeLibraryState(LibraryStateKey.libraryHealthSummary)
    }

    // MARK: - Deletion & Re-Extraction Cleanup
    func invalidateAO3Metadata(for calibreID: Int) throws {
        try db.transaction {
            try db.run("DELETE FROM ao3_metadata WHERE calibre_id = ?", calibreID)
            try db.run("DELETE FROM ao3_extraction_diagnostics WHERE calibre_id = ?", calibreID)
            try db.run("DELETE FROM series_cache WHERE calibre_id = ?", calibreID)
            try db.run("DELETE FROM book_authors WHERE calibre_id = ?", calibreID)
            try db.run("DELETE FROM book_tags WHERE calibre_id = ?", calibreID)
            try db.run("DELETE FROM book_index WHERE calibre_id = ?", calibreID)
            try invalidateSeriesSeedMarker()
            try removeLibraryState(LibraryStateKey.extractionScanFingerprint)
            try removeLibraryState(LibraryStateKey.libraryHealthSummary)
        }
        bookTagsRevision &+= 1
        bumpVisibilityInputsRevision()
        invalidateAO3MetadataCaches(for: calibreID)
        ao3DiagnosticsCache.removeValue(forKey: calibreID)
        invalidateBookIndexCaches(for: calibreID)
        listedNameIndices.removeAll()
        listedRoleCoverageCache.removeAll()
        rawRelationshipCountsCache = nil
        variantRelationshipCountsCache = nil
        invalidateSeriesFlagsCache()
    }

    /// Purges orphaned derived and user-state rows after book IDs are removed from `metadata.db`.
    func cleanupDeletedBooks(calibreIDs: [Int]) throws {
        let uniqueIDs = Array(Set(calibreIDs))
        guard !uniqueIDs.isEmpty else { return }
        let idBinding = SQLIDList.binding(uniqueIDs)
        let idClause = SQLIDList.clause(column: "calibre_id")
        let keyStringsJSON = (try? String(
            data: JSONEncoder().encode(uniqueIDs.map(String.init)),
            encoding: .utf8
        )) ?? "[]"

        try db.transaction {
            for table in [
                "ao3_metadata",
                "ao3_extraction_diagnostics",
                "series_cache",
                "series_collection_exclusions",
                "book_authors",
                "book_tags",
                "book_index",
                "book_state",
                "annotations",
                "reading_history",
                "activity_events",
                "collection_members"
            ] {
                try db.run("DELETE FROM \(table) WHERE \(idClause)", [idBinding])
            }
            try db.run(
                "DELETE FROM maintenance_dismissals WHERE target_key IN (SELECT value FROM json_each(?))",
                [keyStringsJSON as Binding?]
            )
            try invalidateSeriesSeedMarker()
            try db.run(
                "DELETE FROM library_state WHERE key IN (?, ?)",
                LibraryStateKey.libraryHealthSummary,
                LibraryStateKey.extractionScanFingerprint
            )
        }

        bookTagsRevision &+= 1
        bumpVisibilityInputsRevision()
        for calibreID in uniqueIDs {
            bookStateCache.removeValue(forKey: calibreID)
            ao3MetadataCache.removeValue(forKey: calibreID)
            ao3DiagnosticsCache.removeValue(forKey: calibreID)
            seriesEntriesCache.removeValue(forKey: calibreID)
        }
        seriesEntriesByKeyCache.removeAll()
        singletonWarningsCache.removeAll()
        listedNameIndices.removeAll()
        listedRoleCoverageCache.removeAll()
        rawRelationshipCountsCache = nil
        variantRelationshipCountsCache = nil
        invalidateSeriesFlagsCache()
    }
}
