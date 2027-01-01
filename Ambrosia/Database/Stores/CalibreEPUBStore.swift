// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

/// SQLite and filesystem store for Calibre EPUB path lookup, title/author
/// matching, bulk visibility projection, and ID-list counting.
enum CalibreEPUBStore {

    static func existingBookPaths(in libraryRootURL: URL) throws -> Set<String> {
        let dbPath = libraryRootURL.appendingPathComponent("metadata.db").path
        let conn = try Connection(dbPath, readonly: true)
        var existingPaths = Set<String>()
        let stmt = try conn.prepare("SELECT path FROM books")
        while let row = try stmt.failableNext() {
            if let path = row[0] as? String {
                existingPaths.insert(path)
            }
        }
        return existingPaths
    }

    static func findCandidateBookIDs(
        matchingNormalizedTitle title: String,
        db: Connection
    ) -> [Int] {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedTitle.isEmpty else { return [] }
        let sql = "SELECT id FROM books WHERE LOWER(TRIM(title)) = ? ORDER BY id ASC LIMIT 25"
        guard let stmt = try? db.prepare(sql, [normalizedTitle as Binding?]) else { return [] }
        var candidateIDs: [Int] = []
        while let row = try? stmt.failableNext() {
            if let val = row[0] as? Int64 {
                candidateIDs.append(Int(val))
            } else if let val = row[0] as? Int {
                candidateIDs.append(val)
            }
        }
        return candidateIDs
    }

    static func filterBooksByAuthors(
        _ books: [CalibreBook],
        authors: [String]
    ) -> [Int] {
        let normalizedAuthors = Set(
            authors
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        guard !normalizedAuthors.isEmpty else { return books.map(\.id) }
        return books.filter { book in
            let bookAuthors = Set(
                book.displayAuthors
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            )
            return !bookAuthors.isDisjoint(with: normalizedAuthors)
        }.map(\.id)
    }

    static func epubURL(
        calibreID: Int,
        root: URL,
        db: Connection
    ) -> URL? {
        let sql = """
            SELECT b.path, d.name, d.format
            FROM books b
            LEFT JOIN data d ON d.book = b.id AND d.format = 'EPUB'
            WHERE b.id = ?
            LIMIT 1
        """
        guard let stmt = try? db.prepare(sql, [calibreID as Binding?]),
              let row = try? stmt.failableNext(),
              let relativePath = row[0] as? String else { return nil }

        let itemURL = root.appendingPathComponent(relativePath)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: itemURL.path, isDirectory: &isDir) {
            if !isDir.boolValue && itemURL.pathExtension.lowercased() == "epub" {
                return itemURL
            }
        }

        if let name = row[1] as? String, let format = row[2] as? String {
            let candidate = itemURL.appendingPathComponent("\(name).\(format.lowercased())")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }

        let contents = (try? FileManager.default.contentsOfDirectory(
            at: itemURL, includingPropertiesForKeys: nil
        )) ?? []
        return contents.first { $0.pathExtension.lowercased() == "epub" }
    }

    static func allVisibilityBookInputs(db: Connection) -> [CalibreLibrary.VisibilityBookInput] {
        guard let bookRows = try? db.prepare("SELECT id, title FROM books", []) else { return [] }
        var ids: [Int] = []
        var titlesByID: [Int: String] = [:]
        for row in bookRows {
            if let id64 = row[0] as? Int64 {
                let bookID = Int(id64)
                ids.append(bookID)
                if let title = row[1] as? String {
                    titlesByID[bookID] = title
                }
            }
        }
        guard !ids.isEmpty else { return [] }

        var authorsByID: [Int: [String]] = [:]
        let authorSQL = """
            SELECT bal.book, a.name
            FROM books_authors_link bal
            JOIN authors a ON a.id = bal.author
            """
        if let rows = try? db.prepare(authorSQL, []) {
            for row in rows {
                if let id64 = row[0] as? Int64, let name = row[1] as? String {
                    authorsByID[Int(id64), default: []].append(name)
                }
            }
        }

        var tagsByID: [Int: [String]] = [:]
        let tagSQL = """
            SELECT btl.book, t.name
            FROM books_tags_link btl
            JOIN tags t ON t.id = btl.tag
            """
        if let rows = try? db.prepare(tagSQL, []) {
            for row in rows {
                if let id64 = row[0] as? Int64, let name = row[1] as? String {
                    tagsByID[Int(id64), default: []].append(name)
                }
            }
        }

        var seriesByID: [Int: [String]] = [:]
        let seriesSQL = """
            SELECT bsl.book, s.name
            FROM books_series_link bsl
            JOIN series s ON s.id = bsl.series
            """
        if let rows = try? db.prepare(seriesSQL, []) {
            for row in rows {
                if let id64 = row[0] as? Int64, let name = row[1] as? String {
                    seriesByID[Int(id64), default: []].append(name)
                }
            }
        }

        return ids.map { id in
            CalibreLibrary.VisibilityBookInput(
                id: id,
                title: titlesByID[id] ?? "",
                authors: authorsByID[id] ?? [],
                tags: tagsByID[id] ?? [],
                series: seriesByID[id] ?? []
            )
        }
    }

    static func bookCount(ids: [Int], db: Connection) -> Int {
        guard !ids.isEmpty else { return 0 }
        let sql = "SELECT COUNT(*) FROM books WHERE \(SQLIDList.clause(column: "id"))"
        let args: [Binding?] = [SQLIDList.binding(ids)]
        return (try? db.scalar(sql, args) as? Int64).map(Int.init) ?? 0
    }
}
