// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Focused facade over `AmbrosiaMetaDB` for facet browsing, constrained counts, and relevance/filter membership queries.
struct FacetQueryStore: Sendable {
    let metaDB: AmbrosiaMetaDB

    func browseFacets(
        for field: AO3FacetField,
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon,
        limit: Int = 50
    ) async -> FacetPage {
        await metaDB.browseFacets(for: field, query: query, sortOrder: sortOrder, limit: limit)
    }

    func browseRatingFacets(
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon
    ) async -> FacetPage {
        await metaDB.browseRatingFacets(query: query, sortOrder: sortOrder)
    }

    func browseSeriesFacets(
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon,
        limit: Int = 50
    ) async -> FacetPage {
        await metaDB.browseSeriesFacets(query: query, sortOrder: sortOrder, limit: limit)
    }

    func canonicalFacets(for field: AO3FacetField, scopedTo ids: [Int], limit: Int = 10) async -> [(name: String, count: Int)] {
        await metaDB.canonicalFacets(for: field, scopedTo: ids, limit: limit)
    }

    func canonicalFacetsUnconstrained(for field: AO3FacetField, limit: Int = 10) async -> [(name: String, count: Int)] {
        await metaDB.canonicalFacetsUnconstrained(for: field, limit: limit)
    }

    func topRatingFacets(scopedTo ids: [Int]) async -> [(name: String, count: Int)] {
        await metaDB.topRatingFacets(scopedTo: ids)
    }

    func topRatingFacetsUnconstrained() async -> [(name: String, count: Int)] {
        await metaDB.topRatingFacetsUnconstrained()
    }

    func calibreIDsWithBookTags() async throws -> Set<Int> {
        try await metaDB.calibreIDsWithBookTags()
    }

    func listedPositionMembers(
        role: ListedRole,
        terms: [String],
        limit: Int,
        variants: Bool = false
    ) async -> Set<Int> {
        await metaDB.listedPositionMembers(role: role, terms: terms, limit: limit, variants: variants)
    }

    func listedRoleCoverage(role: ListedRole) async -> Set<Int> {
        await metaDB.listedRoleCoverage(role: role)
    }

    func relationshipCountMembers(value: Int, variants: Bool) async -> Set<Int> {
        await metaDB.relationshipCountMembers(value: value, variants: variants)
    }
}

extension AmbrosiaMetaDB {
    nonisolated var facetQueryStore: FacetQueryStore { FacetQueryStore(metaDB: self) }
}
