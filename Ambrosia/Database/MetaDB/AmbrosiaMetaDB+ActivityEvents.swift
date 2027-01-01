// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

extension AmbrosiaMetaDB {
    @discardableResult
    public func recordActivityEvent(
        kind: ActivityEventKind,
        occurredAt: Date = Date(),
        calibreID: Int? = nil,
        entityID: String? = nil,
        payloadJSON: String
    ) throws -> Int64 {
        try ActivityEventStore.recordActivityEvent(
            kind: kind,
            occurredAt: occurredAt,
            calibreID: calibreID,
            entityID: entityID,
            payloadJSON: payloadJSON,
            on: db
        )
    }

    public func upsertSessionActivityEvent(
        sessionID: Int64,
        occurredAt: Date,
        calibreID: Int,
        payloadJSON: String
    ) throws {
        try ActivityEventStore.upsertSessionActivityEvent(
            sessionID: sessionID,
            occurredAt: occurredAt,
            calibreID: calibreID,
            payloadJSON: payloadJSON,
            on: db
        )
    }

    func fetchActivityEvents(
        kinds: [ActivityEventKind]? = nil,
        beforeOccurredAt: Date? = nil,
        beforeID: Int64? = nil,
        limit: Int = 100
    ) throws -> [StoredActivityEvent] {
        try ActivityEventStore.fetchActivityEvents(
            kinds: kinds,
            beforeOccurredAt: beforeOccurredAt,
            beforeID: beforeID,
            limit: limit,
            on: db
        )
    }

    public func activityEventCounts() throws -> [ActivityEventKind: Int] {
        try ActivityEventStore.activityEventCounts(on: db)
    }

    /// Deletes a single activity feed entry without modifying `reading_history`,
    /// `book_state`, collections, or annotations.
    public func deleteActivityEvent(id: Int64) throws {
        try ActivityEventStore.deleteActivityEvent(id: id, on: db)
    }

    /// Clears the unified activity feed and search log while preserving reading stats,
    /// `book_state` positions, collections, and annotations.
    public func clearActivityAndSearchHistory() throws {
        try ActivityEventStore.clearActivityAndSearchHistory(on: db)
    }

    /// Clears recorded reading sessions and session feed events without touching
    /// `book_state` reading positions, collections, or annotations.
    public func clearReadingHistory() throws {
        try transaction {
            try ActivityEventStore.clearReadingHistory(on: db)
        }
    }
}
