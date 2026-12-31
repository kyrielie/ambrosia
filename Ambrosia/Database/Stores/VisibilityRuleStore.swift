// SPDX-License-Identifier: GPL-3.0-only
import Foundation

protocol VisibilityRuleStoring: Sendable {
    func allVisibilityRules() async -> [VisibilityRule]
    func allEnabledVisibilityRules() async -> [VisibilityRule]
    func setVisibilityRuleEnabled(id: Int64, enabled: Bool) async throws
    func deleteVisibilityRule(id: Int64) async throws
}

/// Focused facade over `AmbrosiaMetaDB` for visibility rules and bulk visibility metadata.
struct VisibilityRuleStore: VisibilityRuleStoring, Sendable {
    let metaDB: AmbrosiaMetaDB

    func allVisibilityRules() async -> [VisibilityRule] {
        await metaDB.allVisibilityRules()
    }

    func allEnabledVisibilityRules() async -> [VisibilityRule] {
        await metaDB.allEnabledVisibilityRules()
    }

    func setVisibilityRuleEnabled(id: Int64, enabled: Bool) async throws {
        try await metaDB.setVisibilityRuleEnabled(id: id, enabled: enabled)
    }

    func deleteVisibilityRule(id: Int64) async throws {
        try await metaDB.deleteVisibilityRule(id: id)
    }

    func allVisibilityMetadata() async -> (ao3ByID: [Int: AmbrosiaMetaDB.VisibilityAO3MetadataRow], seriesByID: [Int: [String]]) {
        await metaDB.allVisibilityMetadata()
    }
}

extension AmbrosiaMetaDB {
    nonisolated var visibilityRuleStore: VisibilityRuleStore { VisibilityRuleStore(metaDB: self) }
}
