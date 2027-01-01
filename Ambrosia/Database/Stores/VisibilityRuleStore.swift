// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

protocol VisibilityRuleStoring: Sendable {
    func allVisibilityRules() async -> [VisibilityRule]
    func allEnabledVisibilityRules() async -> [VisibilityRule]
    func setVisibilityRuleEnabled(id: Int64, enabled: Bool) async throws
    func deleteVisibilityRule(id: Int64) async throws
}

/// Owns SQLite queries and mutations for `visibility_rules`, executing reads on
/// `AmbrosiaMetaDBReader` (concurrent WAL) and writes on `AmbrosiaMetaDB`.
struct VisibilityRuleStore: VisibilityRuleStoring, Sendable {
    let metaDB: AmbrosiaMetaDB

    func allVisibilityRules() async -> [VisibilityRule] {
        await metaDB.reader.withConnection { readDB in
            Self.fetchAllVisibilityRules(on: readDB)
        }
    }

    func allEnabledVisibilityRules() async -> [VisibilityRule] {
        await metaDB.reader.withConnection { readDB in
            Self.fetchEnabledVisibilityRules(on: readDB)
        }
    }

    @discardableResult
    func addVisibilityRule(
        ruleType: VisibilityRuleType,
        field: VisibilityRuleField,
        value: String,
        matchMode: VisibilityMatchMode = .exact,
        enabled: Bool = true
    ) async throws -> VisibilityRule {
        let rule = try await metaDB.withWriteConnection { db in
            try Self.insertVisibilityRule(
                ruleType: ruleType,
                field: field,
                value: value,
                matchMode: matchMode,
                enabled: enabled,
                on: db
            )
        }
        await metaDB.bumpVisibilityInputsRevision()
        return rule
    }

    func setVisibilityRuleEnabled(id: Int64, enabled: Bool) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.updateVisibilityRuleEnabled(id: id, enabled: enabled, on: db)
        }
        await metaDB.bumpVisibilityInputsRevision()
    }

    func deleteVisibilityRule(id: Int64) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.removeVisibilityRule(id: id, on: db)
        }
        await metaDB.bumpVisibilityInputsRevision()
    }

    func deleteVisibilityRules(ids: [Int64]) async throws {
        guard !ids.isEmpty else { return }
        try await metaDB.inWriteTransaction { db in
            try Self.removeVisibilityRules(ids: ids, on: db)
        }
        await metaDB.bumpVisibilityInputsRevision()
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

    // MARK: - Direct SQL Operations

    static func fetchAllVisibilityRules(on db: Connection) -> [VisibilityRule] {
        let sql = """
            SELECT id, rule_type, field, value, match_mode, created_at, enabled
            FROM visibility_rules
            ORDER BY rule_type ASC, created_at DESC, id DESC
            """
        guard let rows = try? db.prepare(sql) else { return [] }
        return rows.compactMap(decodeVisibilityRule(from:))
    }

    static func fetchEnabledVisibilityRules(on db: Connection) -> [VisibilityRule] {
        let sql = """
            SELECT id, rule_type, field, value, match_mode, created_at, enabled
            FROM visibility_rules
            WHERE enabled = 1
            ORDER BY rule_type ASC, created_at DESC, id DESC
            """
        guard let rows = try? db.prepare(sql) else { return [] }
        return rows.compactMap(decodeVisibilityRule(from:))
    }

    static func insertVisibilityRule(
        ruleType: VisibilityRuleType,
        field: VisibilityRuleField,
        value: String,
        matchMode: VisibilityMatchMode = .exact,
        enabled: Bool = true,
        on db: Connection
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

    static func updateVisibilityRuleEnabled(id: Int64, enabled: Bool, on db: Connection) throws {
        try db.run(
            "UPDATE visibility_rules SET enabled = ? WHERE id = ?",
            [(enabled ? 1 : 0) as Binding?, id as Binding?]
        )
    }

    static func removeVisibilityRule(id: Int64, on db: Connection) throws {
        try db.run("DELETE FROM visibility_rules WHERE id = ?", [id as Binding?])
    }

    static func removeVisibilityRules(ids: [Int64], on db: Connection) throws {
        for id in ids {
            try db.run("DELETE FROM visibility_rules WHERE id = ?", [id as Binding?])
        }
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

extension AmbrosiaMetaDB {
    nonisolated var visibilityRuleStore: VisibilityRuleStore { VisibilityRuleStore(metaDB: self) }
}
