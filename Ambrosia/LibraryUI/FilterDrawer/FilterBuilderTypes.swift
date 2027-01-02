import Foundation

// MARK: - Library filter debug logging

enum LibraryFilterDebug {
    static func now() -> CFAbsoluteTime { CFAbsoluteTimeGetCurrent() }

    static func log(_ event: String, _ fields: @autoclosure () -> [String: CustomStringConvertible?] = [:]) {
        #if DEBUG
        let detail = fields()
            .compactMap { key, value -> String? in
                guard let value else { return nil }
                return "\(key)=\(value)"
            }
            .joined(separator: " ")
        if detail.isEmpty {
            AmbrosiaLog.debug("[LibraryFilter] \(event)")
        } else {
            AmbrosiaLog.debug("[LibraryFilter] \(event) \(detail)")
        }
        #endif
    }

    static func elapsedMS(since start: CFAbsoluteTime) -> String {
        String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - start) * 1000)
    }

    /// Canonical summary of a FilterExpression for cache keys and signatures.
    /// Despite the `LibraryFilterDebug` namespace, this is the production
    /// `filterSignature` used by PageCacheKey, CountCacheKey, and FilterResult.
    static func summary(expression: FilterExpression) -> String {
        let groups = expression.groups.enumerated().compactMap { idx, group -> String? in
            let tokens = group.completeRules.map(\.cacheToken).sorted()
            guard !tokens.isEmpty else { return nil }
            return "g\(idx)(\(group.conjunction.rawValue)):[\(tokens.joined(separator: ","))]"
        }
        guard !groups.isEmpty else { return "" }
        return "gc:\(expression.groupConjunction.rawValue)|\(groups.joined(separator: ";"))"
    }

    static func summary(query: SearchQuery) -> String {
        func scopedPart(_ label: String, raw: [String], scoped: [SearchTerm]) -> String? {
            if !scoped.isEmpty {
                let items = scoped.map { "\($0.mode.rawValue):\($0.value)" }
                return "\(label):\(items.joined(separator: "|"))"
            }
            return raw.isEmpty ? nil : "\(label):\(raw.joined(separator: "|"))"
        }
        return [
            scopedPart("tag", raw: query.tagTerms, scoped: query.scopedTagTerms),
            scopedPart("author", raw: query.authorTerms, scoped: query.scopedAuthorTerms),
            scopedPart("title", raw: query.titleTerms, scoped: query.scopedTitleTerms),
            scopedPart("series", raw: query.seriesTerms, scoped: query.scopedSeriesTerms),
            query.plainTerms.isEmpty ? nil : "plain:\(query.plainTerms.joined(separator: "|"))",
            query.fulltextPhrase.map { "fulltext:\($0)" },
            query.semanticPhrase.map { "semantic:\($0)" },
            query.ftsMatchedIDs.map { "ftsIDs:\($0.count)" },
            query.expandedTagTerms.isEmpty ? nil : "exp:\(tagExpansionsDigest(query.expandedTagTerms))"
        ]
        .compactMap { $0 }
        .joined(separator: ",")
    }
}

// MARK: - Human-readable filter summary
//
// Used for user-facing labels (feed titles, published-search display) where
// LibraryFilterDebug.summary's "field.op=value" dump reads as raw internal
// state, not something a feed reader's title bar should show.
enum FilterSummary {
    /// Feed titles shouldn't run unbounded with many rules -- clip and mark truncated.
    private static let maxLength = 80

    static func humanReadable(expression: FilterExpression) -> String {
        let groupSummaries = expression.groups.compactMap { group -> String? in
            let ruleSummaries = group.completeRules.map { rule -> String in
                if rule.op.label.contains("rating") {
                    // "min rating Explicit" reads better than "Rating min rating Explicit".
                    return "\(rule.op.label) \(rule.value)"
                }
                return "\(rule.field.label) \(rule.op.label) \(rule.value)"
            }
            guard !ruleSummaries.isEmpty else { return nil }
            let joiner = group.conjunction == .and ? " and " : " or "
            return ruleSummaries.joined(separator: joiner)
        }
        guard !groupSummaries.isEmpty else { return "All books" }
        let joiner = expression.groupConjunction == .and ? " and " : " or "
        let full = groupSummaries.joined(separator: joiner)
        guard full.count > maxLength else { return full }
        let clipped = full.prefix(maxLength).trimmingCharacters(in: .whitespaces)
        return "\(clipped)…"
    }
}

// MARK: - FilterResult

struct FilterResult {
    let calibreIDs: [Int]
    let totalCount: Int?
    let isSQLBacked: Bool
    /// `LibraryFilterDebug.summary(expression:)` for the filter this
    /// `totalCount` was computed against, if any. Lets a surface being
    /// (re)mounted recognize "this exact filter is already counted" and
    /// skip discarding a known count back to nil — see applyFilterRules()
    /// in LibraryRootView/EmailLibraryViewController.
    let filterSignature: String?
    let reloadToken: String

    init(calibreIDs: [Int], totalCount: Int? = nil, isSQLBacked: Bool = false, filterSignature: String? = nil) {
        self.calibreIDs = calibreIDs
        self.totalCount = totalCount
        self.isSQLBacked = isSQLBacked
        self.filterSignature = filterSignature

        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        let prime: UInt64 = 0x0000_0100_0000_01b3

        @inline(__always)
        func mixByte(_ byte: UInt8) {
            hash ^= UInt64(byte)
            hash &*= prime
        }

        @inline(__always)
        func mixUInt64(_ value: UInt64) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { raw in
                for byte in raw {
                    mixByte(byte)
                }
            }
        }

        mixByte(isSQLBacked ? 1 : 0)
        mixUInt64(UInt64(calibreIDs.count))
        for id in calibreIDs {
            mixUInt64(UInt64(bitPattern: Int64(id)))
        }
        self.reloadToken = "\(isSQLBacked ? 1 : 0)-\(calibreIDs.count)-\(String(hash, radix: 16))"
    }
}

struct PendingFullTextSearch: Equatable {
    enum Source: Equatable {
        case searchText
        case filterExpression
    }

    let token: UUID
    let phrase: String
    let source: Source
}

extension FilterExpression {
    var isSQLPageable: Bool {
        let completeRules = groups.flatMap(\.completeRules)
        guard !completeRules.isEmpty else { return false }
        return completeRules.allSatisfy { rule in
            switch rule.field {
            case .collection, .status, .fulltext, .crossover, .series, .authorName,
                 .tag, .rating, .warning, .category,
                 .firstRelationship, .firstCharacter, .relationshipCount,
                 .wordCountGT, .wordCountLT, .kudosGT, .kudosLT:
                return false
            default:
                return true
            }
        }
    }

    var hasSeriesOrMergedEqualsRule: Bool {
        groups.flatMap(\.rules).contains {
            $0.field == .collection &&
                $0.op == .equals &&
                $0.value == SystemCollectionID.seriesOrMergedName
        }
    }

    var referencesSeriesOrMergedCollection: Bool {
        groups.flatMap(\.rules).contains {
            $0.field == .collection &&
                $0.value == SystemCollectionID.seriesOrMergedName
        }
    }

    var referencesFailedExtractionCollection: Bool {
        groups.flatMap(\.rules).contains {
            $0.field == .collection &&
                $0.value == SystemCollectionID.failedExtractionName
        }
    }
}

// MARK: - Per-call tag evaluation state

extension FilterOperator {
    /// The positive form of a negated operator; every other operator maps to
    /// itself. Mirrors the inline switch at the top of
    /// `CalibreLibrary.tagFamilyMatchIDs`, so a negated and a positive rule
    /// over the same value share one match set.
    var positiveForm: FilterOperator {
        switch self {
        case .notContains:     return .contains
        case .notEquals:       return .equals
        case .notMatchesWord:  return .matchesWord
        case .notMatchesRegex: return .matchesRegex
        default:               return self
        }
    }
}

/// The `book_tags` coverage partition, fetched once per `matchingIDs` call
/// instead of once per tag rule. `covered` is every calibre_id with at least
/// one `book_tags` row; `uncovered` is every other book, which is exactly the
/// set the Calibre-side fallback query has to answer for.
struct TagCoverage: Sendable {
    let covered: Set<Int>
    let uncovered: Set<Int>
    let totalCount: Int

    /// True when the fallback `SELECT` should be limited to `uncovered` ids.
    /// Past half the library the `json_each` list costs more than it saves,
    /// so the unrestricted query plus `subtracting(covered)` is kept.
    var shouldRestrictFallback: Bool { uncovered.count * 2 <= totalCount }
}

/// Identity of one tag-family rule's positive match set within a single
/// `matchingIDs` call. Uses the positive operator so `contains X` and
/// `not contains X` share an entry. Stored as raw strings so it does not
/// depend on the field and operator enums' conformances.
struct RuleMatchKey: Hashable {
    let field: String
    let positiveOp: String
    let value: String
    let termsDigest: String
    let limit: Int
    let matchVariants: Bool

    init(rule: FilterRule, tagExpansions: [String: [String]]) {
        field = rule.field.rawValue
        positiveOp = rule.op.positiveForm.rawValue
        value = rule.value
        limit = rule.effectiveLimit
        matchVariants = rule.usesVariants
        let usesSynonyms = rule.field == .tag || rule.field == .firstRelationship || rule.field == .firstCharacter
        if usesSynonyms {
            termsDigest = tagExpansionsDigest([rule.value: tagExpansions[rule.value] ?? [rule.value]])
        } else if rule.field == .relationshipCount && rule.usesVariants {
            termsDigest = AO3TagSeedDatabaseConfig.shared.currentSeedIdentity()
        } else {
            termsDigest = ""
        }
    }
}

/// How one tag-family rule should be evaluated given the running candidate set.
///
/// Derived from a synthetic experiment (50,000 books, 2,000,000 `book_tags`
/// rows, SQLite 3.45): a restricted `LIKE '%x%'` took 12 ms at 4 percent of
/// the library against 179 ms unrestricted, but 122 ms at 40 percent; a
/// restricted `=` was slower than the unrestricted index seek at every size
/// tried (3.8 ms and 42 ms against 0.3 ms). So only the scanning operators are
/// ever restricted, and only while the candidate set is small. The threshold
/// is re-tuned on the real database via gate G2 in the plan.
enum TagRuleStrategy: Equatable {
    case unrestricted
    case restricted(Set<Int>)

    /// Restrict only when the candidates are at most this fraction (1 in N)
    /// of the books that have `book_tags` rows.
    static let restrictionDivisor = 10

    static func choose(op: FilterOperator, candidates: Set<Int>?, coveredCount: Int) -> TagRuleStrategy {
        guard let candidates else { return .unrestricted }
        switch op {
        case .contains, .startsWith, .notContains, .matchesWord, .notMatchesWord, .matchesRegex, .notMatchesRegex:
            // `notContains` is evaluated as `contains` then subtracted.
            guard coveredCount > 0,
                  candidates.count * restrictionDivisor <= coveredCount else { return .unrestricted }
            return .restricted(candidates)
        case .equals, .notEquals, .ratingAtMost, .ratingAtLeast:
            return .unrestricted
        }
    }
}

/// Evaluation order for the tag-family rules of an AND group. Rules commute
/// in an AND group, so this changes cost only, never the result: cheap,
/// selective rules run first so the expensive scanning rules see a small
/// candidate set (and qualify for `TagRuleStrategy.restricted`).
enum AndGroupOrdering {
    /// 0 known set (already evaluated this call), 1 equals, 2 rating range,
    /// 3 contains/startsWith/matches, 4 negated.
    static func costClass(_ op: FilterOperator, knownSize: Int?) -> Int {
        if knownSize != nil { return 0 }
        switch op {
        case .equals:                                                    return 1
        case .ratingAtMost, .ratingAtLeast:                              return 2
        case .contains, .startsWith, .matchesWord, .matchesRegex:        return 3
        case .notContains, .notEquals, .notMatchesWord, .notMatchesRegex: return 4
        }
    }

    /// Stable within a class. Known sets sort by ascending size.
    static func order(_ rules: [FilterRule], knownSize: (FilterRule) -> Int?) -> [FilterRule] {
        rules.enumerated()
            .map { index, rule -> (index: Int, rule: FilterRule, size: Int?, cost: Int) in
                let size = knownSize(rule)
                return (index, rule, size, costClass(rule.op, knownSize: size))
            }
            .sorted { lhs, rhs in
                if lhs.cost != rhs.cost { return lhs.cost < rhs.cost }
                if lhs.cost == 0, let lsize = lhs.size, let rsize = rhs.size, lsize != rsize { return lsize < rsize }
                return lhs.index < rhs.index
            }
            .map(\.rule)
    }
}

/// Per-call memo of tag-family match sets. A value type owned by
/// `matchingIDsSync` and passed `inout` between `FilterBuilder`'s own private
/// functions only. It never crosses into a `CalibreLibrary` method, which is
/// an actor boundary. Holds GLOBAL match sets only: a candidate-restricted set
/// is a subset and would corrupt a later lookup under a different candidate
/// set, so `tagRuleMembers` never stores one.
struct RuleMatchMemo {
    var sets: [RuleMatchKey: Set<Int>] = [:]
}
