// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum VisibilityRuleType: String, CaseIterable, Codable, Sendable, Identifiable {
    case block = "blacklist"
    case allow = "whitelist"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .block: return "Blacklist"
        case .allow: return "Whitelist"
        }
    }
}

enum VisibilityRuleField: String, CaseIterable, Codable, Sendable, Identifiable {
    case tag
    case author
    case series
    case workID = "work_id"
    case calibreID = "calibre_id"
    case rating
    case warning
    case title

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tag:       return "Tag"
        case .author:    return "Author"
        case .series:    return "Series"
        case .workID:    return "Work ID"
        case .calibreID: return "Calibre ID"
        case .rating:    return "Rating"
        case .warning:   return "Warning"
        case .title:     return "Title"
        }
    }
}

enum VisibilityMatchMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case exact
    case contains

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .exact:    return "Exact"
        case .contains: return "Contains"
        }
    }
}

struct VisibilityRule: Identifiable, Codable, Equatable, Sendable {
    let id: Int64
    var ruleType: VisibilityRuleType
    var field: VisibilityRuleField
    var value: String
    var matchMode: VisibilityMatchMode
    var createdAt: Date
    var enabled: Bool
}

/// Pure, actor-free evaluator for Blacklist / Whitelist visibility rules.
///
/// Evaluation order:
/// 1. If `keepInteractedWorksVisible` is true and `protectedIDs.contains(bookID)`
///    (where `protectedIDs` comes from **explicit** Liked / Read Later IDs only,
///    never `effectiveLikedIDs` / `effectiveReadLaterIDs` per D5), the work is kept visible.
/// 2. If any enabled whitelist rule matches the work, it overrides blacklist rules and
///    keeps the work visible.
/// 3. Otherwise, if any enabled blacklist rule matches the work, it is hidden.
enum VisibilityRuleEngine {

    struct WorkInput: Sendable {
        let calibreID: Int
        let tags: [String]
        let authors: [String]
        let seriesNames: [String]
        let workID: String?
        let rating: String?
        let warnings: [String]
        let title: String

        init(
            calibreID: Int,
            tags: [String],
            authors: [String],
            seriesNames: [String],
            workID: String?,
            rating: String?,
            warnings: [String],
            title: String = ""
        ) {
            self.calibreID = calibreID
            self.tags = tags
            self.authors = authors
            self.seriesNames = seriesNames
            self.workID = workID
            self.rating = rating
            self.warnings = warnings
            self.title = title
        }
    }

    struct ImpactPreview: Equatable, Sendable {
        let matchingCount: Int
        let newlyHiddenCount: Int
        let protectedByInteractionCount: Int
    }

    private struct CompiledRule {
        let rule: VisibilityRule
        let exactNeedles: Set<String>
        let containsNeedles: [String]
        let isActive: Bool

        init(rule: VisibilityRule, tagExpansions: [String: [String]]) {
            self.rule = rule
            let needle = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else {
                self.exactNeedles = []
                self.containsNeedles = []
                self.isActive = false
                return
            }

            let expanded: [String]
            if rule.field == .tag, let values = tagExpansions[needle], !values.isEmpty {
                expanded = values
            } else {
                expanded = [needle]
            }

            switch rule.matchMode {
            case .exact:
                self.exactNeedles = Set(expanded.map { $0.lowercased() })
                self.containsNeedles = []
                self.isActive = !self.exactNeedles.isEmpty
            case .contains:
                self.exactNeedles = []
                self.containsNeedles = expanded.map { $0.lowercased() }
                self.isActive = !self.containsNeedles.isEmpty
            }
        }

        func matches(_ work: WorkInput) -> Bool {
            guard isActive else { return false }

            let candidates: [String]
            switch rule.field {
            case .tag:
                candidates = work.tags
            case .author:
                candidates = work.authors
            case .series:
                candidates = work.seriesNames
            case .workID:
                candidates = work.workID.map { [$0] } ?? []
            case .calibreID:
                candidates = [String(work.calibreID)]
            case .rating:
                candidates = work.rating.map { [$0] } ?? []
            case .warning:
                candidates = work.warnings
            case .title:
                candidates = work.title.isEmpty ? [] : [work.title]
            }

            switch rule.matchMode {
            case .exact:
                return candidates.contains { exactNeedles.contains($0.lowercased()) }
            case .contains:
                return candidates.contains { candidate in
                    let lower = candidate.lowercased()
                    return containsNeedles.contains { lower.contains($0) }
                }
            }
        }
    }

    static func evaluateBlockedIDs(
        works: [WorkInput],
        rules: [VisibilityRule],
        protectedIDs: Set<Int>,
        keepInteractedWorksVisible: Bool,
        tagExpansions: [String: [String]] = [:]
    ) -> (blockedIDs: Set<Int>, protectedCount: Int) {
        let blockRules = rules
            .filter { $0.enabled && $0.ruleType == .block }
            .map { CompiledRule(rule: $0, tagExpansions: tagExpansions) }
            .filter(\.isActive)
        guard !blockRules.isEmpty else { return ([], 0) }

        let allowRules = rules
            .filter { $0.enabled && $0.ruleType == .allow }
            .map { CompiledRule(rule: $0, tagExpansions: tagExpansions) }
            .filter(\.isActive)

        var blocked: Set<Int> = []
        var protectedCount = 0

        for work in works {
            let matchesBlock = blockRules.contains { $0.matches(work) }
            guard matchesBlock else { continue }

            if keepInteractedWorksVisible && protectedIDs.contains(work.calibreID) {
                protectedCount += 1
                continue
            }
            if allowRules.contains(where: { $0.matches(work) }) {
                continue
            }
            blocked.insert(work.calibreID)
        }
        return (blocked, protectedCount)
    }

    static func previewImpact(
        adding candidate: VisibilityRule,
        works: [WorkInput],
        existingRules: [VisibilityRule],
        protectedIDs: Set<Int>,
        keepInteractedWorksVisible: Bool,
        tagExpansions: [String: [String]] = [:]
    ) -> ImpactPreview {
        let compiledCandidate = CompiledRule(rule: candidate, tagExpansions: tagExpansions)
        guard candidate.enabled, compiledCandidate.isActive else {
            return ImpactPreview(matchingCount: 0, newlyHiddenCount: 0, protectedByInteractionCount: 0)
        }

        let existingBlockRules = existingRules
            .filter { $0.enabled && $0.ruleType == .block }
            .map { CompiledRule(rule: $0, tagExpansions: tagExpansions) }
            .filter(\.isActive)
        let allowRules = existingRules
            .filter { $0.enabled && $0.ruleType == .allow }
            .map { CompiledRule(rule: $0, tagExpansions: tagExpansions) }
            .filter(\.isActive)

        var matchingCount = 0
        var newlyHiddenCount = 0
        var protectedByInteractionCount = 0

        for work in works {
            guard compiledCandidate.matches(work) else { continue }
            matchingCount += 1

            if keepInteractedWorksVisible && protectedIDs.contains(work.calibreID) {
                protectedByInteractionCount += 1
                continue
            }
            if allowRules.contains(where: { $0.matches(work) }) {
                continue
            }
            if !existingBlockRules.contains(where: { $0.matches(work) }) {
                newlyHiddenCount += 1
            }
        }

        return ImpactPreview(
            matchingCount: matchingCount,
            newlyHiddenCount: newlyHiddenCount,
            protectedByInteractionCount: protectedByInteractionCount
        )
    }

    static func firstMatchingBlockRule(
        for work: WorkInput,
        rules: [VisibilityRule],
        tagExpansions: [String: [String]] = [:]
    ) -> VisibilityRule? {
        for rule in rules where rule.enabled && rule.ruleType == .block {
            if CompiledRule(rule: rule, tagExpansions: tagExpansions).matches(work) {
                return rule
            }
        }
        return nil
    }

    static func matches(
        _ rule: VisibilityRule,
        work: WorkInput,
        tagExpansions: [String: [String]] = [:]
    ) -> Bool {
        CompiledRule(rule: rule, tagExpansions: tagExpansions).matches(work)
    }
}
