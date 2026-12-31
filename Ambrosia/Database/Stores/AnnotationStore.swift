// SPDX-License-Identifier: GPL-3.0-only
import Foundation

protocol AnnotationStoring: Sendable {
    func annotations(for calibreID: Int, spineIndex: Int?) async throws -> [Annotation]
    func annotationCount(for calibreID: Int) async -> Int
    func insertAnnotation(_ annotation: Annotation, calibreID: Int) async throws
    func deleteAnnotation(id: UUID, calibreID: Int) async throws
}

/// Focused facade over `AmbrosiaMetaDB` for annotation queries and mutations.
struct AnnotationStore: AnnotationStoring, Sendable {
    let metaDB: AmbrosiaMetaDB

    func annotations(for calibreID: Int, spineIndex: Int? = nil) async throws -> [Annotation] {
        try await metaDB.annotations(for: calibreID, spineIndex: spineIndex)
    }

    func annotations(byIDs ids: [String]) async throws -> [String: Annotation] {
        try await metaDB.annotations(byIDs: ids)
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

    func searchAnnotations(
        query: String,
        scopeCalibreID: Int? = nil,
        scopeSpineIndex: Int? = nil,
        filterType: AmbrosiaMetaDB.AnnotationFilterType = .all,
        colorKey: AnnotationColor? = nil
    ) async throws -> [(annotation: Annotation, calibreID: Int)] {
        try await metaDB.searchAnnotations(
            query: query,
            scopeCalibreID: scopeCalibreID,
            scopeSpineIndex: scopeSpineIndex,
            filterType: filterType,
            colorKey: colorKey
        )
    }
}

extension AmbrosiaMetaDB {
    nonisolated var annotationStore: AnnotationStore { AnnotationStore(metaDB: self) }
}
