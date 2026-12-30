import Foundation
import SQLite

// MARK: - Shared tag/author/series EXISTS-subquery builders (§3, Phase 2)

/// Free, non-actor-isolated helper shared by `FilterBuilder` (drawer/popup path)
/// and `CalibreLibrarySearch` (search-bar path, an extension on the `CalibreLibrary`
/// actor). Both surfaces need the identical correlated EXISTS/NOT EXISTS subquery
/// shape for tag/author/series matching; living here as static functions on a
/// value-less enum means neither call site pays for or requires actor isolation,
/// and there is exactly one function body instead of one copy-pasted into two files.
/// See Invariant 24 in `docs/search-and-filter.md` for why the subquery shape itself
/// (correlated on `book = b.id`, no outer join) matters.
enum MatchingSubqueryBuilder {

    /// authorName is multi-valued per book (books_authors_link is a many-to-many
    /// join). A correlated EXISTS/NOT EXISTS subquery, evaluated independently per
    /// rule, is required so that two ANDed authorName rules (e.g. "contains Smith"
    /// AND "contains Jones") can each match a different author row on the same
    /// book. A single outer LEFT JOIN alias cannot do this — every rule would be
    /// forced to test the exact same joined row.
    static func authorFragment(op: FilterOperator, value: String) -> (String, [Binding?])? {
        let matcher: String
        let args: [Binding?]
        let negated: Bool
        switch op {
        case .contains:
            let escaped = LibraryQueryHelpers.escapeLikePattern(value.lowercased())
            matcher = "LOWER(a2.name) LIKE ? ESCAPE '\\'"; args = ["%\(escaped)%"]; negated = false
        case .notContains:
            let escaped = LibraryQueryHelpers.escapeLikePattern(value.lowercased())
            matcher = "LOWER(a2.name) LIKE ? ESCAPE '\\'"; args = ["%\(escaped)%"]; negated = true
        case .equals:
            matcher = "LOWER(a2.name) = ?"; args = [value.lowercased()]; negated = false
        case .notEquals:
            matcher = "LOWER(a2.name) = ?"; args = [value.lowercased()]; negated = true
        case .startsWith:
            let escaped = LibraryQueryHelpers.escapeLikePattern(value.lowercased())
            matcher = "LOWER(a2.name) LIKE ? ESCAPE '\\'"; args = ["\(escaped)%"]; negated = false
        case .matchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            matcher = "a2.name REGEXP ?"; args = ["(?i)\\b\(escaped)\\b"]; negated = false
        case .notMatchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            matcher = "a2.name REGEXP ?"; args = ["(?i)\\b\(escaped)\\b"]; negated = true
        case .matchesRegex:
            matcher = "a2.name REGEXP ?"; args = [value]; negated = false
        case .notMatchesRegex:
            matcher = "a2.name REGEXP ?"; args = [value]; negated = true
        case .ratingAtMost, .ratingAtLeast:
            // Not offered for authorName (see FilterRule.availableOperators); no valid SQL shape.
            return nil
        }
        let sub = """
            SELECT 1 FROM books_authors_link bal2
            JOIN authors a2 ON a2.id = bal2.author
            WHERE bal2.book = b.id AND \(matcher)
            """
        return (negated ? "NOT EXISTS (\(sub))" : "EXISTS (\(sub))", args)
    }

    /// Same shape as authorFragment — series is also many-to-many via
    /// books_series_link, so it needs the same correlated-subquery fix. Calibre
    /// books are usually single-series in practice, but the schema treats it as
    /// multi-valued, so this stays consistent with that.
    static func seriesFragment(op: FilterOperator, value: String) -> (String, [Binding?])? {
        let matcher: String
        let args: [Binding?]
        let negated: Bool
        switch op {
        case .contains:
            let escaped = LibraryQueryHelpers.escapeLikePattern(value.lowercased())
            matcher = "LOWER(s2.name) LIKE ? ESCAPE '\\'"; args = ["%\(escaped)%"]; negated = false
        case .notContains:
            let escaped = LibraryQueryHelpers.escapeLikePattern(value.lowercased())
            matcher = "LOWER(s2.name) LIKE ? ESCAPE '\\'"; args = ["%\(escaped)%"]; negated = true
        case .equals:
            matcher = "LOWER(s2.name) = ?"; args = [value.lowercased()]; negated = false
        case .notEquals:
            matcher = "LOWER(s2.name) = ?"; args = [value.lowercased()]; negated = true
        case .startsWith:
            let escaped = LibraryQueryHelpers.escapeLikePattern(value.lowercased())
            matcher = "LOWER(s2.name) LIKE ? ESCAPE '\\'"; args = ["\(escaped)%"]; negated = false
        case .matchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            matcher = "s2.name REGEXP ?"; args = ["(?i)\\b\(escaped)\\b"]; negated = false
        case .notMatchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            matcher = "s2.name REGEXP ?"; args = ["(?i)\\b\(escaped)\\b"]; negated = true
        case .matchesRegex:
            matcher = "s2.name REGEXP ?"; args = [value]; negated = false
        case .notMatchesRegex:
            matcher = "s2.name REGEXP ?"; args = [value]; negated = true
        case .ratingAtMost, .ratingAtLeast:
            // Not offered for series (see FilterRule.availableOperators); no valid SQL shape.
            return nil
        }
        let sub = """
            SELECT 1 FROM books_series_link bsl2
            JOIN series s2 ON s2.id = bsl2.series
            WHERE bsl2.book = b.id AND \(matcher)
            """
        return (negated ? "NOT EXISTS (\(sub))" : "EXISTS (\(sub))", args)
    }

    /// Shared tag-membership EXISTS/NOT EXISTS shape. Callers supply their own
    /// already-formatted `matcher` (e.g. with or without `LOWER()`, single or
    /// OR-joined multi-term for synonym/multi-token expansion) and matching
    /// `args`; this function only owns the correlated-subquery wrapper, not the
    /// per-caller matching semantics.
    static func tagFragment(matcher: String, args: [Binding?], negated: Bool) -> (String, [Binding?])? {
        guard !matcher.isEmpty else { return nil }
        if negated {
            return (
                "NOT EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND (\(matcher)))",
                args
            )
        }
        return (
            "EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND (\(matcher)))",
            args
        )
    }
}

// MARK: - CalibreLibrary SQL filter extension

extension CalibreLibrary {

    func allCalibreIDs() -> [Int] {
        let sql = "SELECT id FROM books ORDER BY id"
        guard let rows = try? db_prepare(sql, []) else { return [] }
        return rows.compactMap { row in (row[0] as? Int64).map(Int.init) }
    }

    // bulkCustomColumnInts moved to CalibreLibrary.swift — this is CalibreLibrary's
    // data, not a filter concern. See "Custom column discovery" section there.

    func calibreIDs(matchingRules rules: [FilterRule], conjunction: FilterConjunction,
                    wordCountFallbackMap: [Int: Int]? = nil,
                    kudosFallbackMap: [Int: Int]? = nil,
                    tagExpansions: [String: [String]] = [:]) -> [Int] {
        guard !rules.isEmpty else { return allCalibreIDs() }

        // §2a: Separate out word-count rules that need in-memory fallback.
        // sqlFragment(for:) returns nil for wordCountGT/LT when no custom column is
        // configured — those rules are handled below against wordCountFallbackMap.
        // §2.2c: kudosGT/LT mirrors this exactly, against kudosFallbackMap.
        var clauses: [String] = []
        var args: [Binding?]  = []

        for rule in rules {
            if let (clause, ruleArgs) = sqlFragment(for: rule, tagExpansions: tagExpansions) {
                clauses.append(clause)
                args.append(contentsOf: ruleArgs)
            }
        }

        // §9: Previously also added a `LEFT JOIN books_tags_link btl / tags t`
        // whenever any rule touched .tag/.rating/.warning/.category. That join
        // is dead weight: every clause for those fields is built by
        // tagMembershipFragment/ao3TagFragment as a self-contained correlated
        // EXISTS/NOT EXISTS subquery aliased btl2/t2 — nothing in this file
        // references the outer t/btl aliases. The outer join fanned every book
        // out to one row per tag (10-20x row multiplication on a 74k-book
        // library) and forced NOT EXISTS to be re-evaluated once per fanned-out
        // row instead of once per book, before SELECT DISTINCT collapsed it
        // back down — this was the dominant cost of exclude/NOT queries, not
        // the correlated-subquery mechanism itself. Removed; see fix plan §1.
        let needsCommentJoin = rules.contains { $0.field == .comment }

        var joins: [String] = []
        if needsCommentJoin {
            joins.append("LEFT JOIN comments c ON c.book = b.id")
        }

        var ids: [Int]
        if clauses.isEmpty {
            ids = allCalibreIDs()
        } else {
            let joinClause = joins.joined(separator: "\n")
            let op         = conjunction == .and ? " AND " : " OR "
            let whereClause = "WHERE " + clauses.joined(separator: op)

            let sql = """
                SELECT DISTINCT b.id FROM books b
                \(joinClause)
                \(whereClause)
                ORDER BY b.id
                """

            guard let rows = try? db_prepare(sql, args) else { return [] }
            ids = rows.compactMap { row in (row[0] as? Int64).map(Int.init) }
        }

        return ids
    }

    /// §4.3 (Phase 3): positive match set for an authorName rule, combining
    /// `book_authors` (ambrosia_meta.db, via `metaDB`) with a Calibre-side
    /// fallback for books `book_authors` doesn't cover (non-`.success`
    /// extractions, or no `metaDB` in scope at all). Always returns the
    /// *positive* matcher regardless of the rule's op sign --
    /// `matchingIDsForGroup` applies negation via `.subtracting` against the
    /// full library, the same way it already does for collection/status
    /// membership maps. That's correct here only because `book_authors` and
    /// the Calibre-side fallback query partition the full calibre_id space
    /// cleanly (every book is either covered by a `book_authors` row set or
    /// falls through to the live Calibre query, never both) -- see the plan's
    /// §4.3 for why that partition is a named precondition, not incidental.
    func authorMatchIDs(nameFragment: String, op: FilterOperator, metaDB: AmbrosiaMetaDB?) async -> Set<Int> {
        let positiveOp = op.positiveForm

        func calibreMatches(excluding coverage: Set<Int>) -> Set<Int> {
            guard let (fragment, args) = MatchingSubqueryBuilder.authorFragment(op: positiveOp, value: nameFragment) else {
                return []
            }
            let sql = "SELECT b.id FROM books b WHERE \(fragment)"
            guard let rows = try? db_prepare(sql, args) else { return [] }
            let matches = Set(rows.compactMap { row in (row[0] as? Int64).map(Int.init) })
            return coverage.isEmpty ? matches : matches.subtracting(coverage)
        }

        guard let metaDB else {
            // No ambrosia_meta.db handle in scope -- fall back to the
            // pre-Phase-3 Calibre-only behavior rather than matching nothing.
            return calibreMatches(excluding: [])
        }
        let bookAuthorsMatches = (try? await metaDB.bookAuthorMatchIDs(nameFragment: nameFragment, op: positiveOp)) ?? []
        let coverage = (try? await metaDB.existingBookAuthorsIDs()) ?? []
        return bookAuthorsMatches.union(calibreMatches(excluding: coverage))
    }

    /// Phase 4 (§5.4): positive match set for a tag/rating/warning/category
    /// rule, combining `book_tags` (ambrosia_meta.db, via `metaDB`) with a
    /// Calibre-side fallback for books `book_tags` doesn't cover -- the same
    /// dual-source-by-exclusion shape as `authorMatchIDs` just above.
    /// `ratingAtMost`/`ratingAtLeast` have no negated counterpart (they're
    /// absolute range checks, not equality), so they pass through unchanged;
    /// `.notContains`/`.notEquals` are normalized to their positive form here
    /// too, same as authorMatchIDs -- the caller (`matchingIDsForGroup`)
    /// applies negation via `.subtracting` against the full library, correct
    /// only because `book_tags` and the Calibre-side fallback partition the
    /// full calibre_id space cleanly (see `AmbrosiaMetaDB.calibreIDsWithBookTags`).
    /// `coverage`, when supplied, replaces the per-rule
    /// `calibreIDsWithBookTags()` fetch, and lets the Calibre-side fallback be
    /// skipped (no uncovered books) or limited to the uncovered ids. Both are
    /// equivalent to the subtract-coverage form because `book_tags` and the
    /// fallback partition the calibre_id space (see above).
    ///
    /// `candidates` is a restriction hint and requires `coverage` (it is ignored
    /// without it). When set, both the `book_tags` query and the Calibre
    /// fallback are limited to those ids, so the result is only guaranteed
    /// correct for ids inside `candidates` and is NOT a global match set: do
    /// not cache it. Callers intersect or subtract it against `candidates`.
    func tagFamilyMatchIDs(field: FilterField, op: FilterOperator, value: String,
                           tagExpansions: [String: [String]], metaDB: AmbrosiaMetaDB?,
                           coverage: TagCoverage? = nil,
                           candidates: Set<Int>? = nil) async -> Set<Int> {
        let positiveOp = op.positiveForm
        let tagType: String?
        switch field {
        case .rating:   tagType = "rating"
        case .warning:  tagType = "warning"
        case .category: tagType = "category"
        default:        tagType = nil  // .tag matches across all types
        }
        let terms = field == .tag ? (tagExpansions[value] ?? [value]) : [value]

        func calibreMatches(excluding coverage: Set<Int>, restrictedTo uncovered: Set<Int>? = nil) -> Set<Int> {
            let fragmentResult: (String, [Binding?])? = field == .tag
                ? expandedTagFragment(op: positiveOp, value: value, tagExpansions: tagExpansions)
                : ao3TagFragment(op: positiveOp, value: value)
            guard let (fragment, args) = fragmentResult else { return [] }
            if let uncovered {
                // Every book is covered: nothing for the fallback to answer.
                if uncovered.isEmpty { return [] }
                let restrictedSQL = "SELECT b.id FROM books b WHERE (\(fragment)) AND "
                    + SQLIDList.clause(column: "b.id")
                let restrictedArgs: [Binding?] = args + [SQLIDList.binding(Array(uncovered))]
                guard let rows = try? db_prepare(restrictedSQL, restrictedArgs) else { return [] }
                return Set(rows.compactMap { row in (row[0] as? Int64).map(Int.init) })
            }
            let sql = "SELECT b.id FROM books b WHERE \(fragment)"
            guard let rows = try? db_prepare(sql, args) else { return [] }
            let matches = Set(rows.compactMap { row in (row[0] as? Int64).map(Int.init) })
            return coverage.isEmpty ? matches : matches.subtracting(coverage)
        }

        guard let metaDB else {
            // No ambrosia_meta.db handle in scope -- fall back to the
            // pre-Phase-4 Calibre-only behavior rather than matching nothing.
            return calibreMatches(excluding: [])
        }
        let restrictedIDs: [Int]? = coverage == nil ? nil : candidates.map { Array($0) }
        let bookTagsMatches: Set<Int>
        do {
            bookTagsMatches = try await metaDB.bookTagMatchIDs(
                op: positiveOp, terms: terms, tagType: tagType,
                coverage: coverage?.covered, restrictedTo: restrictedIDs
            )
        } catch {
            recordSearchError("bookTagMatchIDs error: \(error)")
            return calibreMatches(excluding: [], restrictedTo: candidates)
        }
        if let coverage {
            let fallbackScope: Set<Int>?
            if let candidates {
                fallbackScope = coverage.uncovered.intersection(candidates)
            } else {
                fallbackScope = coverage.shouldRestrictFallback ? coverage.uncovered : nil
            }
            return bookTagsMatches.union(calibreMatches(
                excluding: coverage.covered, restrictedTo: fallbackScope
            ))
        }
        let covered = (try? await metaDB.calibreIDsWithBookTags()) ?? []
        return bookTagsMatches.union(calibreMatches(excluding: covered))
    }

    func sqlFilterClause(for expression: FilterExpression,
                         tagExpansions: [String: [String]] = [:]) -> (String, [Binding?])? {
        guard expression.isSQLPageable else { return nil }
        let completeGroups = expression.groups.filter(\.isComplete)
        var groupClauses: [String] = []
        var args: [Binding?] = []

        for group in completeGroups {
            var clauses: [String] = []
            for rule in group.completeRules {
                guard let (clause, ruleArgs) = sqlFragment(for: rule, tagExpansions: tagExpansions) else { continue }
                clauses.append(clause)
                args.append(contentsOf: ruleArgs)
            }
            if !clauses.isEmpty {
                let op = group.conjunction == .and ? " AND " : " OR "
                groupClauses.append("(\(clauses.joined(separator: op)))")
            }
        }

        guard !groupClauses.isEmpty else { return nil }
        let op = expression.groupConjunction == .and ? " AND " : " OR "
        return (groupClauses.joined(separator: op), args)
    }

    func bookCount(query: SearchQuery, filter: FilterExpression?,
                   filterTagExpansions: [String: [String]] = [:],
                   pinnedCollectionVersion: Int = 0) -> Int {
        // §Phase3: this count is SQL-level only (query + filter), not
        // visibility-filtered — it never took a visibility parameter before
        // this cache existed, so visibilityVersion is fixed at 0 here rather
        // than threaded in from callers, matching its actual semantics
        // instead of over-invalidating on every like/skip toggle.
        let cacheKey = CountCacheKey(
            querySignature: LibraryFilterDebug.summary(query: query),
            filterSignature: filter.map { LibraryFilterDebug.summary(expression: $0) } ?? "",
            tagExpansionsDigest: tagExpansionsDigest(filterTagExpansions),
            visibilityVersion: 0,
            pinnedCollectionVersion: pinnedCollectionVersion,
            queryDigest: QueryDigestBuilder.digest(query: query)
        )
        if let cached = countCache[cacheKey] { return cached }
        let start = LibraryFilterDebug.now()
        LibraryFilterDebug.log("count.start", [
            "mode": "sqlPagedDeferredCount",
            "query": LibraryFilterDebug.summary(query: query),
            "filter": filter.map { LibraryFilterDebug.summary(expression: $0) }
        ])
        do {
            let count = try _bookCount(query: query, filter: filter, filterTagExpansions: filterTagExpansions)
            LibraryFilterDebug.log("count.end", [
                "mode": "sqlPagedDeferredCount",
                "count": count,
                "elapsedMS": LibraryFilterDebug.elapsedMS(since: start)
            ])
            clearSearchError()
            countCache.set(count, for: cacheKey)
            return count
        } catch {
            let message = "bookCount(query:filter:) error: \(error)"
            #if DEBUG
            print("[CalibreLibrary] \(message)")
            #endif
            recordSearchError(message)
            return 0
        }
    }

    private func _bookCount(query: SearchQuery, filter: FilterExpression?,
                            filterTagExpansions: [String: [String]] = [:]) throws -> Int {
        var conditions: [String] = []
        var args: [Binding?] = []

        let (qClause, qArgs) = whereClause(for: query)
        if !qClause.isEmpty {
            conditions.append(qClause)
            args.append(contentsOf: qArgs)
        }
        if let filter, let (fClause, fArgs) = sqlFilterClause(for: filter, tagExpansions: filterTagExpansions) {
            conditions.append(fClause)
            args.append(contentsOf: fArgs)
        }

        let whereSQL = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        // §perf: Only join `comments` when the filter references it.
        let needsCommentJoin = filter?.groups.flatMap(\.completeRules)
            .contains { $0.field == .comment } == true
        let commentJoin = needsCommentJoin ? "LEFT JOIN comments c ON c.book = b.id" : ""
        let sql = """
            SELECT COUNT(DISTINCT b.id)
            FROM books b
            \(commentJoin)
            \(whereSQL)
            """
        let rows = try db.prepare(sql, args).map { $0 }
        return (rows.first?.first as? Int64).map(Int.init) ?? 0
    }

    // MARK: - SQL fragment builder

    private func sqlFragment(for rule: FilterRule,
                             tagExpansions: [String: [String]] = [:]) -> (String, [Binding?])? {
        let trimmedValue = rule.value.trimmingCharacters(in: .whitespaces)

        switch rule.field {

        case .title:
            return textFragment(column: "b.title", op: rule.op, value: trimmedValue)

        case .series:
            // Phase 5: evaluated in-memory against series_cache (via seriesNamesMap)
            // instead of a SQL fragment against Calibre's books_series_link/series.
            // See matchingIDsForGroup. MatchingSubqueryBuilder.seriesFragment still
            // backs the quick search-bar path in CalibreLibrarySearch.swift, which is
            // out of scope here.
            return nil

        case .comment:
            return textFragment(column: "c.text", op: rule.op, value: trimmedValue,
                                nullClause: "c.text IS NULL")

        case .authorName:
            // §4.3 (Phase 3): no longer SQL against metadata.db -- book_authors
            // lives in ambrosia_meta.db, a separate connection (§1's Option A).
            // Evaluated in-memory via CalibreLibrary.authorMatchIDs; see
            // matchingIDsForGroup and isSQLPageable above.
            return nil

        case .tag:
            // Phase 4 (§5.4): no longer SQL against metadata.db -- book_tags
            // lives in ambrosia_meta.db, a separate connection (§1's Option A).
            // Evaluated in-memory via CalibreLibrary.tagFamilyMatchIDs; see
            // matchingIDsForGroup and isSQLPageable above. expandedTagFragment
            // itself is unchanged and still used internally by
            // tagFamilyMatchIDs for the Calibre-side fallback query.
            return nil
        case .rating:
            return nil
        case .warning:
            return nil
        case .category:
            return nil
        case .firstRelationship, .firstCharacter, .relationshipCount:
            return nil

        case .wordCountGT, .wordCountLT, .kudosGT, .kudosLT:
            return nil

        case .crossover:
            // Evaluated in-memory; never produce a SQL fragment.
            return nil

        case .collection, .status, .fulltext:
            return nil
        }
    }

    // MARK: - Fragment helpers

    private func textFragment(column: String, op: FilterOperator, value: String,
                              nullClause: String? = nil) -> (String, [Binding?])? {
        let null = nullClause.map { "(\($0) OR " } ?? ""
        let end  = nullClause != nil ? ")" : ""
        switch op {
        case .contains:
            let escaped = LibraryQueryHelpers.escapeLikePattern(value)
            return ("\(column) LIKE ? ESCAPE '\\'", ["%\(escaped)%"])
        case .notContains:
            let escaped = LibraryQueryHelpers.escapeLikePattern(value)
            return ("\(null)\(column) NOT LIKE ? ESCAPE '\\'\(end)", ["%\(escaped)%"])
        case .equals:
            return ("\(column) = ?", [value])
        case .notEquals:
            return ("\(null)\(column) != ?\(end)", [value])
        case .startsWith:
            let escaped = LibraryQueryHelpers.escapeLikePattern(value)
            return ("\(column) LIKE ? ESCAPE '\\'", ["\(escaped)%"])
        case .matchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            return ("\(column) REGEXP ?", ["(?i)\\b\(escaped)\\b"])
        case .notMatchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            return ("\(null)NOT (\(column) REGEXP ?)\(end)", ["(?i)\\b\(escaped)\\b"])
        case .matchesRegex:
            return ("\(column) REGEXP ?", [value])
        case .notMatchesRegex:
            return ("\(null)NOT (\(column) REGEXP ?)\(end)", [value])
        case .ratingAtMost, .ratingAtLeast:
            return ("\(column) = ?", [value])
        }
    }

    private func expandedTagFragment(op: FilterOperator, value: String,
                                     tagExpansions: [String: [String]]) -> (String, [Binding?])? {
        let terms = tagExpansions[value] ?? [value]
        let matcher: String
        let args: [Binding?]

        switch op {
        case .contains:
            matcher = terms.map { _ in "t2.name LIKE ? ESCAPE '\\'" }.joined(separator: " OR ")
            args = terms.map { "%\(LibraryQueryHelpers.escapeLikePattern($0))%" as Binding? }
            return tagMembershipFragment(matcher: matcher, args: args, negated: false)
        case .notContains:
            matcher = terms.map { _ in "t2.name LIKE ? ESCAPE '\\'" }.joined(separator: " OR ")
            args = terms.map { "%\(LibraryQueryHelpers.escapeLikePattern($0))%" as Binding? }
            return tagMembershipFragment(matcher: matcher, args: args, negated: true)
        case .equals, .ratingAtMost, .ratingAtLeast:
            matcher = terms.map { _ in "LOWER(t2.name) = ?" }.joined(separator: " OR ")
            args = terms.map { $0.lowercased() as Binding? }
            return tagMembershipFragment(matcher: matcher, args: args, negated: false)
        case .notEquals:
            matcher = terms.map { _ in "LOWER(t2.name) = ?" }.joined(separator: " OR ")
            args = terms.map { $0.lowercased() as Binding? }
            return tagMembershipFragment(matcher: matcher, args: args, negated: true)
        case .startsWith:
            matcher = terms.map { _ in "t2.name LIKE ? ESCAPE '\\'" }.joined(separator: " OR ")
            args = terms.map { "\(LibraryQueryHelpers.escapeLikePattern($0))%" as Binding? }
            return tagMembershipFragment(matcher: matcher, args: args, negated: false)
        case .matchesWord:
            let escaped = terms.map { NSRegularExpression.escapedPattern(for: $0) }
            matcher = escaped.map { _ in "t2.name REGEXP ?" }.joined(separator: " OR ")
            args = escaped.map { "(?i)\\b\($0)\\b" as Binding? }
            return tagMembershipFragment(matcher: matcher, args: args, negated: false)
        case .notMatchesWord:
            let escaped = terms.map { NSRegularExpression.escapedPattern(for: $0) }
            matcher = escaped.map { _ in "t2.name REGEXP ?" }.joined(separator: " OR ")
            args = escaped.map { "(?i)\\b\($0)\\b" as Binding? }
            return tagMembershipFragment(matcher: matcher, args: args, negated: true)
        case .matchesRegex:
            matcher = terms.map { _ in "t2.name REGEXP ?" }.joined(separator: " OR ")
            args = terms.map { $0 as Binding? }
            return tagMembershipFragment(matcher: matcher, args: args, negated: false)
        case .notMatchesRegex:
            matcher = terms.map { _ in "t2.name REGEXP ?" }.joined(separator: " OR ")
            args = terms.map { $0 as Binding? }
            return tagMembershipFragment(matcher: matcher, args: args, negated: true)
        }
    }

    /// §8: Rewritten from NOT IN subquery to correlated NOT EXISTS.
    ///
    /// The old shape:
    ///   b.id NOT IN (SELECT book FROM books_tags_link btl2 JOIN tags t2 ... WHERE ...)
    /// Forces SQLite to materialise the entire matching-book set and anti-join against
    /// all of `books`. Leading-wildcard LIKE cannot use any index, so this is a full
    /// scan of `tags` per evaluation — doubly expensive for synonyms.
    ///
    /// The new shape:
    ///   NOT EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ... WHERE btl2.book = b.id AND ...)
    /// Correlates on `btl2.book = b.id` so SQLite can use the index on
    /// `books_tags_link(book)` to seek directly to each book's tag rows. This mirrors
    /// the EXISTS shape already used for positive tag matching in CalibreLibrarySearch.swift.
    private func tagMembershipFragment(matcher: String,
                                       args: [Binding?],
                                       negated: Bool) -> (String, [Binding?])? {
        MatchingSubqueryBuilder.tagFragment(matcher: matcher, args: args, negated: negated)
    }

    /// §8: All negative ao3TagFragment branches use correlated NOT EXISTS, matching
    /// the pattern established for general tags in tagMembershipFragment. This avoids
    /// materialising the full matching-book set for the anti-join.
    private func ao3TagFragment(op: FilterOperator, value: String) -> (String, [Binding?])? {
        switch op {
        case .equals:
            return MatchingSubqueryBuilder.tagFragment(matcher: "LOWER(t2.name) = ?", args: [value.lowercased()], negated: false)
        case .notEquals:
            return MatchingSubqueryBuilder.tagFragment(matcher: "LOWER(t2.name) = ?", args: [value.lowercased()], negated: true)
        case .contains:
            let escaped = LibraryQueryHelpers.escapeLikePattern(value)
            return MatchingSubqueryBuilder.tagFragment(matcher: "t2.name LIKE ? ESCAPE '\\'", args: ["%\(escaped)%"], negated: false)
        case .notContains:
            let escaped = LibraryQueryHelpers.escapeLikePattern(value)
            return MatchingSubqueryBuilder.tagFragment(matcher: "t2.name LIKE ? ESCAPE '\\'", args: ["%\(escaped)%"], negated: true)
        case .startsWith:
            let escaped = LibraryQueryHelpers.escapeLikePattern(value)
            return MatchingSubqueryBuilder.tagFragment(matcher: "t2.name LIKE ? ESCAPE '\\'", args: ["\(escaped)%"], negated: false)
        case .matchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            return MatchingSubqueryBuilder.tagFragment(matcher: "t2.name REGEXP ?", args: ["(?i)\\b\(escaped)\\b"], negated: false)
        case .notMatchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            return MatchingSubqueryBuilder.tagFragment(matcher: "t2.name REGEXP ?", args: ["(?i)\\b\(escaped)\\b"], negated: true)
        case .matchesRegex:
            return MatchingSubqueryBuilder.tagFragment(matcher: "t2.name REGEXP ?", args: [value], negated: false)
        case .notMatchesRegex:
            return MatchingSubqueryBuilder.tagFragment(matcher: "t2.name REGEXP ?", args: [value], negated: true)

        case .ratingAtMost:
            guard let rating = AO3Rating(rawValue: value) else {
                return ao3TagFragment(op: .equals, value: value)
            }
            let higher = rating.higherRatings
            if higher.isEmpty {
                return ("1 = 1", [])
            }
            let placeholders = higher.map { _ in "?" }.joined(separator: ", ")
            let args: [Binding?] = higher.map { $0.rawValue as Binding? }
            return MatchingSubqueryBuilder.tagFragment(matcher: "t2.name IN (\(placeholders))", args: args, negated: true)

        case .ratingAtLeast:
            guard let rating = AO3Rating(rawValue: value) else {
                return ao3TagFragment(op: .equals, value: value)
            }
            guard let myLevel = rating.level else {
                return ao3TagFragment(op: .equals, value: value)
            }
            let qualified = AO3Rating.allCases.filter { ($0.level ?? 0) >= myLevel }
            if qualified.isEmpty { return ("0 = 1", []) }
            let placeholders = qualified.map { _ in "?" }.joined(separator: ", ")
            let args: [Binding?] = qualified.map { $0.rawValue as Binding? }
            return MatchingSubqueryBuilder.tagFragment(matcher: "t2.name IN (\(placeholders))", args: args, negated: false)
        }
    }

    internal func db_prepare(_ sql: String, _ args: [Binding?]) throws -> [[Binding?]] {
        return try db.prepare(sql, args).map { $0 }
    }
}
