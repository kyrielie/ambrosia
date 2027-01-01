import Foundation
@preconcurrency import SQLite

extension AmbrosiaMetaDB {
    // MARK: - Tag Position Extraction for Relevance Sorting

    func firstListedPositions(
        exactTargets: [String],
        containsTargets: [String] = [],
        bookIDs: [Int]
    ) -> [Int: TagPosition] {
        do {
            return try RelevanceQueryStore.firstListedPositions(
                on: db,
                exactTargets: exactTargets,
                containsTargets: containsTargets,
                bookIDs: bookIDs
            )
        } catch {
            _ = try? logError(
                subsystem: "relevance",
                operation: "firstListedPositions",
                message: "Failed to query firstListedPositions: \(error.localizedDescription)"
            )
            return [:]
        }
    }

    func firstListedPositions(targets: [String], bookIDs: [Int]) -> [Int: TagPosition] {
        firstListedPositions(exactTargets: targets, containsTargets: [], bookIDs: bookIDs)
    }

    // MARK: - Listed Role Position Evaluation & Coverage

    static var relationshipCountDedupeCap: Int { RelevanceQueryStore.relationshipCountDedupeCap }

    func nameIndex(for role: ListedRole) -> (level0: [String: Set<String>], level1: [String: Set<String>]) {
        if let cached = listedNameIndices[role], cached.revision == bookTagsRevision {
            return (cached.level0, cached.level1)
        }
        let fetched = RelevanceQueryStore.fetchNameIndex(on: db, for: role)
        listedNameIndices[role] = ListedNameIndexCache(
            revision: bookTagsRevision,
            level0: fetched.level0,
            level1: fetched.level1
        )
        return fetched
    }

    func listedPositionMembers(
        role: ListedRole,
        terms: [String],
        limit: Int,
        variants: Bool = false
    ) -> Set<Int> {
        guard !terms.isEmpty && limit >= 1 else { return [] }
        let index = nameIndex(for: role)
        var resolvedNames = Set<String>()
        for term in terms {
            let k0 = term.lowercased()
            if let matches = index.level0[k0] {
                resolvedNames.formUnion(matches)
            }
            if variants {
                let k1 = TagVariantKey.key(for: term)
                if let vMatches = index.level1[k1] {
                    resolvedNames.formUnion(vMatches)
                }
            }
            resolvedNames.insert(term)
        }
        return RelevanceQueryStore.fetchListedPositionMembers(
            on: db,
            role: role,
            resolvedNames: resolvedNames,
            limit: limit,
            variants: variants
        )
    }

    func listedRoleCoverage(role: ListedRole) -> Set<Int> {
        if let cached = listedRoleCoverageCache[role], cached.revision == bookTagsRevision {
            return cached.ids
        }
        let ids = RelevanceQueryStore.fetchListedRoleCoverage(on: db, role: role)
        listedRoleCoverageCache[role] = (bookTagsRevision, ids)
        return ids
    }

    func relationshipCountMembers(value: Int, variants: Bool) -> Set<Int> {
        guard value >= 1 else { return [] }
        let counts = variants ? variantRelationshipCounts() : rawRelationshipCounts()
        var result = Set<Int>()
        for (id, count) in counts where count == value {
            result.insert(id)
        }
        return result
    }

    func rawRelationshipCounts() -> [Int: Int] {
        if let cached = rawRelationshipCountsCache, cached.revision == bookTagsRevision {
            return cached.counts
        }
        let counts = RelevanceQueryStore.fetchRawRelationshipCounts(on: db)
        rawRelationshipCountsCache = (bookTagsRevision, counts)
        return counts
    }

    func variantRelationshipCounts() -> [Int: Int] {
        let seedIdentity = AO3TagSeedDatabaseConfig.shared.currentSeedIdentity()
        if let cached = variantRelationshipCountsCache,
           cached.revision == bookTagsRevision,
           cached.seedIdentity == seedIdentity {
            return cached.counts
        }
        let rawCounts = rawRelationshipCounts()
        let variantCounts = RelevanceQueryStore.fetchVariantRelationshipCounts(on: db, rawCounts: rawCounts)
        variantRelationshipCountsCache = (bookTagsRevision, seedIdentity, variantCounts)
        return variantCounts
    }

    func tagRoles(for names: [String]) -> [String: Set<AO3TagRole>] {
        RelevanceQueryStore.tagRoles(on: db, for: names)
    }

    func tagRoles(for tagName: String) -> Set<AO3TagRole> {
        let trimmed = tagName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        return RelevanceQueryStore.tagRoles(on: db, for: [trimmed])[trimmed] ?? []
    }

    nonisolated func allTagTypes() async -> [String: (primaryRole: AO3TagRole, roleMask: UInt8)] {
        await relevanceQueryStore.allTagTypes()
    }

    func searchTags(
        query: String,
        field: AO3FacetField,
        fandomContext: [String] = [],
        limit: Int = 20
    ) -> [(name: String, count: Int)] {
        RelevanceQueryStore.searchTags(
            on: db,
            query: query,
            field: field,
            fandomContext: fandomContext,
            limit: limit
        )
    }

    func canonicalize(_ rawFacets: [(name: String, count: Int)]) -> [(name: String, count: Int)] {
        RelevanceQueryStore.canonicalize(rawFacets)
    }

    func allCrossoverBookIDs() -> Set<Int> {
        RelevanceQueryStore.allCrossoverBookIDs(on: db)
    }
}
