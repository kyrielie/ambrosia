// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Shared functional helper for EPUB export visibility filtering and payload prep
/// across both List mode (`LibraryRootView`) and Email mode (`EmailLibraryViewController`).
@MainActor
enum LibraryEPUBExportCoordinator {

    /// Resolves series entries for export while consistently excluding anthologies,
    /// hidden duplicate losers, and hidden blocked works.
    static func visibleSeriesEntries(
        for bookIDs: [Int],
        groupBySeries: Bool,
        session: LibrarySession
    ) async -> [Int: [SeriesCacheEntry]] {
        guard groupBySeries, !bookIDs.isEmpty, let metaDB = session.metaDB else { return [:] }
        let currentAnthologyIDs = await session.library?.anthologyBookIDs() ?? []
        let currentDuplicateLoserIDs = ReaderPreferences.shared.hideDuplicateBooks
            ? (await session.library?.duplicateLoserBookIDs() ?? [])
            : []
        let currentBlockedIDs = ReaderPreferences.shared.hideBlockedBooks
            ? session.cachedBlockedIDs
            : []
        guard let entries = try? await metaDB.ao3MetadataStore.seriesEntries(for: bookIDs) else { return [:] }
        let excluded = currentAnthologyIDs
            .union(currentDuplicateLoserIDs)
            .union(currentBlockedIDs)
        return Dictionary(
            grouping: entries.filter { !excluded.contains($0.calibreID) },
            by: \.calibreID
        )
    }

    /// Consumes `toolbarState.triggerEPUBExport` safely, always resetting the flag
    /// even when no library is currently open.
    static func consumeExportTrigger(toolbarState: LibraryToolbarState, session: LibrarySession) -> URL? {
        guard toolbarState.triggerEPUBExport else { return nil }
        toolbarState.triggerEPUBExport = false
        return session.library?.root
    }
}
