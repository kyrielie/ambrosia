// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

/// Focused store over `AmbrosiaMetaDB` for facet browsing, constrained counts,
/// and relevance/filter membership queries.
///
/// Read-only facet SQL executes directly on `AmbrosiaMetaDBReader` (concurrent
/// WAL reads) rather than serializing on the `AmbrosiaMetaDB` write actor.
struct FacetQueryStore: Sendable {
    let metaDB: AmbrosiaMetaDB

    struct TagFacetQueryOptions: Sendable {
        let query: String
        let fandomContext: [String]
        let orderClause: String
        let fetchLimit: Int
        let canonicalizeNames: Bool
    }

    // MARK: - Async Concurrent WAL Reads

    func topFacets(for field: AO3FacetField, scopedTo ids: [Int], limit: Int = 10) async -> [(name: String, count: Int)] {
        guard !ids.isEmpty else { return [] }
        return await metaDB.reader.withConnection { readDB in
            Self.topFacets(on: readDB, for: field, scopedTo: ids, limit: limit)
        }
    }

    func topFacetsUnconstrained(for field: AO3FacetField, limit: Int = 10) async -> [(name: String, count: Int)] {
        await metaDB.reader.withConnection { readDB in
            Self.topFacetsUnconstrained(on: readDB, for: field, limit: limit)
        }
    }

    func topRatingFacets(scopedTo ids: [Int]) async -> [(name: String, count: Int)] {
        guard !ids.isEmpty else { return [] }
        return await metaDB.reader.withConnection { readDB in
            Self.topRatingFacets(on: readDB, scopedTo: ids)
        }
    }

    func topRatingFacetsUnconstrained() async -> [(name: String, count: Int)] {
        await metaDB.reader.withConnection { readDB in
            Self.topRatingFacetsUnconstrained(on: readDB)
        }
    }

    func canonicalFacets(for field: AO3FacetField, scopedTo ids: [Int], limit: Int = 10) async -> [(name: String, count: Int)] {
        guard !ids.isEmpty else { return [] }
        guard field.tagType != nil else {
            return await topFacets(for: field, scopedTo: ids, limit: limit)
        }
        _ = try? await metaDB.syncTagCanonicalMapIfNeeded()
        return await metaDB.reader.withConnection { readDB in
            Self.canonicalFacets(on: readDB, for: field, scopedTo: ids, limit: limit)
        }
    }

    func canonicalFacetsUnconstrained(for field: AO3FacetField, limit: Int = 10) async -> [(name: String, count: Int)] {
        guard field.tagType != nil else {
            return await topFacetsUnconstrained(for: field, limit: limit)
        }
        _ = try? await metaDB.syncTagCanonicalMapIfNeeded()
        return await metaDB.reader.withConnection { readDB in
            Self.canonicalFacetsUnconstrained(on: readDB, for: field, limit: limit)
        }
    }

    func browseFacets(
        for field: AO3FacetField,
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon,
        limit: Int = 50
    ) async -> FacetPage {
        let clampedLimit = max(1, limit)
        let fetchLimit = clampedLimit + 1
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let orderClause = sortOrder.sqlOrderClause

        if field != .author {
            _ = try? await metaDB.syncTagCanonicalMapIfNeeded()
        }

        return await metaDB.reader.withConnection { readDB in
            Self.browseFacets(
                on: readDB,
                for: field,
                query: trimmed,
                sortOrder: sortOrder,
                orderClause: orderClause,
                clampedLimit: clampedLimit,
                fetchLimit: fetchLimit
            )
        }
    }

    func browseRatingFacets(
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon
    ) async -> FacetPage {
        await metaDB.reader.withConnection { readDB in
            Self.browseRatingFacets(on: readDB, query: query, sortOrder: sortOrder)
        }
    }

    func browseSeriesFacets(
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon,
        limit: Int = 50
    ) async -> FacetPage {
        await metaDB.reader.withConnection { readDB in
            Self.browseSeriesFacets(on: readDB, query: query, sortOrder: sortOrder, limit: limit)
        }
    }

    func calibreIDsWithBookTags() async throws -> Set<Int> {
        try await metaDB.ao3MetadataStore.calibreIDsWithBookTags()
    }

    func listedPositionMembers(
        role: ListedRole,
        terms: [String],
        limit: Int,
        variants: Bool = false
    ) async -> Set<Int> {
        await metaDB.relevanceQueryStore.listedPositionMembers(role: role, terms: terms, limit: limit, variants: variants)
    }

    func listedRoleCoverage(role: ListedRole) async -> Set<Int> {
        await metaDB.relevanceQueryStore.listedRoleCoverage(role: role)
    }

    func relationshipCountMembers(value: Int, variants: Bool) async -> Set<Int> {
        await metaDB.relevanceQueryStore.relationshipCountMembers(value: value, variants: variants)
    }

    // MARK: - SQL Implementation (Connection-level)

    static func topFacets(
        on conn: Connection,
        for field: AO3FacetField,
        scopedTo ids: [Int],
        limit: Int = 10
    ) -> [(name: String, count: Int)] {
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
        guard let rows = try? conn.prepareRows(sql, bindings) else { return [] }
        return mapFacetRows(rows)
    }

    static func topFacetsUnconstrained(
        on conn: Connection,
        for field: AO3FacetField,
        limit: Int = 10
    ) -> [(name: String, count: Int)] {
        let sql = """
            SELECT je.value AS name, COUNT(*) AS cnt
            FROM ao3_metadata,
                 json_each(CASE WHEN json_valid(ao3_metadata.\(field.jsonColumn)) THEN ao3_metadata.\(field.jsonColumn) ELSE '[]' END) AS je
            GROUP BY je.value
            ORDER BY cnt DESC, je.value COLLATE NOCASE ASC
            LIMIT ?
            """
        guard let rows = try? conn.prepareRows(sql, [limit as Binding?]) else { return [] }
        return mapFacetRows(rows)
    }

    static func topRatingFacets(on conn: Connection, scopedTo ids: [Int]) -> [(name: String, count: Int)] {
        guard !ids.isEmpty else { return [] }
        let sql = """
            SELECT rating, COUNT(*) AS cnt
            FROM ao3_metadata
            WHERE \(SQLIDList.clause(column: "calibre_id")) AND rating IS NOT NULL
            GROUP BY rating
            ORDER BY cnt DESC, rating COLLATE NOCASE ASC
            """
        guard let rows = try? conn.prepareRows(sql, [SQLIDList.binding(ids)]) else { return [] }
        return mapFacetRows(rows)
    }

    static func topRatingFacetsUnconstrained(on conn: Connection) -> [(name: String, count: Int)] {
        let sql = """
            SELECT rating, COUNT(*) AS cnt
            FROM ao3_metadata
            WHERE rating IS NOT NULL
            GROUP BY rating
            ORDER BY cnt DESC, rating COLLATE NOCASE ASC
            """
        guard let rows = try? conn.prepareRows(sql) else { return [] }
        return mapFacetRows(rows)
    }

    static func canonicalFacets(
        on conn: Connection,
        for field: AO3FacetField,
        scopedTo ids: [Int],
        limit: Int = 10
    ) -> [(name: String, count: Int)] {
        guard !ids.isEmpty else { return [] }
        guard let tagType = field.tagType else {
            return topFacets(on: conn, for: field, scopedTo: ids, limit: limit)
        }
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
        guard let rows = try? conn.prepareRows(sql, bindings) else {
            return topFacets(on: conn, for: field, scopedTo: ids, limit: limit)
        }
        return mapFacetRows(rows)
    }

    static func canonicalFacetsUnconstrained(
        on conn: Connection,
        for field: AO3FacetField,
        limit: Int = 10
    ) -> [(name: String, count: Int)] {
        guard let tagType = field.tagType else {
            return topFacetsUnconstrained(on: conn, for: field, limit: limit)
        }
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
        guard let rows = try? conn.prepareRows(sql, bindings) else {
            return topFacetsUnconstrained(on: conn, for: field, limit: limit)
        }
        return mapFacetRows(rows)
    }

    // swiftlint:disable:next function_parameter_count
    static func browseFacets(
        on conn: Connection,
        for field: AO3FacetField,
        query: String,
        sortOrder: FacetSortOrder,
        orderClause: String,
        clampedLimit: Int,
        fetchLimit: Int
    ) -> FacetPage {
        let rawRows: [(name: String, count: Int)]
        if field == .author {
            rawRows = queryAuthorFacetRows(
                on: conn,
                query: query,
                fandomContext: [],
                orderClause: orderClause,
                fetchLimit: fetchLimit
            )
        } else if query.isEmpty && sortOrder == .mostCommon {
            rawRows = canonicalFacetsUnconstrained(on: conn, for: field, limit: fetchLimit)
        } else {
            rawRows = queryTagFacetRows(
                on: conn,
                for: field,
                options: TagFacetQueryOptions(
                    query: query,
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

    static func browseSeriesFacets(
        on conn: Connection,
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon,
        limit: Int = 50
    ) -> FacetPage {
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
        guard let rows = try? conn.prepareRows(sql, bindings) else {
            return .empty
        }
        let mapped = rows.compactMap { row -> FacetItem? in
            guard let name = row[0] as? String, !name.isEmpty else { return nil }
            let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
            return FacetItem(name: name, count: count)
        }
        return FacetPage(items: Array(mapped.prefix(clampedLimit)), hasMore: mapped.count > clampedLimit)
    }

    static func browseRatingFacets(
        on conn: Connection,
        query: String = "",
        sortOrder: FacetSortOrder = .mostCommon
    ) -> FacetPage {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var countsByName: [String: Int] = [:]
        for entry in topRatingFacetsUnconstrained(on: conn) {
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

    static func queryAuthorFacetRows(
        on conn: Connection,
        query: String,
        fandomContext: [String],
        orderClause: String,
        fetchLimit: Int
    ) -> [(name: String, count: Int)] {
        let hasBookAuthors = (try? conn.scalar("SELECT 1 FROM book_authors LIMIT 1") as? Int64) != nil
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
            guard let rows = try? conn.prepareRows(sql, bindings) else { return [] }
            return mapFacetRows(rows)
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
        guard let rows = try? conn.prepareRows(sql, bindings) else { return [] }
        return mapFacetRows(rows)
    }

    static func queryTagFacetRows(
        on conn: Connection,
        for field: AO3FacetField,
        options: TagFacetQueryOptions
    ) -> [(name: String, count: Int)] {
        let query = options.query
        let fandomContext = options.fandomContext
        let orderClause = options.orderClause
        let fetchLimit = options.fetchLimit
        let canonicalizeNames = options.canonicalizeNames
        let hasBookTags = (try? conn.scalar("SELECT 1 FROM book_tags LIMIT 1") as? Int64) != nil
        if hasBookTags {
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
            if let rows = try? conn.prepareRows(sql, bindings) {
                return mapFacetRows(rows)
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
        guard let rows = try? conn.prepareRows(sql, bindings) else { return [] }
        return mapFacetRows(rows)
    }

    private static func mapFacetRows(_ rows: [[Binding?]]) -> [(name: String, count: Int)] {
        rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) ?? 0
            return (name, count)
        }
    }
}

extension AmbrosiaMetaDB {
    nonisolated var facetQueryStore: FacetQueryStore { FacetQueryStore(metaDB: self) }
}
