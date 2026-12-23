import CryptoKit
import Foundation
import SQLite

extension AmbrosiaMetaDB {
    func collectUnreferencedSeries() throws {
        try run("""
            DELETE FROM series
            WHERE NOT EXISTS (SELECT 1 FROM series_cache WHERE series_cache.series_id = series.series_id)
              AND NOT EXISTS (SELECT 1 FROM series_collection_members
                              WHERE series_collection_members.series_id = series.series_id)
            """)
        seriesEntriesCache.removeAll()
        seriesEntriesByKeyCache.removeAll()
        singletonWarningsCache.removeAll()
    }

    func hasSeriesFlags() throws -> Bool {
        if let hasSeriesFlagsCache { return hasSeriesFlagsCache }
        let count = (try scalar("SELECT COUNT(*) FROM series_collection_members")) as? Int64 ?? 0
        let result = count > 0
        hasSeriesFlagsCache = result
        return result
    }

    func invalidateSeriesFlagsCache() {
        hasSeriesFlagsCache = nil
    }

    func seriesEntries(for calibreIDs: [Int]) throws -> [SeriesCacheEntry] {
        guard !calibreIDs.isEmpty else { return [] }
        var result: [SeriesCacheEntry] = []
        var missing: [Int] = []
        for id in calibreIDs {
            if let cached = seriesEntriesCache[id] {
                result.append(contentsOf: cached)
            } else {
                missing.append(id)
            }
        }
        if !missing.isEmpty {
            let fetched = try fetchSeriesEntries(for: missing)
            result.append(contentsOf: fetched)
            // Every requested ID gets a cache entry, even ones with no rows,
            // so a book with no series membership isn't re-queried on every call.
            var byID: [Int: [SeriesCacheEntry]] = Dictionary(grouping: fetched, by: { $0.calibreID })
            for id in missing where byID[id] == nil { byID[id] = [] }
            for (id, entries) in byID { seriesEntriesCache.set(entries, for: id) }
        }
        return result.sorted { $0.seriesName != $1.seriesName ? $0.seriesName < $1.seriesName : $0.seriesIndex < $1.seriesIndex }
    }

    func fetchSeriesEntries(for calibreIDs: [Int]) throws -> [SeriesCacheEntry] {
        guard !calibreIDs.isEmpty else { return [] }
        let sql = """
        SELECT m.calibre_id, s.name, m.series_index, s.ao3_series_id,
               m.is_anthology, s.calibre_series_id, s.series_id, s.series_key
        FROM series_cache m JOIN series s ON s.series_id = m.series_id
        WHERE \(SQLIDList.clause(column: "m.calibre_id"))
        ORDER BY s.name, m.series_index
        """
        return try prepare(sql, [SQLIDList.binding(calibreIDs)]).compactMap { row in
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

    func seriesEntries(keys: [String]) throws -> [SeriesCacheEntry] {
        guard !keys.isEmpty else { return [] }
        var result: [SeriesCacheEntry] = []
        var missing: [String] = []
        for key in keys {
            if let cached = seriesEntriesByKeyCache[key] {
                result.append(contentsOf: cached)
            } else {
                missing.append(key)
            }
        }
        if !missing.isEmpty {
            let fetched = try fetchSeriesEntries(keys: missing)
            result.append(contentsOf: fetched)
            var byKey: [String: [SeriesCacheEntry]] = [:]
            for entry in fetched {
                byKey[entry.seriesKey, default: []].append(entry)
            }
            for key in missing where byKey[key] == nil { byKey[key] = [] }
            for (key, entries) in byKey { seriesEntriesByKeyCache.set(entries, for: key) }
        }
        return result.sorted { $0.seriesName != $1.seriesName ? $0.seriesName < $1.seriesName : $0.seriesIndex < $1.seriesIndex }
    }

    func fetchSeriesEntries(keys: [String]) throws -> [SeriesCacheEntry] {
        guard !keys.isEmpty else { return [] }
        let keysJSON = (try? String(data: JSONEncoder().encode(keys), encoding: .utf8)) ?? "[]"
        let sql = """
        SELECT m.calibre_id, s.name, m.series_index, s.ao3_series_id,
               m.is_anthology, s.calibre_series_id, s.series_id, s.series_key
        FROM series_cache m JOIN series s ON s.series_id = m.series_id
        WHERE s.series_key IN (SELECT value FROM json_each(?))
        ORDER BY s.name, m.series_index
        """
        return try prepare(sql, [keysJSON as Binding?]).compactMap { row in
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

    /// Expands a raw set of matched calibre IDs to include every member of any
    /// qualifying series touched by the match. "Qualifying" mirrors
    /// `neverLeadsSeriesIDs()`/`leadsAtLeastOneSeriesIDs()`: more than one
    /// member and not anthology-flagged — a match against a singleton or an
    /// anthology series is left as-is.
    ///
    /// This is series-grouping's Phase 1 fix: today a search hit on a
    /// non-leading member (e.g. book 3 of a series) never pulls in the
    /// series leader, so `LibraryVisibilityPolicy`'s existing
    /// `seriesOrMergedIDs` deny-list strips the only matched row and the
    /// whole series silently disappears from grouped results. Unioning the
    /// full member set into the matched IDs before that filter runs means
    /// the leader survives the deny-list check as it would for any other
    /// query, restoring the series row.
    ///
    /// Returns the union of `calibreIDs` and every expansion; never removes
    /// an ID that was passed in, including ones that don't belong to any
    /// series.
    func expandedSeriesMemberIDs(for calibreIDs: [Int]) throws -> Set<Int> {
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
        let rows = try prepare(sql, args)
        var result = Set(calibreIDs)
        result.formUnion(rows.compactMap { $0.int(at: 0) })
        return result
    }

    /// Maps each of `calibreIDs` that belongs to a qualifying series (>1
    /// member, non-anthology — the same rule as `expandedSeriesMemberIDs`/
    /// `neverLeadsSeriesIDs`) to that series' display name. IDs that don't
    /// belong to a qualifying series are simply absent from the result —
    /// callers fall back to the book's own title as the sort key for those.
    ///
    /// Used by `CalibreLibrary.groupAwareTitleSortedPage` so that, once
    /// series grouping has collapsed a series down to one representative
    /// row, that row sorts alongside other titles by the *series'* name
    /// rather than by the leading book's own (often differently-worded)
    /// title — e.g. so "Some Series, Book 1" sorts under "Some Series" next
    /// to other "S"-titled entries, not wherever "Some Series, Book 1"
    /// alphabetizes on its own.
    func qualifyingSeriesNames(for calibreIDs: [Int]) throws -> [Int: String] {
        guard !calibreIDs.isEmpty else { return [:] }
        let args: [Binding?] = [SQLIDList.binding(calibreIDs)]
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
        let rows = try prepare(sql, args)
        var result: [Int: String] = [:]
        for row in rows {
            guard let calibreID = row.int(at: 0), let seriesName = row[metaSafe: 1] as? String else { continue }
            if result[calibreID] == nil {
                result[calibreID] = seriesName
            }
        }
        return result
    }

    /// Returns every orphaned/non-leading singleton series membership per book, keyed by
    /// calibreID. A book that is a solo, non-leading member of more than one series (e.g.
    /// orphaned #3 of series B and orphaned #5 of series C) gets one entry per series here —
    /// this is intentionally one-to-many. Do not reintroduce a "first match wins" guard;
    /// that was the root cause of silently dropping all but one orphaned membership per book.
    func singletonNonLeadingSeriesEntries(for calibreIDs: [Int]) throws -> [Int: [SingletonSeriesWarning]] {
        guard !calibreIDs.isEmpty else { return [:] }
        let missing = calibreIDs.filter { singletonWarningsCache[$0] == nil }
        if !missing.isEmpty {
            let fetched = try fetchSingletonNonLeadingSeriesEntries(for: missing)
            for id in missing { singletonWarningsCache.set(fetched[id] ?? [], for: id) }
        }
        var result: [Int: [SingletonSeriesWarning]] = [:]
        for id in calibreIDs {
            if let cached = singletonWarningsCache[id], !cached.isEmpty { result[id] = cached }
        }
        return result
    }

    func fetchSingletonNonLeadingSeriesEntries(for calibreIDs: [Int]) throws -> [Int: [SingletonSeriesWarning]] {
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
        for row in try prepare(sql, [SQLIDList.binding(calibreIDs)]) {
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

    /// Inserts Calibre-derived fallback memberships for books that have no
    /// series membership yet. The guard prevents a Calibre fallback from
    /// adding an unrelated second membership after AO3 extraction.
    func insertCalibreSeriesFallback(_ entries: [SeriesCacheWriteInput]) throws {
        guard !entries.isEmpty else { return }
        try transaction {
            for entry in entries {
                let alreadyHasSeries = (try? db.scalar(
                    "SELECT 1 FROM series_cache WHERE calibre_id = ? LIMIT 1",
                    [entry.calibreID]
                )) != nil
                guard !alreadyHasSeries else { continue }
                let seriesID = try resolveSeriesID(name: entry.seriesName,
                                                   ao3ID: entry.ao3SeriesID,
                                                   calibreSeriesID: entry.calibreSeriesID)
                try run(
                    """
                    INSERT INTO series_cache
                    (calibre_id, series_id, series_index, is_anthology)
                    VALUES (?, ?, ?, ?)
                    """,
                    [
                        entry.calibreID,
                        seriesID,
                        entry.seriesIndex,
                        entry.isAnthology ? 1 : 0
                    ]
                )
            }
        }
        // Both the insert and the backfill above only ever touch rows for
        // calibreIDs present in `entries`; conservatively evict all of them
        // along with the by-key/singleton caches they can affect.
        for entry in entries { seriesEntriesCache.removeValue(forKey: entry.calibreID) }
        seriesEntriesByKeyCache.removeAll()
        singletonWarningsCache.removeAll()
        if !entries.isEmpty {
            visibilityInputsRevision &+= 1
        }
    }

    /// Books that do not lead *any* series they belong to. Used to populate
    /// the "Series or Merged" strip set.
    ///
    /// This must be based on whether a book leads at least one of its series,
    /// not on a single series_key in isolation: a book that leads Series A but
    /// is a non-leading member of Series B needs to remain visible (it anchors
    /// A's grouped row), so it must not appear here just because it is rn > 1
    /// within B's partition. The `leadership` CTE collapses each book down to
    /// its best (lowest) rn across every series it qualifies in before this
    /// function decides whether to strip it.
    func neverLeadsSeriesIDs() throws -> Set<Int> {
        // Diagnostic: raw series_cache composition before collapsing, to catch
        // pathological cases (e.g. a single series_key absorbing most of the library,
        // which would indicate a COALESCE key collision rather than real series data).
        #if DEBUG
        let diagSQL = """
        SELECT s.series_key, COUNT(*) AS member_count
        FROM series_cache m JOIN series s ON s.series_id = m.series_id
        GROUP BY s.series_id
        ORDER BY member_count DESC
        LIMIT 5
        """
        let totalRows: Int? = (try? prepare("SELECT COUNT(*) FROM series_cache").first)?.int(at: 0)
        let distinctKeys: Int? = (try? prepare("""
            SELECT COUNT(DISTINCT s.series_id)
            FROM series_cache m JOIN series s ON s.series_id = m.series_id
            """).first)?.int(at: 0)
        let topSeries = (try? prepare(diagSQL).map { row -> (String, Int) in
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
        let rows = try prepare(sql)
        let result = Set(rows.compactMap { $0.int(at: 0) })
        LibraryFilterDebug.log("neverLeadsSeriesIDs.result", [
            "neverLeadsCount": result.count
        ])
        return result
    }

    /// Books that lead at least one of the series they belong to. Used by the
    /// explicit "Series or Merged" filter rule. Complementary to
    /// `neverLeadsSeriesIDs()` by construction — every qualifying book is in
    /// exactly one of the two sets, never both.
    func leadsAtLeastOneSeriesIDs() throws -> Set<Int> {
        let sql = """
        \(Self.seriesLeadershipCTE)
        SELECT calibre_id FROM leadership WHERE best_rn = 1
        """
        let rows = try prepare(sql)
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    func fetchSeriesName(forAO3SeriesID ao3SeriesID: String) throws -> String? {
        let rows = try prepare(
            "SELECT name FROM series WHERE ao3_series_id = ? LIMIT 1",
            [ao3SeriesID]
        )
        return rows.first?[metaSafe: 0] as? String
    }

    /// Shared leadership computation for `neverLeadsSeriesIDs()` and
    /// `leadsAtLeastOneSeriesIDs()`. `ordered` ranks every series_cache row
    /// within its series_key partition (excluding anthology-flagged series and
    /// singleton "series" of one book). `qualifying` keeps only rows that
    /// belong to a real multi-member, non-anthology series. `leadership`
    /// collapses each calibre_id down to its single best (lowest) rn across
    /// every series it qualifies in, so a book's overall leadership status is
    /// decided once, consistently, regardless of how many series it belongs
    /// to. The tie-break (`series_index ASC, calibre_id ASC`) must match the
    /// in-memory sort used when building `SeriesGroup.works` in
    /// `LibraryRootView.rebuildItems` exactly, or the two layers can disagree
    /// about which book is the leader of a given series.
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
}
