// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

/// SQLite read store for Calibre catalog counts, bulk title/rating projections,
/// matching ID queries, and autocomplete suggestion fallbacks.
enum CalibreCatalogStore {

    static func fetchAllMatchingIDs(
        conditions: [String],
        args: [Binding?],
        needsCommentJoin: Bool,
        ordered: Bool,
        db: Connection
    ) -> [Int] {
        let whereSQL = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let commentJoin = needsCommentJoin ? "LEFT JOIN comments c ON c.book = b.id" : ""
        let groupBy = needsCommentJoin ? "GROUP BY b.id" : ""
        let orderBy = ordered ? "ORDER BY b.title ASC, b.id ASC" : ""
        let sql = """
            SELECT b.id FROM books b
            \(commentJoin)
            \(whereSQL)
            \(groupBy)
            \(orderBy)
            """
        guard let rows = try? db.prepare(sql, args).map({ $0 }) else { return [] }
        return rows.compactMap { ($0[0] as? Int64).map(Int.init) }
    }

    static func bookCount(
        whereClause: String,
        args: [Binding?],
        db: Connection
    ) throws -> Int {
        let whereSQL = whereClause.isEmpty ? "" : "WHERE \(whereClause)"
        let sql = """
            SELECT COUNT(DISTINCT b.id)
            FROM books b
            \(whereSQL)
            """
        let rows = try db.prepare(sql, args).map { $0 }
        return (rows.first?.first as? Int64).map(Int.init) ?? 0
    }

    static func bulkTitles(ids: [Int], db: Connection) -> [Int: String] {
        guard !ids.isEmpty else { return [:] }
        let sql = "SELECT id, title FROM books WHERE \(SQLIDList.clause(column: "id"))"
        guard let rows = try? db.prepare(sql, [SQLIDList.binding(ids)]).map({ $0 }) else { return [:] }
        var result: [Int: String] = [:]
        for row in rows {
            guard let id = (row[0] as? Int64).map(Int.init), let title = row[1] as? String else { continue }
            result[id] = title
        }
        return result
    }

    static func bulkRatingTags(ids: [Int], db: Connection) -> [Int: [String]] {
        guard !ids.isEmpty else { return [:] }
        let ratingValues = AO3Rating.allCases.map(\.rawValue)
        let ratingPlaceholders = ratingValues.map { _ in "?" }.joined(separator: ",")
        var result: [Int: [String]] = [:]
        let chunkSize = 900
        for chunkStart in stride(from: 0, to: ids.count, by: chunkSize) {
            let chunk = Array(ids[chunkStart..<min(chunkStart + chunkSize, ids.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let sql = """
                SELECT btl.book, t.name FROM books_tags_link btl
                JOIN tags t ON t.id = btl.tag
                WHERE btl.book IN (\(placeholders))
                  AND t.name IN (\(ratingPlaceholders))
                """
            let args = chunk.map { $0 as Binding? } + ratingValues.map { $0 as Binding? }
            guard let rows = try? db.prepare(sql, args).map({ $0 }) else { continue }
            for row in rows {
                guard let id = (row[0] as? Int64).map(Int.init), let tag = row[1] as? String else { continue }
                result[id, default: []].append(tag)
            }
        }
        return result
    }

    static func titleSuggestions(prefix: String, limit: Int, db: Connection) -> [String] {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let escaped = LibraryQueryHelpers.escapeLikePattern(trimmed.lowercased())
        let sql = "SELECT title FROM books WHERE LOWER(title) LIKE ? ESCAPE '\\' ORDER BY title LIMIT ?"
        let rows = queryRowsBestEffort(sql, bindings: ["%\(escaped)%", limit], db: db)
        return rows.compactMap { $0[0] as? String }
    }

    static func tagSuggestionsFallback(prefix: String, limit: Int, db: Connection) -> [SuggestionMatch] {
        let escaped = LibraryQueryHelpers.escapeLikePattern(prefix.lowercased())
        let sql = """
            SELECT t.name, COUNT(btl.book) AS freq
            FROM tags t
            JOIN books_tags_link btl ON btl.tag = t.id
            WHERE LOWER(t.name) LIKE ? ESCAPE '\\'
            GROUP BY t.id
            ORDER BY freq DESC
            LIMIT ?
            """
        return parseSuggestionRows(queryRowsBestEffort(sql, bindings: ["%\(escaped)%", limit], db: db))
    }

    static func authorSuggestionsFallback(prefix: String, limit: Int, db: Connection) -> [SuggestionMatch] {
        let escaped = LibraryQueryHelpers.escapeLikePattern(prefix.lowercased())
        let sql = """
            SELECT a.name, COUNT(bal.book) AS freq
            FROM authors a
            JOIN books_authors_link bal ON bal.author = a.id
            WHERE LOWER(a.name) LIKE ? ESCAPE '\\'
            GROUP BY a.id
            ORDER BY freq DESC
            LIMIT ?
            """
        return parseSuggestionRows(queryRowsBestEffort(sql, bindings: ["%\(escaped)%", limit], db: db))
    }

    static func seriesSuggestionsFallback(prefix: String, limit: Int, db: Connection) -> [SuggestionMatch] {
        let escaped = LibraryQueryHelpers.escapeLikePattern(prefix.lowercased())
        let sql = """
            SELECT s.name, COUNT(bsl.book) AS freq
            FROM series s
            JOIN books_series_link bsl ON bsl.series = s.id
            WHERE LOWER(s.name) LIKE ? ESCAPE '\\'
            GROUP BY s.id
            ORDER BY freq DESC
            LIMIT ?
            """
        return parseSuggestionRows(queryRowsBestEffort(sql, bindings: ["%\(escaped)%", limit], db: db))
    }

    private static func parseSuggestionRows(_ rows: [[Binding?]]) -> [SuggestionMatch] {
        rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let freq = (row[1] as? Int64).map(Int.init) ?? 1
            return SuggestionMatch(value: name, matchClass: .substring, frequency: freq)
        }
    }

    private static func queryRowsBestEffort(
        _ sql: String,
        bindings: [Binding?],
        db: Connection
    ) -> [[Binding?]] {
        do {
            return try db.prepare(sql, bindings).map { $0 }
        } catch {
            #if DEBUG
            AmbrosiaLog.debug("[CalibreCatalogStore] suggestion fallback query failed: \(error)")
            #endif
            return []
        }
    }
}
