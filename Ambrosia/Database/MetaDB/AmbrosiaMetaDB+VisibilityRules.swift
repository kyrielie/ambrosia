// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

extension AmbrosiaMetaDB {

    nonisolated func allVisibilityRules() async -> [VisibilityRule] {
        await reader.withConnection { readDB in
            let sql = """
                SELECT id, rule_type, field, value, match_mode, created_at, enabled
                FROM visibility_rules
                ORDER BY rule_type ASC, created_at DESC, id DESC
                """
            guard let rows = try? readDB.prepare(sql) else { return [] }
            return rows.compactMap(Self.decodeVisibilityRule(from:))
        }
    }

    nonisolated func allEnabledVisibilityRules() async -> [VisibilityRule] {
        await reader.withConnection { readDB in
            let sql = """
                SELECT id, rule_type, field, value, match_mode, created_at, enabled
                FROM visibility_rules
                WHERE enabled = 1
                ORDER BY rule_type ASC, created_at DESC, id DESC
                """
            guard let rows = try? readDB.prepare(sql) else { return [] }
            return rows.compactMap(Self.decodeVisibilityRule(from:))
        }
    }

    @discardableResult
    func addVisibilityRule(
        ruleType: VisibilityRuleType,
        field: VisibilityRuleField,
        value: String,
        matchMode: VisibilityMatchMode = .exact,
        enabled: Bool = true
    ) throws -> VisibilityRule {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let timestamp = now.timeIntervalSince1970
        let sql = """
            INSERT INTO visibility_rules (rule_type, field, value, match_mode, created_at, enabled)
            VALUES (?, ?, ?, ?, ?, ?)
            """
        try db.run(sql, [
            ruleType.rawValue as Binding?,
            field.rawValue as Binding?,
            trimmed as Binding?,
            matchMode.rawValue as Binding?,
            timestamp as Binding?,
            (enabled ? 1 : 0) as Binding?
        ])
        let rowID = db.lastInsertRowid
        bumpVisibilityInputsRevision()
        return VisibilityRule(
            id: rowID,
            ruleType: ruleType,
            field: field,
            value: trimmed,
            matchMode: matchMode,
            createdAt: now,
            enabled: enabled
        )
    }

    func setVisibilityRuleEnabled(id: Int64, enabled: Bool) throws {
        try db.run(
            "UPDATE visibility_rules SET enabled = ? WHERE id = ?",
            [(enabled ? 1 : 0) as Binding?, id as Binding?]
        )
        bumpVisibilityInputsRevision()
    }

    func deleteVisibilityRule(id: Int64) throws {
        try db.run("DELETE FROM visibility_rules WHERE id = ?", [id as Binding?])
        bumpVisibilityInputsRevision()
    }

    func deleteVisibilityRules(ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try db.transaction {
            for id in ids {
                try db.run("DELETE FROM visibility_rules WHERE id = ?", [id as Binding?])
            }
        }
        bumpVisibilityInputsRevision()
    }

    private static func decodeVisibilityRule(from row: Statement.Element) -> VisibilityRule? {
        guard let id = row[0] as? Int64,
              let rawType = row[1] as? String,
              let ruleType = VisibilityRuleType(rawValue: rawType),
              let rawField = row[2] as? String,
              let field = VisibilityRuleField(rawValue: rawField),
              let value = row[3] as? String,
              let rawMode = row[4] as? String,
              let matchMode = VisibilityMatchMode(rawValue: rawMode) else {
            return nil
        }
        let createdEpoch = (row[5] as? Double) ?? 0
        let enabledInt = (row[6] as? Int64) ?? 1
        return VisibilityRule(
            id: id,
            ruleType: ruleType,
            field: field,
            value: value,
            matchMode: matchMode,
            createdAt: Date(timeIntervalSince1970: createdEpoch),
            enabled: enabledInt != 0
        )
    }
}
