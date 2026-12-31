import CryptoKit
import Foundation
@preconcurrency import SQLite

extension AmbrosiaMetaDB {
    // MARK: - AO3-style filter popup facet querying
    //
    // Mirrors AO3's own ES terms-aggregation-over-filtered_query behavior
    // (`WorkQuery#aggregations`): the "(count)" numbers next to each checkbox
    // are scoped to whatever the current search/filter (base toolbar filter
    // plus the popup's own in-progress selections) already narrows to, not
    // the whole library. Uses SQLite's JSON1 `json_each` against
    // `ao3_metadata`'s existing JSON columns — no schema migration.

    /// Top-N tag values by number of matching books, scoped to `ids`.
    func topFacets(for field: AO3FacetField, scopedTo ids: [Int], limit: Int = 10) -> [(name: String, count: Int)] {
        guard !ids.isEmpty else { return [] }
        let sql = """
            SELECT je.value AS name, COUNT(*) AS cnt
            FROM ao3_metadata,
                 json_each(CASE WHEN json_valid(ao3_metadata.\(field.jsonColumn)) THEN ao3_metadata.\(field.jsonColumn) ELSE '[]' END) AS je
            WHERE \(SQLIDList.clause(column: "ao3_metadata.calibre_id"))
            GROUP BY je.value
            ORDER BY cnt DESC, je.value COLLATE NOCASE ASC
            LIMIT ?
            """
        let bindings: [Binding?] = [SQLIDList.binding(ids), limit as Binding?]
        guard let rows = try? db.prepare(sql, bindings).map({ $0 }) else { return [] }
        return rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
            return (name, count)
        }
    }

    /// Same as `topFacets(for:scopedTo:limit:)`, but with no `WHERE`/`IN`
    /// clause at all. Used when the scope is genuinely "the whole library" --
    /// no active drawer/search filter AND no popup selection for any field.
    /// The ID-list form can't express that safely once the library exceeds
    /// SQLite's bound-parameter limit (`SQLITE_MAX_VARIABLE_NUMBER`, 999 by
    /// default): binding one placeholder per book silently fails past that
    /// many books (the `try?` above swallows the error and returns `[]`),
    /// so "no filter active" -- the single most common way to open the
    /// AO3-style filter popup -- was the exact case most likely to render
    /// every facet section empty on any real-sized library.
    func topFacetsUnconstrained(for field: AO3FacetField, limit: Int = 10) -> [(name: String, count: Int)] {
        let sql = """
            SELECT je.value AS name, COUNT(*) AS cnt
            FROM ao3_metadata,
                 json_each(CASE WHEN json_valid(ao3_metadata.\(field.jsonColumn)) THEN ao3_metadata.\(field.jsonColumn) ELSE '[]' END) AS je
            GROUP BY je.value
            ORDER BY cnt DESC, je.value COLLATE NOCASE ASC
            LIMIT ?
            """
        guard let rows = try? db.prepare(sql, [limit as Binding?]).map({ $0 }) else { return [] }
        return rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
            return (name, count)
        }
    }

    /// Rating facet — `rating` is a single TEXT column, so this is a plain
    /// `GROUP BY`, not a `json_each` aggregation.
    func topRatingFacets(scopedTo ids: [Int]) -> [(name: String, count: Int)] {
        guard !ids.isEmpty else { return [] }
        let sql = """
            SELECT rating, COUNT(*) AS cnt
            FROM ao3_metadata
            WHERE \(SQLIDList.clause(column: "calibre_id")) AND rating IS NOT NULL
            GROUP BY rating
            ORDER BY cnt DESC, rating COLLATE NOCASE ASC
            """
        let bindings: [Binding?] = [SQLIDList.binding(ids)]
        guard let rows = try? db.prepare(sql, bindings).map({ $0 }) else { return [] }
        return rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
            return (name, count)
        }
    }

    /// Unconstrained counterpart to `topRatingFacets(scopedTo:)` -- see
    /// `topFacetsUnconstrained(for:limit:)` for why this needs to exist as a
    /// separate query rather than an ID-list form called with "all IDs."
    func topRatingFacetsUnconstrained() -> [(name: String, count: Int)] {
        let sql = """
            SELECT rating, COUNT(*) AS cnt
            FROM ao3_metadata
            WHERE rating IS NOT NULL
            GROUP BY rating
            ORDER BY cnt DESC, rating COLLATE NOCASE ASC
            """
        guard let rows = try? db.prepare(sql).map({ $0 }) else { return [] }
        return rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
            return (name, count)
        }
    }

    // MARK: - Canonical Facets (Zero-Inflation Tag Deduplication)

    /// Top-N canonical tag values by distinct book count, scoped to `ids`.
    ///
    /// For tag fields, groups by `COALESCE(tag_canonical_map.canonical_name, book_tags.tag_name)`
    /// and aggregates `COUNT(DISTINCT book_tags.calibre_id)`, ensuring books carrying multiple
    /// synonyms of the same canonical tag are counted strictly once, and top-N ranking is
    /// evaluated after canonical merging.
    /// Falls back to `topFacets(for:scopedTo:limit:)` for author facets or if `tagType` is nil.
    func canonicalFacets(for field: AO3FacetField, scopedTo ids: [Int], limit: Int = 10) -> [(name: String, count: Int)] {
        guard !ids.isEmpty else { return [] }
        guard let tagType = field.tagType else {
            return topFacets(for: field, scopedTo: ids, limit: limit)
        }

        _ = try? syncTagCanonicalMapIfNeeded()

        let sql = """
            SELECT COALESCE(m.canonical_name, bt.tag_name) AS name, COUNT(DISTINCT bt.calibre_id) AS cnt
            FROM json_each(?) j
            JOIN book_tags bt ON bt.calibre_id = j.value AND bt.tag_type = ?
            LEFT JOIN tag_canonical_map m ON m.tag_name = bt.tag_name
            GROUP BY name
            ORDER BY cnt DESC, name COLLATE NOCASE ASC
            LIMIT ?
            """
        let bindings: [Binding?] = [SQLIDList.binding(ids), tagType as Binding?, limit as Binding?]
        guard let rows = try? db.prepare(sql, bindings).map({ $0 }) else {
            return topFacets(for: field, scopedTo: ids, limit: limit)
        }
        return rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
            return (name, count)
        }
    }

    /// Unconstrained counterpart to `canonicalFacets(for:scopedTo:limit:)`.
    ///
    /// Scans the entire library for `field`, grouping by canonical tag name and counting distinct
    /// books. Used when no filter or search is active.
    func canonicalFacetsUnconstrained(for field: AO3FacetField, limit: Int = 10) -> [(name: String, count: Int)] {
        guard let tagType = field.tagType else {
            return topFacetsUnconstrained(for: field, limit: limit)
        }

        _ = try? syncTagCanonicalMapIfNeeded()

        let sql = """
            SELECT COALESCE(m.canonical_name, bt.tag_name) AS name, COUNT(DISTINCT bt.calibre_id) AS cnt
            FROM book_tags bt
            LEFT JOIN tag_canonical_map m ON m.tag_name = bt.tag_name
            WHERE bt.tag_type = ?
            GROUP BY name
            ORDER BY cnt DESC, name COLLATE NOCASE ASC
            LIMIT ?
            """
        let bindings: [Binding?] = [tagType as Binding?, limit as Binding?]
        guard let rows = try? db.prepare(sql, bindings).map({ $0 }) else {
            return topFacetsUnconstrained(for: field, limit: limit)
        }
        return rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
            return (name, count)
        }
    }

    // MARK: - Tag Position Extraction for Relevance Sorting (JSON Pushdown)

    /// Finds the earliest (lowest index) tag position per book for the given target tags
    /// across relationships (roleRank 0), characters (1), fandoms (2), and freeform tags (3).
    ///
    /// Option 2 (JSON pushdown): Uses SQLite's JSON1 `json_each` over `ao3_metadata` columns
    /// without schema migration. Requires zero extra storage.
    func firstListedPositions(
        exactTargets: [String],
        containsTargets: [String] = [],
        bookIDs: [Int]
    ) -> [Int: TagPosition] {
        guard !bookIDs.isEmpty && (!exactTargets.isEmpty || !containsTargets.isEmpty) else {
            return [:]
        }

        var cteParts: [String] = []
        var allBindings: [Binding?] = []

        cteParts.append("""
            matched_books AS MATERIALIZED (
                SELECT calibre_id, relationships_json, characters_json, fandoms_json, additional_tags_json
                FROM ao3_metadata
                WHERE ao3_metadata.calibre_id IN (SELECT value FROM json_each(?))
            )
        """)
        allBindings.append(SQLIDList.binding(bookIDs))

        var tagClauses: [String] = []
        if !exactTargets.isEmpty {
            cteParts.append("target_exact AS MATERIALIZED (SELECT lower(value) AS tag FROM json_each(?))")
            let json = (try? String(data: JSONSerialization.data(withJSONObject: exactTargets), encoding: .utf8)) ?? "[]"
            allBindings.append(json as Binding?)
            tagClauses.append("lower(je.value) IN (SELECT tag FROM target_exact)")
        }

        if !containsTargets.isEmpty {
            cteParts.append("target_contains AS MATERIALIZED (SELECT lower(value) AS pattern FROM json_each(?))")
            let json = (try? String(data: JSONSerialization.data(withJSONObject: containsTargets), encoding: .utf8)) ?? "[]"
            allBindings.append(json as Binding?)
            tagClauses.append("EXISTS (SELECT 1 FROM target_contains WHERE instr(lower(je.value), pattern) > 0)")
        }

        let tagCondition = tagClauses.joined(separator: " OR ")

        let facets: [(column: String, roleRank: Int)] = [
            ("relationships_json", 0),
            ("characters_json", 1),
            ("fandoms_json", 2),
            ("additional_tags_json", 3)
        ]

        var unionParts: [String] = []
        for facet in facets {
            let part = """
                SELECT calibre_id, \(facet.roleRank) AS role_rank, je.key AS pos
                FROM matched_books, json_each(CASE WHEN json_valid(matched_books.\(facet.column)) THEN matched_books.\(facet.column) ELSE '[]' END) AS je
                WHERE matched_books.\(facet.column) IS NOT NULL
                  AND matched_books.\(facet.column) NOT IN ('', '[]')
                  AND (\(tagCondition))
                """
            unionParts.append(part)
        }

        let fullSQL = """
            WITH \(cteParts.joined(separator: ",\n"))
            SELECT calibre_id, MIN(role_rank * 1000000 + pos) AS best_pos
            FROM (
                \(unionParts.joined(separator: "\nUNION ALL\n"))
            )
            GROUP BY calibre_id
            """

        do {
            var result: [Int: TagPosition] = [:]
            result.reserveCapacity(bookIDs.count)
            for row in try db.prepare(fullSQL, allBindings).map({ $0 }) {
                guard let bookID = (row[0] as? Int64).map(Int.init),
                      let encoded = (row[1] as? Int64).map(Int.init) else { continue }
                let roleRank = encoded / 1_000_000
                let index = encoded % 1_000_000
                result[bookID] = TagPosition(roleRank: roleRank, index: index)
            }
            return result
        } catch {
            _ = try? logError(
                subsystem: "relevance",
                operation: "firstListedPositions",
                message: "Failed to query firstListedPositions: \(error.localizedDescription)"
            )
            return [:]
        }
    }

    /// Convenience overload accepting a single list of target tags (treated as exact tags).
    func firstListedPositions(targets: [String], bookIDs: [Int]) -> [Int: TagPosition] {
        firstListedPositions(exactTargets: targets, containsTargets: [], bookIDs: bookIDs)
    }

    // MARK: - Listed Role Position Evaluation & Coverage

    static let relationshipCountDedupeCap = 8

    func nameIndex(for role: ListedRole) -> (level0: [String: Set<String>], level1: [String: Set<String>]) {
        if let cached = listedNameIndices[role], cached.revision == bookTagsRevision {
            return (cached.level0, cached.level1)
        }
        let sql = "SELECT tag_name FROM book_tags WHERE tag_type = ? GROUP BY tag_name"
        var l0: [String: Set<String>] = [:]
        var l1: [String: Set<String>] = [:]
        if let rows = try? db.prepare(sql, [role.dbTagType as Binding?]).map({ $0 }) {
            for row in rows {
                guard let name = row[0] as? String, !name.isEmpty else { continue }
                let k0 = name.lowercased()
                l0[k0, default: []].insert(name)
                let k1 = TagVariantKey.key(for: name)
                if !k1.isEmpty {
                    l1[k1, default: []].insert(name)
                }
            }
        }
        listedNameIndices[role] = ListedNameIndexCache(revision: bookTagsRevision, level0: l0, level1: l1)
        return (l0, l1)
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
        guard !resolvedNames.isEmpty else { return [] }

        let namesJSON = (try? String(data: JSONSerialization.data(withJSONObject: Array(resolvedNames)), encoding: .utf8)) ?? "[]"
        let candidateSQL = """
            SELECT DISTINCT calibre_id FROM book_tags
            WHERE tag_type = ? AND tag_name IN (SELECT value FROM json_each(?))
            """
        guard let candidateRows = try? db.prepare(candidateSQL, [role.dbTagType as Binding?, namesJSON as Binding?]).map({ $0 }) else {
            return []
        }
        var candidateIDs: [Int] = []
        for row in candidateRows {
            if let id = (row[0] as? Int64).map(Int.init) {
                candidateIDs.append(id)
            }
        }
        guard !candidateIDs.isEmpty else { return [] }

        let positionSQL = """
            SELECT m.calibre_id, je.value
            FROM ao3_metadata m,
                 json_each(CASE WHEN json_valid(m.\(role.jsonColumn)) THEN m.\(role.jsonColumn) ELSE '[]' END) je
            WHERE m.calibre_id IN (SELECT value FROM json_each(?))
              AND je.key < ?
            """
        let bindings: [Binding?] = [SQLIDList.binding(candidateIDs), limit as Binding?]
        guard let posRows = try? db.prepare(positionSQL, bindings).map({ $0 }) else {
            return []
        }

        let lowerResolved = Set(resolvedNames.map { $0.lowercased() })
        let variantResolved: Set<String> = variants ? Set(resolvedNames.map { TagVariantKey.key(for: $0) }) : []
        var matchedIDs = Set<Int>()
        for row in posRows {
            guard let bookID = (row[0] as? Int64).map(Int.init),
                  let val = row[1] as? String else { continue }
            if resolvedNames.contains(val) || lowerResolved.contains(val.lowercased()) {
                matchedIDs.insert(bookID)
            } else if variants && variantResolved.contains(TagVariantKey.key(for: val)) {
                matchedIDs.insert(bookID)
            }
        }
        return matchedIDs
    }

    func listedRoleCoverage(role: ListedRole) -> Set<Int> {
        if let cached = listedRoleCoverageCache[role], cached.revision == bookTagsRevision {
            return cached.ids
        }
        let sql = """
            SELECT calibre_id FROM ao3_metadata
            WHERE (CASE WHEN json_valid(\(role.jsonColumn)) THEN json_array_length(\(role.jsonColumn)) ELSE 0 END) > 0
            """
        guard let rows = try? db.prepare(sql).map({ $0 }) else { return [] }
        var ids = Set<Int>()
        for row in rows {
            if let id = (row[0] as? Int64).map(Int.init) {
                ids.insert(id)
            }
        }
        listedRoleCoverageCache[role] = (bookTagsRevision, ids)
        return ids
    }

    /// Evaluates `relationshipCount` filter rules, returning all calibre IDs whose
    /// relationship count equals `value`.
    /// When `variants` is false, uses raw array length.
    /// When `variants` is true, canonicalizes and normalizes relationship tags for works
    /// with at most `relationshipCountDedupeCap` (8) relationships, counting distinct tags.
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
        let sql = """
            SELECT calibre_id,
                   CASE WHEN json_valid(relationships_json) THEN json_array_length(relationships_json) ELSE 0 END
            FROM ao3_metadata
            """
        guard let rows = try? db.prepare(sql).map({ $0 }) else { return [:] }
        var counts: [Int: Int] = [:]
        for row in rows {
            guard let id = (row[0] as? Int64).map(Int.init),
                  let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) else { continue }
            if count > 0 {
                counts[id] = count
            }
        }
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
        var variantCounts: [Int: Int] = [:]
        variantCounts.reserveCapacity(rawCounts.count)

        for (id, rawCount) in rawCounts where rawCount > Self.relationshipCountDedupeCap {
            variantCounts[id] = rawCount
        }

        let sql = """
            SELECT calibre_id, relationships_json
            FROM ao3_metadata
            WHERE json_valid(relationships_json)
              AND json_array_length(relationships_json) BETWEEN 1 AND ?
            """
        if let rows = try? db.prepare(sql, [Self.relationshipCountDedupeCap as Binding?]).map({ $0 }) {
            var bookTagsList: [(id: Int, tags: [String])] = []
            var allUniqueTags = Set<String>()
            for row in rows {
                guard let id = (row[0] as? Int64).map(Int.init),
                      let jsonString = row[1] as? String,
                      let data = jsonString.data(using: .utf8),
                      let tags = try? JSONSerialization.jsonObject(with: data) as? [String] else { continue }
                bookTagsList.append((id: id, tags: tags))
                for tag in tags {
                    allUniqueTags.insert(tag)
                }
            }

            let canonicalMap = AO3TagSeedDatabaseConfig.shared.canonicalTagsBatch(for: Array(allUniqueTags))
            for item in bookTagsList {
                var distinctKeys = Set<String>()
                for tag in item.tags {
                    let canonical = canonicalMap[tag] ?? tag
                    distinctKeys.insert(TagVariantKey.key(for: canonical))
                }
                variantCounts[item.id] = distinctKeys.count
            }
        }

        variantRelationshipCountsCache = (bookTagsRevision, seedIdentity, variantCounts)
        return variantCounts
    }

    /// Returns a mapping of tag_name -> Set<AO3TagRole> for the given tag names.
    func tagRoles(for names: [String]) -> [String: Set<AO3TagRole>] {
        guard !names.isEmpty else { return [:] }
        let namesJSON = (try? String(data: JSONSerialization.data(withJSONObject: names), encoding: .utf8)) ?? "[]"
        let sql = """
            SELECT tag_name, tag_type FROM book_tags
            WHERE tag_name IN (SELECT value FROM json_each(?))
            GROUP BY tag_name, tag_type
            """
        guard let rows = try? db.prepare(sql, [namesJSON as Binding?]).map({ $0 }) else { return [:] }
        var result: [String: Set<AO3TagRole>] = [:]
        for row in rows {
            guard let name = row[0] as? String,
                  let rawType = row[1] as? String else { continue }
            let role = AO3TagRole.from(rawType: rawType)
            if role != .unknown {
                result[name, default: []].insert(role)
            }
        }
        return result
    }

    /// Convenience lookup for a single tag name's roles.
    func tagRoles(for tagName: String) -> Set<AO3TagRole> {
        let trimmed = tagName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        return tagRoles(for: [trimmed])[trimmed] ?? []
    }

    /// Returns a mapping of tag_name -> (primaryRole, roleMask) for all tags in book_tags,
    /// ordered by frequency descending so the most common role is primary while `roleMask`
    /// preserves all roles a tag holds.
    nonisolated func allTagTypes() async -> [String: (primaryRole: AO3TagRole, roleMask: UInt8)] {
        await reader.withConnection { readDB in
        let sql = """
            SELECT tag_name, tag_type, COUNT(*) AS cnt
            FROM book_tags
            GROUP BY tag_name, tag_type
            ORDER BY cnt DESC, tag_type ASC
            """
        guard let stmt = try? readDB.prepare(sql) else { return [:] }
        var result: [String: (primaryRole: AO3TagRole, roleMask: UInt8)] = [:]
        do {
            while let row = try stmt.failableNext() {
                guard let name = row[0] as? String, let rawType = row[1] as? String else { continue }
                let role = AO3TagRole.from(rawType: rawType)
                guard role != .unknown else { continue }
                if var existing = result[name] {
                    existing.roleMask |= role.bitMask
                    result[name] = existing
                } else {
                    result[name] = (primaryRole: role, roleMask: role.bitMask)
                }
            }
        } catch {
            return [:]
        }
        return result
        }
    }

    /// Contextual tag search for autocomplete and tag selection popovers.
    /// Fast indexed lookup over `book_tags` / `book_authors` with fallback to `ao3_metadata`.
    func searchTags(
        query: String,
        field: AO3FacetField,
        fandomContext: [String] = [],
        limit: Int = 20
    ) -> [(name: String, count: Int)] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let orderClause = "cnt DESC, name COLLATE NOCASE ASC"
        if field == .author {
            return queryAuthorFacetRows(
                query: trimmed,
                fandomContext: fandomContext,
                orderClause: orderClause,
                fetchLimit: limit
            )
        }
        return queryTagFacetRows(
            for: field,
            options: TagFacetQueryOptions(
                query: trimmed,
                fandomContext: fandomContext,
                orderClause: orderClause,
                fetchLimit: limit,
                canonicalizeNames: false
            )
        )
    }
    /// Re-groups raw facet rows by canonical name when the AO3 tag seed
    /// database is enabled, summing counts for names that canonicalize to
    /// the same tag. No-ops (returns input unchanged, re-sorted) when the
    /// seed DB is disabled or unconfigured, matching `canonicalTerm`'s own
    /// guard.
    func canonicalize(_ rawFacets: [(name: String, count: Int)]) -> [(name: String, count: Int)] {
        guard AO3TagSeedDatabaseConfig.shared.isEnabled,
              AO3TagSeedDatabaseConfig.shared.validDatabaseURLIfEnabled() != nil else {
            return rawFacets.sorted {
                $0.count != $1.count ? $0.count > $1.count : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
        let canonicalMap = canonicalTermsBatch(for: rawFacets.map(\.name))
        var merged: [String: Int] = [:]
        for (name, count) in rawFacets {
            let canonical = canonicalMap[name] ?? name
            merged[canonical, default: 0] += count
        }
        return merged.map { (name: $0.key, count: $0.value) }.sorted {
            $0.count != $1.count ? $0.count > $1.count : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func allCrossoverBookIDs() -> Set<Int> {
        let sql = """
        SELECT calibre_id
        FROM ao3_metadata
        WHERE json_valid(fandoms_json) AND json_array_length(fandoms_json) > 1
        """
        let rows = (try? prepare(sql)) ?? []
        return Set(rows.compactMap { row in
            if let calibreID64 = row[0] as? Int64 { return Int(calibreID64) }
            return row[0] as? Int
        })
    }

    // MARK: - Tag synonym resolution
    //
    // These replace `AO3TagSearchResolver`, which previously opened an independent
    // `Connection` to this file on every call (Invariant 10). Callers that need
    // synchronous behaviour (e.g. the search-as-you-type WHERE clause) should
    // pre-resolve terms with `await` before building the query.

    /// Returns the canonical tag name for `term` if a synonym mapping exists,
    /// otherwise returns `term` unchanged. Delegated directly to the shared
    /// `AO3TagSeedDatabaseConfig` read-only connection without duplicating seeds per library.
    func canonicalTerm(for term: String) -> String {
        AO3TagSeedDatabaseConfig.shared.canonicalTag(for: term)
    }

    /// Returns `term` plus all known synonyms. Returns `[term]` when no mapping exists
    /// or when AO3 tag seeds are disabled. Delegated directly to the shared
    /// `AO3TagSeedDatabaseConfig` read-only connection.
    func expandedTerms(for term: String) -> [String] {
        AO3TagSeedDatabaseConfig.shared.expandedTerms(for: term)
    }

    /// Batched form of `expandedTerms(for:)`. Returns a dictionary keyed by each
    /// input term mapping to its expanded term list. Delegated directly to the shared
    /// `AO3TagSeedDatabaseConfig` read-only connection.
    func expandedTermsBatch(for tags: [String]) -> [String: [String]] {
        AO3TagSeedDatabaseConfig.shared.expandedTermsBatch(for: tags)
    }

    /// Batched form of `canonicalTerm(for:)`. Returns a dictionary mapping each
    /// input tag to its canonical tag name (or the tag unchanged if unmapped).
    func canonicalTermsBatch(for tags: [String]) -> [String: String] {
        AO3TagSeedDatabaseConfig.shared.canonicalTagsBatch(for: tags)
    }

    // MARK: - Shared Paginated Facet Browser

    /// Paginated library-wide facet query shared by filter and visibility UIs.
    /// Fetches `limit + 1` rows to compute an exact `hasMore` flag for "Load More" buttons.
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

        let rawRows: [(name: String, count: Int)]
        if field == .author {
            rawRows = queryAuthorFacetRows(
                query: trimmed,
                fandomContext: [],
                orderClause: orderClause,
                fetchLimit: fetchLimit
            )
        } else if trimmed.isEmpty && sortOrder == .mostCommon {
            rawRows = canonicalFacetsUnconstrained(for: field, limit: fetchLimit)
        } else {
            rawRows = queryTagFacetRows(
                for: field,
                options: TagFacetQueryOptions(
                    query: trimmed,
                    fandomContext: [],
                    orderClause: orderClause,
                    fetchLimit: fetchLimit,
                    canonicalizeNames: true
                )
            )
        }

        let hasMore = rawRows.count > clampedLimit
        let items = rawRows.prefix(clampedLimit).map { FacetItem(name: $0.name, count: $0.count) }
        return FacetPage(items: items, hasMore: hasMore)
    }

    /// Paginated library-wide series facet query over `series_cache` + `series`.
    nonisolated func browseSeriesFacets(
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon,
        limit: Int = 50
    ) async -> FacetPage {
        await reader.withConnection { readDB in
        let clampedLimit = max(1, limit)
        let fetchLimit = clampedLimit + 1
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let orderClause = sortOrder.sqlOrderClause

        var whereClause = ""
        var bindings: [Binding?] = []
        if !trimmed.isEmpty {
            whereClause = "WHERE s.name LIKE ? ESCAPE '\\'"
            bindings.append("%\(LibraryQueryHelpers.escapeLikePattern(trimmed))%")
        }
        let sql = """
            SELECT s.name AS name, COUNT(DISTINCT m.calibre_id) AS cnt
            FROM series_cache m
            JOIN series s ON s.series_id = m.series_id
            \(whereClause)
            GROUP BY s.name
            ORDER BY \(orderClause)
            LIMIT ?
            """
        bindings.append(fetchLimit as Binding?)
        guard let rows = try? readDB.prepare(sql, bindings).map({ $0 }) else {
            return .empty
        }
        let mapped = rows.compactMap { row -> FacetItem? in
            guard let name = row[0] as? String, !name.isEmpty else { return nil }
            let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
            return FacetItem(name: name, count: count)
        }
        return FacetPage(items: Array(mapped.prefix(clampedLimit)), hasMore: mapped.count > clampedLimit)
        }
    }

    /// Library-wide rating facets merged with standard AO3 ratings so zero-count ratings remain selectable.
    func browseRatingFacets(
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon
    ) -> FacetPage {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var countsByName: [String: Int] = [:]
        for entry in topRatingFacetsUnconstrained() {
            countsByName[entry.name] = entry.count
        }
        for standard in VisibilityRuleFilterBridge.standardRatings where countsByName[standard] == nil {
            countsByName[standard] = 0
        }
        var items = countsByName.map { FacetItem(name: $0.key, count: $0.value) }
        if !trimmed.isEmpty {
            items = items.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        }
        items.sort { lhs, rhs in
            switch sortOrder {
            case .mostCommon:
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .leastCommon:
                if lhs.count != rhs.count { return lhs.count < rhs.count }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .alphabetical:
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .reverseAlphabetical:
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedDescending
            }
        }
        return FacetPage(items: items, hasMore: false)
    }

    // MARK: - Shared Facet Query Builders

    private func queryAuthorFacetRows(
        query: String,
        fandomContext: [String],
        orderClause: String,
        fetchLimit: Int
    ) -> [(name: String, count: Int)] {
        let hasBookAuthors = (try? db.scalar("SELECT 1 FROM book_authors LIMIT 1") as? Int64) != nil
        if hasBookAuthors {
            var conditions: [String] = []
            var bindings: [Binding?] = []
            if !query.isEmpty {
                conditions.append("name LIKE ? ESCAPE '\\'")
                bindings.append("%\(LibraryQueryHelpers.escapeLikePattern(query))%")
            }
            if !fandomContext.isEmpty {
                let placeholders = fandomContext.map { _ in "?" }.joined(separator: ", ")
                conditions.append("""
                    calibre_id IN (
                        SELECT calibre_id FROM book_tags
                        WHERE tag_type = 'fandom' AND tag_name IN (\(placeholders))
                    )
                """)
                bindings.append(contentsOf: fandomContext.map { $0 as Binding? })
            }
            let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
            let sql = """
                SELECT name, COUNT(DISTINCT calibre_id) AS cnt
                FROM book_authors
                \(whereClause)
                GROUP BY name
                ORDER BY \(orderClause)
                LIMIT ?
                """
            bindings.append(fetchLimit as Binding?)
            guard let rows = try? db.prepare(sql, bindings).map({ $0 }) else { return [] }
            return rows.compactMap { row in
                guard let name = row[0] as? String else { return nil }
                let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
                return (name, count)
            }
        }

        var whereClause = ""
        var bindings: [Binding?] = []
        if !query.isEmpty {
            whereClause = "WHERE je.value LIKE ? ESCAPE '\\'"
            bindings.append("%\(LibraryQueryHelpers.escapeLikePattern(query))%")
        }
        let sql = """
            SELECT je.value AS name, COUNT(DISTINCT ao3_metadata.calibre_id) AS cnt
            FROM ao3_metadata,
                 json_each(CASE WHEN json_valid(ao3_metadata.author_names_json) THEN ao3_metadata.author_names_json ELSE '[]' END) AS je
            \(whereClause)
            GROUP BY je.value
            ORDER BY \(orderClause)
            LIMIT ?
            """
        bindings.append(fetchLimit as Binding?)
        guard let rows = try? db.prepare(sql, bindings).map({ $0 }) else { return [] }
        return rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
            return (name, count)
        }
    }

    private struct TagFacetQueryOptions {
        let query: String
        let fandomContext: [String]
        let orderClause: String
        let fetchLimit: Int
        let canonicalizeNames: Bool
    }

    private func queryTagFacetRows(
        for field: AO3FacetField,
        options: TagFacetQueryOptions
    ) -> [(name: String, count: Int)] {
        let query = options.query
        let fandomContext = options.fandomContext
        let orderClause = options.orderClause
        let fetchLimit = options.fetchLimit
        let canonicalizeNames = options.canonicalizeNames
        let hasBookTags = (try? db.scalar("SELECT 1 FROM book_tags LIMIT 1") as? Int64) != nil
        if hasBookTags {
            if canonicalizeNames {
                _ = try? syncTagCanonicalMapIfNeeded()
            }
            let nameExpr = canonicalizeNames ? "COALESCE(m.canonical_name, bt.tag_name)" : "bt.tag_name"
            let joinClause = canonicalizeNames ? "LEFT JOIN tag_canonical_map m ON m.tag_name = bt.tag_name" : ""

            var conditions: [String] = ["bt.tag_type = ?"]
            var bindings: [Binding?] = [(field.tagType ?? field.rawValue) as Binding?]
            if !query.isEmpty {
                let entities = (field == .relationship) ? RelationshipQuery.splitEntities(query) : [query]
                for entity in entities where !entity.isEmpty {
                    let escaped = LibraryQueryHelpers.escapeLikePattern(entity)
                    conditions.append("\(nameExpr) LIKE ? ESCAPE '\\'")
                    bindings.append("%\(escaped)%")
                }
            }
            if !fandomContext.isEmpty && field != .fandom {
                let placeholders = fandomContext.map { _ in "?" }.joined(separator: ", ")
                conditions.append("""
                    bt.calibre_id IN (
                        SELECT calibre_id FROM book_tags
                        WHERE tag_type = 'fandom' AND tag_name IN (\(placeholders))
                    )
                """)
                bindings.append(contentsOf: fandomContext.map { $0 as Binding? })
            }
            let whereClause = "WHERE " + conditions.joined(separator: " AND ")
            let sql = """
                SELECT \(nameExpr) AS name, COUNT(DISTINCT bt.calibre_id) AS cnt
                FROM book_tags bt
                \(joinClause)
                \(whereClause)
                GROUP BY name
                ORDER BY \(orderClause)
                LIMIT ?
                """
            bindings.append(fetchLimit as Binding?)
            if let rows = try? db.prepare(sql, bindings).map({ $0 }) {
                return rows.compactMap { row in
                    guard let name = row[0] as? String else { return nil }
                    let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
                    return (name, count)
                }
            }
            return []
        }

        var whereClause = ""
        var bindings: [Binding?] = []
        if !query.isEmpty {
            whereClause = "WHERE je.value LIKE ? ESCAPE '\\'"
            bindings.append("%\(LibraryQueryHelpers.escapeLikePattern(query))%")
        }
        let sql = """
            SELECT je.value AS name, COUNT(DISTINCT ao3_metadata.calibre_id) AS cnt
            FROM ao3_metadata,
                 json_each(CASE WHEN json_valid(ao3_metadata.\(field.jsonColumn)) THEN ao3_metadata.\(field.jsonColumn) ELSE '[]' END) AS je
            \(whereClause)
            GROUP BY je.value
            ORDER BY \(orderClause)
            LIMIT ?
            """
        bindings.append(fetchLimit as Binding?)
        guard let rows = try? db.prepare(sql, bindings).map({ $0 }) else { return [] }
        return rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
            return (name, count)
        }
    }
}
