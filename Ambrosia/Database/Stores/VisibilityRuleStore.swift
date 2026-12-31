// SPDX-License-Identifier: GPL-3.0-only
import Foundation

protocol VisibilityRuleStoring: Sendable {
    func allVisibilityRules() async -> [VisibilityRule]
    func allEnabledVisibilityRules() async -> [VisibilityRule]
    func setVisibilityRuleEnabled(id: Int64, enabled: Bool) async throws
    func deleteVisibilityRule(id: Int64) async throws
}

/// Focused facade over `AmbrosiaMetaDB` for visibility rules, tag roles, and bulk visibility metadata.
struct VisibilityRuleStore: VisibilityRuleStoring, Sendable {
    let metaDB: AmbrosiaMetaDB

    func allVisibilityRules() async -> [VisibilityRule] {
        await metaDB.allVisibilityRules()
    }

    func allEnabledVisibilityRules() async -> [VisibilityRule] {
        await metaDB.allEnabledVisibilityRules()
    }

    @discardableResult
    func addVisibilityRule(
        ruleType: VisibilityRuleType,
        field: VisibilityRuleField,
        value: String,
        matchMode: VisibilityMatchMode = .exact,
        enabled: Bool = true
    ) async throws -> VisibilityRule {
        try await metaDB.addVisibilityRule(
            ruleType: ruleType,
            field: field,
            value: value,
            matchMode: matchMode,
            enabled: enabled
        )
    }

    func setVisibilityRuleEnabled(id: Int64, enabled: Bool) async throws {
        try await metaDB.setVisibilityRuleEnabled(id: id, enabled: enabled)
    }

    func deleteVisibilityRule(id: Int64) async throws {
        try await metaDB.deleteVisibilityRule(id: id)
    }

    func deleteVisibilityRules(ids: [Int64]) async throws {
        try await metaDB.deleteVisibilityRules(ids: ids)
    }

    func allVisibilityMetadata() async -> (ao3ByID: [Int: AmbrosiaMetaDB.VisibilityAO3MetadataRow], seriesByID: [Int: [String]]) {
        await metaDB.allVisibilityMetadata()
    }

    func tagRoles(for names: [String]) async -> [String: Set<AO3TagRole>] {
        await metaDB.tagRoles(for: names)
    }

    func tagRoles(for tagName: String) async -> Set<AO3TagRole> {
        await metaDB.tagRoles(for: tagName)
    }
}

extension AmbrosiaMetaDB {
    nonisolated var visibilityRuleStore: VisibilityRuleStore { VisibilityRuleStore(metaDB: self) }
}
