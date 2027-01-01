// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

public enum ActivityEventKind: String, CaseIterable, Codable, Sendable {
    case session
    case annotation
    case collectionAdd = "collection_add"
    case collectionRemove = "collection_remove"
    case search
}

struct StoredActivityEvent: Identifiable, Hashable, Sendable {
    let id: Int64
    let kind: ActivityEventKind
    let occurredAt: Date
    let calibreID: Int?
    let entityID: String?
    let payloadJSON: String
}

/// Owns SQLite queries and mutations for `activity_events`, executing reads on
/// `AmbrosiaMetaDBReader` (concurrent WAL) and writes on `AmbrosiaMetaDB`.
struct ActivityEventStore: Sendable {
    let metaDB: AmbrosiaMetaDB

    @discardableResult
    func recordActivityEvent(
        kind: ActivityEventKind,
        occurredAt: Date = Date(),
        calibreID: Int? = nil,
        entityID: String? = nil,
        payloadJSON: String
    ) async throws -> Int64 {
        try await metaDB.withWriteConnection { db in
            try Self.recordActivityEvent(
                kind: kind,
                occurredAt: occurredAt,
                calibreID: calibreID,
                entityID: entityID,
                payloadJSON: payloadJSON,
                on: db
            )
        }
    }

    func upsertSessionActivityEvent(
        sessionID: Int64,
        occurredAt: Date,
        calibreID: Int,
        payloadJSON: String
    ) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.upsertSessionActivityEvent(
                sessionID: sessionID,
                occurredAt: occurredAt,
                calibreID: calibreID,
                payloadJSON: payloadJSON,
                on: db
            )
        }
    }

    func fetchActivityEvents(
        kinds: [ActivityEventKind]? = nil,
        beforeOccurredAt: Date? = nil,
        beforeID: Int64? = nil,
        limit: Int = 100
    ) async throws -> [StoredActivityEvent] {
        try await metaDB.reader.withConnection { readDB in
            try Self.fetchActivityEvents(
                kinds: kinds,
                beforeOccurredAt: beforeOccurredAt,
                beforeID: beforeID,
                limit: limit,
                on: readDB
            )
        }
    }

    func activityEventCounts() async throws -> [ActivityEventKind: Int] {
        try await metaDB.reader.withConnection { readDB in
            try Self.activityEventCounts(on: readDB)
        }
    }

    func deleteActivityEvent(id: Int64) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.deleteActivityEvent(id: id, on: db)
        }
    }

    func clearActivityAndSearchHistory() async throws {
        try await metaDB.withWriteConnection { db in
            try Self.clearActivityAndSearchHistory(on: db)
        }
    }

    func clearReadingHistory() async throws {
        try await metaDB.inWriteTransaction { db in
            try Self.clearReadingHistory(on: db)
        }
    }

    // MARK: - Direct SQL Operations

    @discardableResult
    static func recordActivityEvent(
        kind: ActivityEventKind,
        occurredAt: Date = Date(),
        calibreID: Int? = nil,
        entityID: String? = nil,
        payloadJSON: String,
        on db: Connection
    ) throws -> Int64 {
        try db.run(
            """
            INSERT INTO activity_events (kind, occurred_at, calibre_id, entity_id, payload_json)
            VALUES (?, ?, ?, ?, ?)
            """,
            [kind.rawValue, occurredAt.timeIntervalSince1970, calibreID, entityID, payloadJSON]
        )
        return db.lastInsertRowid
    }

    static func upsertSessionActivityEvent(
        sessionID: Int64,
        occurredAt: Date,
        calibreID: Int,
        payloadJSON: String,
        on db: Connection
    ) throws {
        let entityKey = String(sessionID)
        let epoch = occurredAt.timeIntervalSince1970
        let existing = try db.scalar(
            """
            SELECT id FROM activity_events
            WHERE kind = ? AND entity_id = ?
            LIMIT 1
            """,
            [ActivityEventKind.session.rawValue, entityKey]
        )
        if let existingID = existing as? Int64 {
            try db.run(
                """
                UPDATE activity_events
                SET occurred_at = ?, calibre_id = ?, payload_json = ?
                WHERE id = ?
                """,
                [epoch, calibreID, payloadJSON, existingID]
            )
        } else {
            _ = try recordActivityEvent(
                kind: .session,
                occurredAt: occurredAt,
                calibreID: calibreID,
                entityID: entityKey,
                payloadJSON: payloadJSON,
                on: db
            )
        }
    }

    static func fetchActivityEvents(
        kinds: [ActivityEventKind]? = nil,
        beforeOccurredAt: Date? = nil,
        beforeID: Int64? = nil,
        limit: Int = 100,
        on db: Connection
    ) throws -> [StoredActivityEvent] {
        guard limit > 0 else { return [] }

        var clauses: [String] = []
        var bindings: [Binding?] = []

        if let kinds, !kinds.isEmpty {
            let placeholders = Array(repeating: "?", count: kinds.count).joined(separator: ", ")
            clauses.append("kind IN (\(placeholders))")
            for kind in kinds {
                bindings.append(kind.rawValue)
            }
        }

        if let beforeOccurredAt, let beforeID {
            let cursorEpoch = beforeOccurredAt.timeIntervalSince1970
            clauses.append("(occurred_at < ? OR (occurred_at = ? AND id < ?))")
            bindings.append(cursorEpoch)
            bindings.append(cursorEpoch)
            bindings.append(beforeID)
        }

        var sql = """
        SELECT id, kind, occurred_at, calibre_id, entity_id, payload_json
        FROM activity_events
        """
        if !clauses.isEmpty {
            sql += " WHERE " + clauses.joined(separator: " AND ")
        }
        sql += " ORDER BY occurred_at DESC, id DESC LIMIT ?"
        bindings.append(limit)

        let rows = try db.prepareRows(sql, bindings)
        return rows.compactMap { row in
            guard let rowID = row.int64(at: 0),
                  let kindRaw = row[metaSafe: 1] as? String,
                  let kind = ActivityEventKind(rawValue: kindRaw),
                  let occurredEpoch = row.double(at: 2),
                  let payload = row[metaSafe: 5] as? String else {
                return nil
            }
            return StoredActivityEvent(
                id: rowID,
                kind: kind,
                occurredAt: Date(timeIntervalSince1970: occurredEpoch),
                calibreID: row.int(at: 3),
                entityID: row[metaSafe: 4] as? String,
                payloadJSON: payload
            )
        }
    }

    static func activityEventCounts(on db: Connection) throws -> [ActivityEventKind: Int] {
        let rows = try db.prepareRows("SELECT kind, COUNT(*) FROM activity_events GROUP BY kind")
        var counts: [ActivityEventKind: Int] = [:]
        for row in rows {
            guard let kindRaw = row[metaSafe: 0] as? String,
                  let kind = ActivityEventKind(rawValue: kindRaw),
                  let total = row.int(at: 1) else {
                continue
            }
            counts[kind] = total
        }
        return counts
    }

    static func deleteActivityEvent(id: Int64, on db: Connection) throws {
        try db.run("DELETE FROM activity_events WHERE id = ?", [id])
    }

    static func clearActivityAndSearchHistory(on db: Connection) throws {
        try db.run("DELETE FROM activity_events")
    }

    static func clearReadingHistory(on db: Connection) throws {
        try db.run("DELETE FROM reading_history")
        try db.run(
            "DELETE FROM activity_events WHERE kind = ?",
            [ActivityEventKind.session.rawValue]
        )
    }
}

extension AmbrosiaMetaDB {
    nonisolated var activityEventStore: ActivityEventStore { ActivityEventStore(metaDB: self) }
}
