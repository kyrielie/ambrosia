// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - Narrow Domain Store Protocols

protocol AnnotationStoring: Sendable {
    func annotations(for calibreID: Int, spineIndex: Int?) async throws -> [Annotation]
    func annotationCount(for calibreID: Int) async -> Int
    func insertAnnotation(_ annotation: Annotation, calibreID: Int) async throws
    func deleteAnnotation(id: UUID, calibreID: Int) async throws
}

protocol ReadingHistoryStoring: Sendable {
    func bookState(for calibreID: Int) async -> BookState
    func markBookOpened(calibreID: Int, date: Date) async throws
    func addReadingTime(calibreID: Int, seconds: TimeInterval) async throws
    func currentReadingGoal() async -> ReadingGoal?
    func completedBooksCount(start: Date, end: Date, threshold: Double) async throws -> Int
}

protocol VisibilityRuleStoring: Sendable {
    func allVisibilityRules() async -> [VisibilityRule]
    func allEnabledVisibilityRules() async -> [VisibilityRule]
    func setVisibilityRuleEnabled(id: Int64, enabled: Bool) async throws
    func deleteVisibilityRule(id: Int64) async throws
}

// MARK: - Domain Store Facades

/// Focused facade over `AmbrosiaMetaDB` for annotation queries and mutations.
struct AnnotationStore: AnnotationStoring, Sendable {
    let metaDB: AmbrosiaMetaDB

    func annotations(for calibreID: Int, spineIndex: Int? = nil) async throws -> [Annotation] {
        try await metaDB.annotations(for: calibreID, spineIndex: spineIndex)
    }

    func annotationCount(for calibreID: Int) async -> Int {
        await metaDB.annotationCount(for: calibreID)
    }

    func annotationCounts(for calibreIDs: [Int]) async -> [Int: Int] {
        await metaDB.annotationCounts(for: calibreIDs)
    }

    func insertAnnotation(_ annotation: Annotation, calibreID: Int) async throws {
        try await metaDB.insertAnnotation(annotation, calibreID: calibreID)
    }

    func deleteAnnotation(id: UUID, calibreID: Int) async throws {
        try await metaDB.deleteAnnotation(id: id, calibreID: calibreID)
    }

    func recentAnnotations(limit: Int = 250) async throws -> [(annotation: Annotation, calibreID: Int)] {
        try await metaDB.recentAnnotations(limit: limit)
    }
}

/// Focused facade over `AmbrosiaMetaDB` for AO3 metadata, health snapshots, and series cache.
struct AO3MetadataStore: Sendable {
    let metaDB: AmbrosiaMetaDB

    func ao3Metadata(for calibreIDs: [Int]) async throws -> [Int: AO3MetadataRecord] {
        try await metaDB.ao3Metadata(for: calibreIDs)
    }

    func allAO3HealthSnapshots() async -> [AmbrosiaMetaDB.AO3HealthSnapshot] {
        await metaDB.allAO3HealthSnapshots()
    }

    func allAnthologyCacheIDs() async -> Set<Int> {
        await metaDB.allAnthologyCacheIDs()
    }

    func allAO3WorkIDs() async -> [Int: String] {
        await metaDB.allAO3WorkIDs()
    }

    func invalidateAO3Metadata(for calibreID: Int) async throws {
        try await metaDB.invalidateAO3Metadata(for: calibreID)
    }
}

/// Focused facade over `AmbrosiaMetaDB` for book state, reading sessions, and reading goals.
struct ReadingHistoryStore: ReadingHistoryStoring, Sendable {
    let metaDB: AmbrosiaMetaDB

    func bookState(for calibreID: Int) async -> BookState {
        await metaDB.bookState(for: calibreID)
    }

    func bookStates(for calibreIDs: [Int]) async -> [Int: BookState] {
        await metaDB.bookStates(for: calibreIDs)
    }

    func markBookOpened(calibreID: Int, date: Date = Date()) async throws {
        try await metaDB.markBookOpened(calibreID: calibreID, date: date)
    }

    func addReadingTime(calibreID: Int, seconds: TimeInterval) async throws {
        try await metaDB.addReadingTime(calibreID: calibreID, seconds: seconds)
    }

    func currentReadingGoal() async -> ReadingGoal? {
        await metaDB.currentReadingGoal()
    }

    func completedBooksCount(start: Date, end: Date, threshold: Double = 0.98) async throws -> Int {
        try await metaDB.completedBooksCount(start: start, end: end, threshold: threshold)
    }

    func readingStatsInsights(start: Date?, end: Date?) async throws -> ReadingStatsInsights {
        try await metaDB.readingStatsInsights(start: start, end: end)
    }

    func recentReadingHistory(limit: Int = 200) async throws -> [ReadingHistoryEntry] {
        try await metaDB.recentReadingHistory(limit: limit)
    }
}

/// Focused facade over `AmbrosiaMetaDB` for visibility rules and bulk visibility metadata.
struct VisibilityRuleStore: VisibilityRuleStoring, Sendable {
    let metaDB: AmbrosiaMetaDB

    func allVisibilityRules() async -> [VisibilityRule] {
        await metaDB.allVisibilityRules()
    }

    func allEnabledVisibilityRules() async -> [VisibilityRule] {
        await metaDB.allEnabledVisibilityRules()
    }

    func setVisibilityRuleEnabled(id: Int64, enabled: Bool) async throws {
        try await metaDB.setVisibilityRuleEnabled(id: id, enabled: enabled)
    }

    func deleteVisibilityRule(id: Int64) async throws {
        try await metaDB.deleteVisibilityRule(id: id)
    }

    func allVisibilityMetadata() async -> (ao3ByID: [Int: AmbrosiaMetaDB.VisibilityAO3MetadataRow], seriesByID: [Int: [String]]) {
        await metaDB.allVisibilityMetadata()
    }
}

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
    nonisolated var annotationStore: AnnotationStore { AnnotationStore(metaDB: self) }
    nonisolated var ao3MetadataStore: AO3MetadataStore { AO3MetadataStore(metaDB: self) }
    nonisolated var readingHistoryStore: ReadingHistoryStore { ReadingHistoryStore(metaDB: self) }
    nonisolated var visibilityRuleStore: VisibilityRuleStore { VisibilityRuleStore(metaDB: self) }
    nonisolated var maintenanceStore: LibraryMaintenanceStore { LibraryMaintenanceStore(metaDB: self) }
}
