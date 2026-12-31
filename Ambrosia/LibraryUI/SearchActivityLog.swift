// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - SearchActivityLog
//
// Main-actor deduplicating facade for search and filter operations.
// Persists committed searches directly into `activity_events` in SQLite
// (`kind = 'search'`) so search history survives crashes and is included
// in database backups, with no sidecar JSON file.

@MainActor
final class SearchActivityLog {

    static let shared = SearchActivityLog()

    private init() {}

    private(set) var entries: [SearchActivityEntry] = []
    private let capacity = 200

    // MARK: - Write

    /// Record a committed search/filter operation.
    /// Called after the result count is known (i.e. after loadPage returns).
    func append(
        searchText: String,
        filterExpression: FilterExpression?,
        resultCount: Int,
        metaDB: AmbrosiaMetaDB? = nil
    ) {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExpr = filterExpression?.hasCompleteRules == true

        guard !trimmed.isEmpty || hasExpr else { return }

        if let last = entries.last,
           last.searchText == trimmed,
           last.filterExpression == (hasExpr ? filterExpression : nil),
           last.resultCount == resultCount {
            return
        }

        let entry = SearchActivityEntry(
            id: UUID(),
            date: Date(),
            searchText: trimmed,
            filterExpression: hasExpr ? filterExpression : nil,
            resultCount: resultCount
        )

        if entries.count >= capacity { entries.removeFirst() }
        entries.append(entry)

        guard let metaDB else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entry),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        Task {
            try? await metaDB.maintenanceStore.recordActivityEvent(
                kind: .search,
                occurredAt: entry.date,
                calibreID: nil,
                entityID: entry.id.uuidString,
                payloadJSON: json
            )
        }
    }

    // MARK: - Lifecycle

    /// Reset in-memory deduplication state when switching/closing libraries or clearing history.
    func resetDeduplicationState() {
        entries.removeAll()
    }

    /// Backwards-compatible alias used by unit tests.
    func discardWithoutPersisting() {
        resetDeduplicationState()
    }
}
