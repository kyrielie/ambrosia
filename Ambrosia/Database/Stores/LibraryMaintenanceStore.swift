// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

/// Owns SQLite queries and mutations for error logs, maintenance dismissals,
/// library health snapshots, and deletion cleanup, executing reads concurrently
/// on `AmbrosiaMetaDBReader` and writes on `AmbrosiaMetaDB`.
struct LibraryMaintenanceStore: Sendable {
    let metaDB: AmbrosiaMetaDB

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

    // MARK: - Error Log

    func recentErrors(limit: Int = 200) async throws -> [ErrorLogEntry] {
        try await metaDB.reader.withConnection { readDB in
            try Self.fetchRecentErrors(limit: limit, on: readDB)
        }
    }

    func clearErrorLog() async throws {
        try await metaDB.withWriteConnection { db in
            try Self.clearErrorLogRows(on: db)
        }
    }

    func pruneErrorLog(keeping count: Int) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.pruneErrorLogRows(keeping: count, on: db)
        }
    }

    func logError(
        subsystem: String,
        operation: String,
        message: String,
        calibreID: Int? = nil,
        file: String = #fileID,
        line: Int = #line
    ) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.insertErrorLogRow(
                subsystem: subsystem,
                operation: operation,
                message: message,
                calibreID: calibreID,
                file: file,
                line: line,
                on: db
            )
        }
    }

    // MARK: - Maintenance Dismissals & Health Snapshots

    func dismissedMaintenanceKeys(kind: String) async -> Set<String> {
        await metaDB.reader.withConnection { readDB in
            Self.fetchDismissedMaintenanceKeys(kind: kind, on: readDB)
        }
    }

    func dismissMaintenanceItem(kind: String, targetKey: String) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.upsertMaintenanceDismissal(kind: kind, targetKey: targetKey, on: db)
        }
    }

    func undismissMaintenanceItem(kind: String, targetKey: String) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.deleteMaintenanceDismissal(kind: kind, targetKey: targetKey, on: db)
        }
    }

    func allAO3HealthSnapshots() async -> [AO3HealthSnapshot] {
        await metaDB.reader.withConnection { readDB in
            Self.fetchAllAO3HealthSnapshots(on: readDB)
        }
    }

    func allAnthologyCacheIDs() async -> Set<Int> {
        await metaDB.reader.withConnection { readDB in
            Self.fetchAllAnthologyCacheIDs(on: readDB)
        }
    }

    func allSeriesCacheEntries() async -> [SeriesCacheEntry] {
        await metaDB.reader.withConnection { readDB in
            Self.fetchAllSeriesCacheEntries(on: readDB)
        }
    }

    func effectiveCollectionBookIDs(collectionID: String) async -> Set<Int> {
        await metaDB.reader.withConnection { readDB in
            Self.fetchEffectiveCollectionBookIDs(collectionID: collectionID, on: readDB)
        }
    }

    // MARK: - Activity Event Delegation

    func activityEventCounts() async throws -> [ActivityEventKind: Int] {
        try await metaDB.activityEventStore.activityEventCounts()
    }

    func fetchActivityEvents(
        kinds: [ActivityEventKind]? = nil,
        beforeOccurredAt: Date? = nil,
        beforeID: Int64? = nil,
        limit: Int = 100
    ) async throws -> [StoredActivityEvent] {
        try await metaDB.activityEventStore.fetchActivityEvents(
            kinds: kinds,
            beforeOccurredAt: beforeOccurredAt,
            beforeID: beforeID,
            limit: limit
        )
    }

    @discardableResult
    func recordActivityEvent(
        kind: ActivityEventKind,
        occurredAt: Date = Date(),
        calibreID: Int? = nil,
        entityID: String? = nil,
        payloadJSON: String
    ) async throws -> Int64 {
        try await metaDB.activityEventStore.recordActivityEvent(
            kind: kind,
            occurredAt: occurredAt,
            calibreID: calibreID,
            entityID: entityID,
            payloadJSON: payloadJSON
        )
    }

    func deleteActivityEvent(id: Int64) async throws {
        try await metaDB.activityEventStore.deleteActivityEvent(id: id)
    }

    func clearActivityAndSearchHistory() async throws {
        try await metaDB.activityEventStore.clearActivityAndSearchHistory()
    }

    func saveLibraryHealthSummary(_ summary: LibraryHealthSummary) async throws {
        try await metaDB.saveLibraryHealthSummary(summary)
    }

    func vacuumAndCheckpoint() async throws {
        try await metaDB.vacuumAndCheckpoint()
    }

    func fetchOutdatedEPUBs() async throws -> [OutdatedEPUBRecord] {
        try await metaDB.fetchOutdatedEPUBs()
    }

    func existingBookIndexIDs() async throws -> Set<Int> {
        try await metaDB.existingBookIndexIDs()
    }

    // MARK: - Direct SQL Operations

    static func insertErrorLogRow(
        subsystem: String,
        operation: String,
        message: String,
        calibreID: Int? = nil,
        file: String = #fileID,
        line: Int = #line,
        on db: Connection
    ) throws {
        let iso = ISO8601DateFormatter()
        try db.run(
            """
            INSERT INTO error_log (occurred_at, subsystem, operation, message, file, line, calibre_id)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            [iso.string(from: Date()), subsystem, operation, message, file, line, calibreID]
        )
    }

    static func fetchRecentErrors(limit: Int = 200, on db: Connection) throws -> [ErrorLogEntry] {
        let rows = try db.prepareRows(
            """
            SELECT id, occurred_at, subsystem, operation, message, file, line, calibre_id
            FROM error_log
            ORDER BY occurred_at DESC, id DESC
            LIMIT ?
            """,
            [limit]
        )
        let iso = ISO8601DateFormatter()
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

    static func pruneErrorLogRows(keeping count: Int, on db: Connection) throws {
        try db.run(
            """
            DELETE FROM error_log
            WHERE id NOT IN (
                SELECT id FROM error_log ORDER BY occurred_at DESC, id DESC LIMIT ?
            )
            """,
            [count]
        )
    }

    static func clearErrorLogRows(on db: Connection) throws {
        try db.run("DELETE FROM error_log")
    }

    static func fetchAllAO3HealthSnapshots(on db: Connection) -> [AO3HealthSnapshot] {
        let sql = """
            SELECT calibre_id, ao3_work_id, word_count, chapter_current, chapter_total,
                   is_complete, published_date, updated_date, series_json, extracted_at
            FROM ao3_metadata
        """
        guard let rows = try? db.prepare(sql).map({ $0 }) else { return [] }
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

    static func fetchAllAnthologyCacheIDs(on db: Connection) -> Set<Int> {
        let sql = "SELECT DISTINCT calibre_id FROM series_cache WHERE is_anthology = 1"
        guard let rows = try? db.prepare(sql).map({ $0 }) else { return [] }
        var ids = Set<Int>()
        for row in rows {
            if let cid = row.int(at: 0) {
                ids.insert(cid)
            }
        }
        return ids
    }

    static func fetchAllSeriesCacheEntries(on db: Connection) -> [SeriesCacheEntry] {
        let sql = """
        SELECT m.calibre_id, s.name, m.series_index, s.ao3_series_id,
               m.is_anthology, s.calibre_series_id, s.series_id, s.series_key
        FROM series_cache m JOIN series s ON s.series_id = m.series_id
        ORDER BY s.name, m.series_index
        """
        guard let rows = try? db.prepareRows(sql, []) else { return [] }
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

    static func fetchEffectiveCollectionBookIDs(collectionID: String, on db: Connection) -> Set<Int> {
        let sql = "SELECT calibre_id FROM effective_collection_members WHERE collection_id = ?"
        guard let rows = try? db.prepare(sql, collectionID).map({ $0 }) else { return [] }
        var ids = Set<Int>()
        for row in rows {
            if let cid = row.int(at: 0) {
                ids.insert(cid)
            }
        }
        return ids
    }

    static func upsertMaintenanceDismissal(kind: String, targetKey: String, on db: Connection) throws {
        let now = Date.ISO8601FormatStyle().format(Date())
        try db.run(
            """
            INSERT OR REPLACE INTO maintenance_dismissals (kind, target_key, dismissed_at)
            VALUES (?, ?, ?)
            """,
            kind, targetKey, now
        )
    }

    static func deleteMaintenanceDismissal(kind: String, targetKey: String, on db: Connection) throws {
        try db.run(
            "DELETE FROM maintenance_dismissals WHERE kind = ? AND target_key = ?",
            kind, targetKey
        )
    }

    static func fetchDismissedMaintenanceKeys(kind: String, on db: Connection) -> Set<String> {
        let sql = "SELECT target_key FROM maintenance_dismissals WHERE kind = ?"
        guard let rows = try? db.prepare(sql, kind).map({ $0 }) else { return [] }
        var keys = Set<String>()
        for row in rows {
            if let key = row[0] as? String {
                keys.insert(key)
            }
        }
        return keys
    }

    static func deleteAO3MetadataRows(for calibreID: Int, on db: Connection) throws {
        try db.run("DELETE FROM ao3_metadata WHERE calibre_id = ?", calibreID)
        try db.run("DELETE FROM ao3_extraction_diagnostics WHERE calibre_id = ?", calibreID)
        try db.run("DELETE FROM series_cache WHERE calibre_id = ?", calibreID)
        try db.run("DELETE FROM book_authors WHERE calibre_id = ?", calibreID)
        try db.run("DELETE FROM book_tags WHERE calibre_id = ?", calibreID)
        try db.run("DELETE FROM book_index WHERE calibre_id = ?", calibreID)
    }

    static func deleteOrphanedBookRows(uniqueIDs: [Int], on db: Connection) throws {
        let idBinding = SQLIDList.binding(uniqueIDs)
        let idClause = SQLIDList.clause(column: "calibre_id")
        let keyStringsJSON = (try? String(
            data: JSONEncoder().encode(uniqueIDs.map(String.init)),
            encoding: .utf8
        )) ?? "[]"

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
        try db.run(
            "DELETE FROM library_state WHERE key IN (?, ?)",
            LibraryStateKey.libraryHealthSummary,
            LibraryStateKey.extractionScanFingerprint
        )
    }
}

extension AmbrosiaMetaDB {
    nonisolated var maintenanceStore: LibraryMaintenanceStore { LibraryMaintenanceStore(metaDB: self) }
}
