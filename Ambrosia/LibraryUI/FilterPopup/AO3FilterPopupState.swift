import Foundation

// MARK: - AO3FilterPopupState
//
// Independent, checkbox-shaped filter state modeled on AO3's own
// `_filters.html.erb` include/exclude panel. This is intentionally NOT
// derived from or synchronized with `FilterExpression` — it builds its own
// state and performs a one-way overwrite of `LibraryToolbarState
// .filterExpression` on Apply. See the AO3-style filter popup plan, §3.4.

@MainActor
@Observable
final class AO3FilterPopupState {

    // MARK: Tag facet fields (checkbox, include/exclude, mutually exclusive per value)

    var includedFandoms: Set<String> = []
    var excludedFandoms: Set<String> = []
    var includedRelationships: Set<String> = []
    var excludedRelationships: Set<String> = []
    var includedCharacters: Set<String> = []
    var excludedCharacters: Set<String> = []
    var includedFreeforms: Set<String> = []
    var excludedFreeforms: Set<String> = []
    var includedAuthors: Set<String> = []
    var excludedAuthors: Set<String> = []

    // Warning/Category use AO3's own fixed vocabularies (AO3Warning/AO3Category)
    // rather than free-form facet strings, but are still include/exclude pairs.
    var includedWarnings: Set<AO3Warning> = []
    var excludedWarnings: Set<AO3Warning> = []
    var includedCategories: Set<AO3Category> = []
    var excludedCategories: Set<AO3Category> = []

    // MARK: Rating — AO3 renders this as a radio group when including (only one
    // rating can be "included" at a time), but still allows several ratings to
    // be excluded independently. Mirrors that asymmetry exactly (see
    // _filters.html.erb: radio only when filter_action == "include").
    var includedRating: AO3Rating?
    var excludedRatings: Set<AO3Rating> = []

    // MARK: More Options — 3-way, matching AO3's blank/F/T radio groups exactly.
    enum TriState {
        case any
        case excludeOnly
        case includeOnly
    }
    var crossoverState: TriState = .any
    var completionState: TriState = .any

    // MARK: Word Count — authentic AO3 "From / To" bounds
    var wordsFrom: Int?
    var wordsTo: Int?

    // MARK: Passthrough drawer rules and groups preserved losslessly
    var passthroughRules: [FilterRule] = []
    var passthroughGroups: [FilterGroup] = []
    var passthroughGroupConjunction: FilterConjunction = .and

    // MARK: Sort (mirrors AO3's single "Sort and Filter" button doing both jobs)
    var sortField: SortField = .title
    var ascending: Bool = true

    // MARK: Lifetime tracking
    //
    // Digest of (FilterExpression, searchText) captured when this state was
    // created or last applied. Compared against the live toolbar state each
    // time the popup window is (re)opened; a mismatch means the underlying
    // search/filter changed since, so this state is discarded in favor of a
    // fresh `AO3FilterPopupState()`.
    //
    // §9: `var`, not `let` — apply() resynchronizes this after a successful
    // Apply so a reopen of the same popup doesn't see its own just-applied
    // expression as an "external" change and wipe the checkboxes that
    // produced it. See fix plan §3b.
    var capturedDigest: String

    init(capturedDigest: String) {
        self.capturedDigest = capturedDigest
    }

    // MARK: Mutual exclusion helpers (mirrors AO3's toggleInclude/toggleExclude)
    //
    // These switch on an explicit field enum and access each property
    // directly rather than going through a `WritableKeyPath` subscript.
    // `@Observable`'s macro-synthesized storage does not support keyPath
    // subscripting on the type at all -- not just in-place mutation
    // (`self[keyPath: kp].remove(...)`), but even a plain
    // `self[keyPath: kp] = newValue` assignment fails to typecheck
    // ("Cannot assign through subscript: 'self' is immutable"). Ordinary
    // property access (`self.includedFandoms = ...`) is unaffected, so
    // dispatching through a switch avoids the problem entirely.
    enum StringTagField {
        case fandom, relationship, character, freeform, author
    }

    func isIncluded(_ value: String, field: StringTagField) -> Bool {
        switch field {
        case .fandom:       return includedFandoms.contains(value)
        case .relationship: return includedRelationships.contains(value)
        case .character:    return includedCharacters.contains(value)
        case .freeform:     return includedFreeforms.contains(value)
        case .author:       return includedAuthors.contains(value)
        }
    }

    func isExcluded(_ value: String, field: StringTagField) -> Bool {
        switch field {
        case .fandom:       return excludedFandoms.contains(value)
        case .relationship: return excludedRelationships.contains(value)
        case .character:    return excludedCharacters.contains(value)
        case .freeform:     return excludedFreeforms.contains(value)
        case .author:       return excludedAuthors.contains(value)
        }
    }

    func toggleInclude(_ value: String, field: StringTagField) {
        switch field {
        case .fandom:
            if includedFandoms.contains(value) { includedFandoms.remove(value) } else { includedFandoms.insert(value); excludedFandoms.remove(value) }
        case .relationship:
            if includedRelationships.contains(value) {
                includedRelationships.remove(value)
            } else {
                includedRelationships.insert(value)
                excludedRelationships.remove(value)
            }
        case .character:
            if includedCharacters.contains(value) {
                includedCharacters.remove(value)
            } else {
                includedCharacters.insert(value)
                excludedCharacters.remove(value)
            }
        case .freeform:
            if includedFreeforms.contains(value) { includedFreeforms.remove(value) } else { includedFreeforms.insert(value); excludedFreeforms.remove(value) }
        case .author:
            if includedAuthors.contains(value) { includedAuthors.remove(value) } else { includedAuthors.insert(value); excludedAuthors.remove(value) }
        }
    }

    func toggleExclude(_ value: String, field: StringTagField) {
        switch field {
        case .fandom:
            if excludedFandoms.contains(value) { excludedFandoms.remove(value) } else { excludedFandoms.insert(value); includedFandoms.remove(value) }
        case .relationship:
            if excludedRelationships.contains(value) {
                excludedRelationships.remove(value)
            } else {
                excludedRelationships.insert(value)
                includedRelationships.remove(value)
            }
        case .character:
            if excludedCharacters.contains(value) {
                excludedCharacters.remove(value)
            } else {
                excludedCharacters.insert(value)
                includedCharacters.remove(value)
            }
        case .freeform:
            if excludedFreeforms.contains(value) { excludedFreeforms.remove(value) } else { excludedFreeforms.insert(value); includedFreeforms.remove(value) }
        case .author:
            if excludedAuthors.contains(value) { excludedAuthors.remove(value) } else { excludedAuthors.insert(value); includedAuthors.remove(value) }
        }
    }
}

// MARK: - Digest helper

/// Builds the digest used to decide whether a popup's in-progress checkbox
/// state should be kept (search/filter unchanged since last open/Apply) or
/// discarded (search/filter changed underneath it). Reuses
/// `FilterResultCacheKey`'s `expressionDigest` construction rather than
/// inventing a second hashing scheme; the versions are irrelevant here
/// (that field tracks book-list membership, not filter identity) so it is
/// passed as a throwaway constant.
@MainActor
enum AO3FilterPopupDigest {
    static func current(toolbarState: LibraryToolbarState) -> String {
        let key = FilterResultCacheKey(
            expression: toolbarState.filterExpression,
            visibilityVersion: 0,
            pinnedCollectionVersion: 0
        )
        return key.expressionDigest + "||" + toolbarState.searchText
    }
}

// MARK: - Building the final FilterExpression on Apply

extension AO3FilterPopupState {
    /// Builds a fresh `FilterExpression` from the popup's own state. This is
    /// a one-way overwrite target for `LibraryToolbarState.filterExpression`
    /// — it does not attempt to preserve anything from whatever expression
    /// was previously active.
    /// Preserves any unmanaged rules from an existing FilterExpression (e.g. collection, title)
    /// so applying the AO3 filter does not erase them.
    func syncPassthrough(from expression: FilterExpression) {
        var unmanaged: [FilterRule] = []
        for group in expression.groups {
            for rule in group.rules {
                switch rule.field {
                case .tag, .warning, .category, .rating, .crossover, .status, .authorName, .wordCountGT, .wordCountLT:
                    break
                default:
                    unmanaged.append(rule)
                }
            }
        }
        self.passthroughRules = unmanaged
    }

    /// Hydrates AO3 filter popup state from an existing `FilterExpression` using
    /// the fast in-memory `tagRoles` lookup, preserving unmanaged rules in `passthroughRules`.
    func hydrate(from expression: FilterExpression, tagRoles: (String) -> Set<AO3TagRole>) {
        includedFandoms = []
        excludedFandoms = []
        includedRelationships = []
        excludedRelationships = []
        includedCharacters = []
        excludedCharacters = []
        includedFreeforms = []
        excludedFreeforms = []
        includedAuthors = []
        excludedAuthors = []
        includedWarnings = []
        excludedWarnings = []
        includedCategories = []
        excludedCategories = []
        includedRating = nil
        excludedRatings = []
        crossoverState = .any
        completionState = .any
        wordsFrom = nil
        wordsTo = nil
        passthroughRules = []
        passthroughGroups = []
        passthroughGroupConjunction = expression.groupConjunction

        let preserveWholeGroups = expression.groups.count > 1 && expression.groupConjunction == .or
        for group in expression.groups {
            if preserveWholeGroups || group.conjunction == .or {
                if !group.rules.isEmpty {
                    passthroughGroups.append(group)
                }
                continue
            }
            for rule in group.rules {
                guard rule.isComplete else {
                    passthroughRules.append(rule)
                    continue
                }
                hydrateRule(rule, tagRoles: tagRoles)
            }
        }
    }

    private func hydrateRule(_ rule: FilterRule, tagRoles: (String) -> Set<AO3TagRole>) {
        let isExactMatchOp = rule.op == .equals || rule.op == .notEquals
        let isExclude = rule.op.isNegated
        switch rule.field {
        case .tag:
            guard isExactMatchOp else {
                passthroughRules.append(rule)
                return
            }
            let primary = tagRoles(rule.value).first ?? .freeform
            hydrateTagValue(rule.value, role: primary, isExclude: isExclude, originalRule: rule)
        case .authorName:
            guard isExactMatchOp else {
                passthroughRules.append(rule)
                return
            }
            if isExclude { excludedAuthors.insert(rule.value) } else { includedAuthors.insert(rule.value) }
        case .warning:
            guard isExactMatchOp else {
                passthroughRules.append(rule)
                return
            }
            hydrateEnum(AO3Warning(rawValue: rule.value), into: &includedWarnings, excluding: &excludedWarnings,
                        isExclude: isExclude, fallback: rule)
        case .category:
            guard isExactMatchOp else {
                passthroughRules.append(rule)
                return
            }
            hydrateEnum(AO3Category(rawValue: rule.value), into: &includedCategories, excluding: &excludedCategories,
                        isExclude: isExclude, fallback: rule)
        case .rating:
            guard isExactMatchOp else {
                passthroughRules.append(rule)
                return
            }
            hydrateRating(rule.value, isExclude: isExclude, fallback: rule)
        case .crossover:
            guard isExactMatchOp else {
                passthroughRules.append(rule)
                return
            }
            crossoverState = (rule.op == .notEquals) ? .excludeOnly : .includeOnly
        case .status:
            if rule.op == .equals && rule.value == AO3CompletionStatus.complete.rawValue {
                completionState = .includeOnly
            } else if rule.op == .equals && rule.value == AO3CompletionStatus.workInProgress.rawValue {
                completionState = .excludeOnly
            } else {
                passthroughRules.append(rule)
            }
        case .wordCountGT:
            if let parsed = Int(rule.value) {
                wordsFrom = parsed
            } else {
                passthroughRules.append(rule)
            }
        case .wordCountLT:
            if let parsed = Int(rule.value) {
                wordsTo = parsed
            } else {
                passthroughRules.append(rule)
            }
        default:
            passthroughRules.append(rule)
        }
    }

    private func hydrateTagValue(
        _ value: String,
        role: AO3TagRole,
        isExclude: Bool,
        originalRule: FilterRule
    ) {
        switch role {
        case .fandom:
            if isExclude { excludedFandoms.insert(value) } else { includedFandoms.insert(value) }
        case .relationship, .platonicRelationship:
            if isExclude { excludedRelationships.insert(value) } else { includedRelationships.insert(value) }
        case .character:
            if isExclude { excludedCharacters.insert(value) } else { includedCharacters.insert(value) }
        case .warning:
            hydrateEnum(AO3Warning(rawValue: value), into: &includedWarnings, excluding: &excludedWarnings,
                        isExclude: isExclude, fallback: originalRule)
        case .category:
            hydrateEnum(AO3Category(rawValue: value), into: &includedCategories, excluding: &excludedCategories,
                        isExclude: isExclude, fallback: originalRule)
        case .rating:
            hydrateRating(value, isExclude: isExclude, fallback: originalRule)
        case .freeform, .unknown:
            if isExclude { excludedFreeforms.insert(value) } else { includedFreeforms.insert(value) }
        }
    }

    private func hydrateEnum<T: Hashable>(
        _ value: T?,
        into included: inout Set<T>,
        excluding excluded: inout Set<T>,
        isExclude: Bool,
        fallback: FilterRule
    ) {
        guard let value else {
            passthroughRules.append(fallback)
            return
        }
        if isExclude { excluded.insert(value) } else { included.insert(value) }
    }

    private func hydrateRating(_ rawValue: String, isExclude: Bool, fallback: FilterRule) {
        guard let rating = AO3Rating(rawValue: rawValue) else {
            passthroughRules.append(fallback)
            return
        }
        if isExclude { excludedRatings.insert(rating) } else { includedRating = rating }
    }

    func buildExpression() -> FilterExpression {
        var includeGroup = FilterGroup(conjunction: .and)
        var excludeGroup = FilterGroup(conjunction: .and) // AND-of-NOTs == AO3's must_not-any semantics

        func addTagRules(include: Set<String>, exclude: Set<String>, field: FilterField = .tag) {
            for value in include { includeGroup.rules.append(FilterRule(field: field, op: .equals, value: value)) }
            for value in exclude { excludeGroup.rules.append(FilterRule(field: field, op: .notEquals, value: value)) }
        }

        addTagRules(include: includedFandoms, exclude: excludedFandoms)
        addTagRules(include: includedRelationships, exclude: excludedRelationships)
        addTagRules(include: includedCharacters, exclude: excludedCharacters)
        addTagRules(include: includedFreeforms, exclude: excludedFreeforms)
        addTagRules(include: includedAuthors, exclude: excludedAuthors, field: .authorName)

        for warning in includedWarnings { includeGroup.rules.append(FilterRule(field: .warning, op: .equals, value: warning.rawValue)) }
        for warning in excludedWarnings { excludeGroup.rules.append(FilterRule(field: .warning, op: .notEquals, value: warning.rawValue)) }
        for category in includedCategories { includeGroup.rules.append(FilterRule(field: .category, op: .equals, value: category.rawValue)) }
        for category in excludedCategories { excludeGroup.rules.append(FilterRule(field: .category, op: .notEquals, value: category.rawValue)) }

        if let includedRating {
            includeGroup.rules.append(FilterRule(field: .rating, op: .equals, value: includedRating.rawValue))
        }
        for rating in excludedRatings {
            excludeGroup.rules.append(FilterRule(field: .rating, op: .notEquals, value: rating.rawValue))
        }

        switch crossoverState {
        case .any: break
        case .includeOnly: includeGroup.rules.append(FilterRule(field: .crossover, op: .equals))
        case .excludeOnly: includeGroup.rules.append(FilterRule(field: .crossover, op: .notEquals))
        }
        switch completionState {
        case .any: break
        case .includeOnly: includeGroup.rules.append(FilterRule(field: .status, op: .equals, value: AO3CompletionStatus.complete.rawValue))
        case .excludeOnly: includeGroup.rules.append(FilterRule(field: .status, op: .equals, value: AO3CompletionStatus.workInProgress.rawValue))
        }

        if let wordsFrom {
            includeGroup.rules.append(FilterRule(field: .wordCountGT, op: .equals, value: "\(wordsFrom)"))
        }
        if let wordsTo {
            includeGroup.rules.append(FilterRule(field: .wordCountLT, op: .equals, value: "\(wordsTo)"))
        }

        includeGroup.rules.append(contentsOf: passthroughRules)

        var expr = FilterExpression()
        var groups = [includeGroup, excludeGroup].filter { !$0.rules.isEmpty }
        groups.append(contentsOf: passthroughGroups.filter { !$0.rules.isEmpty })
        expr.groups = groups
        expr.groupConjunction = passthroughGroups.isEmpty ? .and : passthroughGroupConjunction
        return expr.groups.isEmpty ? FilterExpression() : expr
    }
}
