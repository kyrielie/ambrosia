// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure SQL WHERE-clause and fuzzy-title condition builder for `SearchQuery`.
public enum CalibreSearchSQLBuilder {

    public static let maxTrigramsPerWord = 6
    public static let fuzzyWordCountLimit = 5

    public static func fuzzyTitleCondition(for query: String) -> SQLFragment {
        let words = query
            .lowercased()
            .components(separatedBy: .whitespaces)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { $0.count >= 2 }

        guard !words.isEmpty else { return SQLFragment(sql: "1=1", args: []) }

        var clauses: [String] = []
        var args: [SQLParameter] = []

        let useFuzzyMatching = words.count <= fuzzyWordCountLimit

        for word in words {
            if useFuzzyMatching && word.count >= 5 {
                let sampled = trigrams(for: word)
                let trigramClauses = sampled.map { _ in "LOWER(b.title) LIKE ?" }
                    .joined(separator: " OR ")
                let exactClause = "LOWER(b.title) LIKE ?"
                clauses.append("(\(exactClause) OR \(trigramClauses))")
                args.append(.text("%\(word)%"))
                for trigram in sampled { args.append(.text("%\(trigram)%")) }
            } else {
                clauses.append("LOWER(b.title) LIKE ?")
                args.append(.text("%\(word)%"))
            }
        }

        return SQLFragment(sql: clauses.joined(separator: " AND "), args: args)
    }

    public static func trigrams(for word: String) -> [String] {
        let chars = Array(word)
        guard chars.count >= 3 else { return [word] }
        let allTrigrams = (0...(chars.count - 3)).map { String(chars[$0..<$0 + 3]) }
        guard allTrigrams.count > maxTrigramsPerWord else { return allTrigrams }
        let stride = Double(allTrigrams.count) / Double(maxTrigramsPerWord)
        var sampled: [String] = []
        var seenIndices = Set<Int>()
        for sampleIndex in 0..<maxTrigramsPerWord {
            let index = min(Int(Double(sampleIndex) * stride), allTrigrams.count - 1)
            if seenIndices.insert(index).inserted { sampled.append(allTrigrams[index]) }
        }
        return sampled
    }

    /// Translates a `SearchQuery` into a SQL WHERE fragment and parameter list.
    /// When `query.ftsMatchedIDs` is non-empty, callers supply `ftsIDListFragment`
    /// (for example using `SQLIDList` in the app target).
    public static func whereClause(
        for query: SearchQuery,
        ftsIDListFragment: SQLFragment? = nil
    ) -> SQLFragment {
        var clauses: [String] = []
        var args: [SQLParameter] = []

        if let ftsIDs = query.ftsMatchedIDs {
            if ftsIDs.isEmpty {
                clauses.append("0 = 1")
            } else if let ftsIDListFragment {
                clauses.append(ftsIDListFragment.sql)
                args.append(contentsOf: ftsIDListFragment.args)
            }
        } else if !query.plainTerms.isEmpty {
            let joined = query.plainTerms.joined(separator: " ")
            let fuzzy = fuzzyTitleCondition(for: joined)
            clauses.append(fuzzy.sql)
            args.append(contentsOf: fuzzy.args)
        }

        appendInclusionClauses(for: query, clauses: &clauses, args: &args)
        appendExclusionClauses(for: query, clauses: &clauses, args: &args)

        if clauses.isEmpty { return SQLFragment(sql: "", args: []) }
        return SQLFragment(sql: clauses.joined(separator: " AND "), args: args)
    }

    private static func appendInclusionClauses(
        for query: SearchQuery,
        clauses: inout [String],
        args: inout [SQLParameter]
    ) {
        for (index, term) in query.tagTerms.enumerated() {
            let mode = query.scopedTagTerms.indices.contains(index) ? query.scopedTagTerms[index].mode : .contains
            switch mode {
            case .exact:
                clauses.append(
                    "EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND LOWER(t2.name) = ?)"
                )
                args.append(.text(term.lowercased()))
            case .regex:
                clauses.append(
                    "EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND t2.name REGEXP ?)"
                )
                args.append(.text(term))
            case .word:
                let escaped = NSRegularExpression.escapedPattern(for: term)
                clauses.append(
                    "EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND t2.name REGEXP ?)"
                )
                args.append(.text("(?i)\\b\(escaped)\\b"))
            case .contains:
                let expandedTerms = query.expandedTagTerms[term] ?? [term]
                let matcher = expandedTerms.map { _ in "LOWER(t2.name) LIKE ? ESCAPE '\\'" }.joined(separator: " OR ")
                let termArgs: [SQLParameter] = expandedTerms.map {
                    .text("%\(SQLFragment.escapeLikePattern($0.lowercased()))%")
                }
                if let frag = CalibreFilterSQLBuilder.tagFragment(matcher: matcher, args: termArgs, negated: false) {
                    clauses.append(frag.sql)
                    args.append(contentsOf: frag.args)
                }
            }
        }

        for (index, term) in query.authorTerms.enumerated() {
            let mode = query.scopedAuthorTerms.indices.contains(index) ? query.scopedAuthorTerms[index].mode : .contains
            let op: FilterOperator
            switch mode {
            case .exact: op = .equals
            case .regex: op = .matchesRegex
            case .word: op = .matchesWord
            case .contains: op = .contains
            }
            if let frag = CalibreFilterSQLBuilder.authorFragment(op: op, value: term) {
                clauses.append(frag.sql)
                args.append(contentsOf: frag.args)
            }
        }

        for (index, term) in query.titleTerms.enumerated() {
            let mode = query.scopedTitleTerms.indices.contains(index) ? query.scopedTitleTerms[index].mode : .contains
            switch mode {
            case .exact:
                clauses.append("LOWER(b.title) = ?")
                args.append(.text(term.lowercased()))
            case .regex:
                clauses.append("b.title REGEXP ?")
                args.append(.text(term))
            case .word:
                let escaped = NSRegularExpression.escapedPattern(for: term)
                clauses.append("b.title REGEXP ?")
                args.append(.text("(?i)\\b\(escaped)\\b"))
            case .contains:
                clauses.append("LOWER(b.title) LIKE ? ESCAPE '\\'")
                args.append(.text("%\(SQLFragment.escapeLikePattern(term.lowercased()))%"))
            }
        }

        for (index, term) in query.seriesTerms.enumerated() {
            let mode = query.scopedSeriesTerms.indices.contains(index) ? query.scopedSeriesTerms[index].mode : .contains
            let op: FilterOperator
            switch mode {
            case .exact: op = .equals
            case .regex: op = .matchesRegex
            case .word: op = .matchesWord
            case .contains: op = .contains
            }
            if let frag = CalibreFilterSQLBuilder.seriesFragment(op: op, value: term) {
                clauses.append(frag.sql)
                args.append(contentsOf: frag.args)
            }
        }
    }

    private static func appendExclusionClauses(
        for query: SearchQuery,
        clauses: inout [String],
        args: inout [SQLParameter]
    ) {
        for (index, term) in query.excludedTagTerms.enumerated() {
            let mode = query.scopedExcludedTagTerms.indices.contains(index) ? query.scopedExcludedTagTerms[index].mode : .contains
            switch mode {
            case .exact:
                clauses.append(
                    "NOT EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND LOWER(t2.name) = ?)"
                )
                args.append(.text(term.lowercased()))
            case .regex:
                clauses.append(
                    "NOT EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND t2.name REGEXP ?)"
                )
                args.append(.text(term))
            case .word:
                let escaped = NSRegularExpression.escapedPattern(for: term)
                clauses.append(
                    "NOT EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND t2.name REGEXP ?)"
                )
                args.append(.text("(?i)\\b\(escaped)\\b"))
            case .contains:
                let expandedTerms = query.expandedTagTerms[term] ?? [term]
                let matcher = expandedTerms.map { _ in "LOWER(t2.name) LIKE ? ESCAPE '\\'" }.joined(separator: " OR ")
                let termArgs: [SQLParameter] = expandedTerms.map {
                    .text("%\(SQLFragment.escapeLikePattern($0.lowercased()))%")
                }
                if let frag = CalibreFilterSQLBuilder.tagFragment(matcher: matcher, args: termArgs, negated: true) {
                    clauses.append(frag.sql)
                    args.append(contentsOf: frag.args)
                }
            }
        }

        for (index, term) in query.excludedAuthorTerms.enumerated() {
            let mode = query.scopedExcludedAuthorTerms.indices.contains(index) ? query.scopedExcludedAuthorTerms[index].mode : .contains
            let op: FilterOperator
            switch mode {
            case .exact: op = .notEquals
            case .regex: op = .notMatchesRegex
            case .word: op = .notMatchesWord
            case .contains: op = .notContains
            }
            if let frag = CalibreFilterSQLBuilder.authorFragment(op: op, value: term) {
                clauses.append(frag.sql)
                args.append(contentsOf: frag.args)
            }
        }

        for (index, term) in query.excludedTitleTerms.enumerated() {
            let mode = query.scopedExcludedTitleTerms.indices.contains(index) ? query.scopedExcludedTitleTerms[index].mode : .contains
            switch mode {
            case .exact:
                clauses.append("LOWER(b.title) != ?")
                args.append(.text(term.lowercased()))
            case .regex:
                clauses.append("NOT (b.title REGEXP ?)")
                args.append(.text(term))
            case .word:
                let escaped = NSRegularExpression.escapedPattern(for: term)
                clauses.append("NOT (b.title REGEXP ?)")
                args.append(.text("(?i)\\b\(escaped)\\b"))
            case .contains:
                clauses.append("LOWER(b.title) NOT LIKE ? ESCAPE '\\'")
                args.append(.text("%\(SQLFragment.escapeLikePattern(term.lowercased()))%"))
            }
        }

        for (index, term) in query.excludedSeriesTerms.enumerated() {
            let mode = query.scopedExcludedSeriesTerms.indices.contains(index) ? query.scopedExcludedSeriesTerms[index].mode : .contains
            let op: FilterOperator
            switch mode {
            case .exact: op = .notEquals
            case .regex: op = .notMatchesRegex
            case .word: op = .notMatchesWord
            case .contains: op = .notContains
            }
            if let frag = CalibreFilterSQLBuilder.seriesFragment(op: op, value: term) {
                clauses.append(frag.sql)
                args.append(contentsOf: frag.args)
            }
        }
    }
}
