// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

/// Owns relevance-scoring, listed-position, relationship-count, tag-role, and
/// crossover SQL queries previously embedded in `AmbrosiaMetaDB+Relevance.swift`.
///
/// Pure read queries execute concurrently on `AmbrosiaMetaDBReader` (WAL mode).
struct RelevanceQueryStore: Sendable {
    let metaDB: AmbrosiaMetaDB

    static let relationshipCountDedupeCap = 8

    // MARK: - Async Concurrent WAL Reads

    func firstListedPositions(
        exactTargets: [String],
        containsTargets: [String] = [],
        bookIDs: [Int]
    ) async -> [Int: TagPosition] {
        guard !bookIDs.isEmpty && (!exactTargets.isEmpty || !containsTargets.isEmpty) else {
            return [:]
        }
        do {
            return try await metaDB.reader.withConnection { readDB in
                try Self.firstListedPositions(
                    on: readDB,
                    exactTargets: exactTargets,
                    containsTargets: containsTargets,
                    bookIDs: bookIDs
                )
            }
        } catch {
            _ = try? await metaDB.maintenanceStore.logError(
                subsystem: "relevance",
                operation: "firstListedPositions",
                message: "Failed to query firstListedPositions: \(error.localizedDescription)"
            )
            return [:]
        }
    }

    func firstListedPositions(targets: [String], bookIDs: [Int]) async -> [Int: TagPosition] {
        await firstListedPositions(exactTargets: targets, containsTargets: [], bookIDs: bookIDs)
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

    func tagRoles(for names: [String]) async -> [String: Set<AO3TagRole>] {
        guard !names.isEmpty else { return [:] }
        return await metaDB.reader.withConnection { readDB in
            Self.tagRoles(on: readDB, for: names)
        }
    }

    func tagRoles(for tagName: String) async -> Set<AO3TagRole> {
        let trimmed = tagName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        return await tagRoles(for: [trimmed])[trimmed] ?? []
    }

    func allTagTypes() async -> [String: (primaryRole: AO3TagRole, roleMask: UInt8)] {
        await metaDB.reader.withConnection { readDB in
            Self.allTagTypes(on: readDB)
        }
    }

    func searchTags(
        query: String,
        field: AO3FacetField,
        fandomContext: [String] = [],
        limit: Int = 20
    ) async -> [(name: String, count: Int)] {
        await metaDB.reader.withConnection { readDB in
            Self.searchTags(
                on: readDB,
                query: query,
                field: field,
                fandomContext: fandomContext,
                limit: limit
            )
        }
    }

    func allCrossoverBookIDs() async -> Set<Int> {
        await metaDB.reader.withConnection { readDB in
            Self.allCrossoverBookIDs(on: readDB)
        }
    }

    // MARK: - SQL Implementation (Connection-level)

    static func firstListedPositions(
        on conn: Connection,
        exactTargets: [String],
        containsTargets: [String] = [],
        bookIDs: [Int]
    ) throws -> [Int: TagPosition] {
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

        var result: [Int: TagPosition] = [:]
        result.reserveCapacity(bookIDs.count)
        for row in try conn.prepareRows(fullSQL, allBindings) {
            guard let bookID = (row[0] as? Int64).map(Int.init),
                  let encoded = (row[1] as? Int64).map(Int.init) else { continue }
            let roleRank = encoded / 1_000_000
            let index = encoded % 1_000_000
            result[bookID] = TagPosition(roleRank: roleRank, index: index)
        }
        return result
    }

    static func fetchNameIndex(
        on conn: Connection,
        for role: ListedRole
    ) -> (level0: [String: Set<String>], level1: [String: Set<String>]) {
        let sql = "SELECT tag_name FROM book_tags WHERE tag_type = ? GROUP BY tag_name"
        var l0: [String: Set<String>] = [:]
        var l1: [String: Set<String>] = [:]
        if let rows = try? conn.prepareRows(sql, [role.dbTagType as Binding?]) {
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
        return (l0, l1)
    }

    static func fetchListedPositionMembers(
        on conn: Connection,
        role: ListedRole,
        resolvedNames: Set<String>,
        limit: Int,
        variants: Bool
    ) -> Set<Int> {
        guard !resolvedNames.isEmpty && limit >= 1 else { return [] }
        let namesJSON = (try? String(data: JSONSerialization.data(withJSONObject: Array(resolvedNames)), encoding: .utf8)) ?? "[]"
        let candidateSQL = """
            SELECT DISTINCT calibre_id FROM book_tags
            WHERE tag_type = ? AND tag_name IN (SELECT value FROM json_each(?))
            """
        guard let candidateRows = try? conn.prepareRows(candidateSQL, [role.dbTagType as Binding?, namesJSON as Binding?]) else {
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
        guard let posRows = try? conn.prepareRows(positionSQL, bindings) else {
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

    static func fetchListedRoleCoverage(on conn: Connection, role: ListedRole) -> Set<Int> {
        let sql = """
            SELECT calibre_id FROM ao3_metadata
            WHERE (CASE WHEN json_valid(\(role.jsonColumn)) THEN json_array_length(\(role.jsonColumn)) ELSE 0 END) > 0
            """
        guard let rows = try? conn.prepareRows(sql) else { return [] }
        var ids = Set<Int>()
        for row in rows {
            if let id = (row[0] as? Int64).map(Int.init) {
                ids.insert(id)
            }
        }
        return ids
    }

    static func fetchRawRelationshipCounts(on conn: Connection) -> [Int: Int] {
        let sql = """
            SELECT calibre_id,
                   CASE WHEN json_valid(relationships_json) THEN json_array_length(relationships_json) ELSE 0 END
            FROM ao3_metadata
            """
        guard let rows = try? conn.prepareRows(sql) else { return [:] }
        var counts: [Int: Int] = [:]
        for row in rows {
            guard let id = (row[0] as? Int64).map(Int.init),
                  let count = (row[1] as? Int64).map(Int.init) ?? (row[1] as? Int) else { continue }
            if count > 0 {
                counts[id] = count
            }
        }
        return counts
    }

    static func fetchVariantRelationshipCounts(
        on conn: Connection,
        rawCounts: [Int: Int]
    ) -> [Int: Int] {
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
        if let rows = try? conn.prepareRows(sql, [Self.relationshipCountDedupeCap as Binding?]) {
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

        return variantCounts
    }

    static func tagRoles(on conn: Connection, for names: [String]) -> [String: Set<AO3TagRole>] {
        guard !names.isEmpty else { return [:] }
        let namesJSON = (try? String(data: JSONSerialization.data(withJSONObject: names), encoding: .utf8)) ?? "[]"
        let sql = """
            SELECT tag_name, tag_type FROM book_tags
            WHERE tag_name IN (SELECT value FROM json_each(?))
            GROUP BY tag_name, tag_type
            """
        guard let rows = try? conn.prepareRows(sql, [namesJSON as Binding?]) else { return [:] }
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

    static func allTagTypes(on conn: Connection) -> [String: (primaryRole: AO3TagRole, roleMask: UInt8)] {
        let sql = """
            SELECT tag_name, tag_type, COUNT(*) AS cnt
            FROM book_tags
            GROUP BY tag_name, tag_type
            ORDER BY cnt DESC, tag_type ASC
            """
        guard let stmt = try? conn.prepare(sql) else { return [:] }
        defer { stmt.reset() }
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

    static func searchTags(
        on conn: Connection,
        query: String,
        field: AO3FacetField,
        fandomContext: [String] = [],
        limit: Int = 20
    ) -> [(name: String, count: Int)] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let orderClause = "cnt DESC, name COLLATE NOCASE ASC"
        if field == .author {
            return FacetQueryStore.queryAuthorFacetRows(
                on: conn,
                query: trimmed,
                fandomContext: fandomContext,
                orderClause: orderClause,
                fetchLimit: limit
            )
        }
        return FacetQueryStore.queryTagFacetRows(
            on: conn,
            for: field,
            options: FacetQueryStore.TagFacetQueryOptions(
                query: trimmed,
                fandomContext: fandomContext,
                orderClause: orderClause,
                fetchLimit: limit,
                canonicalizeNames: false
            )
        )
    }

    static func canonicalize(_ rawFacets: [(name: String, count: Int)]) -> [(name: String, count: Int)] {
        guard AO3TagSeedDatabaseConfig.shared.isEnabled,
              AO3TagSeedDatabaseConfig.shared.validDatabaseURLIfEnabled() != nil else {
            return rawFacets.sorted {
                $0.count != $1.count ? $0.count > $1.count : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
        let canonicalMap = AO3TagSeedDatabaseConfig.shared.canonicalTagsBatch(for: rawFacets.map(\.name))
        var merged: [String: Int] = [:]
        for (name, count) in rawFacets {
            let canonical = canonicalMap[name] ?? name
            merged[canonical, default: 0] += count
        }
        return merged.map { (name: $0.key, count: $0.value) }.sorted {
            $0.count != $1.count ? $0.count > $1.count : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func allCrossoverBookIDs(on conn: Connection) -> Set<Int> {
        let sql = """
        SELECT calibre_id
        FROM ao3_metadata
        WHERE json_valid(fandoms_json) AND json_array_length(fandoms_json) > 1
        """
        let rows = (try? conn.prepareRows(sql)) ?? []
        return Set(rows.compactMap { row in
            if let calibreID64 = row[0] as? Int64 { return Int(calibreID64) }
            return row[0] as? Int
        })
    }
}

extension AmbrosiaMetaDB {
    nonisolated var relevanceQueryStore: RelevanceQueryStore { RelevanceQueryStore(metaDB: self) }
}
