// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

/// Owns `ao3_metadata`, `ao3_extraction_diagnostics`, `book_authors`,
/// `book_tags`, and `book_index` SQL queries previously embedded in
/// `AmbrosiaMetaDB+AO3Metadata.swift`.
///
/// Uncached read queries execute concurrently on `AmbrosiaMetaDBReader` (WAL mode).
struct AO3MetadataStore: Sendable {
    let metaDB: AmbrosiaMetaDB

    // MARK: - Async Store API

    func ao3Metadata(for calibreIDs: [Int]) async throws -> [Int: AO3MetadataRecord] {
        try await metaDB.ao3Metadata(for: calibreIDs)
    }

    func allAO3HealthSnapshots() async -> [AmbrosiaMetaDB.AO3HealthSnapshot] {
        await metaDB.maintenanceStore.allAO3HealthSnapshots()
    }

    func allAnthologyCacheIDs() async -> Set<Int> {
        await metaDB.maintenanceStore.allAnthologyCacheIDs()
    }

    func allAO3WorkIDs() async -> [Int: String] {
        await metaDB.ao3RemoteStatusStore.allAO3WorkIDs()
    }

    func invalidateAO3Metadata(for calibreID: Int) async throws {
        try await metaDB.invalidateAO3Metadata(for: calibreID)
    }

    func seriesEntries(for calibreIDs: [Int]) async throws -> [SeriesCacheEntry] {
        try await metaDB.seriesEntries(for: calibreIDs)
    }

    func seriesEntries(keys: [String]) async throws -> [SeriesCacheEntry] {
        try await metaDB.seriesEntries(keys: keys)
    }

    func allSeriesCacheEntries() async -> [SeriesCacheEntry] {
        await metaDB.maintenanceStore.allSeriesCacheEntries()
    }

    func singletonNonLeadingSeriesEntries(for calibreIDs: [Int]) async throws -> [Int: [SingletonSeriesWarning]] {
        try await metaDB.singletonNonLeadingSeriesEntries(for: calibreIDs)
    }

    func allAO3Diagnostics(failedOnly: Bool = false) async throws -> [AO3ExtractionDiagnostic] {
        try await metaDB.reader.withConnection { readDB in
            try Self.allAO3Diagnostics(on: readDB, failedOnly: failedOnly)
        }
    }

    func ao3ExtractionDiagnostics(for calibreIDs: [Int]) async throws -> [Int: AO3ExtractionDiagnostic] {
        try await metaDB.ao3ExtractionDiagnostics(for: calibreIDs)
    }

    func ao3CompletionStatusIDs(_ status: AO3CompletionStatus) async throws -> Set<Int> {
        try await metaDB.reader.withConnection { readDB in
            try Self.ao3CompletionStatusIDs(on: readDB, status)
        }
    }

    func leadsAtLeastOneSeriesIDs() async throws -> Set<Int> {
        try await metaDB.seriesStore.leadsAtLeastOneSeriesIDs()
    }

    func canonicalTerm(for term: String) async -> String {
        AO3TagSeedDatabaseConfig.shared.canonicalTag(for: term)
    }

    func clearAO3TagSynonymCacheAndReloadSeeds() async throws {
        try await metaDB.clearAO3TagSynonymCacheAndReloadSeeds()
    }

    func ao3TagSeedCounts() async throws -> AO3TagSeedDatabaseConfig.Counts {
        try await metaDB.ao3TagSeedCounts()
    }

    func existingAO3MetadataIDs() async throws -> Set<Int> {
        try await metaDB.reader.withConnection { readDB in
            try Self.existingAO3MetadataIDs(on: readDB)
        }
    }

    func existingBookIndexIDs() async throws -> Set<Int> {
        try await metaDB.reader.withConnection { readDB in
            try Self.existingBookIndexIDs(on: readDB)
        }
    }

    func attemptedAO3ExtractionIDs() async throws -> Set<Int> {
        try await metaDB.reader.withConnection { readDB in
            try Self.attemptedAO3ExtractionIDs(on: readDB)
        }
    }

    func existingBookAuthorsIDs() async throws -> Set<Int> {
        try await metaDB.reader.withConnection { readDB in
            try Self.existingBookAuthorsIDs(on: readDB)
        }
    }

    func calibreIDsWithBookTags() async throws -> Set<Int> {
        try await metaDB.reader.withConnection { readDB in
            try Self.calibreIDsWithBookTags(on: readDB)
        }
    }

    func ao3Ratings(for calibreIDs: [Int]) async throws -> [Int: String] {
        guard !calibreIDs.isEmpty else { return [:] }
        return try await metaDB.reader.withConnection { readDB in
            try Self.ao3Ratings(on: readDB, for: calibreIDs)
        }
    }

    func syncTagCanonicalMapIfNeeded(seedURL: URL? = nil, explicitIdentity: String? = nil) async throws -> Bool {
        try await metaDB.syncTagCanonicalMapIfNeeded(seedURL: seedURL, explicitIdentity: explicitIdentity)
    }

    // MARK: - Read SQL (Connection-level)

    static func existingAO3MetadataIDs(on conn: Connection) throws -> Set<Int> {
        let rows = try conn.prepareRows("SELECT calibre_id FROM ao3_metadata")
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    static func existingBookIndexIDs(on conn: Connection) throws -> Set<Int> {
        let rows = try conn.prepareRows("SELECT calibre_id FROM book_index")
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    static func attemptedAO3ExtractionIDs(on conn: Connection) throws -> Set<Int> {
        let rows = try conn.prepareRows("SELECT calibre_id FROM ao3_extraction_diagnostics")
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    static func existingBookAuthorsIDs(on conn: Connection) throws -> Set<Int> {
        let rows = try conn.prepareRows("SELECT DISTINCT calibre_id FROM book_authors")
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    static func bookAuthorMatchIDs(
        on conn: Connection,
        nameFragment: String,
        op: FilterOperator
    ) throws -> Set<Int> {
        let value = nameFragment.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return [] }
        let matcher: String
        let arg: Binding?
        switch op {
        case .contains, .notContains:
            matcher = "LOWER(name) LIKE ? ESCAPE '\\'"
            let escaped = LibraryQueryHelpers.escapeLikePattern(value.lowercased())
            arg = "%\(escaped)%"
        case .equals, .notEquals:
            matcher = "LOWER(name) = ?"
            arg = value.lowercased()
        case .startsWith:
            matcher = "LOWER(name) LIKE ? ESCAPE '\\'"
            let escaped = LibraryQueryHelpers.escapeLikePattern(value.lowercased())
            arg = "\(escaped)%"
        case .matchesWord, .notMatchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            matcher = "name REGEXP ?"
            arg = "(?i)\\b\(escaped)\\b"
        case .matchesRegex, .notMatchesRegex:
            matcher = "name REGEXP ?"
            arg = value
        case .ratingAtMost, .ratingAtLeast:
            return []
        }
        let rows = try conn.prepareRows("SELECT DISTINCT calibre_id FROM book_authors WHERE \(matcher)", [arg])
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    static func calibreIDsWithBookTags(on conn: Connection) throws -> Set<Int> {
        let rows = try conn.prepareRows("SELECT DISTINCT calibre_id FROM book_tags")
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    static func bookTagMatchIDs(
        on conn: Connection,
        op: FilterOperator,
        terms: [String],
        tagType: String?,
        coverage: Set<Int>? = nil,
        restrictedTo: [Int]? = nil
    ) throws -> Set<Int> {
        guard !terms.isEmpty else { return [] }

        if op == .ratingAtMost || op == .ratingAtLeast {
            guard let rating = AO3Rating(rawValue: terms[0]) else {
                return try bookTagMatchIDs(on: conn, op: .equals, terms: terms, tagType: tagType)
            }
            if op == .ratingAtMost {
                let higher = rating.higherRatings
                if higher.isEmpty { return try coverage ?? calibreIDsWithBookTags(on: conn) }
                let higherMatches = try bookTagMatchIDs(on: conn, op: .equals, terms: higher.map(\.rawValue), tagType: tagType)
                return try (coverage ?? calibreIDsWithBookTags(on: conn)).subtracting(higherMatches)
            } else {
                guard let myLevel = rating.level else {
                    return try bookTagMatchIDs(on: conn, op: .equals, terms: terms, tagType: tagType)
                }
                let qualified = AO3Rating.allCases.filter { ($0.level ?? 0) >= myLevel }
                if qualified.isEmpty { return [] }
                return try bookTagMatchIDs(on: conn, op: .equals, terms: qualified.map(\.rawValue), tagType: tagType)
            }
        }

        if case .equals = op, terms.count > 1 {
            return try bookTagMatchIDsBatch(on: conn, op: op, terms: terms, tagType: tagType, restrictedTo: restrictedTo)
        }
        if case .notEquals = op, terms.count > 1 {
            return try bookTagMatchIDsBatch(on: conn, op: op, terms: terms, tagType: tagType, restrictedTo: restrictedTo)
        }

        let chunkSize = 400
        if terms.count <= chunkSize {
            return try bookTagMatchIDsBatch(on: conn, op: op, terms: terms, tagType: tagType, restrictedTo: restrictedTo)
        }
        var combined = Set<Int>()
        for start in stride(from: 0, to: terms.count, by: chunkSize) {
            let chunk = Array(terms[start..<min(start + chunkSize, terms.count)])
            let batchIDs = try bookTagMatchIDsBatch(on: conn, op: op, terms: chunk, tagType: tagType, restrictedTo: restrictedTo)
            combined.formUnion(batchIDs)
        }
        return combined
    }

    static func bookTagMatchIDsBatch(
        on conn: Connection,
        op: FilterOperator,
        terms: [String],
        tagType: String?,
        restrictedTo: [Int]?
    ) throws -> Set<Int> {
        let matcher: String
        let args: [Binding?]
        switch op {
        case .contains, .notContains:
            matcher = terms.map { _ in "tag_name LIKE ? ESCAPE '\\'" }.joined(separator: " OR ")
            args = terms.map { "%\(LibraryQueryHelpers.escapeLikePattern($0))%" as Binding? }
        case .startsWith:
            matcher = terms.map { _ in "tag_name LIKE ? ESCAPE '\\'" }.joined(separator: " OR ")
            args = terms.map { "\(LibraryQueryHelpers.escapeLikePattern($0))%" as Binding? }
        case .equals, .notEquals:
            let lowerTerms = terms.map { $0.lowercased() }
            if lowerTerms.count > 1,
               let jsonData = try? JSONSerialization.data(withJSONObject: lowerTerms),
               let json = String(data: jsonData, encoding: .utf8) {
                matcher = "LOWER(tag_name) IN (SELECT value FROM json_each(?))"
                args = [json as Binding?]
            } else {
                matcher = lowerTerms.map { _ in "LOWER(tag_name) = ?" }.joined(separator: " OR ")
                args = lowerTerms.map { $0 as Binding? }
            }
        case .matchesWord, .notMatchesWord:
            let escaped = terms.map { NSRegularExpression.escapedPattern(for: $0) }
            matcher = escaped.map { _ in "tag_name REGEXP ?" }.joined(separator: " OR ")
            args = escaped.map { "(?i)\\b\($0)\\b" as Binding? }
        case .matchesRegex, .notMatchesRegex:
            matcher = terms.map { _ in "tag_name REGEXP ?" }.joined(separator: " OR ")
            args = terms.map { $0 as Binding? }
        case .ratingAtMost, .ratingAtLeast:
            return []
        }

        var allArgs = args
        var sql = "SELECT DISTINCT calibre_id FROM book_tags WHERE (\(matcher))"
        if let tagType {
            sql += " AND tag_type = ?"
            allArgs.append(tagType)
        }
        if let restrictedTo {
            if restrictedTo.isEmpty { return [] }
            sql += " AND " + SQLIDList.clause(column: "calibre_id")
            allArgs.append(SQLIDList.binding(restrictedTo))
        }
        let rows = try conn.prepareRows(sql, allArgs)
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    static func ao3CompletionStatusIDs(on conn: Connection, _ status: AO3CompletionStatus) throws -> Set<Int> {
        let predicate: String
        switch status {
        case .complete:
            predicate = """
            chapter_current IS NOT NULL
              AND chapter_total IS NOT NULL
              AND chapter_current = chapter_total
            """
        case .workInProgress:
            predicate = """
            chapter_current IS NOT NULL
              AND (chapter_total IS NULL OR chapter_current != chapter_total)
            """
        }
        let rows = try conn.prepareRows("SELECT calibre_id FROM ao3_metadata WHERE \(predicate)")
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    static func fetchAO3ExtractionDiagnostics(
        on conn: Connection,
        for calibreIDs: [Int]
    ) throws -> [Int: AO3ExtractionDiagnostic] {
        guard !calibreIDs.isEmpty else { return [:] }
        let sql = """
        SELECT calibre_id, status, reason, epub_path, epub_filename, spine_items_checked, attempted_at
        FROM ao3_extraction_diagnostics
        WHERE \(SQLIDList.clause(column: "calibre_id"))
        """
        var result: [Int: AO3ExtractionDiagnostic] = [:]
        for row in try conn.prepareRows(sql, [SQLIDList.binding(calibreIDs)]) {
            guard let id = row.int(at: 0),
                  let status = row[metaSafe: 1] as? String,
                  let reason = row[metaSafe: 2] as? String,
                  let attemptedAt = row[metaSafe: 6] as? String else { continue }
            result[id] = AO3ExtractionDiagnostic(
                calibreID: id,
                status: status,
                reason: reason,
                epubPath: row[metaSafe: 3] as? String,
                epubFilename: row[metaSafe: 4] as? String,
                spineItemsChecked: row.int(at: 5),
                attemptedAt: attemptedAt
            )
        }
        return result
    }

    static func pruneResolvedDiagnostics(on conn: Connection) throws {
        try conn.run("""
            DELETE FROM ao3_extraction_diagnostics
            WHERE calibre_id IN (SELECT calibre_id FROM ao3_metadata);
            """)
    }

    static func allAO3Diagnostics(on conn: Connection, failedOnly: Bool = false) throws -> [AO3ExtractionDiagnostic] {
        let condition = failedOnly ? "WHERE status = 'failed' OR reason LIKE '%error%'" : ""
        let sql = """
        SELECT calibre_id, status, reason, epub_path, epub_filename, spine_items_checked, attempted_at
        FROM ao3_extraction_diagnostics
        \(condition)
        ORDER BY calibre_id ASC
        """
        var result: [AO3ExtractionDiagnostic] = []
        for row in try conn.prepareRows(sql) {
            guard let id = row.int(at: 0),
                  let status = row[metaSafe: 1] as? String,
                  let reason = row[metaSafe: 2] as? String,
                  let attemptedAt = row[metaSafe: 6] as? String else { continue }
            result.append(AO3ExtractionDiagnostic(
                calibreID: id,
                status: status,
                reason: reason,
                epubPath: row[metaSafe: 3] as? String,
                epubFilename: row[metaSafe: 4] as? String,
                spineItemsChecked: row.int(at: 5),
                attemptedAt: attemptedAt
            ))
        }
        return result
    }

    static func fetchAO3Metadata(on conn: Connection, for calibreIDs: [Int]) throws -> [Int: AO3MetadataRecord] {
        guard !calibreIDs.isEmpty else { return [:] }
        let sql = """
        SELECT calibre_id, story_url, ao3_work_id, authors_json, kudos_count, word_count,
               chapter_current, chapter_total, is_complete, language, published_date, updated_date,
               fandoms_json, relationships_json, characters_json, additional_tags_json, category_json,
               ao3_collections_json, series_json, rating, warnings_json, extracted_at, is_restricted
        FROM ao3_metadata
        WHERE \(SQLIDList.clause(column: "calibre_id"))
        """
        let decoder = JSONDecoder()

        var result: [Int: AO3MetadataRecord] = [:]
        for row in try conn.prepareRows(sql, [SQLIDList.binding(calibreIDs)]) {
            guard let id = row.int(at: 0),
                  let extractedAt = row[metaSafe: 21] as? String else { continue }
            result[id] = AO3MetadataRecord(
                storyURL: row[metaSafe: 1] as? String,
                workID: row[metaSafe: 2] as? String,
                authors: AmbrosiaMetaDB.decodeJSON([AO3AuthorEntry].self, from: row.binding(at: 3), decoder: decoder) ?? [],
                kudosCount: row.int(at: 4),
                wordCount: row.int(at: 5),
                chapterCurrent: row.int(at: 6),
                chapterTotal: row.int(at: 7),
                isComplete: (row.int(at: 8) ?? 0) != 0,
                language: row[metaSafe: 9] as? String,
                publishedDate: row[metaSafe: 10] as? String,
                updatedDate: row[metaSafe: 11] as? String,
                fandoms: AmbrosiaMetaDB.decodeStrings(from: row.binding(at: 12), decoder: decoder),
                relationships: AmbrosiaMetaDB.decodeStrings(from: row.binding(at: 13), decoder: decoder),
                characters: AmbrosiaMetaDB.decodeStrings(from: row.binding(at: 14), decoder: decoder),
                additionalTags: AmbrosiaMetaDB.decodeStrings(from: row.binding(at: 15), decoder: decoder),
                categories: AmbrosiaMetaDB.decodeStrings(from: row.binding(at: 16), decoder: decoder),
                ao3Collections: AmbrosiaMetaDB.decodeStrings(from: row.binding(at: 17), decoder: decoder),
                series: AmbrosiaMetaDB.decodeJSON([AO3MetadataRecord.SeriesEntry].self, from: row.binding(at: 18), decoder: decoder) ?? [],
                rating: row[metaSafe: 19] as? String,
                warnings: AmbrosiaMetaDB.decodeStrings(from: row.binding(at: 20), decoder: decoder),
                extractedAt: extractedAt,
                isRestricted: row.int(at: 22).map { $0 != 0 }
            )
        }
        return result
    }

    static func ao3Ratings(on conn: Connection, for calibreIDs: [Int]) throws -> [Int: String] {
        guard !calibreIDs.isEmpty else { return [:] }
        let sql = """
        SELECT calibre_id, rating
        FROM ao3_metadata
        WHERE \(SQLIDList.clause(column: "calibre_id"))
          AND rating IS NOT NULL
        """
        var result: [Int: String] = [:]
        for row in try conn.prepareRows(sql, [SQLIDList.binding(calibreIDs)]) {
            if let id = row.int(at: 0), let rating = row[metaSafe: 1] as? String {
                result[id] = rating
            }
        }
        return result
    }

    // MARK: - Write SQL (Connection-level)

    static let upsertAO3MetadataSQL = """
        INSERT INTO ao3_metadata
        (calibre_id, story_url, ao3_work_id, authors_json, author_names_json, kudos_count, word_count,
         chapter_current, chapter_total, is_complete, language, published_date, updated_date,
         fandoms_json, relationships_json, characters_json, additional_tags_json, category_json,
         ao3_collections_json, series_json, rating, warnings_json, extracted_at, is_restricted)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(calibre_id) DO UPDATE SET
            story_url = excluded.story_url,
            ao3_work_id = excluded.ao3_work_id,
            authors_json = excluded.authors_json,
            author_names_json = excluded.author_names_json,
            kudos_count = excluded.kudos_count,
            word_count = excluded.word_count,
            chapter_current = excluded.chapter_current,
            chapter_total = excluded.chapter_total,
            is_complete = excluded.is_complete,
            language = excluded.language,
            published_date = excluded.published_date,
            updated_date = excluded.updated_date,
            fandoms_json = excluded.fandoms_json,
            relationships_json = excluded.relationships_json,
            characters_json = excluded.characters_json,
            additional_tags_json = excluded.additional_tags_json,
            category_json = excluded.category_json,
            ao3_collections_json = excluded.ao3_collections_json,
            series_json = excluded.series_json,
            rating = excluded.rating,
            warnings_json = excluded.warnings_json,
            extracted_at = excluded.extracted_at,
            is_restricted = excluded.is_restricted
        """

    static func writeAO3MetadataRow(
        on conn: Connection,
        metadata: AO3MetadataRecord,
        calibreID: Int,
        encoder: JSONEncoder = JSONEncoder(),
        insertStmt: Statement? = nil
    ) throws {
        func json(_ values: [String]) -> String {
            guard !values.isEmpty else { return "[]" }
            guard let data = try? encoder.encode(values) else { return "[]" }
            return String(data: data, encoding: .utf8) ?? "[]"
        }
        let seriesJSON: String
        if metadata.series.isEmpty {
            seriesJSON = "[]"
        } else {
            let seriesData = (try? encoder.encode(metadata.series)) ?? Data("[]".utf8)
            seriesJSON = String(data: seriesData, encoding: .utf8) ?? "[]"
        }
        let authorsJSON: String
        if metadata.authors.isEmpty {
            authorsJSON = "[]"
        } else {
            let authorsData = (try? encoder.encode(metadata.authors)) ?? Data("[]".utf8)
            authorsJSON = String(data: authorsData, encoding: .utf8) ?? "[]"
        }
        let authorNames = metadata.authors.map { $0.pseud ?? $0.username }
        let authorNamesJSON = json(authorNames)

        let bindings: [Binding?] = [
            calibreID,
            metadata.storyURL,
            metadata.workID,
            authorsJSON,
            authorNamesJSON,
            metadata.kudosCount,
            metadata.wordCount,
            metadata.chapterCurrent,
            metadata.chapterTotal,
            metadata.isComplete ? 1 : 0,
            metadata.language,
            metadata.publishedDate,
            metadata.updatedDate,
            json(metadata.fandoms),
            json(metadata.relationships),
            json(metadata.characters),
            json(metadata.additionalTags),
            json(metadata.categories),
            json(metadata.ao3Collections),
            seriesJSON,
            metadata.rating,
            json(metadata.warnings),
            metadata.extractedAt,
            metadata.isRestricted.map { $0 ? 1 : 0 }
        ]
        if let insertStmt {
            try insertStmt.run(bindings)
        } else {
            try conn.run(Self.upsertAO3MetadataSQL, bindings)
        }

        try conn.run("DELETE FROM series_cache WHERE calibre_id = ?", [calibreID])
        try conn.run("DELETE FROM ao3_extraction_diagnostics WHERE calibre_id = ?", [calibreID])
    }

    static func writeBookAuthors(
        on conn: Connection,
        authors: [AO3AuthorEntry],
        calibreID: Int,
        deleteStmt: Statement? = nil,
        insertStmt: Statement? = nil
    ) throws {
        if let deleteStmt {
            try deleteStmt.run([calibreID])
        } else {
            try conn.run("DELETE FROM book_authors WHERE calibre_id = ?", [calibreID])
        }
        if !authors.isEmpty {
            let stmt = try insertStmt ?? conn.prepare(
                """
                INSERT OR REPLACE INTO book_authors
                (calibre_id, name, source, sort_order)
                VALUES (?, ?, ?, ?)
                """
            )
            for (index, author) in authors.enumerated() {
                try stmt.run([calibreID, author.pseud ?? author.username, author.source.rawValue, index])
            }
        }
    }

    static func writeBookTags(
        on conn: Connection,
        metadata: AO3MetadataRecord,
        calibreID: Int,
        deleteStmt: Statement? = nil,
        insertStmt: Statement? = nil
    ) throws {
        if let deleteStmt {
            try deleteStmt.run([calibreID])
        } else {
            try conn.run("DELETE FROM book_tags WHERE calibre_id = ?", [calibreID])
        }
        let stmt = try insertStmt ?? conn.prepare(
            "INSERT OR REPLACE INTO book_tags (calibre_id, tag_name, tag_type) VALUES (?, ?, ?)"
        )
        func insertAll(_ names: [String], type: String) throws {
            for name in names where !name.isEmpty {
                try stmt.run([calibreID, name, type])
            }
        }
        try insertAll(metadata.fandoms, type: "fandom")
        try insertAll(metadata.relationships, type: "relationship")
        try insertAll(metadata.characters, type: "character")
        try insertAll(metadata.additionalTags, type: "freeform")
        try insertAll(metadata.categories, type: "category")
        try insertAll(metadata.warnings, type: "warning")
        if let rating = metadata.rating, !rating.isEmpty {
            try insertAll([rating], type: "rating")
        }
    }

    static func writeAO3Diagnostic(on conn: Connection, diagnostic: AO3ExtractionDiagnostic) throws {
        try conn.run(
            """
            INSERT OR REPLACE INTO ao3_extraction_diagnostics
            (calibre_id, status, reason, epub_path, epub_filename, spine_items_checked, attempted_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            [
                diagnostic.calibreID,
                diagnostic.status,
                diagnostic.reason,
                diagnostic.epubPath,
                diagnostic.epubFilename,
                diagnostic.spineItemsChecked,
                diagnostic.attemptedAt
            ]
        )
    }

    static func writeBookIndex(on conn: Connection, record: BookIndexRecord, calibreID: Int) throws {
        try conn.run(
            """
            INSERT OR REPLACE INTO book_index
            (calibre_id, title, description, word_count, pub_date, publisher, subject, indexed_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                calibreID,
                record.title,
                record.description,
                record.wordCount,
                record.pubDate,
                record.publisher,
                record.subject,
                record.indexedAt
            ]
        )
    }
}

extension AmbrosiaMetaDB {
    nonisolated var ao3MetadataStore: AO3MetadataStore { AO3MetadataStore(metaDB: self) }
}
