import Foundation

// MARK: - SearchQuery

/// Structured result of parsing a free-form search string.
///
/// Supported prefix syntax:
///   tag:<value>      → filter by tag (whole remainder is the value)
///   author:<value>   → filter by author
///   title:<value>    → filter by title
///   series:<value>   → filter by series
///   status:<value>   → filter by AO3 completion status
///   fulltext:<value> → search EPUB body text
///   <plain text>     → fuzzy title search
///
/// Only ONE prefix token is expected per search string. When the user commits
/// a token (Return or suggestion tap), it is immediately translated into a
/// FilterRule and the search field is cleared. The parser is also used to
/// detect the active prefix while the user is still typing, to drive suggestions.
public struct SearchQuery: Sendable {
    public let tagTerms: [String]
    public let authorTerms: [String]
    public let titleTerms: [String]
    public let seriesTerms: [String]
    public let statusTerms: [String]
    public let fulltextPhrase: String?
    public var plainTerms: [String]

    public var scopedTagTerms: [SearchTerm] = []
    public var scopedAuthorTerms: [SearchTerm] = []
    public var scopedTitleTerms: [SearchTerm] = []
    public var scopedSeriesTerms: [SearchTerm] = []
    public var semanticPhrase: String?

    public var excludedTagTerms: [String] = []
    public var excludedAuthorTerms: [String] = []
    public var excludedTitleTerms: [String] = []
    public var excludedSeriesTerms: [String] = []
    public var scopedExcludedTagTerms: [SearchTerm] = []
    public var scopedExcludedAuthorTerms: [SearchTerm] = []
    public var scopedExcludedTitleTerms: [SearchTerm] = []
    public var scopedExcludedSeriesTerms: [SearchTerm] = []
    public var wordCountGT: Int?
    public var wordCountLT: Int?

    /// IDs matched by full-text search. When non-nil, plainTerms are replaced
    /// by this explicit ID set in the SQL layer.
    public var ftsMatchedIDs: [Int]?

    /// Pre-resolved synonym expansions for each tag term, populated asynchronously
    /// by the caller via `AmbrosiaMetaDB.expandedTerms(for:)` before any SQL is built.
    /// When nil for a given term, `whereClause` falls back to the raw term.
    public var expandedTagTerms: [String: [String]] = [:]

    /// True when a single scoped-prefix token's value contains a second known
    /// prefix token (e.g. "tag:horror author:smith"). Only one prefix is parsed
    /// per search string — the rest becomes part of the first prefix's literal
    /// value — so this flags the case where that's probably not what the user
    /// intended, without changing parsing behavior (see Phase 5 of the gap
    /// closure plan; multi-token parsing is explicitly out of scope here).
    public var hasTrailingPrefixWarning: Bool = false

    public var isEmpty: Bool {
        tagTerms.isEmpty && authorTerms.isEmpty &&
            titleTerms.isEmpty && seriesTerms.isEmpty &&
            statusTerms.isEmpty &&
            (fulltextPhrase?.isEmpty ?? true) &&
            (semanticPhrase?.isEmpty ?? true) &&
            plainTerms.isEmpty &&
            (ftsMatchedIDs?.isEmpty ?? true) &&
            excludedTagTerms.isEmpty && excludedAuthorTerms.isEmpty &&
            excludedTitleTerms.isEmpty && excludedSeriesTerms.isEmpty &&
            wordCountGT == nil && wordCountLT == nil
    }

    // MARK: - Scoped token detection

    /// If the entire search string is a single scoped prefix token, returns the
    /// corresponding FilterRule. Used by the commit path to convert "tag:horror"
    /// into a FilterRule without leaving residual plain terms.
    ///
    /// `resolvedTagTerm` is the canonical form of `tagTerms[0]` after synonym
    /// resolution, provided by the async caller via `AmbrosiaMetaDB.canonicalTerm`.
    /// When nil (seeds disabled or metaDB unavailable), the raw tag term is used.
    public func asSingleFilterRule(resolvedTagTerm: String? = nil) -> FilterRule? {
        guard excludedTagTerms.isEmpty && excludedAuthorTerms.isEmpty
            && excludedTitleTerms.isEmpty && excludedSeriesTerms.isEmpty
            && wordCountGT == nil && wordCountLT == nil else {
            return nil
        }
        let hasFulltext = !(fulltextPhrase?.isEmpty ?? true)
        // Exactly one scoped term and no plain text
        if tagTerms.count == 1 && authorTerms.isEmpty && titleTerms.isEmpty
            && seriesTerms.isEmpty && statusTerms.isEmpty && plainTerms.isEmpty
            && !hasFulltext && (semanticPhrase?.isEmpty ?? true) {
            let term = scopedTagTerms.first ?? SearchTerm.parse(prefixValue: tagTerms[0])
            let resolvedTag = resolvedTagTerm ?? term.value
            // AO3 rating/warning/category tags get their proper field and operator.
            // Rating tags default to .ratingAtMost — almost always the right intent.
            let kind = QueryTagClassification.classify(resolvedTag)
            let field = kind.filterField
            let op: FilterOperator
            switch term.mode {
            case .exact: op = .equals
            case .regex: op = .matchesRegex
            case .word:  op = .matchesWord
            case .contains:
                switch kind {
                case .rating: op = .ratingAtMost
                default:      op = .equals
                }
            }
            return FilterRule(field: field, op: op, value: resolvedTag)
        }
        if authorTerms.count == 1 && tagTerms.isEmpty && titleTerms.isEmpty
            && seriesTerms.isEmpty && statusTerms.isEmpty && plainTerms.isEmpty
            && !hasFulltext && (semanticPhrase?.isEmpty ?? true) {
            let term = scopedAuthorTerms.first ?? SearchTerm.parse(prefixValue: authorTerms[0])
            let op: FilterOperator
            switch term.mode {
            case .exact: op = .equals
            case .regex: op = .matchesRegex
            case .word:  op = .matchesWord
            case .contains: op = .equals
            }
            return FilterRule(field: .authorName, op: op, value: term.value)
        }
        if titleTerms.count == 1 && tagTerms.isEmpty && authorTerms.isEmpty
            && seriesTerms.isEmpty && statusTerms.isEmpty && plainTerms.isEmpty
            && !hasFulltext && (semanticPhrase?.isEmpty ?? true) {
            let term = scopedTitleTerms.first ?? SearchTerm.parse(prefixValue: titleTerms[0])
            let op: FilterOperator
            switch term.mode {
            case .exact: op = .equals
            case .regex: op = .matchesRegex
            case .word:  op = .matchesWord
            case .contains: op = .contains
            }
            return FilterRule(field: .title, op: op, value: term.value)
        }
        if seriesTerms.count == 1 && tagTerms.isEmpty && authorTerms.isEmpty
            && titleTerms.isEmpty && statusTerms.isEmpty && plainTerms.isEmpty
            && !hasFulltext && (semanticPhrase?.isEmpty ?? true) {
            let term = scopedSeriesTerms.first ?? SearchTerm.parse(prefixValue: seriesTerms[0])
            let op: FilterOperator
            switch term.mode {
            case .exact: op = .equals
            case .regex: op = .matchesRegex
            case .word:  op = .matchesWord
            case .contains: op = .contains
            }
            return FilterRule(field: .series, op: op, value: term.value)
        }
        if statusTerms.count == 1 && tagTerms.isEmpty && authorTerms.isEmpty
            && titleTerms.isEmpty && seriesTerms.isEmpty && plainTerms.isEmpty
            && !hasFulltext && (semanticPhrase?.isEmpty ?? true),
           let status = AO3CompletionStatus(userValue: statusTerms[0]) {
            return FilterRule(field: .status, op: .equals, value: status.rawValue)
        }
        if let fulltextPhrase, !fulltextPhrase.isEmpty, tagTerms.isEmpty && authorTerms.isEmpty
            && titleTerms.isEmpty && seriesTerms.isEmpty && statusTerms.isEmpty && plainTerms.isEmpty && (semanticPhrase?.isEmpty ?? true) {
            return FilterRule(field: .fulltext, op: .contains, value: fulltextPhrase)
        }
        return nil
    }

    /// Converts all scoped terms in this query into an array of `FilterRule`s.
    /// Tags are canonicalized via `canonicalTagResolver` if provided.
    public func asFilterRules(canonicalTagResolver: (@Sendable (String) async -> String)? = nil) async -> [FilterRule] {
        var rules: [FilterRule] = []

        for (index, tag) in tagTerms.enumerated() {
            let resolved: String
            if let resolver = canonicalTagResolver {
                resolved = await resolver(tag)
            } else {
                resolved = tag
            }
            let term = scopedTagTerms.indices.contains(index) ? scopedTagTerms[index] : SearchTerm.parse(prefixValue: tag)
            let kind = QueryTagClassification.classify(resolved)
            let field = kind.filterField
            let op: FilterOperator
            switch term.mode {
            case .exact: op = .equals
            case .regex: op = .matchesRegex
            case .word:  op = .matchesWord
            case .contains:
                switch kind {
                case .rating: op = .ratingAtMost
                default:      op = .equals
                }
            }
            rules.append(FilterRule(field: field, op: op, value: resolved))
        }

        for (index, author) in authorTerms.enumerated() {
            let term = scopedAuthorTerms.indices.contains(index) ? scopedAuthorTerms[index] : SearchTerm.parse(prefixValue: author)
            let op: FilterOperator
            switch term.mode {
            case .exact: op = .equals
            case .regex: op = .matchesRegex
            case .word:  op = .matchesWord
            case .contains: op = .equals
            }
            rules.append(FilterRule(field: .authorName, op: op, value: term.value))
        }

        for (index, title) in titleTerms.enumerated() {
            let term = scopedTitleTerms.indices.contains(index) ? scopedTitleTerms[index] : SearchTerm.parse(prefixValue: title)
            let op: FilterOperator
            switch term.mode {
            case .exact: op = .equals
            case .regex: op = .matchesRegex
            case .word:  op = .matchesWord
            case .contains: op = .contains
            }
            rules.append(FilterRule(field: .title, op: op, value: term.value))
        }

        for (index, series) in seriesTerms.enumerated() {
            let term = scopedSeriesTerms.indices.contains(index) ? scopedSeriesTerms[index] : SearchTerm.parse(prefixValue: series)
            let op: FilterOperator
            switch term.mode {
            case .exact: op = .equals
            case .regex: op = .matchesRegex
            case .word:  op = .matchesWord
            case .contains: op = .contains
            }
            rules.append(FilterRule(field: .series, op: op, value: term.value))
        }

        for status in statusTerms {
            if let parsed = AO3CompletionStatus(userValue: status) {
                rules.append(FilterRule(field: .status, op: .equals, value: parsed.rawValue))
            }
        }

        if let fulltext = fulltextPhrase, !fulltext.isEmpty {
            rules.append(FilterRule(field: .fulltext, op: .contains, value: fulltext))
        }

        rules.append(contentsOf: await excludedFilterRules(canonicalTagResolver: canonicalTagResolver))

        if let gt = wordCountGT {
            rules.append(FilterRule(field: .wordCountGT, op: .equals, value: "\(gt)"))
        }

        if let lt = wordCountLT {
            rules.append(FilterRule(field: .wordCountLT, op: .equals, value: "\(lt)"))
        }

        return rules
    }

    private func excludedFilterRules(canonicalTagResolver: ((String) async -> String)?) async -> [FilterRule] {
        var rules: [FilterRule] = []
        for (index, tag) in excludedTagTerms.enumerated() {
            let term = scopedExcludedTagTerms.indices.contains(index)
                ? scopedExcludedTagTerms[index]
                : SearchTerm.parse(prefixValue: tag)
            let resolved: String
            if term.mode == .regex {
                resolved = term.value
            } else if let resolver = canonicalTagResolver {
                resolved = await resolver(term.value)
            } else {
                resolved = term.value
            }
            let kind = QueryTagClassification.classify(resolved)
            let field = kind.filterField
            let op: FilterOperator
            switch term.mode {
            case .exact:    op = .notEquals
            case .regex:    op = .notMatchesRegex
            case .word:     op = .notMatchesWord
            case .contains: op = .notEquals
            }
            rules.append(FilterRule(field: field, op: op, value: resolved))
        }

        for (index, author) in excludedAuthorTerms.enumerated() {
            let term = scopedExcludedAuthorTerms.indices.contains(index)
                ? scopedExcludedAuthorTerms[index]
                : SearchTerm.parse(prefixValue: author)
            let op: FilterOperator
            switch term.mode {
            case .exact:    op = .notEquals
            case .regex:    op = .notMatchesRegex
            case .word:     op = .notMatchesWord
            case .contains: op = .notEquals
            }
            rules.append(FilterRule(field: .authorName, op: op, value: term.value))
        }

        for (index, title) in excludedTitleTerms.enumerated() {
            let term = scopedExcludedTitleTerms.indices.contains(index)
                ? scopedExcludedTitleTerms[index]
                : SearchTerm.parse(prefixValue: title)
            let op: FilterOperator
            switch term.mode {
            case .exact:    op = .notEquals
            case .regex:    op = .notMatchesRegex
            case .word:     op = .notMatchesWord
            case .contains: op = .notContains
            }
            rules.append(FilterRule(field: .title, op: op, value: term.value))
        }

        for (index, series) in excludedSeriesTerms.enumerated() {
            let term = scopedExcludedSeriesTerms.indices.contains(index)
                ? scopedExcludedSeriesTerms[index]
                : SearchTerm.parse(prefixValue: series)
            let op: FilterOperator
            switch term.mode {
            case .exact:    op = .notEquals
            case .regex:    op = .notMatchesRegex
            case .word:     op = .notMatchesWord
            case .contains: op = .notContains
            }
            rules.append(FilterRule(field: .series, op: op, value: term.value))
        }
        return rules
    }

    /// Returns validation error messages for any invalid or overlong `.regex` terms in this query.
    public var regexValidationErrors: [String] {
        let allTerms = scopedTagTerms + scopedAuthorTerms + scopedTitleTerms + scopedSeriesTerms
            + scopedExcludedTagTerms + scopedExcludedAuthorTerms + scopedExcludedTitleTerms + scopedExcludedSeriesTerms
        return allTerms.compactMap { term in
            guard term.mode == .regex else { return nil }
            return FilterRule.validateRegexPattern(term.value)
        }
    }

    // Convenience init without seriesTerms
    public init(tagTerms: [String], authorTerms: [String], titleTerms: [String],
                plainTerms: [String], ftsMatchedIDs: [Int]? = nil,
                scopedTagTerms: [SearchTerm]? = nil, scopedAuthorTerms: [SearchTerm]? = nil,
                scopedTitleTerms: [SearchTerm]? = nil, scopedSeriesTerms: [SearchTerm]? = nil,
                semanticPhrase: String? = nil) {
        self.tagTerms      = tagTerms
        self.authorTerms   = authorTerms
        self.titleTerms    = titleTerms
        self.seriesTerms   = []
        self.statusTerms   = []
        self.fulltextPhrase = nil
        self.plainTerms    = plainTerms
        self.ftsMatchedIDs = ftsMatchedIDs
        self.scopedTagTerms = scopedTagTerms ?? tagTerms.map { SearchTerm.parse(prefixValue: $0) }
        self.scopedAuthorTerms = scopedAuthorTerms ?? authorTerms.map { SearchTerm.parse(prefixValue: $0) }
        self.scopedTitleTerms = scopedTitleTerms ?? titleTerms.map { SearchTerm.parse(prefixValue: $0) }
        self.scopedSeriesTerms = scopedSeriesTerms ?? []
        self.semanticPhrase = semanticPhrase
    }

    public init(tagTerms: [String], authorTerms: [String], titleTerms: [String],
                seriesTerms: [String], plainTerms: [String], ftsMatchedIDs: [Int]? = nil,
                scopedTagTerms: [SearchTerm]? = nil, scopedAuthorTerms: [SearchTerm]? = nil,
                scopedTitleTerms: [SearchTerm]? = nil, scopedSeriesTerms: [SearchTerm]? = nil,
                semanticPhrase: String? = nil) {
        self.tagTerms      = tagTerms
        self.authorTerms   = authorTerms
        self.titleTerms    = titleTerms
        self.seriesTerms   = seriesTerms
        self.statusTerms   = []
        self.fulltextPhrase = nil
        self.plainTerms    = plainTerms
        self.ftsMatchedIDs = ftsMatchedIDs
        self.scopedTagTerms = scopedTagTerms ?? tagTerms.map { SearchTerm.parse(prefixValue: $0) }
        self.scopedAuthorTerms = scopedAuthorTerms ?? authorTerms.map { SearchTerm.parse(prefixValue: $0) }
        self.scopedTitleTerms = scopedTitleTerms ?? titleTerms.map { SearchTerm.parse(prefixValue: $0) }
        self.scopedSeriesTerms = scopedSeriesTerms ?? seriesTerms.map { SearchTerm.parse(prefixValue: $0) }
        self.semanticPhrase = semanticPhrase
    }

    public init(tagTerms: [String], authorTerms: [String], titleTerms: [String],
                seriesTerms: [String], statusTerms: [String], fulltextPhrase: String? = nil,
                plainTerms: [String], ftsMatchedIDs: [Int]? = nil,
                scopedTagTerms: [SearchTerm]? = nil, scopedAuthorTerms: [SearchTerm]? = nil,
                scopedTitleTerms: [SearchTerm]? = nil, scopedSeriesTerms: [SearchTerm]? = nil,
                semanticPhrase: String? = nil) {
        self.tagTerms      = tagTerms
        self.authorTerms   = authorTerms
        self.titleTerms    = titleTerms
        self.seriesTerms   = seriesTerms
        self.statusTerms   = statusTerms
        self.fulltextPhrase = fulltextPhrase
        self.plainTerms    = plainTerms
        self.ftsMatchedIDs = ftsMatchedIDs
        self.scopedTagTerms = scopedTagTerms ?? tagTerms.map { SearchTerm.parse(prefixValue: $0) }
        self.scopedAuthorTerms = scopedAuthorTerms ?? authorTerms.map { SearchTerm.parse(prefixValue: $0) }
        self.scopedTitleTerms = scopedTitleTerms ?? titleTerms.map { SearchTerm.parse(prefixValue: $0) }
        self.scopedSeriesTerms = scopedSeriesTerms ?? seriesTerms.map { SearchTerm.parse(prefixValue: $0) }
        self.semanticPhrase = semanticPhrase
    }
}

// MARK: - SearchQueryParser

// Multi-token parsing is supported via `parseMultiToken` (used by the search bar in
// `LibraryWindowController` to parse multi-rule expressions like "tag:x author:y").
// The simpler `parse` method remains active across direct callers and parses a single
// prefix or plain terms. Both parser entry points are live.
public struct SearchQueryParser: Sendable {

    /// Trims whitespace and strips one pair of surrounding double quotes.
    private static func unquoted(_ val: String) -> String {
        var str = val.trimmingCharacters(in: .whitespaces)
        if str.hasPrefix("\"") && str.hasSuffix("\"") && str.count >= 2 {
            str = String(str.dropFirst().dropLast())
        }
        return str
    }

    /// Parse a raw search string into a `SearchQuery`.
    ///
    /// Tag, author, title, series values consume EVERYTHING after the colon —
    /// spaces included — so "tag:Middle School" becomes tagTerms: ["Middle School"].
    /// This matches the commit behaviour where the whole field content after the
    /// prefix is the value.
    public static func parse(_ input: String) -> SearchQuery {
        let trimmed = input.trimmingCharacters(in: .whitespaces)

        // Check for a leading prefix that consumes the rest of the string.
        // Order matters: check longest prefixes first.
        let prefixes: [(String, (String) -> SearchQuery)] = [
            ("author:=", { value in
                let clean = unquoted(value)
                let term = SearchTerm(mode: .exact, value: clean)
                return SearchQuery(tagTerms: [], authorTerms: [clean], titleTerms: [], seriesTerms: [],
                                   plainTerms: [], scopedAuthorTerms: [term])
            }),
            ("author:~", { value in
                let clean = unquoted(value)
                let term = SearchTerm(mode: .regex, value: clean)
                return SearchQuery(tagTerms: [], authorTerms: [clean], titleTerms: [], seriesTerms: [],
                                   plainTerms: [], scopedAuthorTerms: [term])
            }),
            ("author:", { value in
                let term = SearchTerm.parse(prefixValue: value)
                return SearchQuery(tagTerms: [], authorTerms: [term.value], titleTerms: [], seriesTerms: [],
                                   plainTerms: [], scopedAuthorTerms: [term])
            }),
            ("series:=", { value in
                let clean = unquoted(value)
                let term = SearchTerm(mode: .exact, value: clean)
                return SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], seriesTerms: [clean],
                                   plainTerms: [], scopedSeriesTerms: [term])
            }),
            ("series:~", { value in
                let clean = unquoted(value)
                let term = SearchTerm(mode: .regex, value: clean)
                return SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], seriesTerms: [clean],
                                   plainTerms: [], scopedSeriesTerms: [term])
            }),
            ("series:", { value in
                let term = SearchTerm.parse(prefixValue: value)
                return SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], seriesTerms: [term.value],
                                   plainTerms: [], scopedSeriesTerms: [term])
            }),
            ("status:", { value in SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], seriesTerms: [], statusTerms: [value], plainTerms: []) }),
            ("fulltext:", { value in
                SearchQuery(
                    tagTerms: [], authorTerms: [], titleTerms: [], seriesTerms: [],
                    statusTerms: [], fulltextPhrase: unquoted(value), plainTerms: []
                )
            }),
            ("semantic:", { value in
                SearchQuery(
                    tagTerms: [], authorTerms: [], titleTerms: [], seriesTerms: [],
                    statusTerms: [], plainTerms: [], semanticPhrase: unquoted(value)
                )
            }),
            ("title:=", { value in
                let clean = unquoted(value)
                let term = SearchTerm(mode: .exact, value: clean)
                return SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [clean], seriesTerms: [],
                                   plainTerms: [], scopedTitleTerms: [term])
            }),
            ("title:~", { value in
                let clean = unquoted(value)
                let term = SearchTerm(mode: .regex, value: clean)
                return SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [clean], seriesTerms: [],
                                   plainTerms: [], scopedTitleTerms: [term])
            }),
            ("title:", { value in
                let term = SearchTerm.parse(prefixValue: value)
                return SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [term.value], seriesTerms: [],
                                   plainTerms: [], scopedTitleTerms: [term])
            }),
            ("tag:=", { value in
                let clean = unquoted(value)
                let term = SearchTerm(mode: .exact, value: clean)
                return SearchQuery(tagTerms: [clean], authorTerms: [], titleTerms: [], seriesTerms: [],
                                   plainTerms: [], scopedTagTerms: [term])
            }),
            ("tag:~", { value in
                let clean = unquoted(value)
                let term = SearchTerm(mode: .regex, value: clean)
                return SearchQuery(tagTerms: [clean], authorTerms: [], titleTerms: [], seriesTerms: [],
                                   plainTerms: [], scopedTagTerms: [term])
            }),
            ("tag:", { value in
                let term = SearchTerm.parse(prefixValue: value)
                return SearchQuery(tagTerms: [term.value], authorTerms: [], titleTerms: [], seriesTerms: [],
                                   plainTerms: [], scopedTagTerms: [term])
            }),
            ("warning:=", { value in
                let clean = unquoted(value)
                let term = SearchTerm(mode: .exact, value: clean)
                return SearchQuery(tagTerms: [clean], authorTerms: [], titleTerms: [], seriesTerms: [],
                                   plainTerms: [], scopedTagTerms: [term])
            }),
            ("warning:~", { value in
                let clean = unquoted(value)
                let term = SearchTerm(mode: .regex, value: clean)
                return SearchQuery(tagTerms: [clean], authorTerms: [], titleTerms: [], seriesTerms: [],
                                   plainTerms: [], scopedTagTerms: [term])
            }),
            ("warning:", { value in
                let term = SearchTerm.parse(prefixValue: value)
                return SearchQuery(tagTerms: [term.value], authorTerms: [], titleTerms: [], seriesTerms: [],
                                   plainTerms: [], scopedTagTerms: [term])
            }),
            ("category:=", { value in
                let clean = unquoted(value)
                let term = SearchTerm(mode: .exact, value: clean)
                return SearchQuery(tagTerms: [clean], authorTerms: [], titleTerms: [], seriesTerms: [],
                                   plainTerms: [], scopedTagTerms: [term])
            }),
            ("category:~", { value in
                let clean = unquoted(value)
                let term = SearchTerm(mode: .regex, value: clean)
                return SearchQuery(tagTerms: [clean], authorTerms: [], titleTerms: [], seriesTerms: [],
                                   plainTerms: [], scopedTagTerms: [term])
            }),
            ("category:", { value in
                let term = SearchTerm.parse(prefixValue: value)
                return SearchQuery(tagTerms: [term.value], authorTerms: [], titleTerms: [], seriesTerms: [],
                                   plainTerms: [], scopedTagTerms: [term])
            })
        ]

        for (prefix, builder) in prefixes where trimmed.lowercased().hasPrefix(prefix) {
            let value = String(trimmed.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespaces)
            if !value.isEmpty {
                var query = builder(value)
                let lowerValue = value.lowercased()
                query.hasTrailingPrefixWarning = prefixes.contains { otherPrefix, _ in
                    otherPrefix != prefix && lowerValue.contains(otherPrefix)
                }
                return query
            }
        }

        // No prefix — treat entire string as plain search terms
        let words = trimmed
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
        return SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [],
                           seriesTerms: [], plainTerms: words)
    }

    /// Parse multiple tokens (e.g. `author:Alice tag:"Slow Burn" title:Secret -tag:Angst words:>50k`)
    /// into structured scoped lists, numeric ranges, and remaining plain search words.
    public static func parseMultiToken(_ input: String) -> SearchQuery {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], seriesTerms: [], plainTerms: [])
        }

        var tags: [String] = []
        var authors: [String] = []
        var titles: [String] = []
        var series: [String] = []
        var scopedTags: [SearchTerm] = []
        var scopedAuthors: [SearchTerm] = []
        var scopedTitles: [SearchTerm] = []
        var scopedSeries: [SearchTerm] = []
        var statuses: [String] = []
        var fulltext: String?
        var semantic: String?
        var excludedTags: [String] = []
        var excludedAuthors: [String] = []
        var excludedTitles: [String] = []
        var excludedSeries: [String] = []
        var scopedExcludedTags: [SearchTerm] = []
        var scopedExcludedAuthors: [SearchTerm] = []
        var scopedExcludedTitles: [SearchTerm] = []
        var scopedExcludedSeries: [SearchTerm] = []
        var wordGT: Int?
        var wordLT: Int?
        var plain: [String] = []

        let tokens = tokenize(trimmed)
        let prefixMap: [(String, (String) -> Void)] = [
            ("-author:=", { val in
                let clean = unquoted(val)
                excludedAuthors.append(clean)
                scopedExcludedAuthors.append(SearchTerm(mode: .exact, value: clean))
            }),
            ("-author:~", { val in
                let clean = unquoted(val)
                excludedAuthors.append(clean)
                scopedExcludedAuthors.append(SearchTerm(mode: .regex, value: clean))
            }),
            ("-author:", { val in
                let term = SearchTerm.parse(prefixValue: val)
                excludedAuthors.append(term.value)
                scopedExcludedAuthors.append(term)
            }),
            ("-series:=", { val in
                let clean = unquoted(val)
                excludedSeries.append(clean)
                scopedExcludedSeries.append(SearchTerm(mode: .exact, value: clean))
            }),
            ("-series:~", { val in
                let clean = unquoted(val)
                excludedSeries.append(clean)
                scopedExcludedSeries.append(SearchTerm(mode: .regex, value: clean))
            }),
            ("-series:", { val in
                let term = SearchTerm.parse(prefixValue: val)
                excludedSeries.append(term.value)
                scopedExcludedSeries.append(term)
            }),
            ("-title:=", { val in
                let clean = unquoted(val)
                excludedTitles.append(clean)
                scopedExcludedTitles.append(SearchTerm(mode: .exact, value: clean))
            }),
            ("-title:~", { val in
                let clean = unquoted(val)
                excludedTitles.append(clean)
                scopedExcludedTitles.append(SearchTerm(mode: .regex, value: clean))
            }),
            ("-title:", { val in
                let term = SearchTerm.parse(prefixValue: val)
                excludedTitles.append(term.value)
                scopedExcludedTitles.append(term)
            }),
            ("-tag:=", { val in
                let clean = unquoted(val)
                excludedTags.append(clean)
                scopedExcludedTags.append(SearchTerm(mode: .exact, value: clean))
            }),
            ("-tag:~", { val in
                let clean = unquoted(val)
                excludedTags.append(clean)
                scopedExcludedTags.append(SearchTerm(mode: .regex, value: clean))
            }),
            ("-tag:", { val in
                let term = SearchTerm.parse(prefixValue: val)
                excludedTags.append(term.value)
                scopedExcludedTags.append(term)
            }),
            ("-warning:=", { val in
                let clean = unquoted(val)
                excludedTags.append(clean)
                scopedExcludedTags.append(SearchTerm(mode: .exact, value: clean))
            }),
            ("-warning:~", { val in
                let clean = unquoted(val)
                excludedTags.append(clean)
                scopedExcludedTags.append(SearchTerm(mode: .regex, value: clean))
            }),
            ("-warning:", { val in
                let term = SearchTerm.parse(prefixValue: val)
                excludedTags.append(term.value)
                scopedExcludedTags.append(term)
            }),
            ("-category:=", { val in
                let clean = unquoted(val)
                excludedTags.append(clean)
                scopedExcludedTags.append(SearchTerm(mode: .exact, value: clean))
            }),
            ("-category:~", { val in
                let clean = unquoted(val)
                excludedTags.append(clean)
                scopedExcludedTags.append(SearchTerm(mode: .regex, value: clean))
            }),
            ("-category:", { val in
                let term = SearchTerm.parse(prefixValue: val)
                excludedTags.append(term.value)
                scopedExcludedTags.append(term)
            }),
            ("author:=", { val in
                let clean = unquoted(val)
                authors.append(clean)
                scopedAuthors.append(SearchTerm(mode: .exact, value: clean))
            }),
            ("author:~", { val in
                let clean = unquoted(val)
                authors.append(clean)
                scopedAuthors.append(SearchTerm(mode: .regex, value: clean))
            }),
            ("author:", { val in
                let term = SearchTerm.parse(prefixValue: val)
                authors.append(term.value)
                scopedAuthors.append(term)
            }),
            ("series:=", { val in
                let clean = unquoted(val)
                series.append(clean)
                scopedSeries.append(SearchTerm(mode: .exact, value: clean))
            }),
            ("series:~", { val in
                let clean = unquoted(val)
                series.append(clean)
                scopedSeries.append(SearchTerm(mode: .regex, value: clean))
            }),
            ("series:", { val in
                let term = SearchTerm.parse(prefixValue: val)
                series.append(term.value)
                scopedSeries.append(term)
            }),
            ("status:", { statuses.append(unquoted($0)) }),
            ("fulltext:", { fulltext = unquoted($0) }),
            ("semantic:", { semantic = unquoted($0) }),
            ("title:=", { val in
                let clean = unquoted(val)
                titles.append(clean)
                scopedTitles.append(SearchTerm(mode: .exact, value: clean))
            }),
            ("title:~", { val in
                let clean = unquoted(val)
                titles.append(clean)
                scopedTitles.append(SearchTerm(mode: .regex, value: clean))
            }),
            ("title:", { val in
                let term = SearchTerm.parse(prefixValue: val)
                titles.append(term.value)
                scopedTitles.append(term)
            }),
            ("tag:=", { val in
                let clean = unquoted(val)
                tags.append(clean)
                scopedTags.append(SearchTerm(mode: .exact, value: clean))
            }),
            ("tag:~", { val in
                let clean = unquoted(val)
                tags.append(clean)
                scopedTags.append(SearchTerm(mode: .regex, value: clean))
            }),
            ("tag:", { val in
                let term = SearchTerm.parse(prefixValue: val)
                tags.append(term.value)
                scopedTags.append(term)
            }),
            ("warning:=", { val in
                let clean = unquoted(val)
                tags.append(clean)
                scopedTags.append(SearchTerm(mode: .exact, value: clean))
            }),
            ("warning:~", { val in
                let clean = unquoted(val)
                tags.append(clean)
                scopedTags.append(SearchTerm(mode: .regex, value: clean))
            }),
            ("warning:", { val in
                let term = SearchTerm.parse(prefixValue: val)
                tags.append(term.value)
                scopedTags.append(term)
            }),
            ("category:=", { val in
                let clean = unquoted(val)
                tags.append(clean)
                scopedTags.append(SearchTerm(mode: .exact, value: clean))
            }),
            ("category:~", { val in
                let clean = unquoted(val)
                tags.append(clean)
                scopedTags.append(SearchTerm(mode: .regex, value: clean))
            }),
            ("category:", { val in
                let term = SearchTerm.parse(prefixValue: val)
                tags.append(term.value)
                scopedTags.append(term)
            })
        ]

        applyMultiTokens(tokens, prefixMap: prefixMap, wordGT: &wordGT, wordLT: &wordLT, plain: &plain)

        var query = SearchQuery(
            tagTerms: tags,
            authorTerms: authors,
            titleTerms: titles,
            seriesTerms: series,
            statusTerms: statuses,
            fulltextPhrase: fulltext,
            plainTerms: plain,
            scopedTagTerms: scopedTags,
            scopedAuthorTerms: scopedAuthors,
            scopedTitleTerms: scopedTitles,
            scopedSeriesTerms: scopedSeries,
            semanticPhrase: semantic
        )
        query.excludedTagTerms = excludedTags
        query.excludedAuthorTerms = excludedAuthors
        query.excludedTitleTerms = excludedTitles
        query.excludedSeriesTerms = excludedSeries
        query.scopedExcludedTagTerms = scopedExcludedTags
        query.scopedExcludedAuthorTerms = scopedExcludedAuthors
        query.scopedExcludedTitleTerms = scopedExcludedTitles
        query.scopedExcludedSeriesTerms = scopedExcludedSeries
        query.wordCountGT = wordGT
        query.wordCountLT = wordLT
        return query
    }

    private static func applyMultiTokens(
        _ tokens: [String],
        prefixMap: [(String, (String) -> Void)],
        wordGT: inout Int?,
        wordLT: inout Int?,
        plain: inout [String]
    ) {
        for token in tokens {
            let lower = token.lowercased()
            if lower.hasPrefix("words:") {
                applyWordCountRange(String(token.dropFirst("words:".count)), wordGT: &wordGT, wordLT: &wordLT)
                continue
            }

            var matched = false
            for (prefix, assign) in prefixMap where lower.hasPrefix(prefix) {
                let rawVal = String(token.dropFirst(prefix.count))
                let val = rawVal.hasPrefix("\"") ? rawVal : rawVal.trimmingCharacters(in: .whitespaces)
                if !val.isEmpty {
                    assign(val)
                    matched = true
                    break
                }
            }
            if !matched && !token.isEmpty {
                plain.append(unquoted(token))
            }
        }
    }

    private static func applyWordCountRange(_ raw: String, wordGT: inout Int?, wordLT: inout Int?) {
        let rangeStr = raw.trimmingCharacters(in: .whitespaces)
        if rangeStr.hasPrefix(">") {
            wordGT = parseWordCount(String(rangeStr.dropFirst()))
        } else if rangeStr.hasPrefix("<") {
            wordLT = parseWordCount(String(rangeStr.dropFirst()))
        } else if rangeStr.contains("-") {
            let parts = rangeStr.split(separator: "-", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                wordGT = parseWordCount(parts[0])
                wordLT = parseWordCount(parts[1])
            }
        } else if let exact = parseWordCount(rangeStr) {
            // Bare `words:<n>` intentionally acts as a minimum word-count lower bound (pinned by SearchQueryParserTests).
            wordGT = exact
        }
    }

    private static func parseWordCount(_ str: String) -> Int? {
        let lower = str.lowercased().trimmingCharacters(in: .whitespaces)
        if lower.hasSuffix("k") {
            let num = String(lower.dropLast())
            if let doubleVal = Double(num), doubleVal.isFinite {
                let scaled = doubleVal * 1000
                guard scaled.isFinite, scaled >= 0, scaled < Double(Int.max) else {
                    return nil
                }
                return Int(scaled)
            }
            return nil
        }
        guard let value = Int(lower), value >= 0 else { return nil }
        return value
    }

    /// Splits input into tokens while respecting double quotes (e.g. `tag:"Slow Burn"`).
    private static func tokenize(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false

        for char in input {
            if char == "\"" {
                inQuotes.toggle()
                current.append(char)
            } else if char.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    /// Removes any `fulltext:...` token from the search text, preserving other tokens and quotes.
    public static func removingFulltext(from input: String) -> String {
        let tokens = tokenize(input)
        let filtered = tokens.filter { !$0.lowercased().hasPrefix("fulltext:") }
        return filtered.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - activePrefixValue helper (used by autocomplete suggestion computation)

extension String {
    /// Returns the typed value after the last occurrence of a known prefix, or nil.
    /// e.g. "tag:Middle Sc" → activePrefixValue(for: "tag:") → "Middle Sc"
    public func activePrefixValue(for prefix: String) -> String? {
        let lower = lowercased()
        guard lower.hasPrefix(prefix.lowercased()) else { return nil }
        return String(dropFirst(prefix.count))
    }
}
