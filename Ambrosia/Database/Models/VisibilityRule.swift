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

    static func evaluateBlockedIDs(
        works: [WorkInput],
        rules: [VisibilityRule],
        protectedIDs: Set<Int>,
        keepInteractedWorksVisible: Bool,
        tagExpansions: [String: [String]] = [:]
    ) -> (blockedIDs: Set<Int>, protectedCount: Int) {
        let enabledRules = rules.filter { $0.enabled && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let blockRules = enabledRules.filter { $0.ruleType == .block }
        guard !blockRules.isEmpty else { return ([], 0) }
        let allowRules = enabledRules.filter { $0.ruleType == .allow }

        var blocked: Set<Int> = []
        var protectedCount = 0

        for work in works {
            let matchesBlock = blockRules.contains { matches($0, work: work, tagExpansions: tagExpansions) }
            guard matchesBlock else { continue }

            if keepInteractedWorksVisible && protectedIDs.contains(work.calibreID) {
                protectedCount += 1
                continue
            }
            if allowRules.contains(where: { matches($0, work: work, tagExpansions: tagExpansions) }) {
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
        let before = evaluateBlockedIDs(
            works: works,
            rules: existingRules,
            protectedIDs: protectedIDs,
            keepInteractedWorksVisible: keepInteractedWorksVisible,
            tagExpansions: tagExpansions
        )
        let after = evaluateBlockedIDs(
            works: works,
            rules: existingRules + [candidate],
            protectedIDs: protectedIDs,
            keepInteractedWorksVisible: keepInteractedWorksVisible,
            tagExpansions: tagExpansions
        )

        let matchingWorks = works.filter { matches(candidate, work: $0, tagExpansions: tagExpansions) }
        let newlyHidden = after.blockedIDs.subtracting(before.blockedIDs).count
        let protectedMatches = keepInteractedWorksVisible
            ? matchingWorks.filter { protectedIDs.contains($0.calibreID) }.count
            : 0

        return ImpactPreview(
            matchingCount: matchingWorks.count,
            newlyHiddenCount: newlyHidden,
            protectedByInteractionCount: protectedMatches
        )
    }

    static func firstMatchingBlockRule(
        for work: WorkInput,
        rules: [VisibilityRule],
        tagExpansions: [String: [String]] = [:]
    ) -> VisibilityRule? {
        rules.first { rule in
            rule.enabled
                && rule.ruleType == .block
                && matches(rule, work: work, tagExpansions: tagExpansions)
        }
    }

    static func matches(
        _ rule: VisibilityRule,
        work: WorkInput,
        tagExpansions: [String: [String]] = [:]
    ) -> Bool {
        let needle = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return false }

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

        let needles: [String]
        if rule.field == .tag, let expanded = tagExpansions[needle], !expanded.isEmpty {
            needles = expanded
        } else {
            needles = [needle]
        }

        switch rule.matchMode {
        case .exact:
            return candidates.contains { candidate in
                needles.contains { candidate.caseInsensitiveCompare($0) == .orderedSame }
            }
        case .contains:
            return candidates.contains { candidate in
                needles.contains { candidate.localizedCaseInsensitiveContains($0) }
            }
        }
    }
}
