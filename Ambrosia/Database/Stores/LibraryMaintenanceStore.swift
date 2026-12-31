// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Focused facade over `AmbrosiaMetaDB` for error logs, maintenance dismissals, and activity events.
struct LibraryMaintenanceStore: Sendable {
    let metaDB: AmbrosiaMetaDB

    func recentErrors(limit: Int = 200) async throws -> [ErrorLogEntry] {
        try await metaDB.recentErrors(limit: limit)
    }

    func clearErrorLog() async throws {
        try await metaDB.clearErrorLog()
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

    func deleteActivityEvent(id: Int64) async throws {
        try await metaDB.deleteActivityEvent(id: id)
    }
}

extension AmbrosiaMetaDB {
    nonisolated var maintenanceStore: LibraryMaintenanceStore { LibraryMaintenanceStore(metaDB: self) }
}
