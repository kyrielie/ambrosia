// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure bridge converting `FilterExpression` rules (from `FilterDrawerView` or the active
/// library filter) into flat `VisibilityRule` drafts for Blacklist / Whitelist import.
enum VisibilityRuleFilterBridge {

    struct DraftRule: Equatable, Sendable {
        let field: VisibilityRuleField
        let value: String
        let matchMode: VisibilityMatchMode
    }

    struct ConversionResult: Equatable, Sendable {
        let drafts: [DraftRule]
        let skippedCount: Int
    }

    static var standardRatings: [String] {
        AO3Rating.allCases.map(\.rawValue)
    }

    static var standardWarnings: [String] {
        AO3Warning.allCases.map(\.rawValue)
    }

    static let commonTitlePresets: [String] = [
        "podfic",
        "[art]",
        "(art)",
        "[podfic]"
    ]

    static func filterField(for field: VisibilityRuleField) -> FilterField? {
        switch field {
        case .tag: return .tag
        case .author: return .authorName
        case .series: return .series
        case .rating: return .rating
        case .warning: return .warning
        case .title: return .title
        case .workID, .calibreID: return nil
        }
    }

    static func convert(_ expression: FilterExpression) -> ConversionResult {
        var drafts: [DraftRule] = []
        var seen: Set<String> = []
        var skipped = 0

        for group in expression.groups {
            for rule in group.rules {
                let trimmed = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }

                guard let mappedField = mapField(rule.field),
                      let mappedMode = mapMatchMode(rule.op) else {
                    skipped += 1
                    continue
                }

                let dedupeKey = "\(mappedField.rawValue)|\(mappedMode.rawValue)|\(trimmed.lowercased())"
                if seen.insert(dedupeKey).inserted {
                    drafts.append(DraftRule(field: mappedField, value: trimmed, matchMode: mappedMode))
                }
            }
        }
        return ConversionResult(drafts: drafts, skippedCount: skipped)
    }

    private static func mapField(_ field: FilterField) -> VisibilityRuleField? {
        switch field {
        case .tag, .category, .firstRelationship, .firstCharacter:
            return .tag
        case .authorName:
            return .author
        case .series:
            return .series
        case .rating:
            return .rating
        case .warning:
            return .warning
        case .title:
            return .title
        default:
            return nil
        }
    }

    private static func mapMatchMode(_ op: FilterOperator) -> VisibilityMatchMode? {
        switch op {
        case .equals:
            return .exact
        case .contains, .startsWith, .matchesWord:
            return .contains
        case .notContains, .notEquals, .notMatchesWord, .matchesRegex, .notMatchesRegex, .ratingAtMost, .ratingAtLeast:
            return nil
        }
    }
}
