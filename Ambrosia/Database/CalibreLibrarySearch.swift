import SQLite
import Foundation

// MARK: - Search query integration

extension CalibreLibrary {

    // MARK: - WHERE clause builder for SearchQuery

    /// Translates a `SearchQuery` into a SQL WHERE fragment and binding args.
    /// Caller is responsible for prepending "WHERE " when the clause is non-empty.
    func whereClause(for query: SearchQuery) -> (String, [Binding?]) {
        var clauses: [String] = []
        var args: [Binding?]  = []

        // FTS-matched IDs take priority over plain terms
        if let ftsIDs = query.ftsMatchedIDs {
            if ftsIDs.isEmpty {
                clauses.append("0 = 1")
            } else {
                clauses.append(SQLIDList.clause(column: "b.id"))
                args.append(SQLIDList.binding(ftsIDs))
            }
        } else if !query.plainTerms.isEmpty {
            let joined = query.plainTerms.joined(separator: " ")
            let (fuzzyClause, fuzzyArgs) = CalibreLibrary.fuzzyTitleCondition(for: joined)
            clauses.append(fuzzyClause)
            args.append(contentsOf: fuzzyArgs)
        }

        appendInclusionClauses(for: query, clauses: &clauses, args: &args)
        appendExclusionClauses(for: query, clauses: &clauses, args: &args)

        if clauses.isEmpty { return ("", []) }
        return (clauses.joined(separator: " AND "), args)
    }

    private func appendInclusionClauses(
        for query: SearchQuery,
        clauses: inout [String],
        args: inout [Binding?]
    ) {
        for (index, term) in query.tagTerms.enumerated() {
            let mode = query.scopedTagTerms.indices.contains(index) ? query.scopedTagTerms[index].mode : .contains
            switch mode {
            case .exact:
                clauses.append(
                    "EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND LOWER(t2.name) = ?)"
                )
                args.append(term.lowercased())
            case .regex:
                clauses.append(
                    "EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND t2.name REGEXP ?)"
                )
                args.append(term)
            case .word:
                let escaped = NSRegularExpression.escapedPattern(for: term)
                clauses.append(
                    "EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND t2.name REGEXP ?)"
                )
                args.append("(?i)\\b\(escaped)\\b")
            case .contains:
                let expandedTerms = query.expandedTagTerms[term] ?? [term]
                let matcher = expandedTerms.map { _ in "LOWER(t2.name) LIKE ? ESCAPE '\\'" }.joined(separator: " OR ")
                let termArgs: [Binding?] = expandedTerms.map {
                    "%\(LibraryQueryHelpers.escapeLikePattern($0.lowercased()))%" as Binding?
                }
                if let (clause, fragArgs) = MatchingSubqueryBuilder.tagFragment(matcher: matcher, args: termArgs, negated: false) {
                    clauses.append(clause)
                    args.append(contentsOf: fragArgs)
                }
            }
        }

        for (index, term) in query.authorTerms.enumerated() {
            let mode = query.scopedAuthorTerms.indices.contains(index) ? query.scopedAuthorTerms[index].mode : .contains
            let op: FilterOperator
            switch mode {
            case .exact: op = .equals
            case .regex: op = .matchesRegex
            case .word:  op = .matchesWord
            case .contains: op = .contains
            }
            if let (clause, fragArgs) = MatchingSubqueryBuilder.authorFragment(op: op, value: term) {
                clauses.append(clause)
                args.append(contentsOf: fragArgs)
            }
        }

        for (index, term) in query.titleTerms.enumerated() {
            let mode = query.scopedTitleTerms.indices.contains(index) ? query.scopedTitleTerms[index].mode : .contains
            switch mode {
            case .exact:
                clauses.append("LOWER(b.title) = ?")
                args.append(term.lowercased())
            case .regex:
                clauses.append("b.title REGEXP ?")
                args.append(term)
            case .word:
                let escaped = NSRegularExpression.escapedPattern(for: term)
                clauses.append("b.title REGEXP ?")
                args.append("(?i)\\b\(escaped)\\b")
            case .contains:
                clauses.append("LOWER(b.title) LIKE ? ESCAPE '\\'")
                args.append("%\(LibraryQueryHelpers.escapeLikePattern(term.lowercased()))%")
            }
        }

        for (index, term) in query.seriesTerms.enumerated() {
            let mode = query.scopedSeriesTerms.indices.contains(index) ? query.scopedSeriesTerms[index].mode : .contains
            let op: FilterOperator
            switch mode {
            case .exact: op = .equals
            case .regex: op = .matchesRegex
            case .word:  op = .matchesWord
            case .contains: op = .contains
            }
            if let (clause, fragArgs) = MatchingSubqueryBuilder.seriesFragment(op: op, value: term) {
                clauses.append(clause)
                args.append(contentsOf: fragArgs)
            }
        }
    }

    private func appendExclusionClauses(
        for query: SearchQuery,
        clauses: inout [String],
        args: inout [Binding?]
    ) {
        for (index, term) in query.excludedTagTerms.enumerated() {
            let mode = query.scopedExcludedTagTerms.indices.contains(index) ? query.scopedExcludedTagTerms[index].mode : .contains
            switch mode {
            case .exact:
                clauses.append(
                    "NOT EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND LOWER(t2.name) = ?)"
                )
                args.append(term.lowercased())
            case .regex:
                clauses.append(
                    "NOT EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND t2.name REGEXP ?)"
                )
                args.append(term)
            case .word:
                let escaped = NSRegularExpression.escapedPattern(for: term)
                clauses.append(
                    "NOT EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND t2.name REGEXP ?)"
                )
                args.append("(?i)\\b\(escaped)\\b")
            case .contains:
                let expandedTerms = query.expandedTagTerms[term] ?? [term]
                let matcher = expandedTerms.map { _ in "LOWER(t2.name) LIKE ? ESCAPE '\\'" }.joined(separator: " OR ")
                let termArgs: [Binding?] = expandedTerms.map {
                    "%\(LibraryQueryHelpers.escapeLikePattern($0.lowercased()))%" as Binding?
                }
                if let (clause, fragArgs) = MatchingSubqueryBuilder.tagFragment(matcher: matcher, args: termArgs, negated: true) {
                    clauses.append(clause)
                    args.append(contentsOf: fragArgs)
                }
            }
        }

        for (index, term) in query.excludedAuthorTerms.enumerated() {
            let mode = query.scopedExcludedAuthorTerms.indices.contains(index) ? query.scopedExcludedAuthorTerms[index].mode : .contains
            switch mode {
            case .exact:
                clauses.append(
                    "NOT EXISTS (SELECT 1 FROM books_authors_link bal2 JOIN authors a2 "
                        + "ON a2.id = bal2.author WHERE bal2.book = b.id AND LOWER(a2.name) = ?)"
                )
                args.append(term.lowercased())
            case .regex:
                clauses.append(
                    "NOT EXISTS (SELECT 1 FROM books_authors_link bal2 JOIN authors a2 "
                        + "ON a2.id = bal2.author WHERE bal2.book = b.id AND a2.name REGEXP ?)"
                )
                args.append(term)
            case .word:
                let escaped = NSRegularExpression.escapedPattern(for: term)
                clauses.append(
                    "NOT EXISTS (SELECT 1 FROM books_authors_link bal2 JOIN authors a2 "
                        + "ON a2.id = bal2.author WHERE bal2.book = b.id AND a2.name REGEXP ?)"
                )
                args.append("(?i)\\b\(escaped)\\b")
            case .contains:
                if let (clause, fragArgs) = MatchingSubqueryBuilder.authorFragment(op: .notContains, value: term) {
                    clauses.append(clause)
                    args.append(contentsOf: fragArgs)
                }
            }
        }

        for (index, term) in query.excludedTitleTerms.enumerated() {
            let mode = query.scopedExcludedTitleTerms.indices.contains(index) ? query.scopedExcludedTitleTerms[index].mode : .contains
            switch mode {
            case .exact:
                clauses.append("LOWER(b.title) != ?")
                args.append(term.lowercased())
            case .regex:
                clauses.append("NOT (b.title REGEXP ?)")
                args.append(term)
            case .word:
                let escaped = NSRegularExpression.escapedPattern(for: term)
                clauses.append("NOT (b.title REGEXP ?)")
                args.append("(?i)\\b\(escaped)\\b")
            case .contains:
                clauses.append("LOWER(b.title) NOT LIKE ? ESCAPE '\\'")
                args.append("%\(LibraryQueryHelpers.escapeLikePattern(term.lowercased()))%")
            }
        }

        for (index, term) in query.excludedSeriesTerms.enumerated() {
            let mode = query.scopedExcludedSeriesTerms.indices.contains(index) ? query.scopedExcludedSeriesTerms[index].mode : .contains
            switch mode {
            case .exact:
                clauses.append(
                    "NOT EXISTS (SELECT 1 FROM books_series_link bsl2 JOIN series s2 "
                        + "ON s2.id = bsl2.series WHERE bsl2.book = b.id AND LOWER(s2.name) = ?)"
                )
                args.append(term.lowercased())
            case .regex:
                clauses.append(
                    "NOT EXISTS (SELECT 1 FROM books_series_link bsl2 JOIN series s2 "
                        + "ON s2.id = bsl2.series WHERE bsl2.book = b.id AND s2.name REGEXP ?)"
                )
                args.append(term)
            case .word:
                let escaped = NSRegularExpression.escapedPattern(for: term)
                clauses.append(
                    "NOT EXISTS (SELECT 1 FROM books_series_link bsl2 JOIN series s2 "
                        + "ON s2.id = bsl2.series WHERE bsl2.book = b.id AND s2.name REGEXP ?)"
                )
                args.append("(?i)\\b\(escaped)\\b")
            case .contains:
                if let (clause, fragArgs) = MatchingSubqueryBuilder.seriesFragment(op: .notContains, value: term) {
                    clauses.append(clause)
                    args.append(contentsOf: fragArgs)
                }
            }
        }
    }

    // MARK: - Count queries using SearchQuery

    func bookCount(query: SearchQuery) -> Int {
        do {
            let count = try _bookCount(query: query)
            clearSearchError()
            return count
        } catch {
            let message = "bookCount(query:) error: \(error)"
            #if DEBUG
            print("[CalibreLibrary] \(message)")
            #endif
            recordSearchError(message)
            return 0
        }
    }

    private func _bookCount(query: SearchQuery) throws -> Int {
        let (qClause, qArgs) = whereClause(for: query)
        let whereSQL = qClause.isEmpty ? "" : "WHERE \(qClause)"
        let sql = """
            SELECT COUNT(DISTINCT b.id)
            FROM books b
            \(whereSQL)
            """
        let rows = try db.prepare(sql, qArgs).map { $0 }
        return (rows.first?.first as? Int64).map(Int.init) ?? 0
    }

    // MARK: - Autocomplete suggestion queries

    /// Returns structured tag matches with match class, tag type, and link frequency.
    /// Fast nonisolated path reads from `suggestionStore` snapshot off-actor.
    nonisolated func tagMatches(prefix: String, limit: Int = 8, roleMask: UInt8? = nil) async -> [SuggestionMatch] {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let snapshot = suggestionStore.tagSnapshot {
            return snapshot.search(query: trimmed, limit: limit, roleMask: roleMask)
        }
        return await _tagSuggestionsFallback(prefix: trimmed, limit: limit)
    }

    /// Returns structured author matches with match class and link frequency.
    nonisolated func authorMatches(prefix: String, limit: Int = 8) async -> [SuggestionMatch] {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let snapshot = suggestionStore.authorSnapshot {
            return snapshot.search(query: trimmed, limit: limit)
        }
        return await _authorSuggestionsFallback(prefix: trimmed, limit: limit)
    }

    /// Returns structured series matches with match class and link frequency.
    nonisolated func seriesMatches(prefix: String, limit: Int = 8) async -> [SuggestionMatch] {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let snapshot = suggestionStore.seriesSnapshot {
            return snapshot.search(query: trimmed, limit: limit)
        }
        return await _seriesSuggestionsFallback(prefix: trimmed, limit: limit)
    }

    /// Title suggestions querying SQLite directly with LIKE metacharacter escaping.
    func titleSuggestions(prefix: String, limit: Int = 8) -> [String] {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let escaped = Self.escapeLikePattern(trimmed.lowercased())
        let sql = "SELECT title FROM books WHERE LOWER(title) LIKE ? ESCAPE '\\' ORDER BY title LIMIT ?"
        let rows = queryRowsBestEffort(sql, bindings: ["%\(escaped)%", limit])
        return rows.compactMap { $0[0] as? String }
    }

    // MARK: - Isolated SQLite Fallbacks (used during initial warm-up)

    private func _tagSuggestionsFallback(prefix: String, limit: Int) -> [SuggestionMatch] {
        let escaped = Self.escapeLikePattern(prefix.lowercased())
        let sql = """
            SELECT t.name, COUNT(btl.book) AS freq
            FROM tags t
            JOIN books_tags_link btl ON btl.tag = t.id
            WHERE LOWER(t.name) LIKE ? ESCAPE '\\'
            GROUP BY t.id
            ORDER BY freq DESC
            LIMIT ?
            """
        let rows = queryRowsBestEffort(sql, bindings: ["%\(escaped)%", limit])
        return rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let freq = (row[1] as? Int64).map(Int.init) ?? 1
            return SuggestionMatch(value: name, matchClass: .substring, frequency: freq)
        }
    }

    private func _authorSuggestionsFallback(prefix: String, limit: Int) -> [SuggestionMatch] {
        let escaped = Self.escapeLikePattern(prefix.lowercased())
        let sql = """
            SELECT a.name, COUNT(bal.book) AS freq
            FROM authors a
            JOIN books_authors_link bal ON bal.author = a.id
            WHERE LOWER(a.name) LIKE ? ESCAPE '\\'
            GROUP BY a.id
            ORDER BY freq DESC
            LIMIT ?
            """
        let rows = queryRowsBestEffort(sql, bindings: ["%\(escaped)%", limit])
        return rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let freq = (row[1] as? Int64).map(Int.init) ?? 1
            return SuggestionMatch(value: name, matchClass: .substring, frequency: freq)
        }
    }

    private func _seriesSuggestionsFallback(prefix: String, limit: Int) -> [SuggestionMatch] {
        let escaped = Self.escapeLikePattern(prefix.lowercased())
        let sql = """
            SELECT s.name, COUNT(bsl.book) AS freq
            FROM series s
            JOIN books_series_link bsl ON bsl.series = s.id
            WHERE LOWER(s.name) LIKE ? ESCAPE '\\'
            GROUP BY s.id
            ORDER BY freq DESC
            LIMIT ?
            """
        let rows = queryRowsBestEffort(sql, bindings: ["%\(escaped)%", limit])
        return rows.compactMap { row in
            guard let name = row[0] as? String else { return nil }
            let freq = (row[1] as? Int64).map(Int.init) ?? 1
            return SuggestionMatch(value: name, matchClass: .substring, frequency: freq)
        }
    }

    private func queryRowsBestEffort(_ sql: String, bindings: [Binding?]) -> [[Binding?]] {
        do {
            return try db.prepare(sql, bindings).map { $0 }
        } catch {
            #if DEBUG
            print("[CalibreLibrarySearch] suggestion fallback query failed: \(error)")
            #endif
            return []
        }
    }

    private static func escapeLikePattern(_ pattern: String) -> String {
        LibraryQueryHelpers.escapeLikePattern(pattern)
    }
}
