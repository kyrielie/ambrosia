// swiftlint:disable file_length
import CryptoKit
import Foundation
import SQLite

extension AmbrosiaMetaDB {
    func existingAO3MetadataIDs() throws -> Set<Int> {
        let rows = try prepare("SELECT calibre_id FROM ao3_metadata")
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    /// §7.3 (Phase 6): mirrors existingAO3MetadataIDs()'s own shape. Required
    /// as a third exclusion set in startAO3Extraction's `missing` computation
    /// — without it, every non-AO3 book (which writes to book_index but
    /// neither ao3_metadata nor ao3_extraction_diagnostics) gets fully
    /// re-parsed on every library open, forever.
    func existingBookIndexIDs() throws -> Set<Int> {
        let rows = try prepare("SELECT calibre_id FROM book_index")
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    func attemptedAO3ExtractionIDs() throws -> Set<Int> {
        let rows = try prepare("SELECT calibre_id FROM ao3_extraction_diagnostics")
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    /// §4.3 (Phase 3): the book_authors/Calibre-fallback partition's
    /// "covered" side -- every calibre_id with at least one `book_authors`
    /// row. `CalibreLibrary.authorMatchIDs` subtracts this from its
    /// Calibre-side positive matches, so a book with a `book_authors` row
    /// (whose AO3-sourced author name may differ from Calibre's own author
    /// field) is never double-counted via that Calibre field. Mirrors
    /// `existingAO3MetadataIDs()`/`existingBookIndexIDs()`'s own shape.
    func existingBookAuthorsIDs() throws -> Set<Int> {
        let rows = try prepare("SELECT DISTINCT calibre_id FROM book_authors")
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    /// §4.3 (Phase 3): positive-match calibre_ids for an authorName rule
    /// against `book_authors`. Always the *positive* matcher regardless of
    /// the rule's op sign -- `.notContains`/`.notEquals` use the identical
    /// matcher to `.contains`/`.equals`. The caller
    /// (`CalibreLibrary.authorMatchIDs`) applies negation via `.subtracting`
    /// against the full library, the same way `matchingIDsForGroup` already
    /// does for collection/status membership maps -- correct only because
    /// `book_authors` and the Calibre-side fallback query partition the
    /// full calibre_id space cleanly; see the plan's §4.3 for why that's a
    /// named precondition here, not an incidental property.
    func bookAuthorMatchIDs(nameFragment: String, op: FilterOperator) throws -> Set<Int> {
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
            // Not offered for authorName (see FilterRule.availableOperators); no valid SQL shape.
            return []
        }
        let rows = try prepare("SELECT DISTINCT calibre_id FROM book_authors WHERE \(matcher)", [arg])
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    /// Phase 4 (§5.4): the book_tags/Calibre-fallback partition's "covered"
    /// side -- every calibre_id with at least one `book_tags` row. Mirrors
    /// `existingBookAuthorsIDs()`'s own role for authorName.
    func calibreIDsWithBookTags() throws -> Set<Int> {
        let rows = try prepare("SELECT DISTINCT calibre_id FROM book_tags")
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    /// Phase 4 (§5.4): positive-match calibre_ids for a tag/rating/warning/
    /// category rule against `book_tags`, already normalized to its
    /// positive-match form by the caller (mirrors `bookAuthorMatchIDs`).
    /// `terms` is the already-expanded synonym list for `.tag` rules (so
    /// `TagExpansionResolver` keeps working here, same as it does for the
    /// Calibre-side fallback); for rating/warning/category it's always a
    /// single-element list. `tagType` restricts to one column ("rating"/
    /// "warning"/"category"), or nil to match any type (`.tag`'s "any of
    /// this book's tags" scope).
    /// `coverage`, when non-nil, is a caller-supplied
    /// `calibreIDsWithBookTags()` result. The rating range ops need it, and
    /// without this parameter each such rule re-ran the full
    /// `SELECT DISTINCT calibre_id FROM book_tags` scan.
    /// `restrictedTo`, when non-nil, limits the plain string-match query to
    /// those calibre_ids (one `json_each` binding, see `SQLIDList`). It is a
    /// hint for the contains/startsWith scans only: on synthetic data a
    /// restricted `LIKE '%x%'` over a small id list was far faster than the
    /// unrestricted scan, while a restricted `=` was slower than its index
    /// seek (the caller, `TagRuleStrategy`, never asks for that). The rating
    /// range ops ignore it, so callers must still intersect the result.
    func bookTagMatchIDs(op: FilterOperator, terms: [String], tagType: String?,
                         coverage: Set<Int>? = nil,
                         restrictedTo: [Int]? = nil) throws -> Set<Int> {
        guard !terms.isEmpty else { return [] }

        // ratingAtMost/ratingAtLeast compare against AO3Rating's ordinal
        // hierarchy rather than a simple string match -- mirrors
        // FilterBuilder's own ao3TagFragment logic, just queried directly
        // against this table instead of built as a Calibre SQL fragment.
        if op == .ratingAtMost || op == .ratingAtLeast {
            guard let rating = AO3Rating(rawValue: terms[0]) else {
                return try bookTagMatchIDs(op: .equals, terms: terms, tagType: tagType)
            }
            if op == .ratingAtMost {
                let higher = rating.higherRatings
                if higher.isEmpty { return try coverage ?? calibreIDsWithBookTags() }
                let higherMatches = try bookTagMatchIDs(op: .equals, terms: higher.map(\.rawValue), tagType: tagType)
                return try (coverage ?? calibreIDsWithBookTags()).subtracting(higherMatches)
            } else {
                guard let myLevel = rating.level else {
                    return try bookTagMatchIDs(op: .equals, terms: terms, tagType: tagType)
                }
                let qualified = AO3Rating.allCases.filter { ($0.level ?? 0) >= myLevel }
                if qualified.isEmpty { return [] }
                return try bookTagMatchIDs(op: .equals, terms: qualified.map(\.rawValue), tagType: tagType)
            }
        }

        if case .equals = op, terms.count > 1 {
            return try bookTagMatchIDsBatch(op: op, terms: terms, tagType: tagType, restrictedTo: restrictedTo)
        }
        if case .notEquals = op, terms.count > 1 {
            return try bookTagMatchIDsBatch(op: op, terms: terms, tagType: tagType, restrictedTo: restrictedTo)
        }

        let chunkSize = 400
        if terms.count <= chunkSize {
            return try bookTagMatchIDsBatch(op: op, terms: terms, tagType: tagType, restrictedTo: restrictedTo)
        }
        var combined = Set<Int>()
        for start in stride(from: 0, to: terms.count, by: chunkSize) {
            let chunk = Array(terms[start..<min(start + chunkSize, terms.count)])
            let batchIDs = try bookTagMatchIDsBatch(op: op, terms: chunk, tagType: tagType, restrictedTo: restrictedTo)
            combined.formUnion(batchIDs)
        }
        return combined
    }

    private func bookTagMatchIDsBatch(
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
        let rows = try prepare(sql, allArgs)
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    func ao3CompletionStatusIDs(_ status: AO3CompletionStatus) throws -> Set<Int> {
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
        let rows = try prepare("SELECT calibre_id FROM ao3_metadata WHERE \(predicate)")
        return Set(rows.compactMap { $0.int(at: 0) })
    }

    func ao3ExtractionDiagnostics(for calibreIDs: [Int]) throws -> [Int: AO3ExtractionDiagnostic] {
        guard !calibreIDs.isEmpty else { return [:] }
        let missing = calibreIDs.filter { ao3DiagnosticsCache[$0] == nil }
        if !missing.isEmpty {
            let fetched = try fetchAO3ExtractionDiagnostics(for: missing)
            for (id, diagnostic) in fetched { ao3DiagnosticsCache.set(diagnostic, for: id) }
        }
        var result: [Int: AO3ExtractionDiagnostic] = [:]
        for id in calibreIDs {
            if let cached = ao3DiagnosticsCache[id] { result[id] = cached }
        }
        return result
    }

    func fetchAO3ExtractionDiagnostics(for calibreIDs: [Int]) throws -> [Int: AO3ExtractionDiagnostic] {
        guard !calibreIDs.isEmpty else { return [:] }
        let sql = """
        SELECT calibre_id, status, reason, epub_path, epub_filename, spine_items_checked, attempted_at
        FROM ao3_extraction_diagnostics
        WHERE \(SQLIDList.clause(column: "calibre_id"))
        """
        var result: [Int: AO3ExtractionDiagnostic] = [:]
        for row in try prepare(sql, [SQLIDList.binding(calibreIDs)]) {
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

    /// Prunes extraction diagnostics for books that have now succeeded extraction (present in `ao3_metadata`).
    func pruneResolvedDiagnostics() throws {
        try run("""
            DELETE FROM ao3_extraction_diagnostics
            WHERE calibre_id IN (SELECT calibre_id FROM ao3_metadata);
            """)
        ao3DiagnosticsCache.removeAll()
    }

    /// Fetches all stored extraction diagnostics, optionally filtering to failures only.
    func allAO3Diagnostics(failedOnly: Bool = false) throws -> [AO3ExtractionDiagnostic] {
        let condition = failedOnly ? "WHERE status = 'failed' OR reason LIKE '%error%'" : ""
        let sql = """
        SELECT calibre_id, status, reason, epub_path, epub_filename, spine_items_checked, attempted_at
        FROM ao3_extraction_diagnostics
        \(condition)
        ORDER BY calibre_id ASC
        """
        var result: [AO3ExtractionDiagnostic] = []
        for row in try prepare(sql) {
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

    func ao3Metadata(for calibreIDs: [Int]) throws -> [Int: AO3MetadataRecord] {
        guard !calibreIDs.isEmpty else { return [:] }
        let missing = calibreIDs.filter { ao3MetadataCache[$0] == nil }
        if !missing.isEmpty {
            let fetched = try fetchAO3Metadata(for: missing)
            for (id, record) in fetched { ao3MetadataCache.set(record, for: id) }
        }
        var result: [Int: AO3MetadataRecord] = [:]
        for id in calibreIDs {
            if let cached = ao3MetadataCache[id] { result[id] = cached }
        }
        return result
    }

    func fetchAO3Metadata(for calibreIDs: [Int]) throws -> [Int: AO3MetadataRecord] {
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
        func decodeStrings(_ value: Binding?) -> [String] {
            guard let string = value as? String, let data = string.data(using: .utf8) else { return [] }
            return (try? decoder.decode([String].self, from: data)) ?? []
        }
        func decodeSeries(_ value: Binding?) -> [AO3MetadataRecord.SeriesEntry] {
            guard let string = value as? String, let data = string.data(using: .utf8) else { return [] }
            return (try? decoder.decode([AO3MetadataRecord.SeriesEntry].self, from: data)) ?? []
        }
        func decodeAuthors(_ value: Binding?) -> [AO3AuthorEntry] {
            guard let string = value as? String, let data = string.data(using: .utf8) else { return [] }
            return (try? decoder.decode([AO3AuthorEntry].self, from: data)) ?? []
        }

        var result: [Int: AO3MetadataRecord] = [:]
        for row in try prepare(sql, [SQLIDList.binding(calibreIDs)]) {
            guard let id = row.int(at: 0),
                  let extractedAt = row[metaSafe: 21] as? String else { continue }
            result[id] = AO3MetadataRecord(
                storyURL: row[metaSafe: 1] as? String,
                workID: row[metaSafe: 2] as? String,
                authors: decodeAuthors(row.binding(at: 3)),
                kudosCount: row.int(at: 4),
                wordCount: row.int(at: 5),
                chapterCurrent: row.int(at: 6),
                chapterTotal: row.int(at: 7),
                isComplete: (row.int(at: 8) ?? 0) != 0,
                language: row[metaSafe: 9] as? String,
                publishedDate: row[metaSafe: 10] as? String,
                updatedDate: row[metaSafe: 11] as? String,
                fandoms: decodeStrings(row.binding(at: 12)),
                relationships: decodeStrings(row.binding(at: 13)),
                characters: decodeStrings(row.binding(at: 14)),
                additionalTags: decodeStrings(row.binding(at: 15)),
                categories: decodeStrings(row.binding(at: 16)),
                ao3Collections: decodeStrings(row.binding(at: 17)),
                series: decodeSeries(row.binding(at: 18)),
                rating: row[metaSafe: 19] as? String,
                warnings: decodeStrings(row.binding(at: 20)),
                extractedAt: extractedAt,
                isRestricted: row.int(at: 22).map { $0 != 0 }
            )
        }
        return result
    }

    /// Lightweight rating-only lookup for callers (such as widget rating-ceiling
    /// filtering) that do not need full AO3 JSON column decoding.
    func ao3Ratings(for calibreIDs: [Int]) throws -> [Int: String] {
        guard !calibreIDs.isEmpty else { return [:] }
        let sql = """
        SELECT calibre_id, rating
        FROM ao3_metadata
        WHERE \(SQLIDList.clause(column: "calibre_id"))
          AND rating IS NOT NULL
        """
        var result: [Int: String] = [:]
        for row in try prepare(sql, [SQLIDList.binding(calibreIDs)]) {
            if let id = row.int(at: 0), let rating = row[metaSafe: 1] as? String {
                result[id] = rating
            }
        }
        return result
    }

    func insert(_ metadata: AO3MetadataRecord, calibreID: Int) throws {
        try transaction {
            try writeAO3Metadata(metadata, calibreID: calibreID)
            try writeBookAuthors(metadata.authors, calibreID: calibreID)
            try writeBookTags(metadata, calibreID: calibreID)
        }
        invalidateAO3MetadataCaches(for: calibreID)
        bumpVisibilityInputsRevision()
    }

    /// Writes one book's `ao3_metadata` row and its `series_cache` rows
    /// without opening its own transaction. `insert(_:calibreID:)` wraps this
    /// in a transaction for standalone callers; `insertBatch` calls it
    /// directly inside its own single transaction. Previously
    /// `insert(_:calibreID:)` always opened `transaction { }` itself, so
    /// `insertBatch` was nesting one transaction per row inside its outer
    /// transaction — if any row in a batch failed, the whole nested/outer
    /// transaction could roll back and, combined with `flushBatch`'s `try?`
    /// on the call site, silently drop that batch's results with no retry.
    func writeAO3Metadata(
        _ metadata: AO3MetadataRecord,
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
            try run(
                """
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
                """,
                bindings
            )
        }

        try run("DELETE FROM series_cache WHERE calibre_id = ?", [calibreID])
        try run("DELETE FROM ao3_extraction_diagnostics WHERE calibre_id = ?", [calibreID])
        ao3DiagnosticsCache.removeValue(forKey: calibreID)
        try invalidateSeriesSeedMarker()
        for entry in metadata.series where !entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let seriesID = try resolveSeriesID(name: entry.name, ao3ID: entry.ao3ID, calibreSeriesID: nil)
            try run(
                """
                INSERT OR REPLACE INTO series_cache
                (calibre_id, series_id, series_index, is_anthology)
                VALUES (?, ?, ?, 0)
                """,
                [calibreID, seriesID, entry.index]
            )
        }
    }

    /// §4.2 (Phase 3): writes one book's `book_authors` rows, replacing any
    /// existing set for that calibre_id -- called inside `insertBatch`'s
    /// transaction alongside `writeAO3Metadata`, so a partial-batch failure
    /// can't leave `ao3_metadata` and `book_authors` out of sync for the same
    /// book. `name` is `pseud ?? username` -- the same display-name
    /// derivation `author_names_json` above already uses; reused verbatim
    /// rather than re-derived, per the plan's explicit decision (§4.1).
    func writeBookAuthors(
        _ authors: [AO3AuthorEntry],
        calibreID: Int,
        deleteStmt: Statement? = nil,
        insertStmt: Statement? = nil
    ) throws {
        if let deleteStmt {
            try deleteStmt.run([calibreID])
        } else {
            try run("DELETE FROM book_authors WHERE calibre_id = ?", [calibreID])
        }
        if !authors.isEmpty {
            let stmt = try insertStmt ?? db.prepare(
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
        bumpVisibilityInputsRevision(persist: insertStmt == nil)
    }

    /// Phase 4 (§5.3): (calibre_id, tag_name, tag_type) rows for one book,
    /// sourced directly from `AO3MetadataRecord`'s already-typed fields (no
    /// string-matching heuristic at insert time, unlike today's row-render
    /// classification via `AO3TagKind.classify()`). `rating` is a scalar
    /// field on the record rather than an array, so it gets at most one row.
    func writeBookTags(
        _ metadata: AO3MetadataRecord,
        calibreID: Int,
        deleteStmt: Statement? = nil,
        insertStmt: Statement? = nil
    ) throws {
        if let deleteStmt {
            try deleteStmt.run([calibreID])
        } else {
            try run("DELETE FROM book_tags WHERE calibre_id = ?", [calibreID])
        }
        let stmt = try insertStmt ?? db.prepare(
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
        bookTagsRevision &+= 1
        bumpVisibilityInputsRevision(persist: insertStmt == nil)
    }

    func invalidateAO3MetadataCaches(for calibreID: Int) {
        ao3MetadataCache.removeValue(forKey: calibreID)
        // series_cache rows for this calibreID were replaced wholesale above
        // (by-key and singleton-warning entries derived from them may now be
        // stale for series this book participates in), so drop all series
        // caches rather than try to reconstruct exactly which keys changed.
        seriesEntriesCache.removeValue(forKey: calibreID)
        seriesEntriesByKeyCache.removeAll()
        singletonWarningsCache.removeAll()
    }

    func insert(_ diagnostic: AO3ExtractionDiagnostic) throws {
        try writeAO3Diagnostic(diagnostic)
        ao3DiagnosticsCache.removeValue(forKey: diagnostic.calibreID)
    }

    /// Writes one `ao3_extraction_diagnostics` row without opening its own
    /// transaction — see `writeAO3Metadata` for why this matters inside
    /// `insertBatch`.
    func writeAO3Diagnostic(_ diagnostic: AO3ExtractionDiagnostic) throws {
        try run(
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

    /// Writes one `book_index` row without opening its own transaction — same
    /// reason as `writeAO3Metadata`/`writeAO3Diagnostic`: `insertBatch` calls
    /// this directly inside its own single transaction (§7.3).
    func writeBookIndex(_ record: BookIndexRecord, calibreID: Int) throws {
        try run(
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

    func invalidateBookIndexCaches(for calibreID: Int) {
        _ = calibreID
    }

    /// Flush a batch of extraction results in a single transaction.
    ///
    /// Called from the AO3 extraction loop every N books. Grouping writes into one
    /// transaction means the actor is only acquired once per batch rather than once
    /// per book, so read queries (e.g. collection membership for filter results) can
    /// cut in between batches instead of waiting for thousands of individual inserts.
    ///
    /// Uses the non-transactional `writeAO3Metadata`/`writeAO3Diagnostic` helpers
    /// rather than `insert(_:calibreID:)`/`insert(_:)` — those each open their own
    /// `transaction { }`, which used to nest a transaction per row inside this
    /// function's outer transaction.
    func insertBatch(_ records: [(AO3MetadataRecord, Int)],
                     diagnostics: [AO3ExtractionDiagnostic],
                     indexed: [(BookIndexRecord, Int)] = []) throws {
        try transaction {
            let encoder = JSONEncoder()
            let ao3InsertStmt = try db.prepare(
                """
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
            )
            let authorDeleteStmt = try db.prepare("DELETE FROM book_authors WHERE calibre_id = ?")
            let authorInsertStmt = try db.prepare(
                """
                INSERT OR REPLACE INTO book_authors
                (calibre_id, name, source, sort_order)
                VALUES (?, ?, ?, ?)
                """
            )
            let tagDeleteStmt = try db.prepare("DELETE FROM book_tags WHERE calibre_id = ?")
            let tagInsertStmt = try db.prepare(
                "INSERT OR REPLACE INTO book_tags (calibre_id, tag_name, tag_type) VALUES (?, ?, ?)"
            )
            for (metadata, calibreID) in records {
                try writeAO3Metadata(metadata, calibreID: calibreID, encoder: encoder, insertStmt: ao3InsertStmt)
                try writeBookAuthors(
                    metadata.authors,
                    calibreID: calibreID,
                    deleteStmt: authorDeleteStmt,
                    insertStmt: authorInsertStmt
                )
                try writeBookTags(
                    metadata,
                    calibreID: calibreID,
                    deleteStmt: tagDeleteStmt,
                    insertStmt: tagInsertStmt
                )
            }
            for diagnostic in diagnostics {
                try writeAO3Diagnostic(diagnostic)
            }
            for (record, calibreID) in indexed {
                try writeBookIndex(record, calibreID: calibreID)
            }
        }
        if !records.isEmpty {
            for (_, calibreID) in records {
                ao3MetadataCache.removeValue(forKey: calibreID)
                seriesEntriesCache.removeValue(forKey: calibreID)
            }
            seriesEntriesByKeyCache.removeAll()
            singletonWarningsCache.removeAll()
            persistVisibilityInputsRevision()
        }
        for diagnostic in diagnostics {
            ao3DiagnosticsCache.removeValue(forKey: diagnostic.calibreID)
        }
        for (_, calibreID) in indexed {
            invalidateBookIndexCaches(for: calibreID)
        }
    }

    func clearAO3Metadata() throws {
        try transaction {
            try run("DELETE FROM ao3_metadata")
            try run("DELETE FROM ao3_extraction_diagnostics")
            try run("DELETE FROM series_cache")
            try run("DELETE FROM book_authors")
            try run("DELETE FROM book_tags")
            try run("DELETE FROM tag_canonical_map")
            try invalidateSeriesSeedMarker()
            try removeLibraryState(LibraryStateKey.extractionScanFingerprint)
            try removeLibraryState(LibraryStateKey.tagCanonicalSeedIdentity)
        }
        bookTagsRevision &+= 1
        bumpVisibilityInputsRevision()
        lastSyncedTagCanonicalRevision = -1
        ao3MetadataCache.removeAll()
        ao3DiagnosticsCache.removeAll()
        seriesEntriesCache.removeAll()
        seriesEntriesByKeyCache.removeAll()
        singletonWarningsCache.removeAll()
        listedNameIndices.removeAll()
        listedRoleCoverageCache.removeAll()
        rawRelationshipCountsCache = nil
        variantRelationshipCountsCache = nil
    }
    // MARK: - Bulk AO3 metadata reads
    //
    // These three methods are the sole owners of cross-database AO3 metadata
    // reads (Invariant 10). `CalibreLibrary` previously opened its own
    // read-only `Connection` to this same file to serve these queries; that
    // connection has been removed. `LibrarySession` calls these on the actor
    // and pushes the results into `CalibreLibrary`'s in-memory caches via
    // `updateAO3MetaCaches`.

    struct AO3MetaCacheSnapshot: Sendable {
        let wordCounts: [Int: Int]
        let kudos: [Int: Int]
        let dates: [Int: (published: String?, updated: String?)]
        let crossoverIDs: Set<Int>
        let workIDs: [Int: String]
    }

    /// Loads all five AO3 bulk caches in a single streaming pass over `book_index`
    /// and `ao3_metadata` instead of five separate full-table scans.
    func allAO3MetaCacheSnapshot() -> AO3MetaCacheSnapshot {
        var wordCounts: [Int: Int] = [:]
        var kudos: [Int: Int] = [:]
        var dates: [Int: (published: String?, updated: String?)] = [:]
        var crossoverIDs: Set<Int> = []
        var workIDs: [Int: String] = [:]

        let indexSQL = "SELECT calibre_id, word_count FROM book_index WHERE word_count IS NOT NULL AND word_count > 0"
        if let stmt = try? readDB.prepare(indexSQL) {
            defer { stmt.reset() }
            while let row = try? stmt.failableNext() {
                if let id64 = row[0] as? Int64, let wc64 = row[1] as? Int64 {
                    wordCounts[Int(id64)] = Int(wc64)
                }
            }
        }

        let ao3SQL = """
            SELECT calibre_id, word_count, kudos_count, published_date, updated_date, ao3_work_id,
                   CASE WHEN json_valid(fandoms_json) AND json_array_length(fandoms_json) > 1 THEN 1 ELSE 0 END
            FROM ao3_metadata
            """
        if let stmt = try? readDB.prepare(ao3SQL) {
            defer { stmt.reset() }
            while let row = try? stmt.failableNext() {
                guard let id64 = row[0] as? Int64 else { continue }
                let cid = Int(id64)
                if let wc64 = row[1] as? Int64 {
                    wordCounts[cid] = Int(wc64)
                }
                if let kc64 = row[2] as? Int64 {
                    kudos[cid] = Int(kc64)
                }
                dates[cid] = (row[3] as? String, row[4] as? String)
                if let workID = row[5] as? String, !workID.isEmpty {
                    workIDs[cid] = workID
                }
                if let isCrossover = row[6] as? Int64, isCrossover != 0 {
                    crossoverIDs.insert(cid)
                }
            }
        }

        return AO3MetaCacheSnapshot(
            wordCounts: wordCounts,
            kudos: kudos,
            dates: dates,
            crossoverIDs: crossoverIDs,
            workIDs: workIDs
        )
    }

    func allAO3WordCounts() -> [Int: Int] {
        var result: [Int: Int] = [:]
        // Base: non-AO3 EPUB word counts from book_index
        let indexSQL = "SELECT calibre_id, word_count FROM book_index WHERE word_count IS NOT NULL AND word_count > 0"
        if let indexRows = try? readDB.prepare(indexSQL) {
            for row in indexRows {
                if let idBind = row[0] as? Int64, let wc = row[1] as? Int64 {
                    result[Int(idBind)] = Int(wc)
                }
            }
        }
        // Overlay: AO3 stated word counts take precedence
        let ao3SQL = "SELECT calibre_id, word_count FROM ao3_metadata WHERE word_count IS NOT NULL"
        if let ao3Rows = try? readDB.prepare(ao3SQL) {
            for row in ao3Rows {
                if let idBind = row[0] as? Int64, let wc = row[1] as? Int64 {
                    result[Int(idBind)] = Int(wc)
                }
            }
        }
        return result
    }

    /// §2.2a: mirrors allAO3WordCounts() exactly, for the kudos fallback cache.
    func allAO3Kudos() -> [Int: Int] {
        let sql = "SELECT calibre_id, kudos_count FROM ao3_metadata WHERE kudos_count IS NOT NULL"
        guard let rows = try? readDB.prepare(sql).map({ $0 }) else { return [:] }
        var result: [Int: Int] = [:]
        for row in rows {
            if let idBind = row[0] as? Int64, let kc = row[1] as? Int64 {
                result[Int(idBind)] = Int(kc)
            }
        }
        return result
    }

    func allAO3Dates() -> [Int: (published: String?, updated: String?)] {
        let sql = "SELECT calibre_id, published_date, updated_date FROM ao3_metadata"
        guard let rows = try? readDB.prepare(sql).map({ $0 }) else { return [:] }
        var result: [Int: (published: String?, updated: String?)] = [:]
        for row in rows {
            guard let id = (row[0] as? Int64).map(Int.init) else { continue }
            result[id] = (row[1] as? String, row[2] as? String)
        }
        return result
    }

    /// Bulk-fetches every calibre_id -> ao3_work_id mapping with a non-null,
    /// non-empty work id. Used by `DuplicateBookDetector` to find calibre
    /// rows that share the same AO3 work (see `LibrarySession.refreshAO3MetaCaches()`).
    func allAO3WorkIDs() -> [Int: String] {
        let sql = """
        SELECT calibre_id, ao3_work_id
        FROM ao3_metadata
        WHERE ao3_work_id IS NOT NULL AND ao3_work_id != ''
        """
        guard let rows = try? readDB.prepare(sql).map({ $0 }) else { return [:] }
        var result: [Int: String] = [:]
        for row in rows {
            guard let id = (row[0] as? Int64).map(Int.init), let workID = row[1] as? String else { continue }
            result[id] = workID
        }
        return result
    }

    struct VisibilityAO3MetadataRow: Sendable {
        let calibreID: Int
        let workID: String?
        let authors: [AO3AuthorEntry]
        let fandoms: [String]
        let relationships: [String]
        let characters: [String]
        let additionalTags: [String]
        let categories: [String]
        let rating: String?
        let warnings: [String]
    }

    /// Cache-free bulk projection of visibility-relevant AO3 metadata and series names.
    /// Bypasses LRU caches and `SQLIDList` chunking so whole-library visibility scans
    /// never thrash active-page caches.
    func allVisibilityMetadata() -> (ao3ByID: [Int: VisibilityAO3MetadataRow], seriesByID: [Int: [String]]) {
        var ao3ByID: [Int: VisibilityAO3MetadataRow] = [:]
        let ao3SQL = """
            SELECT calibre_id, ao3_work_id, authors_json, fandoms_json, relationships_json,
                   characters_json, additional_tags_json, category_json, rating, warnings_json
            FROM ao3_metadata
            """
        let decoder = JSONDecoder()
        func decodeStrings(_ raw: Binding?) -> [String] {
            guard let text = raw as? String, text.count > 2 else { return [] }
            return (try? decoder.decode([String].self, from: Data(text.utf8))) ?? []
        }
        func decodeAuthors(_ raw: Binding?) -> [AO3AuthorEntry] {
            guard let text = raw as? String, text.count > 2 else { return [] }
            return (try? decoder.decode([AO3AuthorEntry].self, from: Data(text.utf8))) ?? []
        }
        if let stmt = try? readDB.prepare(ao3SQL) {
            defer { stmt.reset() }
            while let row = try? stmt.failableNext() {
                guard let id64 = row[0] as? Int64 else { continue }
                let cid = Int(id64)
                let workID = row[1] as? String
                ao3ByID[cid] = VisibilityAO3MetadataRow(
                    calibreID: cid,
                    workID: workID,
                    authors: decodeAuthors(row[2]),
                    fandoms: decodeStrings(row[3]),
                    relationships: decodeStrings(row[4]),
                    characters: decodeStrings(row[5]),
                    additionalTags: decodeStrings(row[6]),
                    categories: decodeStrings(row[7]),
                    rating: row[8] as? String,
                    warnings: decodeStrings(row[9])
                )
            }
        }

        var seriesByID: [Int: [String]] = [:]
        let seriesSQL = "SELECT m.calibre_id, s.name FROM series_cache m JOIN series s ON s.series_id = m.series_id"
        if let sStmt = try? readDB.prepare(seriesSQL) {
            defer { sStmt.reset() }
            while let row = try? sStmt.failableNext() {
                guard let id64 = row[0] as? Int64, let name = row[1] as? String else { continue }
                seriesByID[Int(id64), default: []].append(name)
            }
        }
        return (ao3ByID, seriesByID)
    }

    /// Returns freeform tags with distinct work counts restricted to `allowedBookIDs`.
    func freeformTagCounts(
        allowedBookIDs: Set<Int>,
        minWorkCount: Int? = nil,
        maxWorkCount: Int? = nil,
        orderByRandom: Bool = false,
        limit: Int = 200
    ) throws -> [(tag: String, count: Int)] {
        guard !allowedBookIDs.isEmpty, limit > 0 else { return [] }
        var havingClauses: [String] = []
        var bindings: [Binding?] = [SQLIDList.binding(Array(allowedBookIDs))]
        if let minWorkCount {
            havingClauses.append("COUNT(DISTINCT calibre_id) >= ?")
            bindings.append(minWorkCount)
        }
        if let maxWorkCount {
            havingClauses.append("COUNT(DISTINCT calibre_id) <= ?")
            bindings.append(maxWorkCount)
        }
        let havingSQL = havingClauses.isEmpty ? "" : "HAVING " + havingClauses.joined(separator: " AND ")
        let orderSQL = orderByRandom ? "ORDER BY RANDOM()" : "ORDER BY work_count DESC, tag_name ASC"
        bindings.append(limit)
        let sql = """
        SELECT tag_name, COUNT(DISTINCT calibre_id) AS work_count
        FROM book_tags
        WHERE tag_type = 'freeform'
          AND \(SQLIDList.clause(column: "calibre_id"))
        GROUP BY tag_name
        \(havingSQL)
        \(orderSQL)
        LIMIT ?
        """
        let rows = try prepare(sql, bindings)
        var results: [(tag: String, count: Int)] = []
        for row in rows {
            guard let tag = row[metaSafe: 0] as? String,
                  !tag.isEmpty,
                  let count = row.int(at: 1),
                  count > 0 else { continue }
            results.append((tag: tag, count: count))
        }
        return results
    }
}

// MARK: - Remote AO3 Status & Nectar Metadata-Only Import

struct AO3RemoteStatus: Sendable, Equatable {
    let chapterCurrent: Int?
    let chapterTotal: Int?
    let wordCount: Int?
    let isComplete: Bool?
    let updatedDate: String?
    let checkedAt: Date
    let source: String
}

struct OutdatedEPUBRecord: Identifiable, Sendable, Equatable {
    var id: Int { calibreID }
    let calibreID: Int
    let ao3WorkID: String?
    let storyURL: String?
    let localChapterCurrent: Int?
    let localChapterTotal: Int?
    let localWordCount: Int?
    let localIsComplete: Bool
    let localUpdatedDate: String?
    let remoteChapterCurrent: Int?
    let remoteChapterTotal: Int?
    let remoteWordCount: Int?
    let remoteIsComplete: Bool?
    let remoteUpdatedDate: String?
    let remoteCheckedAt: Date?
    let remoteSource: String?

    var canonicalAO3URL: String? {
        if let storyURL, !storyURL.isEmpty { return storyURL }
        if let ao3WorkID, !ao3WorkID.isEmpty { return "https://archiveofourown.org/works/\(ao3WorkID)" }
        return nil
    }
}

struct NectarMetadataImportResult: Sendable, Equatable {
    let updatedBooksCount: Int
    let backfilledFieldsCount: Int
    let outdatedEPUBsDetectedCount: Int
    let skippedCount: Int
}

extension AmbrosiaMetaDB {

    struct AO3ComparisonSnapshot: Sendable, Equatable {
        let chapterCurrent: Int?
        let wordCount: Int?
        let isComplete: Bool?
        let updatedDate: String?
    }

    /// Pure comparison helper determining whether a local EPUB baseline is behind a remote AO3 snapshot.
    nonisolated static func isOutdatedAgainstRemote(
        local: AO3ComparisonSnapshot,
        remote: AO3ComparisonSnapshot
    ) -> Bool {
        if let remoteCh = remote.chapterCurrent, let localCh = local.chapterCurrent, remoteCh > localCh {
            return true
        }
        if let remoteWords = remote.wordCount, let localWords = local.wordCount, localWords > 0, remoteWords > localWords {
            return true
        }
        if remote.isComplete == true && local.isComplete != true {
            return true
        }
        if local.chapterCurrent == nil && local.wordCount == nil,
           let remoteDate = remote.updatedDate, !remoteDate.isEmpty,
           let localDate = local.updatedDate, !localDate.isEmpty,
           remoteDate > localDate {
            return true
        }
        return false
    }

    /// Fetches all books whose recorded remote AO3 status is ahead of their local EPUB baseline.
    func fetchOutdatedEPUBs() throws -> [OutdatedEPUBRecord] {
        let rows = try prepare(
            """
            SELECT calibre_id, ao3_work_id, story_url,
                   chapter_current, chapter_total, word_count, is_complete, updated_date,
                   remote_chapter_current, remote_chapter_total, remote_word_count,
                   remote_is_complete, remote_updated_date, remote_checked_at, remote_source
            FROM ao3_metadata
            WHERE remote_checked_at IS NOT NULL
            ORDER BY calibre_id ASC
            """
        )
        var results: [OutdatedEPUBRecord] = []
        for row in rows {
            guard let calibreID = row.int(at: 0) else { continue }
            let localCh = row.int(at: 3)
            let localTotal = row.int(at: 4)
            let localWords = row.int(at: 5)
            let localComplete = (row.int(at: 6) ?? 0) != 0
            let localUpdated = row[metaSafe: 7] as? String
            let remoteCh = row.int(at: 8)
            let remoteTotal = row.int(at: 9)
            let remoteWords = row.int(at: 10)
            let remoteComplete = row.int(at: 11).map { $0 != 0 }
            let remoteUpdated = row[metaSafe: 12] as? String
            let remoteChecked = (row[metaSafe: 13] as? Double).map { Date(timeIntervalSince1970: $0) }
            let remoteSource = row[metaSafe: 14] as? String

            guard Self.isOutdatedAgainstRemote(
                local: AO3ComparisonSnapshot(
                    chapterCurrent: localCh,
                    wordCount: localWords,
                    isComplete: localComplete,
                    updatedDate: localUpdated
                ),
                remote: AO3ComparisonSnapshot(
                    chapterCurrent: remoteCh,
                    wordCount: remoteWords,
                    isComplete: remoteComplete,
                    updatedDate: remoteUpdated
                )
            ) else { continue }

            results.append(OutdatedEPUBRecord(
                calibreID: calibreID,
                ao3WorkID: row[metaSafe: 1] as? String,
                storyURL: row[metaSafe: 2] as? String,
                localChapterCurrent: localCh,
                localChapterTotal: localTotal,
                localWordCount: localWords,
                localIsComplete: localComplete,
                localUpdatedDate: localUpdated,
                remoteChapterCurrent: remoteCh,
                remoteChapterTotal: remoteTotal,
                remoteWordCount: remoteWords,
                remoteIsComplete: remoteComplete,
                remoteUpdatedDate: remoteUpdated,
                remoteCheckedAt: remoteChecked,
                remoteSource: remoteSource
            ))
        }
        return results
    }

    func outdatedEPUBCount() throws -> Int {
        try fetchOutdatedEPUBs().count
    }

    /// Applies an additive AO3 metadata-only update from a Nectar backup for a single matched Calibre book.
    /// Never overwrites local EPUB content baseline (`chapter_current`, `chapter_total`, `word_count`,
    /// `is_complete`, `updated_date`), reading progress, or annotations.
    @discardableResult
    func applyNectarMetadataUpdate(
        calibreID: Int,
        work: NectarBackupImporter.ImportedWork,
        checkedAt: Date,
        source: String = "nectar-backup"
    ) throws -> (backfilledFields: Int, isOutdated: Bool) {
        let encoder = JSONEncoder()
        func encodeStringArray(_ arr: [String]) -> String? {
            guard !arr.isEmpty, let data = try? encoder.encode(arr) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        func encodeSeries(_ arr: [AO3MetadataRecord.SeriesEntry]) -> String? {
            guard !arr.isEmpty, let data = try? encoder.encode(arr) else { return nil }
            return String(data: data, encoding: .utf8)
        }

        let existing = try fetchAO3Metadata(for: [calibreID])[calibreID]
        let nowISO = Date.ISO8601FormatStyle().format(checkedAt)
        let checkedAtEpoch = checkedAt.timeIntervalSince1970
        let derivedStoryURL = work.storyURL ?? work.ao3WorkID.map { "https://archiveofourown.org/works/\($0)" }

        var backfilledCount = 0

        if let existing {
            var merged = existing
            if (merged.workID ?? "").isEmpty, let wid = work.ao3WorkID, !wid.isEmpty {
                merged.workID = wid
                backfilledCount += 1
            }
            if (merged.storyURL ?? "").isEmpty, let url = derivedStoryURL, !url.isEmpty {
                merged.storyURL = url
                backfilledCount += 1
            }
            if (merged.rating ?? "").isEmpty, let rating = work.rating, !rating.isEmpty {
                merged.rating = rating
                backfilledCount += 1
            }
            if merged.warnings.isEmpty, !work.warnings.isEmpty {
                merged.warnings = work.warnings
                backfilledCount += 1
            }
            if merged.fandoms.isEmpty, !work.fandoms.isEmpty {
                merged.fandoms = work.fandoms
                backfilledCount += 1
            }
            if merged.relationships.isEmpty, !work.relationships.isEmpty {
                merged.relationships = work.relationships
                backfilledCount += 1
            }
            if merged.characters.isEmpty, !work.characters.isEmpty {
                merged.characters = work.characters
                backfilledCount += 1
            }
            if merged.additionalTags.isEmpty, !work.additionalTags.isEmpty {
                merged.additionalTags = work.additionalTags
                backfilledCount += 1
            }
            if merged.categories.isEmpty, !work.categories.isEmpty {
                merged.categories = work.categories
                backfilledCount += 1
            }
            if merged.ao3Collections.isEmpty, !work.ao3Collections.isEmpty {
                merged.ao3Collections = work.ao3Collections
                backfilledCount += 1
            }
            if merged.series.isEmpty, !work.series.isEmpty {
                merged.series = work.series
                backfilledCount += 1
            }
            if (merged.language ?? "").isEmpty, let lang = work.language, !lang.isEmpty {
                merged.language = lang
                backfilledCount += 1
            }
            if (merged.publishedDate ?? "").isEmpty, let pub = work.publishedDate, !pub.isEmpty {
                merged.publishedDate = pub
                backfilledCount += 1
            }
            if let kudos = work.kudosCount, merged.kudosCount == nil || kudos > (merged.kudosCount ?? -1) {
                merged.kudosCount = kudos
                backfilledCount += 1
            }
            if let restricted = work.isRestricted, merged.isRestricted != restricted {
                merged.isRestricted = restricted
                backfilledCount += 1
            }

            let existingRemoteChecked = (try prepare(
                "SELECT remote_checked_at FROM ao3_metadata WHERE calibre_id = ?",
                [calibreID]
            ).first?[0] as? Double)
            let shouldUpdateRemote = existingRemoteChecked == nil || checkedAtEpoch >= (existingRemoteChecked ?? 0)

            try run(
                """
                UPDATE ao3_metadata
                SET story_url = ?,
                    ao3_work_id = ?,
                    kudos_count = ?,
                    language = ?,
                    published_date = ?,
                    fandoms_json = ?,
                    relationships_json = ?,
                    characters_json = ?,
                    additional_tags_json = ?,
                    category_json = ?,
                    ao3_collections_json = ?,
                    series_json = ?,
                    rating = ?,
                    warnings_json = ?,
                    is_restricted = ?,
                    remote_chapter_current = CASE WHEN ? THEN ? ELSE remote_chapter_current END,
                    remote_chapter_total = CASE WHEN ? THEN ? ELSE remote_chapter_total END,
                    remote_word_count = CASE WHEN ? THEN ? ELSE remote_word_count END,
                    remote_is_complete = CASE WHEN ? THEN ? ELSE remote_is_complete END,
                    remote_updated_date = CASE WHEN ? THEN ? ELSE remote_updated_date END,
                    remote_checked_at = CASE WHEN ? THEN ? ELSE remote_checked_at END,
                    remote_source = CASE WHEN ? THEN ? ELSE remote_source END
                WHERE calibre_id = ?
                """,
                [
                    merged.storyURL,
                    merged.workID,
                    merged.kudosCount,
                    merged.language,
                    merged.publishedDate,
                    encodeStringArray(merged.fandoms),
                    encodeStringArray(merged.relationships),
                    encodeStringArray(merged.characters),
                    encodeStringArray(merged.additionalTags),
                    encodeStringArray(merged.categories),
                    encodeStringArray(merged.ao3Collections),
                    encodeSeries(merged.series),
                    merged.rating,
                    encodeStringArray(merged.warnings),
                    merged.isRestricted.map { $0 ? 1 : 0 },
                    shouldUpdateRemote ? 1 : 0, work.chapterCurrent,
                    shouldUpdateRemote ? 1 : 0, work.chapterTotal,
                    shouldUpdateRemote ? 1 : 0, work.wordCount,
                    shouldUpdateRemote ? 1 : 0, work.isComplete.map { $0 ? 1 : 0 },
                    shouldUpdateRemote ? 1 : 0, work.updatedDate,
                    shouldUpdateRemote ? 1 : 0, checkedAtEpoch,
                    shouldUpdateRemote ? 1 : 0, source,
                    calibreID
                ]
            )
            try writeBookTags(merged, calibreID: calibreID)
            invalidateAO3MetadataCaches(for: calibreID)

            let isOutdated = Self.isOutdatedAgainstRemote(
                local: AO3ComparisonSnapshot(
                    chapterCurrent: existing.chapterCurrent, wordCount: existing.wordCount,
                    isComplete: existing.isComplete, updatedDate: existing.updatedDate
                ),
                remote: AO3ComparisonSnapshot(
                    chapterCurrent: work.chapterCurrent, wordCount: work.wordCount,
                    isComplete: work.isComplete, updatedDate: work.updatedDate
                )
            )
            return (backfilledCount, isOutdated)
        } else {
            // No local ao3_metadata row yet: insert backfilled AO3 metadata + remote status,
            // keeping local EPUB baseline fields (chapter_current, word_count, updated_date) nil.
            let nonEmptyChecks: [Bool] = [
                !(work.ao3WorkID ?? "").isEmpty,
                !(derivedStoryURL ?? "").isEmpty,
                !(work.rating ?? "").isEmpty,
                !work.warnings.isEmpty,
                !work.fandoms.isEmpty,
                !work.relationships.isEmpty,
                !work.characters.isEmpty,
                !work.additionalTags.isEmpty,
                !work.categories.isEmpty,
                !work.ao3Collections.isEmpty,
                !work.series.isEmpty,
                !(work.language ?? "").isEmpty,
                !(work.publishedDate ?? "").isEmpty,
                work.kudosCount != nil,
                work.isRestricted != nil
            ]
            backfilledCount = nonEmptyChecks.filter { $0 }.count

            try run(
                """
                INSERT INTO ao3_metadata
                (calibre_id, story_url, ao3_work_id, authors_json, author_names_json, kudos_count, word_count,
                 chapter_current, chapter_total, is_complete, language, published_date, updated_date,
                 fandoms_json, relationships_json, characters_json, additional_tags_json, category_json,
                 ao3_collections_json, series_json, rating, warnings_json, extracted_at, is_restricted,
                 remote_chapter_current, remote_chapter_total, remote_word_count, remote_is_complete,
                 remote_updated_date, remote_checked_at, remote_source)
                VALUES (?, ?, ?, NULL, NULL, ?, NULL, NULL, NULL, 0, ?, ?, NULL,
                        ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?,
                        ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    calibreID,
                    derivedStoryURL,
                    work.ao3WorkID,
                    work.kudosCount,
                    work.language,
                    work.publishedDate,
                    encodeStringArray(work.fandoms),
                    encodeStringArray(work.relationships),
                    encodeStringArray(work.characters),
                    encodeStringArray(work.additionalTags),
                    encodeStringArray(work.categories),
                    encodeStringArray(work.ao3Collections),
                    encodeSeries(work.series),
                    work.rating,
                    encodeStringArray(work.warnings),
                    nowISO,
                    work.isRestricted.map { $0 ? 1 : 0 },
                    work.chapterCurrent,
                    work.chapterTotal,
                    work.wordCount,
                    work.isComplete.map { $0 ? 1 : 0 },
                    work.updatedDate,
                    checkedAtEpoch,
                    source
                ]
            )
            let insertedRecord = AO3MetadataRecord(
                storyURL: derivedStoryURL,
                workID: work.ao3WorkID,
                authors: [],
                kudosCount: work.kudosCount,
                wordCount: nil,
                chapterCurrent: nil,
                chapterTotal: nil,
                isComplete: false,
                language: work.language,
                publishedDate: work.publishedDate,
                updatedDate: nil,
                fandoms: work.fandoms,
                relationships: work.relationships,
                characters: work.characters,
                additionalTags: work.additionalTags,
                categories: work.categories,
                ao3Collections: work.ao3Collections,
                series: work.series,
                rating: work.rating,
                warnings: work.warnings,
                extractedAt: nowISO,
                isRestricted: work.isRestricted
            )
            try writeBookTags(insertedRecord, calibreID: calibreID)
            invalidateAO3MetadataCaches(for: calibreID)

            let isOutdated = Self.isOutdatedAgainstRemote(
                local: AO3ComparisonSnapshot(chapterCurrent: nil, wordCount: nil, isComplete: false, updatedDate: nil),
                remote: AO3ComparisonSnapshot(
                    chapterCurrent: work.chapterCurrent, wordCount: work.wordCount,
                    isComplete: work.isComplete, updatedDate: work.updatedDate
                )
            )
            return (backfilledCount, isOutdated)
        }
    }

    func applyNectarMetadataBatch(
        _ items: [(calibreID: Int, work: NectarBackupImporter.ImportedWork)],
        checkedAt: Date,
        source: String = "nectar-backup"
    ) throws -> NectarMetadataImportResult {
        var updatedBooks = 0
        var totalBackfilled = 0
        var outdatedDetected = 0
        var skipped = 0

        try transaction {
            for item in items {
                let outcome = try applyNectarMetadataUpdate(
                    calibreID: item.calibreID,
                    work: item.work,
                    checkedAt: checkedAt,
                    source: source
                )
                if outcome.backfilledFields > 0 || item.work.chapterCurrent != nil || item.work.wordCount != nil || item.work.isComplete != nil {
                    updatedBooks += 1
                } else {
                    skipped += 1
                }
                totalBackfilled += outcome.backfilledFields
                if outcome.isOutdated {
                    outdatedDetected += 1
                }
            }
        }
        return NectarMetadataImportResult(
            updatedBooksCount: updatedBooks,
            backfilledFieldsCount: totalBackfilled,
            outdatedEPUBsDetectedCount: outdatedDetected,
            skippedCount: skipped
        )
    }
}
