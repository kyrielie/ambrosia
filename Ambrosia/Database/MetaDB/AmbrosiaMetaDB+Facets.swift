import Foundation
@preconcurrency import SQLite

extension AmbrosiaMetaDB {
    typealias TagFacetQueryOptions = FacetQueryStore.TagFacetQueryOptions

    // MARK: - AO3-style filter popup facet querying

    func topFacets(for field: AO3FacetField, scopedTo ids: [Int], limit: Int = 10) -> [(name: String, count: Int)] {
        FacetQueryStore.topFacets(on: db, for: field, scopedTo: ids, limit: limit)
    }

    func topFacetsUnconstrained(for field: AO3FacetField, limit: Int = 10) -> [(name: String, count: Int)] {
        FacetQueryStore.topFacetsUnconstrained(on: db, for: field, limit: limit)
    }

    func topRatingFacets(scopedTo ids: [Int]) -> [(name: String, count: Int)] {
        FacetQueryStore.topRatingFacets(on: db, scopedTo: ids)
    }

    func topRatingFacetsUnconstrained() -> [(name: String, count: Int)] {
        FacetQueryStore.topRatingFacetsUnconstrained(on: db)
    }

    // MARK: - Canonical Facets (Zero-Inflation Tag Deduplication)

    func canonicalFacets(for field: AO3FacetField, scopedTo ids: [Int], limit: Int = 10) -> [(name: String, count: Int)] {
        guard !ids.isEmpty else { return [] }
        guard field.tagType != nil else {
            return FacetQueryStore.topFacets(on: db, for: field, scopedTo: ids, limit: limit)
        }
        _ = try? syncTagCanonicalMapIfNeeded()
        return FacetQueryStore.canonicalFacets(on: db, for: field, scopedTo: ids, limit: limit)
    }

    func canonicalFacetsUnconstrained(for field: AO3FacetField, limit: Int = 10) -> [(name: String, count: Int)] {
        guard field.tagType != nil else {
            return FacetQueryStore.topFacetsUnconstrained(on: db, for: field, limit: limit)
        }
        _ = try? syncTagCanonicalMapIfNeeded()
        return FacetQueryStore.canonicalFacetsUnconstrained(on: db, for: field, limit: limit)
    }

    // MARK: - Tag synonym resolution

    func canonicalTerm(for term: String) -> String {
        AO3TagSeedDatabaseConfig.shared.canonicalTag(for: term)
    }

    func expandedTerms(for term: String) -> [String] {
        AO3TagSeedDatabaseConfig.shared.expandedTerms(for: term)
    }

    func expandedTermsBatch(for tags: [String]) -> [String: [String]] {
        AO3TagSeedDatabaseConfig.shared.expandedTermsBatch(for: tags)
    }

    func canonicalTermsBatch(for tags: [String]) -> [String: String] {
        AO3TagSeedDatabaseConfig.shared.canonicalTagsBatch(for: tags)
    }

    // MARK: - Shared Paginated Facet Browser

    func browseFacets(
        for field: AO3FacetField,
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon,
        limit: Int = 50
    ) -> FacetPage {
        let clampedLimit = max(1, limit)
        let fetchLimit = clampedLimit + 1
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let orderClause = sortOrder.sqlOrderClause
        if field != .author {
            _ = try? syncTagCanonicalMapIfNeeded()
        }
        return FacetQueryStore.browseFacets(
            on: db,
            for: field,
            query: trimmed,
            sortOrder: sortOrder,
            orderClause: orderClause,
            clampedLimit: clampedLimit,
            fetchLimit: fetchLimit
        )
    }

    nonisolated func browseSeriesFacets(
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon,
        limit: Int = 50
    ) async -> FacetPage {
        await facetQueryStore.browseSeriesFacets(query: query, sortOrder: sortOrder, limit: limit)
    }

    func browseRatingFacets(
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon
    ) -> FacetPage {
        FacetQueryStore.browseRatingFacets(on: db, query: query, sortOrder: sortOrder)
    }

    // MARK: - Shared Facet Query Builders

    func queryAuthorFacetRows(
        query: String,
        fandomContext: [String],
        orderClause: String,
        fetchLimit: Int
    ) -> [(name: String, count: Int)] {
        FacetQueryStore.queryAuthorFacetRows(
            on: db,
            query: query,
            fandomContext: fandomContext,
            orderClause: orderClause,
            fetchLimit: fetchLimit
        )
    }

    func queryTagFacetRows(
        for field: AO3FacetField,
        options: TagFacetQueryOptions
    ) -> [(name: String, count: Int)] {
        if options.canonicalizeNames {
            _ = try? syncTagCanonicalMapIfNeeded()
        }
        return FacetQueryStore.queryTagFacetRows(on: db, for: field, options: options)
    }
}
