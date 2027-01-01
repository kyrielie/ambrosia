// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

/// Owns `series` and `series_cache` SQL queries previously embedded in
/// `AmbrosiaMetaDB+Series.swift`.
///
/// Uncached read queries execute concurrently on `AmbrosiaMetaDBReader` (WAL mode).
struct SeriesStore: Sendable {
    let metaDB: AmbrosiaMetaDB

    /// Shared leadership computation for `neverLeadsSeriesIDs()` and
    /// `leadsAtLeastOneSeriesIDs()`. The tie-break (`series_index ASC, calibre_id ASC`)
    /// must match the in-memory sort used when building `SeriesGroup.works`.
    static let seriesLeadershipCTE = """
    WITH series_totals AS (
        SELECT series_id,
               COUNT(*) AS series_count,
               MAX(is_anthology) AS anthology
        FROM series_cache
        GROUP BY series_id
    ),
    ordered AS (
        SELECT sc.calibre_id,
               sc.series_id,
               ROW_NUMBER() OVER (
                   PARTITION BY sc.series_id
                   ORDER BY sc.series_index ASC, sc.calibre_id ASC
               ) AS rn
        FROM series_cache sc
    ),
    qualifying AS (
        SELECT o.calibre_id, o.rn
        FROM ordered o
        JOIN series_totals st ON st.series_id = o.series_id
        WHERE st.series_count > 1 AND st.anthology = 0
    ),
    leadership AS (
        SELECT calibre_id, MIN(rn) AS best_rn FROM qualifying GROUP BY calibre_id
    )
    """

    // MARK: - Async Concurrent WAL Reads

    func expandedSeriesMemberIDs(for calibreIDs: [Int]) async throws -> Set<Int> {
        guard !calibreIDs.isEmpty else { return [] }
        return try await metaDB.reader.withConnection { readDB in
            try Self.expandedSeriesMemberIDs(on: readDB, for: calibreIDs)
        }
    }

    func qualifyingSeriesNames(for calibreIDs: [Int]) async throws -> [Int: String] {
        guard !calibreIDs.isEmpty else { return [:] }
        return try await metaDB.reader.withConnection { readDB in
            try Self.qualifyingSeriesNames(on: readDB, for: calibreIDs)
        }
    }

    func neverLeadsSeriesIDs() async throws -> Set<Int> {
        try await metaDB.reader.withConnection { readDB in
            try Self.neverLeadsSeriesIDs(on: readDB)
        }
    }

    func leadsAtLeastOneSeriesIDs() async throws -> Set<Int> {
        try await metaDB.reader.withConnection { readDB in
            try Self.leadsAtLeastOneSeriesIDs(on: readDB)
        }
    }

    func fetchSeriesName(forAO3SeriesID ao3SeriesID: String) async throws -> String? {
        try await metaDB.reader.withConnection { readDB in
            try Self.fetchSeriesName(on: readDB, forAO3SeriesID: ao3SeriesID)
        }
    }

    func seriesEntries(for calibreIDs: [Int]) async throws -> [SeriesCacheEntry] {
        try await metaDB.seriesEntries(for: calibreIDs)
    }

    func seriesEntries(keys: [String]) async throws -> [SeriesCacheEntry] {
        try await metaDB.seriesEntries(keys: keys)
    }

    func singletonNonLeadingSeriesEntries(for calibreIDs: [Int]) async throws -> [Int: [SingletonSeriesWarning]] {
        try await metaDB.singletonNonLeadingSeriesEntries(for: calibreIDs)
    }

    func hasSeriesFlags() async throws -> Bool {
        try await metaDB.hasSeriesFlags()
    }

    func collectUnreferencedSeries() async throws {
        try await metaDB.collectUnreferencedSeries()
    }

    func insertCalibreSeriesFallback(_ entries: [SeriesCacheWriteInput]) async throws {
        try await metaDB.insertCalibreSeriesFallback(entries)
    }

    // MARK: - SQL Implementation (Connection-level)

    static func collectUnreferencedSeries(on conn: Connection) throws {
        try conn.run("""
            DELETE FROM series
            WHERE NOT EXISTS (SELECT 1 FROM series_cache WHERE series_cache.series_id = series.series_id)
              AND NOT EXISTS (SELECT 1 FROM series_collection_members
                              WHERE series_collection_members.series_id = series.series_id)
            """)
    }

    static func hasSeriesFlags(on conn: Connection) throws -> Bool {
        let count = (try conn.scalar("SELECT COUNT(*) FROM series_collection_members")) as? Int64 ?? 0
        return count > 0
    }

    static func fetchSeriesEntries(on conn: Connection, for calibreIDs: [Int]) throws -> [SeriesCacheEntry] {
        guard !calibreIDs.isEmpty else { return [] }
        let sql = """
        SELECT m.calibre_id, s.name, m.series_index, s.ao3_series_id,
               m.is_anthology, s.calibre_series_id, s.series_id, s.series_key
        FROM series_cache m JOIN series s ON s.series_id = m.series_id
        WHERE \(SQLIDList.clause(column: "m.calibre_id"))
        ORDER BY s.name, m.series_index
        """
        return try conn.prepareRows(sql, [SQLIDList.binding(calibreIDs)]).compactMap { row in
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

    static func fetchSeriesEntries(on conn: Connection, keys: [String]) throws -> [SeriesCacheEntry] {
        guard !keys.isEmpty else { return [] }
        let keysJSON = (try? String(data: JSONEncoder().encode(keys), encoding: .utf8)) ?? "[]"
        let sql = """
        SELECT m.calibre_id, s.name, m.series_index, s.ao3_series_id,
               m.is_anthology, s.calibre_series_id, s.series_id, s.series_key
        FROM series_cache m JOIN series s ON s.series_id = m.series_id
        WHERE s.series_key IN (SELECT value FROM json_each(?))
        ORDER BY s.name, m.series_index
        """
        return try conn.prepareRows(sql, [keysJSON as Binding?]).compactMap { row in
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

    static func expandedSeriesMemberIDs(on conn: Connection, for calibreIDs: [Int]) throws -> Set<Int> {
        guard !calibreIDs.isEmpty else { return [] }
        let args: [Binding?] = [SQLIDList.binding(calibreIDs)]
        let sql = """
        WITH keyed AS (
            SELECT m.calibre_id, s.series_id, m.is_anthology
            FROM series_cache m JOIN series s ON s.series_id = m.series_id
        ),
        matched_keys AS (
            SELECT DISTINCT series_id FROM keyed WHERE \(SQLIDList.clause(column: "calibre_id"))
        ),
        qualifying_keys AS (
            SELECT series_id
            FROM keyed
            WHERE series_id IN (SELECT series_id FROM matched_keys)
            GROUP BY series_id
            HAVING COUNT(*) > 1 AND MAX(is_anthology) = 0
        )
        SELECT calibre_id
        FROM keyed
        WHERE series_id IN (SELECT series_id FROM qualifying_keys)
        """
        let rows = try conn.prepareRows(sql, args)
        var result = Set(calibreIDs)
        result.formUnion(rows.compactMap { $0.int(at: 0) })
        return result
    }

    static func qualifyingSeriesNames(on conn: Connection, for calibreIDs: [Int]) throws -> [Int: String] {
        guard !calibreIDs.isEmpty else { return [:] }
        let idBinding = SQLIDList.binding(calibreIDs)
        let args: [Binding?] = [idBinding, idBinding]
        let sql = """
        WITH keyed AS (
            SELECT m.calibre_id, s.name AS series_name, s.series_key, s.series_id, m.is_anthology
            FROM series_cache m JOIN series s ON s.series_id = m.series_id
        ),
        matched_keys AS (
            SELECT DISTINCT series_id FROM keyed WHERE \(SQLIDList.clause(column: "calibre_id"))
        ),
        qualifying_keys AS (
            SELECT series_id
            FROM keyed
            WHERE series_id IN (SELECT series_id FROM matched_keys)
            GROUP BY series_id
            HAVING COUNT(*) > 1 AND MAX(is_anthology) = 0
        )
        SELECT calibre_id, series_name
        FROM keyed
        WHERE \(SQLIDList.clause(column: "calibre_id"))
          AND series_id IN (SELECT series_id FROM qualifying_keys)
        ORDER BY series_name COLLATE NOCASE ASC, series_id ASC
        """
        let rows = try conn.prepareRows(sql, args)
        var result: [Int: String] = [:]
        for row in rows {
            guard let calibreID = row.int(at: 0), let seriesName = row[metaSafe: 1] as? String else { continue }
            if result[calibreID] == nil {
                result[calibreID] = seriesName
            }
        }
        return result
    }

    static func fetchSingletonNonLeadingSeriesEntries(
        on conn: Connection,
        for calibreIDs: [Int]
    ) throws -> [Int: [SingletonSeriesWarning]] {
        guard !calibreIDs.isEmpty else { return [:] }
        let sql = """
        WITH counted AS (
            SELECT m.calibre_id, s.name AS series_name, m.series_index, m.is_anthology,
                   s.series_id,
                   s.series_key AS series_key,
                   COUNT(*) OVER (
                       PARTITION BY s.series_id
                   ) AS series_count,
                   MAX(is_anthology) OVER (
                       PARTITION BY s.series_id
                   ) AS anthology
            FROM series_cache m JOIN series s ON s.series_id = m.series_id
        )
        SELECT calibre_id, series_key, series_name, series_index
        FROM counted
        WHERE \(SQLIDList.clause(column: "calibre_id"))
          AND series_count = 1
          AND anthology = 0
          AND is_anthology = 0
          AND series_index > 1
        ORDER BY calibre_id, series_name
        """
        var result: [Int: [SingletonSeriesWarning]] = [:]
        for row in try conn.prepareRows(sql, [SQLIDList.binding(calibreIDs)]) {
            guard let calibreID = row.int(at: 0),
                  let seriesKey = row[metaSafe: 1] as? String,
                  let seriesName = row[metaSafe: 2] as? String,
                  let seriesIndex = row.int(at: 3) else { continue }
            result[calibreID, default: []].append(
                SingletonSeriesWarning(seriesKey: seriesKey, seriesName: seriesName, seriesIndex: seriesIndex, title: "")
            )
        }
        return result
    }

    static func neverLeadsSeriesIDs(on conn: Connection) throws -> Set<Int> {
        #if DEBUG
        let diagSQL = """
        SELECT s.series_key, COUNT(*) AS member_count
        FROM series_cache m JOIN series s ON s.series_id = m.series_id
        GROUP BY s.series_id
        ORDER BY member_count DESC
        LIMIT 5
        """
        let totalRows: Int? = (try? conn.prepareRows("SELECT COUNT(*) FROM series_cache").first)?.int(at: 0)
        let distinctKeys: Int? = (try? conn.prepareRows("""
            SELECT COUNT(DISTINCT s.series_id)
            FROM series_cache m JOIN series s ON s.series_id = m.series_id
            """).first)?.int(at: 0)
        let topSeries = (try? conn.prepareRows(diagSQL).map { row -> (String, Int) in
            let key = (row[metaSafe: 0] as? String) ?? "?"
            let count = row.int(at: 1) ?? 0
            return (key, count)
        }) ?? []
        LibraryFilterDebug.log("neverLeadsSeriesIDs.diagnostic", [
            "seriesCacheTotalRows": totalRows ?? -1,
            "distinctSeriesKeys": distinctKeys ?? -1,
            "top5SeriesByMemberCount": topSeries.map { "\($0.0)=\($0.1)" }.joined(separator: ", ")
        ])
        #endif
        let sql = """
        \(Self.seriesLeadershipCTE)
        SELECT calibre_id FROM leadership WHERE best_rn > 1
        """
        let rows = try conn.prepareRows(sql)
        let result = Set(rows.compactMap { $0.int(at: 0) })
        LibraryFilterDebug.log("neverLeadsSeriesIDs.result", [
            "neverLeadsCount": result.count
        ])
        return result
    }

    static func leadsAtLeastOneSeriesIDs(on conn: Connection) throws -> Set<Int> {
        let sql = """
        \(Self.seriesLeadershipCTE)
        SELECT calibre_id FROM leadership WHERE best_rn = 1
        """
        let rows = try conn.prepareRows(sql)
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    static func fetchSeriesName(on conn: Connection, forAO3SeriesID ao3SeriesID: String) throws -> String? {
        let rows = try conn.prepareRows(
            "SELECT name FROM series WHERE ao3_series_id = ? LIMIT 1",
            [ao3SeriesID]
        )
        return rows.first?[metaSafe: 0] as? String
    }
}

extension AmbrosiaMetaDB {
    nonisolated var seriesStore: SeriesStore { SeriesStore(metaDB: self) }
}
