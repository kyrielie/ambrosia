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

    func queryAuthorFacetRows(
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

    struct TagFacetQueryOptions {
        let query: String
        let fandomContext: [String]
        let orderClause: String
        let fetchLimit: Int
        let canonicalizeNames: Bool
    }

    func queryTagFacetRows(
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
