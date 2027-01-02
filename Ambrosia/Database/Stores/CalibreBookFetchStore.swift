// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SQLite

/// Stateless SQLite hydration and bulk-metadata fetch helpers extracted from
/// `CalibreLibrary+Fetch.swift` so row mapping and chunked metadata queries
/// are cleanly separated from the `CalibreLibrary` actor facade.
enum CalibreBookFetchStore {

    private static let sqlChunkSize = 900

    static func mapBookRows(
        _ rows: [[Binding?]],
        parseDate: (String) -> Date?
    ) -> [CalibreBook] {
        rows.compactMap { row -> CalibreBook? in
            guard let idBind = row[0] as? Int64,
                  let title = row[1] as? String,
                  let path = row[2] as? String else { return nil }
            return CalibreBook(
                id: Int(idBind),
                title: title,
                series: row[4] as? String,
                seriesIndex: row[5] as? Double,
                wordCount: nil,
                kudos: nil,
                publishedDate: (row[3] as? String).flatMap(parseDate),
                publisher: row[6] as? String,
                relativePath: path
            )
        }
    }

    static func reorderBooks(_ books: [CalibreBook], matching ids: [Int]) -> [CalibreBook] {
        guard !ids.isEmpty else { return [] }
        var bookMap: [Int: CalibreBook] = [:]
        bookMap.reserveCapacity(books.count)
        for book in books {
            bookMap[book.id] = book
        }
        var seen = Set<Int>()
        var result: [CalibreBook] = []
        result.reserveCapacity(ids.count)
        for id in ids {
            if seen.insert(id).inserted, let book = bookMap[id] {
                result.append(book)
            }
        }
        return result
    }

    static func authors(for ids: [Int], db: Connection) throws -> [Int: [String]] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: [String]] = [:]
        for chunkStart in stride(from: 0, to: ids.count, by: sqlChunkSize) {
            let chunk = Array(ids[chunkStart..<min(chunkStart + sqlChunkSize, ids.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let sql = """
                SELECT bal.book, a.name FROM books_authors_link bal
                JOIN authors a ON a.id = bal.author
                WHERE bal.book IN (\(placeholders))
                ORDER BY bal.book, a.id
                """
            let args = chunk.map { $0 as Binding? }
            let stmt = try db.prepare(sql, args)
            while let row = try stmt.failableNext() {
                guard let cidBind = row[0] as? Int64,
                      let name = row[1] as? String else { continue }
                result[Int(cidBind), default: []].append(name)
            }
        }
        return result
    }

    static func tags(for ids: [Int], db: Connection) throws -> [Int: [String]] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: [String]] = [:]
        for chunkStart in stride(from: 0, to: ids.count, by: sqlChunkSize) {
            let chunk = Array(ids[chunkStart..<min(chunkStart + sqlChunkSize, ids.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let sql = """
                SELECT btl.book, t.name FROM books_tags_link btl
                JOIN tags t ON t.id = btl.tag
                WHERE btl.book IN (\(placeholders))
                ORDER BY btl.book, t.name
                """
            let args = chunk.map { $0 as Binding? }
            let stmt = try db.prepare(sql, args)
            while let row = try stmt.failableNext() {
                guard let cidBind = row[0] as? Int64,
                      let name = row[1] as? String else { continue }
                result[Int(cidBind), default: []].append(name)
            }
        }
        return result
    }

    static func comments(for ids: [Int], db: Connection) throws -> [Int: String] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: String] = [:]
        for chunkStart in stride(from: 0, to: ids.count, by: sqlChunkSize) {
            let chunk = Array(ids[chunkStart..<min(chunkStart + sqlChunkSize, ids.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let sql = "SELECT book, text FROM comments WHERE book IN (\(placeholders))"
            let args = chunk.map { $0 as Binding? }
            let stmt = try db.prepare(sql, args)
            while let row = try stmt.failableNext() {
                guard let cidBind = row[0] as? Int64,
                      let text = row[1] as? String else { continue }
                result[Int(cidBind)] = text
            }
        }
        return result
    }

    static func dateAdded(
        for ids: [Int],
        db: Connection,
        parseDate: (String) -> Date?
    ) -> [Int: Date] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: Date] = [:]
        for start in stride(from: 0, to: ids.count, by: sqlChunkSize) {
            let chunk = Array(ids[start..<min(start + sqlChunkSize, ids.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let sql = "SELECT id, timestamp FROM books WHERE id IN (\(placeholders))"
            let bindings: [Binding?] = chunk.map { $0 as Binding? }
            guard let rows = try? db.prepare(sql, bindings).map({ $0 }) else { continue }
            for row in rows {
                guard let rawID = row[0] as? Int64,
                      let tsStr = row[1] as? String,
                      let date = parseDate(tsStr) else { continue }
                result[Int(rawID)] = date
            }
        }
        return result
    }

    static func calibreSeriesBookIDs(db: Connection) -> Set<Int> {
        guard let rows = try? db.prepare("SELECT book FROM books_series_link", []).map({ $0 }) else { return [] }
        var result = Set<Int>()
        for row in rows {
            if let rawID = row[0] as? Int64 {
                result.insert(Int(rawID))
            }
        }
        return result
    }

    static func calibrePubdates(for ids: [Int], db: Connection) -> [Int: String] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: String] = [:]
        result.reserveCapacity(ids.count)
        let sql = "SELECT id, pubdate FROM books WHERE \(SQLIDList.clause(column: "id")) AND pubdate IS NOT NULL"
        guard let rows = try? db.prepare(sql, [SQLIDList.binding(ids)]).map({ $0 }) else {
            return [:]
        }
        for row in rows {
            guard let id64 = row[0] as? Int64,
                  let raw = row[1] as? String,
                  !raw.hasPrefix("2000-12-31"),
                  !raw.hasPrefix("0101-01-01") else { continue }
            result[Int(id64)] = String(raw.prefix(10))
        }
        return result
    }
}
