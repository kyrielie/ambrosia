@preconcurrency import SQLite
import Foundation
import os

extension CalibreLibrary {

    func ao3Kudos(ids: [Int]) -> [Int: Int] {
        CalibreSortedPageStore.ao3Kudos(ids: ids, cache: ao3KudosCache)
    }

    func ao3Dates(ids: [Int]) -> [Int: (published: String?, updated: String?)] {
        CalibreSortedPageStore.ao3Dates(
            ids: ids,
            compactCache: ao3CompactDateCache,
            overflowCache: ao3DateOverflowCache
        )
    }

    func sortedByDate(
        books: [CalibreBook],
        field: SortField,
        ascending: Bool
    ) -> [CalibreBook] {
        CalibreSortedPageStore.sortedByDate(
            books: books,
            field: field,
            ascending: ascending,
            ao3Dates: ao3Dates(ids: books.map(\.id))
        )
    }

    func sortedByAO3Date(
        books: [CalibreBook],
        keyPath: KeyPath<(published: String?, updated: String?), String?>,
        ascending: Bool
    ) -> [CalibreBook] {
        CalibreSortedPageStore.sortedByAO3Date(
            books: books,
            keyPath: keyPath,
            ascending: ascending,
            ao3Dates: ao3Dates(ids: books.map(\.id))
        )
    }

    func sortedByWordCount(
        books: [CalibreBook],
        ascending: Bool,
        ao3WordCounts: [Int: Int]
    ) -> [CalibreBook] {
        CalibreSortedPageStore.sortedByWordCount(
            books: books,
            ascending: ascending,
            ao3WordCounts: ao3WordCounts
        )
    }

    func compareNumericD4(
        first: (id: Int, val: Int?),
        second: (id: Int, val: Int?),
        titles: [Int: String],
        ascending: Bool
    ) -> Bool {
        CalibreSortedPageStore.compareNumericD4(
            first: first,
            second: second,
            titles: titles,
            ascending: ascending
        )
    }

    func bulkTitles(ids: [Int]) -> [Int: String] {
        CalibreCatalogStore.bulkTitles(ids: ids, db: db)
    }

    func bulkRatingTags(ids: [Int]) -> [Int: [String]] {
        CalibreCatalogStore.bulkRatingTags(ids: ids, db: db)
    }

    /// The filter/visibility inputs shared by every `*SortedPage` function
    /// below (word count, kudos, group-aware title, random, relevance).
    struct PageQuery {
        var query: SearchQuery
        var filter: FilterExpression?
        var restrictIDs: [Int]?
        var visibility: LibraryVisibilityPolicy = .allowAll
        var filterTagExpansions: [String: [String]] = [:]
        var visibilityVersion: Int = 0
        var pinnedCollectionVersion: Int = 0
        var metaDB: AmbrosiaMetaDB?
        var rankedIDs: [Int]?
        var relevanceTargets: TagRelevanceTargets = .init()
        var rankedIDsAreOrdered: Bool = true
        var queryDigest: String

        init(
            query: SearchQuery,
            filter: FilterExpression? = nil,
            restrictIDs: [Int]? = nil,
            visibility: LibraryVisibilityPolicy = .allowAll,
            filterTagExpansions: [String: [String]] = [:],
            visibilityVersion: Int = 0,
            pinnedCollectionVersion: Int = 0,
            metaDB: AmbrosiaMetaDB? = nil,
            rankedIDs: [Int]? = nil,
            relevanceTargets: TagRelevanceTargets = .init(),
            rankedIDsAreOrdered: Bool = true,
            queryDigest: String? = nil
        ) {
            self.query = query
            self.filter = filter
            self.restrictIDs = restrictIDs
            self.visibility = visibility
            self.filterTagExpansions = filterTagExpansions
            self.visibilityVersion = visibilityVersion
            self.pinnedCollectionVersion = pinnedCollectionVersion
            self.metaDB = metaDB
            self.rankedIDs = rankedIDs
            self.relevanceTargets = relevanceTargets
            self.rankedIDsAreOrdered = rankedIDsAreOrdered
            self.queryDigest = queryDigest ?? QueryDigestBuilder.digest(
                query: query,
                filter: filter,
                restrictIDs: restrictIDs,
                filterTagExpansions: filterTagExpansions,
                rankedIDs: rankedIDs,
                relevanceTargets: relevanceTargets,
                rankedIDsAreOrdered: rankedIDsAreOrdered
            )
        }
    }

    enum SortKind: Sendable {
        case random
        case relevance
        case wordCount
        case kudos
        case groupAwareTitle
        case published
        case updated
    }

    func makePageCacheKey(
        pageQuery: PageQuery,
        sortField: SortField,
        ascending: Bool,
        offset: Int,
        limit: Int
    ) -> PageCacheKey {
        PageCacheKey(
            querySignature: LibraryFilterDebug.summary(query: pageQuery.query),
            filterSignature: pageQuery.filter.map { LibraryFilterDebug.summary(expression: $0) } ?? "",
            tagExpansionsDigest: tagExpansionsDigest(pageQuery.filterTagExpansions),
            visibilityVersion: pageQuery.visibilityVersion,
            pinnedCollectionVersion: pageQuery.pinnedCollectionVersion,
            visibilitySignature: pageQuery.visibility.cacheSignature,
            sortField: sortField,
            ascending: ascending,
            randomSeed: randomSeed,
            queryDigest: pageQuery.queryDigest,
            offset: offset,
            limit: limit
        )
    }

    func materializedSortedIDs(
        key: SortedIDsCacheKey,
        kind: SortKind,
        pageQuery: PageQuery,
        ascending: Bool
    ) async -> [Int] {
        if let cached = sortedIDsCache.get(key) {
            LaunchSignposts.event("sortedIDsCache.hit")
            return cached
        }
        if let running = sortedIDsInFlight[key] {
            LaunchSignposts.event("sortedIDsInFlight.join")
            return await running.value
        }
        let generation = sortedIDsGeneration
        let task = Task { await self.computeSortedIDs(kind: kind, pageQuery: pageQuery, ascending: ascending) }
        sortedIDsInFlight[key] = task
        let ids = await task.value
        if sortedIDsGeneration == generation {
            sortedIDsInFlight[key] = nil
            sortedIDsCache.set(ids, for: key)
        }
        return ids
    }

    func computeSortedIDs(
        kind: SortKind,
        pageQuery: PageQuery,
        ascending: Bool
    ) async -> [Int] {
        sortedIDsComputeCount += 1
        LaunchSignposts.event("sortedIDsCache.compute")
        switch kind {
        case .random:
            return await computeRandomSortedIDs(ascending: ascending, pageQuery)
        case .relevance:
            return await computeRelevanceSortedIDs(ascending: ascending, pageQuery)
        case .wordCount:
            return await computeWordCountSortedIDs(ascending: ascending, pageQuery)
        case .kudos:
            return await computeKudosSortedIDs(ascending: ascending, pageQuery)
        case .groupAwareTitle:
            return await computeGroupAwareTitleSortedIDs(ascending: ascending, pageQuery)
        case .published:
            return await computeDateSortedIDs(field: .published, ascending: ascending, pageQuery)
        case .updated:
            return await computeDateSortedIDs(field: .updated, ascending: ascending, pageQuery)
        }
    }

    /// Fetches the full matching set, sorts it by effective published/updated date in memory
    /// with D4 tie-breaking, caching the sorted ID array across pages.
    func dateSortedPage(
        offset: Int,
        limit: Int,
        field: SortField,
        ascending: Bool,
        _ pageQuery: PageQuery
    ) async -> (page: [CalibreBook], hasMore: Bool) {
        let sortField: SortField = (field == .updated) ? .updated : .published
        let sortKind: SortKind = (sortField == .updated) ? .updated : .published
        let cacheKey = makePageCacheKey(
            pageQuery: pageQuery,
            sortField: sortField,
            ascending: ascending,
            offset: offset,
            limit: limit
        )
        if let cached = pageCache[cacheKey] { LaunchSignposts.event("pageCache.hit"); return cached }
        let generation = sortedIDsGeneration

        let sortedIDs = await materializedSortedIDs(
            key: cacheKey.sortedKey,
            kind: sortKind,
            pageQuery: pageQuery,
            ascending: ascending
        )
        let start = min(offset, sortedIDs.count)
        let end   = min(offset + limit, sortedIDs.count)
        guard start < end else {
            if sortedIDsGeneration == generation {
                pageCache.set(([], false), for: cacheKey)
            }
            return ([], false)
        }
        let pageIDs = Array(sortedIDs[start..<end])
        let page = orderedBooks(for: pageIDs)
        let result = (page, end < sortedIDs.count)
        if sortedIDsGeneration == generation {
            pageCache.set(result, for: cacheKey)
        }
        return result
    }

    func computeDateSortedIDs(
        field: SortField,
        ascending: Bool,
        _ pageQuery: PageQuery
    ) async -> [Int] {
        let rawMatchedIDs = fetchAllMatchingIDs(
            query: pageQuery.query,
            filter: pageQuery.filter,
            restrictIDs: pageQuery.restrictIDs,
            filterTagExpansions: pageQuery.filterTagExpansions
        )
        let matchedIDs = await SeriesMatchExpansion.expand(
            matchedIDs: rawMatchedIDs,
            shouldGroupSeriesRows: pageQuery.visibility.shouldGroupSeriesRows,
            filter: pageQuery.filter,
            library: self,
            metaDB: pageQuery.metaDB
        )
        let allIDs = pageQuery.visibility.filter(matchedIDs)
        guard !allIDs.isEmpty else { return [] }

        let dates = ao3Dates(ids: allIDs)
        let calibrePubdates = bulkCalibrePubdates(ids: allIDs)
        let titles = bulkTitles(ids: allIDs)

        let effectiveDates: [Int: String] = Dictionary(
            uniqueKeysWithValues: allIDs.compactMap { id in
                let ao3 = dates[id]
                let value: String? = if field == .updated {
                    ao3?.updated ?? ao3?.published ?? calibrePubdates[id]
                } else {
                    ao3?.published ?? calibrePubdates[id]
                }
                guard let value else { return nil }
                return (id, value)
            }
        )
        let lowerTitles = titles.mapValues { $0.lowercased() }

        return allIDs.sorted { idA, idB in
            switch (effectiveDates[idA], effectiveDates[idB]) {
            case let (dA?, dB?) where dA != dB:
                return ascending ? dA < dB : dA > dB
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            default:
                let tA = lowerTitles[idA] ?? ""
                let tB = lowerTitles[idB] ?? ""
                if tA != tB { return tA < tB }
                return idA < idB
            }
        }
    }

    /// Bulk-fetches `YYYY-MM-DD` publication date prefixes for the given book IDs,
    /// skipping Calibre's sentinel unset dates (`2000-12-31` and `0101-01-01`).
    func calibrePubdates(for ids: [Int]) -> [Int: String] {
        bulkCalibrePubdates(ids: ids)
    }

    func bulkCalibrePubdates(ids: [Int]) -> [Int: String] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: String] = [:]
        result.reserveCapacity(ids.count)
        let sql = "SELECT id, pubdate FROM books WHERE \(SQLIDList.clause(column: "id")) AND pubdate IS NOT NULL"
        guard let rows = try? db.prepare(sql, [SQLIDList.binding(ids)]).map({ $0 }) else {
            return [:]
        }
        for row in rows {
            guard let id64 = row[0] as? Int64,
                  let raw = row[1] as? String,
                  !raw.hasPrefix("2000-12-31"),
                  !raw.hasPrefix("0101-01-01") else { continue }
            result[Int(id64)] = String(raw.prefix(10))
        }
        return result
    }

    /// Fetches the full matching set, sorts it by word count in memory with D4 tie-breaking,
    /// caching the sorted ID array so subsequent page requests are served without re-querying.
    func wordCountSortedPage(offset: Int, limit: Int, ascending: Bool,
                             _ pageQuery: PageQuery) async -> (page: [CalibreBook], hasMore: Bool) {
        let cacheKey = makePageCacheKey(
            pageQuery: pageQuery,
            sortField: .wordCount,
            ascending: ascending,
            offset: offset,
            limit: limit
        )
        if let cached = pageCache[cacheKey] { LaunchSignposts.event("pageCache.hit"); return cached }
        let generation = sortedIDsGeneration

        let sortedIDs = await materializedSortedIDs(
            key: cacheKey.sortedKey,
            kind: .wordCount,
            pageQuery: pageQuery,
            ascending: ascending
        )
        let start = min(offset, sortedIDs.count)
        let end   = min(offset + limit, sortedIDs.count)
        guard start < end else {
            if sortedIDsGeneration == generation {
                pageCache.set(([], false), for: cacheKey)
            }
            return ([], false)
        }
        let pageIDs = Array(sortedIDs[start..<end])
        let page = orderedBooks(for: pageIDs)
        let result = (page, end < sortedIDs.count)
        if sortedIDsGeneration == generation {
            pageCache.set(result, for: cacheKey)
        }
        return result
    }

    func computeWordCountSortedIDs(ascending: Bool, _ pageQuery: PageQuery) async -> [Int] {
        let rawMatchedIDs = fetchAllMatchingIDs(
            query: pageQuery.query,
            filter: pageQuery.filter,
            restrictIDs: pageQuery.restrictIDs,
            filterTagExpansions: pageQuery.filterTagExpansions
        )
        let matchedIDs = await SeriesMatchExpansion.expand(
            matchedIDs: rawMatchedIDs,
            shouldGroupSeriesRows: pageQuery.visibility.shouldGroupSeriesRows,
            filter: pageQuery.filter,
            library: self,
            metaDB: pageQuery.metaDB
        )
        let allIDs = pageQuery.visibility.filter(matchedIDs)

        let wordCounts = ao3WordCounts(ids: allIDs)

        let titles = bulkTitles(ids: allIDs)
        return allIDs.sorted { idA, idB in
            compareNumericD4(
                first: (idA, wordCounts[idA]),
                second: (idB, wordCounts[idB]),
                titles: titles,
                ascending: ascending
            )
        }
    }

    /// Fetches the full matching set, sorts it by kudos in memory with D4 tie-breaking,
    /// caching the sorted ID array so subsequent page requests are served without re-querying.
    func kudosSortedPage(offset: Int, limit: Int, ascending: Bool,
                         _ pageQuery: PageQuery) async -> (page: [CalibreBook], hasMore: Bool) {
        let cacheKey = makePageCacheKey(
            pageQuery: pageQuery,
            sortField: .kudos,
            ascending: ascending,
            offset: offset,
            limit: limit
        )
        if let cached = pageCache[cacheKey] { LaunchSignposts.event("pageCache.hit"); return cached }
        let generation = sortedIDsGeneration

        let sortedIDs = await materializedSortedIDs(
            key: cacheKey.sortedKey,
            kind: .kudos,
            pageQuery: pageQuery,
            ascending: ascending
        )
        let start = min(offset, sortedIDs.count)
        let end   = min(offset + limit, sortedIDs.count)
        guard start < end else {
            if sortedIDsGeneration == generation {
                pageCache.set(([], false), for: cacheKey)
            }
            return ([], false)
        }
        let pageIDs = Array(sortedIDs[start..<end])
        let page = orderedBooks(for: pageIDs)
        let result = (page, end < sortedIDs.count)
        if sortedIDsGeneration == generation {
            pageCache.set(result, for: cacheKey)
        }
        return result
    }

    func computeKudosSortedIDs(ascending: Bool, _ pageQuery: PageQuery) async -> [Int] {
        let rawMatchedIDs = fetchAllMatchingIDs(
            query: pageQuery.query,
            filter: pageQuery.filter,
            restrictIDs: pageQuery.restrictIDs,
            filterTagExpansions: pageQuery.filterTagExpansions
        )
        let matchedIDs = await SeriesMatchExpansion.expand(
            matchedIDs: rawMatchedIDs,
            shouldGroupSeriesRows: pageQuery.visibility.shouldGroupSeriesRows,
            filter: pageQuery.filter,
            library: self,
            metaDB: pageQuery.metaDB
        )
        let allIDs = pageQuery.visibility.filter(matchedIDs)

        let kudos = ao3Kudos(ids: allIDs)

        let titles = bulkTitles(ids: allIDs)
        return allIDs.sorted { idA, idB in
            compareNumericD4(
                first: (idA, kudos[idA]),
                second: (idB, kudos[idB]),
                titles: titles,
                ascending: ascending
            )
        }
    }

    /// Group-aware title-sorted page. Caches the full sorted ID array so
    /// subsequent page requests are served without re-querying.
    func groupAwareTitleSortedPage(offset: Int, limit: Int, ascending: Bool,
                                   _ pageQuery: PageQuery) async -> (page: [CalibreBook], hasMore: Bool) {
        let cacheKey = makePageCacheKey(
            pageQuery: pageQuery,
            sortField: .title,
            ascending: ascending,
            offset: offset,
            limit: limit
        )
        if let cached = pageCache[cacheKey] { LaunchSignposts.event("pageCache.hit"); return cached }
        let generation = sortedIDsGeneration

        let sortedIDs = await materializedSortedIDs(
            key: cacheKey.sortedKey,
            kind: .groupAwareTitle,
            pageQuery: pageQuery,
            ascending: ascending
        )
        let start = min(offset, sortedIDs.count)
        let end   = min(offset + limit, sortedIDs.count)
        guard start < end else {
            if sortedIDsGeneration == generation {
                pageCache.set(([], false), for: cacheKey)
            }
            return ([], false)
        }
        let pageIDs = Array(sortedIDs[start..<end])
        let page = orderedBooks(for: pageIDs)
        let result = (page, end < sortedIDs.count)
        if sortedIDsGeneration == generation {
            pageCache.set(result, for: cacheKey)
        }
        return result
    }

    /// Materialize every matching id, apply series expansion and visibility,
    /// and sort.
    func computeGroupAwareTitleSortedIDs(ascending: Bool, _ pageQuery: PageQuery) async -> [Int] {
        let query = pageQuery.query
        let filter = pageQuery.filter
        let restrictIDs = pageQuery.restrictIDs
        let visibility = pageQuery.visibility
        let filterTagExpansions = pageQuery.filterTagExpansions
        let metaDB = pageQuery.metaDB

        let computeSignpost = LaunchSignposts.begin("groupAwareTitleSortedPage.compute")
        defer { LaunchSignposts.end("groupAwareTitleSortedPage.compute", computeSignpost) }
        let t0 = LibraryFilterDebug.now()
        let rawMatchedIDs = fetchAllMatchingIDs(query: query, filter: filter, restrictIDs: restrictIDs,
                                                filterTagExpansions: filterTagExpansions)
        let matchedIDs = await SeriesMatchExpansion.expand(
            matchedIDs: rawMatchedIDs,
            shouldGroupSeriesRows: visibility.shouldGroupSeriesRows,
            filter: filter,
            library: self,
            metaDB: metaDB
        )
        let allIDs = visibility.filter(matchedIDs)
        let tFiltered = LibraryFilterDebug.elapsedMS(since: t0)

        let seriesNames: [Int: String]
        if let metaDB {
            seriesNames = (try? await metaDB.qualifyingSeriesNames(for: allIDs)) ?? [:]
        } else {
            seriesNames = [:]
        }
        let tSeriesNames = LibraryFilterDebug.elapsedMS(since: t0)
        let titles = bulkTitles(ids: allIDs)
        let tTitles = LibraryFilterDebug.elapsedMS(since: t0)
        let sortedIDs = GroupAwareSorter.sort(ids: allIDs, seriesNames: seriesNames,
                                              titles: titles, ascending: ascending)

        LibraryFilterDebug.log("groupAwareTitleSortedPage.stages", [
            "matched": rawMatchedIDs.count,
            "visible": allIDs.count,
            "filteredMS(cumulative)": tFiltered,
            "seriesNamesMS(cumulative)": tSeriesNames,
            "titlesMS(cumulative)": tTitles,
            "sortedMS(cumulative)": LibraryFilterDebug.elapsedMS(since: t0)
        ])
        return sortedIDs
    }

    /// Group-aware total: the count of matching books that would actually be
    /// shown once skip/series-grouping/AO3-publisher/anthology visibility is
    /// applied — not the raw SQL row count `fetchAllMatchingIDs` alone would
    /// give (which double-counts collapsed series members and ignores the
    /// publisher/anthology toggles). Used for "Page X of Y" in grouped mode.
    func visibleBookCount(_ pageQuery: PageQuery) async -> Int {
        let query = pageQuery.query
        let filter = pageQuery.filter
        let restrictIDs = pageQuery.restrictIDs
        let visibility = pageQuery.visibility
        let filterTagExpansions = pageQuery.filterTagExpansions
        let visibilityVersion = pageQuery.visibilityVersion
        let metaDB = pageQuery.metaDB
        let cacheKey = GroupAwareCountCacheKey(
            querySignature: LibraryFilterDebug.summary(query: query),
            filterSignature: filter.map { LibraryFilterDebug.summary(expression: $0) } ?? "",
            tagExpansionsDigest: tagExpansionsDigest(filterTagExpansions),
            visibilityVersion: visibilityVersion,
            pinnedCollectionVersion: pageQuery.pinnedCollectionVersion,
            visibilitySignature: visibility.cacheSignature,
            queryDigest: pageQuery.queryDigest
        )
        if let cached = groupAwareCountCache[cacheKey] { return cached }
        let rawMatchedIDs = fetchAllMatchingIDs(query: query, filter: filter, restrictIDs: restrictIDs,
                                                filterTagExpansions: filterTagExpansions)
        let matchedIDs = await SeriesMatchExpansion.expand(
            matchedIDs: rawMatchedIDs,
            shouldGroupSeriesRows: visibility.shouldGroupSeriesRows,
            filter: filter,
            library: self,
            metaDB: metaDB
        )
        let count = visibility.filter(matchedIDs).count
        groupAwareCountCache.set(count, for: cacheKey)
        return count
    }

    /// Random-sorted page, caching the shuffled ID list per seed so
    /// subsequent page requests preserve the shuffle without reshuffling.
    func randomSortedPage(offset: Int, limit: Int,
                          _ pageQuery: PageQuery) async -> (page: [CalibreBook], hasMore: Bool) {
        let cacheKey = makePageCacheKey(
            pageQuery: pageQuery,
            sortField: .random,
            ascending: true,
            offset: offset,
            limit: limit
        )
        if let cached = pageCache[cacheKey] { LaunchSignposts.event("pageCache.hit"); return cached }
        let generation = sortedIDsGeneration

        let sortedIDs = await materializedSortedIDs(
            key: cacheKey.sortedKey,
            kind: .random,
            pageQuery: pageQuery,
            ascending: true
        )
        let start = min(offset, sortedIDs.count)
        let end   = min(offset + limit, sortedIDs.count)
        guard start < end else {
            if sortedIDsGeneration == generation {
                pageCache.set(([], false), for: cacheKey)
            }
            return ([], false)
        }
        let pageIDs = Array(sortedIDs[start..<end])
        let page = orderedBooks(for: pageIDs)
        let result = (page, end < sortedIDs.count)
        if sortedIDsGeneration == generation {
            pageCache.set(result, for: cacheKey)
        }
        return result
    }

    func computeRandomSortedIDs(ascending: Bool, _ pageQuery: PageQuery) async -> [Int] {
        let rawMatchedIDs = fetchAllMatchingIDs(
            query: pageQuery.query,
            filter: pageQuery.filter,
            restrictIDs: pageQuery.restrictIDs,
            filterTagExpansions: pageQuery.filterTagExpansions
        )
        let matchedIDs = await SeriesMatchExpansion.expand(
            matchedIDs: rawMatchedIDs,
            shouldGroupSeriesRows: pageQuery.visibility.shouldGroupSeriesRows,
            filter: pageQuery.filter,
            library: self,
            metaDB: pageQuery.metaDB
        )
        let allIDs = pageQuery.visibility.filter(matchedIDs)
        return sortedRandomly(allIDs)
    }

    /// Relevance-sorted page for search and filter hits, caching the ranked ID array.
    func relevanceSortedPage(
        offset: Int,
        limit: Int,
        ascending: Bool,
        _ pageQuery: PageQuery
    ) async -> (page: [CalibreBook], hasMore: Bool) {
        let cacheKey = makePageCacheKey(
            pageQuery: pageQuery,
            sortField: .relevance,
            ascending: ascending,
            offset: offset,
            limit: limit
        )
        if let cached = pageCache[cacheKey] { LaunchSignposts.event("pageCache.hit"); return cached }
        let generation = sortedIDsGeneration

        let sortedIDs = await materializedSortedIDs(
            key: cacheKey.sortedKey,
            kind: .relevance,
            pageQuery: pageQuery,
            ascending: ascending
        )
        let start = min(offset, sortedIDs.count)
        let end   = min(offset + limit, sortedIDs.count)
        guard start < end else {
            if sortedIDsGeneration == generation {
                pageCache.set(([], false), for: cacheKey)
            }
            return ([], false)
        }
        let pageIDs = Array(sortedIDs[start..<end])
        let page = orderedBooks(for: pageIDs)
        let result = (page, end < sortedIDs.count)
        if sortedIDsGeneration == generation {
            pageCache.set(result, for: cacheKey)
        }
        return result
    }

    func computeRelevanceSortedIDs(ascending: Bool, _ pageQuery: PageQuery) async -> [Int] {
        let rawMatchedIDs = fetchAllMatchingIDs(
            query: pageQuery.query,
            filter: pageQuery.filter,
            restrictIDs: pageQuery.restrictIDs,
            filterTagExpansions: pageQuery.filterTagExpansions
        )
        let matchedIDs = await SeriesMatchExpansion.expand(
            matchedIDs: rawMatchedIDs,
            shouldGroupSeriesRows: pageQuery.visibility.shouldGroupSeriesRows,
            filter: pageQuery.filter,
            library: self,
            metaDB: pageQuery.metaDB
        )
        let allIDs = pageQuery.visibility.filter(matchedIDs)

        let targets = !pageQuery.relevanceTargets.isEmpty
            ? pageQuery.relevanceTargets
            : TagRelevanceTargets.make(
                expression: pageQuery.filter,
                query: pageQuery.query,
                expansions: pageQuery.filterTagExpansions
            )
        let exactTargets = targets.exact
        let containsTargets = targets.contains

        var posMap: [Int: TagPosition]?
        if !exactTargets.isEmpty || !containsTargets.isEmpty, let metaDB = pageQuery.metaDB {
            posMap = await metaDB.firstListedPositions(
                exactTargets: exactTargets,
                containsTargets: containsTargets,
                bookIDs: allIDs
            )
            guard !Task.isCancelled else { return [] }
        }

        let candidateRanked = pageQuery.rankedIDs ?? pageQuery.query.ftsMatchedIDs
        let rankMap: [Int: Int]?
        if pageQuery.rankedIDsAreOrdered, let ranked = candidateRanked, !ranked.isEmpty {
            rankMap = Dictionary(ranked.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        } else {
            rankMap = nil
        }

        if rankMap == nil && (posMap?.isEmpty ?? true) {
            return allIDs
        }

        let idIndexMap = Dictionary(allIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let tieBreak: (Int, Int) -> Bool = { idA, idB in
            let idxA = idIndexMap[idA] ?? Int.max
            let idxB = idIndexMap[idB] ?? Int.max
            if idxA != idxB {
                return idxA < idxB
            }
            return idA < idB
        }

        return allIDs.sorted { idA, idB in
            RelevanceOrdering.areInIncreasingOrder(
                idA: idA,
                idB: idB,
                rankMap: rankMap,
                posMap: posMap,
                ascending: ascending,
                tieBreak: tieBreak
            )
        }
    }

}
