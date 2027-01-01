import Foundation
import SQLite

extension AmbrosiaMetaDB {
    static var seriesLeadershipCTE: String { SeriesStore.seriesLeadershipCTE }

    func collectUnreferencedSeries() throws {
        try SeriesStore.collectUnreferencedSeries(on: db)
        seriesEntriesCache.removeAll()
        seriesEntriesByKeyCache.removeAll()
        singletonWarningsCache.removeAll()
    }

    func hasSeriesFlags() throws -> Bool {
        if let hasSeriesFlagsCache { return hasSeriesFlagsCache }
        let result = try SeriesStore.hasSeriesFlags(on: db)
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
            var byID: [Int: [SeriesCacheEntry]] = Dictionary(grouping: fetched, by: { $0.calibreID })
            for id in missing where byID[id] == nil { byID[id] = [] }
            for (id, entries) in byID { seriesEntriesCache.set(entries, for: id) }
        }
        return result.sorted { $0.seriesName != $1.seriesName ? $0.seriesName < $1.seriesName : $0.seriesIndex < $1.seriesIndex }
    }

    func fetchSeriesEntries(for calibreIDs: [Int]) throws -> [SeriesCacheEntry] {
        try SeriesStore.fetchSeriesEntries(on: db, for: calibreIDs)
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
        try SeriesStore.fetchSeriesEntries(on: db, keys: keys)
    }

    func expandedSeriesMemberIDs(for calibreIDs: [Int]) throws -> Set<Int> {
        try SeriesStore.expandedSeriesMemberIDs(on: db, for: calibreIDs)
    }

    func qualifyingSeriesNames(for calibreIDs: [Int]) throws -> [Int: String] {
        try SeriesStore.qualifyingSeriesNames(on: db, for: calibreIDs)
    }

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
        try SeriesStore.fetchSingletonNonLeadingSeriesEntries(on: db, for: calibreIDs)
    }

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
        for entry in entries { seriesEntriesCache.removeValue(forKey: entry.calibreID) }
        seriesEntriesByKeyCache.removeAll()
        singletonWarningsCache.removeAll()
        if !entries.isEmpty {
            bumpVisibilityInputsRevision()
        }
    }

    func neverLeadsSeriesIDs() throws -> Set<Int> {
        try SeriesStore.neverLeadsSeriesIDs(on: db)
    }

    func leadsAtLeastOneSeriesIDs() throws -> Set<Int> {
        try SeriesStore.leadsAtLeastOneSeriesIDs(on: db)
    }

    func fetchSeriesName(forAO3SeriesID ao3SeriesID: String) throws -> String? {
        try SeriesStore.fetchSeriesName(on: db, forAO3SeriesID: ao3SeriesID)
    }
}
