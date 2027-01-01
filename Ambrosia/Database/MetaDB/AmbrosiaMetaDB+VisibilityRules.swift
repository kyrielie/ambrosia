// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

extension AmbrosiaMetaDB {

    nonisolated func allVisibilityRules() async -> [VisibilityRule] {
        await visibilityRuleStore.allVisibilityRules()
    }

    nonisolated func allEnabledVisibilityRules() async -> [VisibilityRule] {
        await visibilityRuleStore.allEnabledVisibilityRules()
    }

    @discardableResult
    func addVisibilityRule(
        ruleType: VisibilityRuleType,
        field: VisibilityRuleField,
        value: String,
        matchMode: VisibilityMatchMode = .exact,
        enabled: Bool = true
    ) throws -> VisibilityRule {
        let rule = try VisibilityRuleStore.insertVisibilityRule(
            ruleType: ruleType,
            field: field,
            value: value,
            matchMode: matchMode,
            enabled: enabled,
            on: db
        )
        bumpVisibilityInputsRevision()
        return rule
    }

    func setVisibilityRuleEnabled(id: Int64, enabled: Bool) throws {
        try VisibilityRuleStore.updateVisibilityRuleEnabled(id: id, enabled: enabled, on: db)
        bumpVisibilityInputsRevision()
    }

    func deleteVisibilityRule(id: Int64) throws {
        try VisibilityRuleStore.removeVisibilityRule(id: id, on: db)
        bumpVisibilityInputsRevision()
    }

    func deleteVisibilityRules(ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try db.transaction {
            try VisibilityRuleStore.removeVisibilityRules(ids: ids, on: db)
        }
        bumpVisibilityInputsRevision()
    }
}
