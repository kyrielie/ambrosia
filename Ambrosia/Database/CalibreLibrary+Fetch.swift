@preconcurrency import SQLite
import Foundation
import os

extension CalibreLibrary {

    // MARK: - §1: fetchAllMatchingIDs (lightweight — IDs only, no hydration)
    //
    // Used by wordCountSortedPage to get the full matching set without the cost of
    // hydrating authors, tags, and comments for every book. The authors LEFT JOIN is
    // kept because whereClause may emit author conditions; tags and comments joins
    // are omitted (never referenced in WHERE by fetchBooksInternal).

    func fetchAllMatchingIDs(
        query: SearchQuery,
        filter: FilterExpression?,
        restrictIDs: [Int]?,
        filterTagExpansions: [String: [String]] = [:],
        ordered: Bool = true
    ) -> [Int] {
        var conditions: [String] = []
        var args: [Binding?] = []

        if let ids = restrictIDs {
            if ids.isEmpty {
                conditions.append("0 = 1")
            } else {
                conditions.append(SQLIDList.clause(column: "b.id"))
                args.append(SQLIDList.binding(ids))
            }
        }
        let (qClause, qArgs) = whereClause(for: query)
        if !qClause.isEmpty {
            conditions.append(qClause)
            args.append(contentsOf: qArgs)
        }
        if let filter {
            if let (fClause, fArgs) = sqlFilterClause(for: filter, tagExpansions: filterTagExpansions) {
                conditions.append(fClause)
                args.append(contentsOf: fArgs)
            } else if filter.hasCompleteRules {
                conditions.append("0 = 1")
            }
        }
        let whereSQL = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        // §perf: Only join `comments` when a filter rule references the comment field.
        let needsCommentJoin = filter?.groups.flatMap(\.completeRules)
            .contains { $0.field == .comment } == true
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

    // MARK: - §1: fetchAllMatchingBooks
    //
    // Fetches every book matching the current search query + filter result without
    // pagination. Used exclusively by ExportManager. Returns at most 50 000 books
    // to prevent runaway memory use; the UI shows a warning if the cap is hit.
    //
    // This path must NOT re-run FilterBuilder — the caller already has a FilterResult
    // from the normal paged flow and passes the resolved calibreIDs directly.

    static let exportCap = 50_000

    /// Fetch all matching books (no pagination) for export.
    /// - Parameter ids: The pre-resolved calibre IDs from the active FilterResult (or nil for unfiltered).
    /// - Parameter query: The active search query for additional SQL-level narrowing.
    /// - Parameter filter: The active FilterExpression for SQL-backed filters (e.g. NOT-tag rules)
    ///   whose matches aren't pre-resolved into an ID list. Pass nil when `ids` already fully
    ///   represents the active filter (the explicit-IDs path).
    /// - Parameter sort / ascending: Passed through to order the CSV consistently with the UI.
    func fetchAllMatchingBooks(ids: [Int]?,
                               query: SearchQuery,
                               filter: FilterExpression? = nil,
                               sort: SortField,
                               ascending: Bool) -> [CalibreBook] {
        do {
            let cap = Self.exportCap
            let rows = try fetchBooksInternal(
                offset: 0, limit: cap + 1,
                sort: sort, ascending: ascending,
                query: query, filter: filter,
                restrictIDs: ids
            )
            let fetchedIDs = rows.map(\.id)
            let authorsMap  = try authorsInternal(for: fetchedIDs)
            let tagsMap     = try tagsInternal(for: fetchedIDs)
            let commentsMap = try commentsInternal(for: fetchedIDs)
            return rows.prefix(cap).map { book in
                var enrichedBook = book
                enrichedBook.authors = authorsMap[book.id] ?? []
                enrichedBook.tags    = tagsMap[book.id] ?? []
                enrichedBook.comment = commentsMap[book.id]
                return enrichedBook
            }
        } catch {
            #if DEBUG
            print("[CalibreLibrary] fetchAllMatchingBooks error: \(error)")
            #endif
            return []
        }
    }

    // MARK: - Core fetch (search/filter path)

    func books(
        offset: Int,
        limit: Int,
        sort: SortField,
        ascending: Bool,
        query: SearchQuery = SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: []),
        filter: FilterExpression? = nil,
        filterTagExpansions: [String: [String]] = [:],
        visibilityVersion: Int = 0,
        pinnedCollectionVersion: Int = 0
    ) -> [CalibreBook] {
        // §Phase3: this is the hot path hit on every page load/switch when no
        // explicit ID set is active (the scenario the page cache targets —
        // identical filter/sort/page on List vs Email used to both hit SQL).
        // Cache is keyed on the page contents only (offset/limit), NOT on
        // hasMore, since this overload has no "more pages" concept of its own.
        let cacheKey = PageCacheKey(
            querySignature: LibraryFilterDebug.summary(query: query),
            filterSignature: filter.map { LibraryFilterDebug.summary(expression: $0) } ?? "",
            tagExpansionsDigest: tagExpansionsDigest(filterTagExpansions),
            visibilityVersion: visibilityVersion,
            pinnedCollectionVersion: pinnedCollectionVersion,
            visibilitySignature: "",   // caller (the view) applies visibility to the raw page
            sortField: sort,
            ascending: ascending,
            randomSeed: randomSeed,
            queryDigest: QueryDigestBuilder.digest(query: query),
            offset: offset,
            limit: limit
        )
        if let cached = pageCache[cacheKey] {
            LaunchSignposts.event("pageCache.hit")
            LibraryFilterDebug.log("books.cacheHit", ["rows": cached.page.count])
            return cached.page
        }
        let generation = sortedIDsGeneration
        let start = LibraryFilterDebug.now()
        do {
            let rows = try fetchBooksInternal(
                offset: offset, limit: limit,
                sort: sort, ascending: ascending,
                query: query, filter: filter,
                restrictIDs: nil,
                filterTagExpansions: filterTagExpansions
            )
            let fetchedIDs = rows.map(\.id)
            let authorsMap  = try authorsInternal(for: fetchedIDs)
            let tagsMap     = try tagsInternal(for: fetchedIDs)
            let commentsMap = try commentsInternal(for: fetchedIDs)
            LibraryFilterDebug.log("books.end", [
                "rows": rows.count,
                "elapsedMS": LibraryFilterDebug.elapsedMS(since: start)
            ])
            var result = rows.map { book in
                var enrichedBook = book
                enrichedBook.authors = authorsMap[book.id] ?? []
                enrichedBook.tags    = tagsMap[book.id] ?? []
                enrichedBook.comment = commentsMap[book.id]
                return enrichedBook
            }
            switch sort {
            case .published, .updated:
                result = sortedByDate(books: result, field: sort, ascending: ascending)
            default:
                break
            }
            // hasMore is not knowable from this overload alone (callers infer it
            // from rows.count vs the limit they passed); store false as a filler,
            // it is never read back — only `.page` is used by this overload's callers.
            if sortedIDsGeneration == generation {
                pageCache.set((result, false), for: cacheKey)
            }
            return result
        } catch {
            #if DEBUG
            print("[CalibreLibrary] books error: \(error)")
            #endif
            return []
        }
    }

    // MARK: - Internal fetch implementation

    func fetchBooksInternal(
        offset: Int,
        limit: Int,
        sort: SortField,
        ascending: Bool,
        query: SearchQuery,
        filter: FilterExpression? = nil,
        restrictIDs: [Int]? = nil,
        filterTagExpansions: [String: [String]] = [:],
        skipSort: Bool = false
    ) throws -> [CalibreBook] {
        let direction = ascending ? "ASC" : "DESC"
        // §6 fix: random sort falls back to title in SQL; caller reshuffles post-fetch.
        let orderBy = skipSort ? "b.id ASC" : orderByClause(sort: sort, direction: direction)

        // Pass 3 item 5: bal / a joins only when sorting by author.
        let authorJoin: String = {
            guard sort == .author else { return "" }
            return """
            LEFT JOIN books_authors_link bal ON bal.book = b.id
            LEFT JOIN authors a ON a.id = bal.author
            """
        }()

        // §perf: Only join `comments` when a filter rule references the comment field.
        // `comments` stores large HTML blobs; joining it unconditionally forces SQLite to
        // walk the table for every query even though the comment text is never read from
        // the main row (it is bulk-fetched separately by commentsInternal(for:)).
        let needsCommentJoin = filter?.groups.flatMap(\.completeRules)
            .contains { $0.field == .comment } == true
        let commentJoin = needsCommentJoin ? "LEFT JOIN comments c ON c.book = b.id" : ""

        var conditions: [String] = []
        var args: [Binding?] = []

        // Restrict to explicit ID set (FilterResult path)
        if let ids = restrictIDs {
            if ids.isEmpty {
                conditions.append("0 = 1")
            } else {
                conditions.append(SQLIDList.clause(column: "b.id"))
                args.append(SQLIDList.binding(ids))
            }
        }

        let (qClause, qArgs) = whereClause(for: query)
        if !qClause.isEmpty {
            conditions.append(qClause)
            args.append(contentsOf: qArgs)
        }
        if let filter {
            if let (fClause, fArgs) = sqlFilterClause(for: filter, tagExpansions: filterTagExpansions) {
                conditions.append(fClause)
                args.append(contentsOf: fArgs)
            } else if filter.hasCompleteRules {
                conditions.append("0 = 1")
            }
        }

        let whereSQL = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")

        // §perf: DROP `SELECT DISTINCT` — `GROUP BY b.id` already deduplicates. DISTINCT
        // on top of GROUP BY adds a redundant sort+hash step that costs ~30 % of query time
        // on large libraries with multi-author or multi-series books.
        let sql = """
            SELECT b.id, b.title, b.path, b.pubdate, s.name, b.series_index, p.name
            FROM books b
            \(authorJoin)
            LEFT JOIN books_series_link bsl ON bsl.book = b.id
            LEFT JOIN series s ON s.id = bsl.series
            LEFT JOIN books_publishers_link bpl ON bpl.book = b.id
            LEFT JOIN publishers p ON p.id = bpl.publisher
            \(commentJoin)
            \(whereSQL)
            GROUP BY b.id
            ORDER BY \(orderBy)
            LIMIT ? OFFSET ?
            """
        args.append(contentsOf: [limit as Binding?, offset as Binding?])
        return try mapBookRows(db.prepare(sql, args).map { $0 })
    }

    func mapBookRows(_ rows: [[Binding?]]) throws -> [CalibreBook] {
        rows.compactMap { row -> CalibreBook? in
            guard let idBind    = row[0] as? Int64,
                  let title     = row[1] as? String,
                  let path      = row[2] as? String else { return nil }
            return CalibreBook(
                id: Int(idBind),
                title: title,
                series: row[4] as? String,
                seriesIndex: row[5] as? Double,
                wordCount: nil,  // populated by bulk custom-column fetch in caller
                kudos: nil,
                publishedDate: (row[3] as? String).flatMap(parseDate),
                publisher: row[6] as? String,
                relativePath: path
            )
        }
    }

    /// Fetch from an explicit ID set with optional additional SearchQuery filtering.
    ///
    /// `context` is a short caller label (e.g. "feed:collection/<id>",
    /// "ui:libraryRootView") attached to the `books.page.end` debug log below.
    /// It exists because this method is called concurrently from unrelated
    /// subsystems that all contend for the same SQLite connection — the feed
    /// server and the app's own UI browsing chief among them — and without it
    /// a slow `books.page.end` line can't be attributed to its caller from the
    /// log alone.
    func books(
        ids: [Int]?,
        offset: Int,
        limit: Int,
        sort: SortField,
        ascending: Bool,
        query: SearchQuery = SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: []),
        context: String = "unknown"
    ) -> [CalibreBook] {
        let start = LibraryFilterDebug.now()
        do {
            let rows = try fetchBooksQueryIDsInternal(
                ids: ids, offset: offset, limit: limit,
                sort: sort, ascending: ascending, query: query)
            let fetchedIDs = rows.map(\.id)
            let authorsMap  = try authorsInternal(for: fetchedIDs)
            let tagsMap     = try tagsInternal(for: fetchedIDs)
            let commentsMap = try commentsInternal(for: fetchedIDs)
            var books = rows.map { book in
                var enrichedBook = book
                enrichedBook.authors = authorsMap[book.id] ?? []
                enrichedBook.tags    = tagsMap[book.id] ?? []
                enrichedBook.comment = commentsMap[book.id]
                return enrichedBook
            }
            switch sort {
            case .published, .updated:
                books = sortedByDate(books: books, field: sort, ascending: ascending)
            default:
                break
            }
            LibraryFilterDebug.log("books.page.end", [
                "context": context,
                "mode": ids == nil ? "unfilteredIDs" : "explicitIDs",
                "candidateIDs": ids?.count,
                "offset": offset,
                "limit": limit,
                "rows": books.count,
                "query": LibraryFilterDebug.summary(query: query),
                "elapsedMS": LibraryFilterDebug.elapsedMS(since: start)
            ])
            return books
        } catch {
            #if DEBUG
            print("[CalibreLibrary] books(ids:query:) error: \(error)")
            #endif
            return []
        }
    }

    func hydratedBooks(
        for ids: [Int],
        skipSort: Bool = false,
        includeTagsAndComments: Bool = true
    ) -> [CalibreBook] {
        guard !ids.isEmpty else { return [] }
        do {
            let rows = try fetchBooksQueryIDsInternal(
                ids: ids,
                offset: 0,
                limit: max(ids.count, 1),
                sort: .title,
                ascending: true,
                query: SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: []),
                skipSort: skipSort
            )
            let fetchedIDs = rows.map(\.id)
            let authorsMap = try authorsInternal(for: fetchedIDs)
            let tagsMap = includeTagsAndComments ? (try tagsInternal(for: fetchedIDs)) : [:]
            let commentsMap = includeTagsAndComments ? (try commentsInternal(for: fetchedIDs)) : [:]
            return rows.map { book in
                var enrichedBook = book
                enrichedBook.authors = authorsMap[book.id] ?? []
                enrichedBook.tags = tagsMap[book.id] ?? []
                enrichedBook.comment = commentsMap[book.id]
                return enrichedBook
            }
        } catch {
            #if DEBUG
            print("[CalibreLibrary] booksForIDs error: \(error)")
            #endif
            return []
        }
    }

    /// Lightweight book hydration (title, authors, word count, publisher, series, path)
    /// skipping tags, HTML comment blobs, and SQL sorting.
    func bookSummaries(for ids: [Int]) -> [CalibreBook] {
        hydratedBooks(for: ids, skipSort: true, includeTagsAndComments: false)
    }

    /// Hydrates Calibre books for the given IDs, retaining historical SQL title ordering.
    /// Used by non-page callers that index results or expect alphabetical title order.
    func booksForIDs(_ ids: [Int]) -> [CalibreBook] {
        hydratedBooks(for: ids, skipSort: false)
    }

    /// Hydrates Calibre books strictly preserving the input `ids` sequence.
    /// Duplicate IDs yield a single entry (first occurrence). Missing IDs are dropped silently.
    func orderedBooks(for ids: [Int]) -> [CalibreBook] {
        guard !ids.isEmpty else { return [] }
        let books = hydratedBooks(for: ids, skipSort: true)
        var bookMap: [Int: CalibreBook] = [:]
        for book in books {
            bookMap[book.id] = book
        }
        var seen = Set<Int>()
        var result: [CalibreBook] = []
        for id in ids {
            if seen.insert(id).inserted, let book = bookMap[id] {
                result.append(book)
            }
        }
        return result
    }

    func fetchBooksQueryIDsInternal(
        ids: [Int]? = nil,
        offset: Int,
        limit: Int,
        sort: SortField,
        ascending: Bool,
        query: SearchQuery,
        skipSort: Bool = false
    ) throws -> [CalibreBook] {
        try fetchBooksInternal(
            offset: offset, limit: limit,
            sort: sort, ascending: ascending,
            query: query, filter: nil,
            restrictIDs: ids,
            skipSort: skipSort
        )
    }

    // MARK: - Bulk metadata helpers

    internal func authorsInternal(for ids: [Int]) throws -> [Int: [String]] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: [String]] = [:]
        // SQLite's default SQLITE_MAX_VARIABLE_NUMBER is 999. Exceeding it while
        // iterating results crashes via `try!` in SQLite.swift's FailableIterator.
        // Chunk to stay safely under that limit regardless of how many IDs arrive.
        let chunkSize = 900
        for chunkStart in stride(from: 0, to: ids.count, by: chunkSize) {
            let chunk = Array(ids[chunkStart..<min(chunkStart + chunkSize, ids.count)])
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
                      let name   = row[1] as? String else { continue }
                let cid = Int(cidBind)
                result[cid, default: []].append(name)
            }
        }
        return result
    }

    internal func tagsInternal(for ids: [Int]) throws -> [Int: [String]] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: [String]] = [:]
        let chunkSize = 900
        for chunkStart in stride(from: 0, to: ids.count, by: chunkSize) {
            let chunk = Array(ids[chunkStart..<min(chunkStart + chunkSize, ids.count)])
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
                      let name   = row[1] as? String else { continue }
                let cid = Int(cidBind)
                result[cid, default: []].append(name)
            }
        }
        return result
    }

    internal func commentsInternal(for ids: [Int]) throws -> [Int: String] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: String] = [:]
        let chunkSize = 900
        for chunkStart in stride(from: 0, to: ids.count, by: chunkSize) {
            let chunk = Array(ids[chunkStart..<min(chunkStart + chunkSize, ids.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let sql = "SELECT book, text FROM comments WHERE book IN (\(placeholders))"
            let args = chunk.map { $0 as Binding? }
            let stmt = try db.prepare(sql, args)
            while let row = try stmt.failableNext() {
                guard let cidBind = row[0] as? Int64,
                      let text   = row[1] as? String else { continue }
                result[Int(cidBind)] = text
            }
        }
        return result
    }

    // MARK: - Date parsing

    internal func parseDate(_ string: String) -> Date? {
        if let parsedDate = isoWithFractional.date(from: string) { return parsedDate }
        if let parsedDate = isoWithoutFractional.date(from: string) { return parsedDate }
        // Calibre SQLite timestamps often use a space separator ("YYYY-MM-DD HH:MM:SS[.ffffff]+00:00")
        let normalized = string.replacingOccurrences(of: " ", with: "T")
        if normalized != string {
            if let parsedDate = isoWithFractional.date(from: normalized) { return parsedDate }
            if let parsedDate = isoWithoutFractional.date(from: normalized) { return parsedDate }
        }
        return ymdFormatter.date(from: string)
    }

    /// Fetches Calibre's `books.timestamp` (Date Added) for the given book IDs.
    func fetchDateAdded(for ids: [Int]) -> [Int: Date] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: Date] = [:]
        for start in stride(from: 0, to: ids.count, by: 900) {
            let chunk = Array(ids[start..<min(start + 900, ids.count)])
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

    /// Returns all Calibre book IDs that have an entry in `books_series_link`.
    func fetchCalibreSeriesBookIDs() -> Set<Int> {
        guard let rows = try? db.prepare("SELECT book FROM books_series_link", []).map({ $0 }) else { return [] }
        var result = Set<Int>()
        for row in rows {
            if let rawID = row[0] as? Int64 {
                result.insert(Int(rawID))
            }
        }
        return result
    }

}
