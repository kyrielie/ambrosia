// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

extension AmbrosiaMetaDB {
    typealias AO3HealthSnapshot = LibraryMaintenanceStore.AO3HealthSnapshot

    // MARK: - Error log

    func logError(
        subsystem: String,
        operation: String,
        message: String,
        calibreID: Int? = nil,
        file: String = #fileID,
        line: Int = #line
    ) throws {
        try LibraryMaintenanceStore.insertErrorLogRow(
            subsystem: subsystem,
            operation: operation,
            message: message,
            calibreID: calibreID,
            file: file,
            line: line,
            on: db
        )
    }

    func recentErrors(limit: Int = 200) throws -> [ErrorLogEntry] {
        try LibraryMaintenanceStore.fetchRecentErrors(limit: limit, on: db)
    }

    func pruneErrorLog(keeping count: Int) throws {
        try LibraryMaintenanceStore.pruneErrorLogRows(keeping: count, on: db)
    }

    func clearErrorLog() throws {
        try LibraryMaintenanceStore.clearErrorLogRows(on: db)
    }

    // MARK: - Library Health & Maintenance Queries

    nonisolated func allAO3HealthSnapshots() async -> [AO3HealthSnapshot] {
        await maintenanceStore.allAO3HealthSnapshots()
    }

    nonisolated func allAnthologyCacheIDs() async -> Set<Int> {
        await maintenanceStore.allAnthologyCacheIDs()
    }

    func allSeriesCacheEntries() -> [SeriesCacheEntry] {
        LibraryMaintenanceStore.fetchAllSeriesCacheEntries(on: db)
    }

    nonisolated func effectiveCollectionBookIDs(collectionID: String) async -> Set<Int> {
        await maintenanceStore.effectiveCollectionBookIDs(collectionID: collectionID)
    }

    func dismissMaintenanceItem(kind: String, targetKey: String) throws {
        try LibraryMaintenanceStore.upsertMaintenanceDismissal(kind: kind, targetKey: targetKey, on: db)
    }

    func undismissMaintenanceItem(kind: String, targetKey: String) throws {
        try LibraryMaintenanceStore.deleteMaintenanceDismissal(kind: kind, targetKey: targetKey, on: db)
    }

    nonisolated func dismissedMaintenanceKeys(kind: String) async -> Set<String> {
        await maintenanceStore.dismissedMaintenanceKeys(kind: kind)
    }

    // MARK: - Persisted Library Health Summary

    func savedLibraryHealthSummary() -> LibraryHealthSummary? {
        LibraryHealthSummary.decode(libraryState(LibraryStateKey.libraryHealthSummary))
    }

    func saveLibraryHealthSummary(_ summary: LibraryHealthSummary) throws {
        let encoded = summary.encoded()
        guard !encoded.isEmpty else { return }
        try setLibraryState(LibraryStateKey.libraryHealthSummary, encoded)
    }

    func clearLibraryHealthSummary() throws {
        try removeLibraryState(LibraryStateKey.libraryHealthSummary)
    }

    // MARK: - Deletion & Re-Extraction Cleanup

    func invalidateAO3Metadata(for calibreID: Int) throws {
        try db.transaction {
            try LibraryMaintenanceStore.deleteAO3MetadataRows(for: calibreID, on: db)
            try invalidateSeriesSeedMarker()
            try removeLibraryState(LibraryStateKey.extractionScanFingerprint)
            try removeLibraryState(LibraryStateKey.libraryHealthSummary)
        }
        bookTagsRevision &+= 1
        bumpVisibilityInputsRevision()
        invalidateAO3MetadataCaches(for: calibreID)
        ao3DiagnosticsCache.removeValue(forKey: calibreID)
        invalidateBookIndexCaches(for: calibreID)
        listedNameIndices.removeAll()
        listedRoleCoverageCache.removeAll()
        rawRelationshipCountsCache = nil
        variantRelationshipCountsCache = nil
        invalidateSeriesFlagsCache()
    }

    /// Purges orphaned derived and user-state rows after book IDs are removed from `metadata.db`.
    func cleanupDeletedBooks(calibreIDs: [Int]) throws {
        let uniqueIDs = Array(Set(calibreIDs))
        guard !uniqueIDs.isEmpty else { return }

        try db.transaction {
            try LibraryMaintenanceStore.deleteOrphanedBookRows(uniqueIDs: uniqueIDs, on: db)
            try invalidateSeriesSeedMarker()
        }

        bookTagsRevision &+= 1
        bumpVisibilityInputsRevision()
        for calibreID in uniqueIDs {
            bookStateCache.removeValue(forKey: calibreID)
            ao3MetadataCache.removeValue(forKey: calibreID)
            ao3DiagnosticsCache.removeValue(forKey: calibreID)
            seriesEntriesCache.removeValue(forKey: calibreID)
        }
        seriesEntriesByKeyCache.removeAll()
        singletonWarningsCache.removeAll()
        listedNameIndices.removeAll()
        listedRoleCoverageCache.removeAll()
        rawRelationshipCountsCache = nil
        variantRelationshipCountsCache = nil
        invalidateSeriesFlagsCache()
    }
}
