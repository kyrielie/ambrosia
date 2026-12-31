// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Focused facade over `AmbrosiaMetaDB` for error logs, maintenance dismissals, activity events, and health/index tasks.
struct LibraryMaintenanceStore: Sendable {
    let metaDB: AmbrosiaMetaDB

    func recentErrors(limit: Int = 200) async throws -> [ErrorLogEntry] {
        try await metaDB.recentErrors(limit: limit)
    }

    func clearErrorLog() async throws {
        try await metaDB.clearErrorLog()
    }

    func logError(
        subsystem: String,
        operation: String,
        message: String,
        calibreID: Int? = nil,
        file: String = #fileID,
        line: Int = #line
    ) async throws {
        try await metaDB.logError(
            subsystem: subsystem,
            operation: operation,
            message: message,
            calibreID: calibreID,
            file: file,
            line: line
        )
    }

    func dismissedMaintenanceKeys(kind: String) async -> Set<String> {
        await metaDB.dismissedMaintenanceKeys(kind: kind)
    }

    func dismissMaintenanceItem(kind: String, targetKey: String) async throws {
        try await metaDB.dismissMaintenanceItem(kind: kind, targetKey: targetKey)
    }

    func undismissMaintenanceItem(kind: String, targetKey: String) async throws {
        try await metaDB.undismissMaintenanceItem(kind: kind, targetKey: targetKey)
    }

    func activityEventCounts() async throws -> [ActivityEventKind: Int] {
        try await metaDB.activityEventCounts()
    }

    func fetchActivityEvents(
        kinds: [ActivityEventKind]? = nil,
        beforeOccurredAt: Date? = nil,
        beforeID: Int64? = nil,
        limit: Int = 100
    ) async throws -> [StoredActivityEvent] {
        try await metaDB.fetchActivityEvents(
            kinds: kinds,
            beforeOccurredAt: beforeOccurredAt,
            beforeID: beforeID,
            limit: limit
        )
    }

    @discardableResult
    func recordActivityEvent(
        kind: ActivityEventKind,
        occurredAt: Date = Date(),
        calibreID: Int? = nil,
        entityID: String? = nil,
        payloadJSON: String
    ) async throws -> Int64 {
        try await metaDB.recordActivityEvent(
            kind: kind,
            occurredAt: occurredAt,
            calibreID: calibreID,
            entityID: entityID,
            payloadJSON: payloadJSON
        )
    }

    func deleteActivityEvent(id: Int64) async throws {
        try await metaDB.deleteActivityEvent(id: id)
    }

    func clearActivityAndSearchHistory() async throws {
        try await metaDB.clearActivityAndSearchHistory()
    }

    func saveLibraryHealthSummary(_ summary: LibraryHealthSummary) async throws {
        try await metaDB.saveLibraryHealthSummary(summary)
    }

    func vacuumAndCheckpoint() async throws {
        try await metaDB.vacuumAndCheckpoint()
    }

    func effectiveCollectionBookIDs(collectionID: String) async -> Set<Int> {
        await metaDB.effectiveCollectionBookIDs(collectionID: collectionID)
    }

    func fetchOutdatedEPUBs() async throws -> [OutdatedEPUBRecord] {
        try await metaDB.fetchOutdatedEPUBs()
    }

    func existingBookIndexIDs() async throws -> Set<Int> {
        try await metaDB.existingBookIndexIDs()
    }
}

extension AmbrosiaMetaDB {
    nonisolated var maintenanceStore: LibraryMaintenanceStore { LibraryMaintenanceStore(metaDB: self) }
}
