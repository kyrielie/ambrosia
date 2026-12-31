import Foundation

// MARK: - Filter field

public enum FilterField: String, CaseIterable, Identifiable, Codable, Sendable {
    case title
    case authorName
    case tag
    case rating
    case warning
    case category
    case series
    case comment
    case wordCountGT
    case wordCountLT
    case kudosGT
    case kudosLT
    case collection
    case status
    case fulltext
    case crossover  // §6: new; boolean — fandoms.count > 1
    case firstRelationship
    case firstCharacter
    case relationshipCount

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .title:             return "Title"
        case .authorName:        return "Author"
        case .tag:               return "Tag"
        case .rating:            return "Rating"
        case .warning:           return "Warning"
        case .category:          return "Category"
        case .series:            return "Series"
        case .comment:           return "Description"
        case .wordCountGT:       return "Word count >"
        case .wordCountLT:       return "Word count <"
        case .kudosGT:           return "Kudos >"
        case .kudosLT:           return "Kudos <"
        case .collection:        return "Collection"
        case .status:            return "Status"
        case .fulltext:          return "Full text"
        case .crossover:         return "Crossover"
        case .firstRelationship: return "First-listed relationship"
        case .firstCharacter:    return "First-listed character"
        case .relationshipCount: return "Relationship count"
        }
    }

    public var expectsText: Bool {
        switch self {
        case .title, .authorName, .tag, .rating, .warning, .category, .series, .comment,
             .collection, .status, .fulltext, .firstRelationship, .firstCharacter:
            return true
        case .wordCountGT, .wordCountLT, .kudosGT, .kudosLT, .crossover, .relationshipCount:
            return false
        }
    }

    /// Whether filtering this field requires a JOIN against a related table.
    public var requiresJoin: Bool {
        switch self {
        case .authorName, .tag, .rating, .warning, .category: return true
        default: return false
        }
    }

    public static var visibleCases: [FilterField] { allCases }
}

// MARK: - AO3CompletionStatus
//
// §5: Renamed from .finished/.unfinished → .complete/.workInProgress.
// Raw values updated to "Complete"/"Work in Progress" (UI labels).
// init?(userValue:) accepts legacy "finished"/"unfinished" so that saved
// FilterRule.value strings and typed search text continue to resolve correctly.
// Does NOT touch SystemCollectionID.finished ("Finished" reading collection).

public enum AO3CompletionStatus: String, CaseIterable, Identifiable, Sendable {
    case complete       = "Complete"
    case workInProgress = "Work in Progress"

    public var id: String { rawValue }

    public init?(userValue: String) {
        switch userValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "complete", "finished":
            self = .complete
        case "work in progress", "wip", "incomplete", "unfinished":
            self = .workInProgress
        default:
            return nil
        }
    }
}

// MARK: - Filter operator

public enum FilterOperator: String, CaseIterable, Identifiable, Codable, Sendable {
    case contains
    case notContains
    case equals
    case notEquals
    case startsWith
    case matchesWord
    case notMatchesWord
    case matchesRegex
    case notMatchesRegex
    /// Rating ceiling: matches books whose highest rating is ≤ this value.
    /// Books with "Not Rated" ARE included (they are not higher than anything).
    case ratingAtMost
    /// Rating floor: matches books whose lowest rating is ≥ this value.
    /// Books with "Not Rated" are excluded.
    case ratingAtLeast

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .contains:     return "contains"
        case .notContains:  return "does not contain"
        case .equals:       return "is"
        case .notEquals:    return "is not"
        case .startsWith:   return "starts with"
        case .matchesWord:     return "matches whole word"
        case .notMatchesWord:  return "does not match whole word"
        case .matchesRegex:    return "matches regex"
        case .notMatchesRegex: return "does not match regex"
        case .ratingAtMost:    return "max rating"
        case .ratingAtLeast:   return "min rating"
        }
    }

    public static var numericOperators: [FilterOperator] { [.equals, .notEquals] }
    public static var textOperators: [FilterOperator] {
        [.contains, .notContains, .equals, .startsWith, .matchesWord, .notMatchesWord, .matchesRegex, .notMatchesRegex]
    }
    public static var exactOperators: [FilterOperator] { [.equals, .notEquals] }
    public static var ratingOperators: [FilterOperator] { [.equals, .notEquals, .ratingAtMost, .ratingAtLeast] }

    public var isNegated: Bool {
        switch self {
        case .notContains, .notEquals, .notMatchesWord, .notMatchesRegex:
            return true
        case .contains, .equals, .startsWith, .matchesWord, .matchesRegex, .ratingAtMost, .ratingAtLeast:
            return false
        }
    }

    /// The negation counterpart, or nil when the operator has none.
    public var negatedCounterpart: FilterOperator? {
        switch self {
        case .contains:        return .notContains
        case .notContains:     return .contains
        case .equals:          return .notEquals
        case .notEquals:       return .equals
        case .matchesWord:     return .notMatchesWord
        case .notMatchesWord:  return .matchesWord
        case .matchesRegex:    return .notMatchesRegex
        case .notMatchesRegex: return .matchesRegex
        case .startsWith, .ratingAtMost, .ratingAtLeast:
            return nil
        }
    }
}

// MARK: - Filter conjunction

public enum FilterConjunction: String, CaseIterable, Identifiable, Codable, Sendable {
    case and = "AND"
    case or  = "OR"
    public var id: String { rawValue }
    public var label: String { rawValue }
}

// MARK: - ListedRole

public enum ListedRole: String, Sendable {
    case relationship
    case character

    public var jsonColumn: String {
        switch self {
        case .relationship: return "relationships_json"
        case .character:    return "characters_json"
        }
    }

    public var tagType: AO3TagRole {
        switch self {
        case .relationship: return .relationship
        case .character:    return .character
        }
    }

    public var dbTagType: String {
        switch self {
        case .relationship: return "relationship"
        case .character:    return "character"
        }
    }
}

// MARK: - FilterRule

public struct FilterRule: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var field: FilterField
    public var op: FilterOperator
    public var value: String
    public var limit: Int?
    public var matchVariants: Bool?

    public init(
        field: FilterField = .title,
        op: FilterOperator = .contains,
        value: String = "",
        limit: Int? = nil,
        matchVariants: Bool? = nil
    ) {
        self.field = field
        self.op    = op
        self.value = value
        self.limit = limit
        self.matchVariants = matchVariants
    }

    public var listedRole: ListedRole? {
        switch field {
        case .firstRelationship: return .relationship
        case .firstCharacter:    return .character
        default:                 return nil
        }
    }

    public static let limitPresets = [1, 2, 3, 5]

    public static func defaultLimit(for role: ListedRole) -> Int {
        switch role {
        case .relationship: return 1
        case .character:    return 3
        }
    }

    public var effectiveLimit: Int {
        guard let role = listedRole else { return 1 }
        let raw = limit ?? Self.defaultLimit(for: role)
        return min(max(raw, 1), 10)
    }

    public var usesVariants: Bool {
        matchVariants ?? false
    }

    public var cacheToken: String {
        let base = "\(field.rawValue).\(op.rawValue)=\(value)"
        switch field {
        case .firstRelationship, .firstCharacter:
            let variantSuffix = usesVariants ? "|v=1" : ""
            return "\(base)|n=\(effectiveLimit)\(variantSuffix)"
        case .relationshipCount:
            let variantSuffix = usesVariants ? "|v=1" : ""
            return "\(base)\(variantSuffix)"
        default:
            return base
        }
    }

    public var displayLabel: String {
        let text: String
        switch field {
        case .firstRelationship:
            text = effectiveLimit == 1 ? "First-listed relationship" : "Relationship in first \(effectiveLimit)"
        case .firstCharacter:
            text = effectiveLimit == 1 ? "First-listed character" : "Character in first \(effectiveLimit)"
        case .relationshipCount:
            text = "Relationship count"
        default:
            text = field.label
        }
        return usesVariants ? "\(text) (variants)" : text
    }

    /// Non-nil when this rule uses a regex operator with an invalid or overlong pattern.
    public var regexValidationError: String? {
        guard op == .matchesRegex || op == .notMatchesRegex else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return Self.validateRegexPattern(trimmed)
    }

    private static let maxRegexPatternLength = 512

    static func validateRegexPattern(
        _ pattern: String,
        options: NSRegularExpression.Options = [.caseInsensitive]
    ) -> String? {
        if pattern.utf16.count > maxRegexPatternLength {
            return "Regex pattern exceeds maximum length of \(maxRegexPatternLength) characters."
        }
        if pattern.range(of: #"\\[1-9]"#, options: .regularExpression) != nil
            || pattern.range(of: #"\([^()]*[*+?{][^()]*\)\s*[*+?{]"#, options: .regularExpression) != nil {
            return "Regex pattern uses nested quantifiers or backreferences that are disallowed for safety."
        }
        do {
            _ = try NSRegularExpression(pattern: pattern, options: options)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public var isComplete: Bool {
        switch field {
        case .crossover:
            return true
        case .status:
            return AO3CompletionStatus(userValue: value) != nil
        case .wordCountGT, .wordCountLT, .kudosGT, .kudosLT:
            return Int(value) != nil
        case .relationshipCount:
            guard let num = Int(value.trimmingCharacters(in: .whitespaces)) else { return false }
            return num >= 1
        default:
            return !value.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    public var numericValue: Int? { Int(value) }

    /// Operators valid for the current field.
    ///
    /// §9 (revised): `.tag` previously fell through to `default` ->
    /// `textOperators`, which does not include `.notEquals`. FilterRuleRow's
    /// `rule` is a live `@Binding` straight into the applied
    /// `FilterExpression`, and both `normalizeOperator()` (called on
    /// `.onAppear`) and `operatorBinding`'s getter treat any `op` not in
    /// `availableOperators` as invalid, silently overwriting it with
    /// `availableOperators[0]`. Since the AO3-style filter popup writes
    /// `.tag`/`.notEquals` rules for every excluded tag (see
    /// `AO3FilterPopupState.buildExpression`), simply opening the regular
    /// filter drawer -- which renders one `FilterRuleRow` per rule --
    /// silently rewrote every excluded tag into `.contains` (a substring
    /// *include*, not an exclude) before the user touched anything. `.tag`
    /// now gets its own case so `.notEquals` survives the round trip; order
    /// matches `textOperators` with `.notEquals` appended last so a
    /// freshly-switched-to-`.tag` row (via the field Picker's
    /// `.onChange`-driven reset to `availableOperators[0]`) still defaults
    /// to `.contains`, unchanged from before this fix.
    public var availableOperators: [FilterOperator] {
        switch field {
        case .rating:
            return FilterOperator.ratingOperators
        case .warning, .category, .collection, .status, .crossover, .firstRelationship, .firstCharacter:
            return FilterOperator.exactOperators
        case .tag, .authorName:
            return FilterOperator.textOperators + [.notEquals]
        case .fulltext:
            return [.contains, .notContains]
        case .wordCountGT, .wordCountLT, .kudosGT, .kudosLT, .relationshipCount:
            return FilterOperator.numericOperators
        default:
            return FilterOperator.textOperators
        }
    }

    /// True only when the counterpart exists AND this rule's field offers it.
    public var canToggleNegation: Bool {
        guard let other = op.negatedCounterpart else { return false }
        return availableOperators.contains(other)
    }

    /// Field-aware display label for operators in UI pickers.
    public func operatorLabel(_ op: FilterOperator) -> String {
        if field == .tag && op == .startsWith {
            return "name starts with"
        }
        return op.label
    }
}

// MARK: - FilterGroup

/// A group of rules joined by a single conjunction.
/// Multiple groups are joined by the OPPOSITE conjunction at the top level.
///
/// Example — two groups, top-level OR between them:
///   Group 1 (AND): Tag=Fantasy, Tag=Romance   → Fantasy AND Romance
///   Group 2 (AND): Rating=Explicit            → Explicit
///   Result: (Fantasy AND Romance) OR Explicit
///
/// The top-level conjunction is stored on the first group; it is the conjunction
/// used *between* groups (not within them). Within a group, `conjunction` applies.
public struct FilterGroup: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var rules: [FilterRule]
    /// How rules within this group are joined.
    public var conjunction: FilterConjunction

    public init(rules: [FilterRule] = [], conjunction: FilterConjunction = .and) {
        self.rules = rules
        self.conjunction = conjunction
    }

    public var isComplete: Bool { rules.contains(where: \.isComplete) }
    public var completeRules: [FilterRule] { rules.filter(\.isComplete) }
}

// MARK: - FilterExpression

/// The full filter state: a list of groups joined by `groupConjunction`.
public struct FilterExpression: Codable, Equatable, Sendable {
    public var groups: [FilterGroup]
    /// How groups are joined to each other.
    public var groupConjunction: FilterConjunction

    public init() {
        groups = [FilterGroup()]
        groupConjunction = .or
    }

    public init(groups: [FilterGroup], groupConjunction: FilterConjunction = .or) {
        self.groups = groups
        self.groupConjunction = groupConjunction
    }

    public var isEmpty: Bool { groups.allSatisfy { $0.rules.isEmpty } }
    public var hasCompleteRules: Bool { groups.contains { $0.isComplete } }
}
