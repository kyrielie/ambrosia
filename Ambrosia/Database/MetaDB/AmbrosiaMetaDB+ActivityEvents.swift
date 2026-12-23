// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SQLite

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

extension AmbrosiaMetaDB {
    @discardableResult
    public func recordActivityEvent(
        kind: ActivityEventKind,
        occurredAt: Date = Date(),
        calibreID: Int? = nil,
        entityID: String? = nil,
        payloadJSON: String
    ) throws -> Int64 {
        try run(
            """
            INSERT INTO activity_events (kind, occurred_at, calibre_id, entity_id, payload_json)
            VALUES (?, ?, ?, ?, ?)
            """,
            [kind.rawValue, occurredAt.timeIntervalSince1970, calibreID, entityID, payloadJSON]
        )
        return db.lastInsertRowid
    }

    public func upsertSessionActivityEvent(
        sessionID: Int64,
        occurredAt: Date,
        calibreID: Int,
        payloadJSON: String
    ) throws {
        let entityKey = String(sessionID)
        let epoch = occurredAt.timeIntervalSince1970
        let existing = try scalar(
            """
            SELECT id FROM activity_events
            WHERE kind = ? AND entity_id = ?
            LIMIT 1
            """,
            [ActivityEventKind.session.rawValue, entityKey]
        )
        if let existingID = existing as? Int64 {
            try run(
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
                payloadJSON: payloadJSON
            )
        }
    }

    func fetchActivityEvents(
        kinds: [ActivityEventKind]? = nil,
        beforeOccurredAt: Date? = nil,
        beforeID: Int64? = nil,
        limit: Int = 100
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

        let rows = try prepare(sql, bindings)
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

    public func activityEventCounts() throws -> [ActivityEventKind: Int] {
        let rows = try prepare("SELECT kind, COUNT(*) FROM activity_events GROUP BY kind")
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

    /// Deletes a single activity feed entry without modifying `reading_history`,
    /// `book_state`, collections, or annotations.
    public func deleteActivityEvent(id: Int64) throws {
        try run(
            "DELETE FROM activity_events WHERE id = ?",
            [id]
        )
    }

    /// Clears the unified activity feed and search log while preserving reading stats,
    /// `book_state` positions, collections, and annotations.
    public func clearActivityAndSearchHistory() throws {
        try run("DELETE FROM activity_events")
    }

    /// Clears recorded reading sessions and session feed events without touching
    /// `book_state` reading positions, collections, or annotations.
    public func clearReadingHistory() throws {
        try transaction {
            try run("DELETE FROM reading_history")
            try run(
                "DELETE FROM activity_events WHERE kind = ?",
                [ActivityEventKind.session.rawValue]
            )
        }
    }
}
