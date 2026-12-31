@preconcurrency import SQLite
import Foundation

// MARK: - EPUB path lookup

extension CalibreLibrary {
    /// Finds book IDs whose title (case-insensitive trimmed) and at least one author match.
    func findBookIDs(matchingNormalizedTitle title: String, authors: [String]) -> [Int] {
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
        guard !candidateIDs.isEmpty else { return [] }
        let normalizedAuthors = Set(
            authors
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        guard !normalizedAuthors.isEmpty else { return candidateIDs }

        let books = booksForIDs(candidateIDs)
        return books.filter { book in
            let bookAuthors = Set(
                book.displayAuthors
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            )
            return !bookAuthors.isDisjoint(with: normalizedAuthors)
        }.map(\.id)
    }

    /// Returns the absolute URL of the EPUB file for the given Calibre book ID,
    /// or nil if the book is not found or has no .epub file.
    /// Handles both direct relative file paths and standard Calibre directories via data table / folder scans.
    func epubURL(calibreID: Int) -> URL? {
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
                            at: itemURL, includingPropertiesForKeys: nil)) ?? []
        return contents.first { $0.pathExtension.lowercased() == "epub" }
    }
}

// MARK: - Fuzzy search helper

extension CalibreLibrary {
    /// Cap on trigram clauses generated per word. Each trigram adds one
    /// `LIKE` clause to the query; uncapped, a long word (e.g. a 20-character
    /// title fragment) generates 18 clauses on its own. 6 was chosen empirically
    /// against a real test library: it keeps the common typo/partial-title
    /// cases matching (which usually only need a handful of trigrams to
    /// disambiguate) while bounding worst-case clause count.
    private static let maxTrigramsPerWord = 6

    /// Above this word count, fuzzy per-word trigram matching is skipped in
    /// favor of plain multi-word AND-of-LIKE. A query with this many words is
    /// almost always a long title pasted in verbatim rather than a typo the
    /// trigram matching is meant to correct for, and the trigram cost scales
    /// with word count on top of the per-word cap above.
    private static let fuzzyWordCountLimit = 5

    static func fuzzyTitleCondition(for query: String) -> (String, [Binding?]) {
        let words = query
            .lowercased()
            .components(separatedBy: .whitespaces)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { $0.count >= 2 }

        guard !words.isEmpty else { return ("1=1", []) }

        var clauses: [String] = []
        var args: [Binding?]  = []

        let useFuzzyMatching = words.count <= fuzzyWordCountLimit

        for word in words {
            if useFuzzyMatching && word.count >= 5 {
                let trigrams = Self.trigrams(for: word)
                let trigramClauses = trigrams.map { _ in "LOWER(b.title) LIKE ?" }
                    .joined(separator: " OR ")
                let exactClause = "LOWER(b.title) LIKE ?"
                clauses.append("(\(exactClause) OR \(trigramClauses))")
                args.append("%\(word)%" as Binding?)
                for trigram in trigrams { args.append("%\(trigram)%" as Binding?) }
            } else {
                clauses.append("LOWER(b.title) LIKE ?")
                args.append("%\(word)%" as Binding?)
            }
        }

        return (clauses.joined(separator: " AND "), args)
    }

    private static func trigrams(for word: String) -> [String] {
        let chars = Array(word)
        guard chars.count >= 3 else { return [word] }
        let allTrigrams = (0...(chars.count - 3)).map { String(chars[$0..<$0+3]) }
        guard allTrigrams.count > maxTrigramsPerWord else { return allTrigrams }
        // Evenly sample across the word rather than always taking the prefix,
        // so the cap doesn't silently ignore the back half of long words.
        let stride = Double(allTrigrams.count) / Double(maxTrigramsPerWord)
        var sampled: [String] = []
        var seenIndices = Set<Int>()
        for sampleIndex in 0..<maxTrigramsPerWord {
            let index = min(Int(Double(sampleIndex) * stride), allTrigrams.count - 1)
            if seenIndices.insert(index).inserted { sampled.append(allTrigrams[index]) }
        }
        return sampled
    }

    struct VisibilityBookInput: Sendable {
        let id: Int
        let title: String
        let authors: [String]
        let tags: [String]
        let series: [String]
    }

    /// Cache-free, bulk projection for `LibrarySession.recomputeBlockedIDs()`.
    /// Skips HTML `comments`, `publishers`, `SQLIDList` chunking, and `ORDER BY`.
    func allVisibilityBookInputs() -> [VisibilityBookInput] {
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
            VisibilityBookInput(
                id: id,
                title: titlesByID[id] ?? "",
                authors: authorsByID[id] ?? [],
                tags: tagsByID[id] ?? [],
                series: seriesByID[id] ?? []
            )
        }
    }

    /// Count books within a given ID set (for the footer when a filter is active).
    func bookCount(ids: [Int]) -> Int {
        guard !ids.isEmpty else { return 0 }
        let sql = "SELECT COUNT(*) FROM books WHERE \(SQLIDList.clause(column: "id"))"
        let args: [Binding?] = [SQLIDList.binding(ids)]
        return (try? db.scalar(sql, args) as? Int64).map(Int.init) ?? 0
    }
}

/// `(st_dev, st_ino)` of a file. Equal identities mean the same file, so a
/// changed identity means it was replaced rather than written in place.
struct CalibreFileIdentity: Equatable {
    let device: UInt64
    let inode: UInt64

    static func of(path: String) -> CalibreFileIdentity? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved),
              let device = attrs[.systemNumber] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber else { return nil }
        return CalibreFileIdentity(device: device.uint64Value, inode: inode.uint64Value)
    }
}
