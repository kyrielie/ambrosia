// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

extension AmbrosiaMetaDB {

    typealias ReanchorUpdate = AnnotationStore.ReanchorUpdate
    typealias AnnotationDetailsUpdate = AnnotationStore.AnnotationDetailsUpdate
    typealias AnnotationFilterType = AnnotationStore.AnnotationFilterType

    func annotations(for calibreID: Int, spineIndex: Int? = nil) throws -> [Annotation] {
        try AnnotationStore.fetchAnnotations(for: calibreID, spineIndex: spineIndex, on: db)
    }

    func annotations(byIDs ids: [String]) throws -> [String: Annotation] {
        try AnnotationStore.fetchAnnotations(byIDs: ids, on: db)
    }

    func annotationCounts(for calibreIDs: [Int]) -> [Int: Int] {
        AnnotationStore.fetchAnnotationCounts(for: calibreIDs, on: db)
    }

    func insertAnnotation(_ annotation: Annotation, calibreID: Int) throws {
        try db.transaction {
            try AnnotationStore.insertAnnotationRow(annotation, calibreID: calibreID, on: db)
        }
        notifyMutation(.annotationsDidChange)
    }

    func reanchorAnnotation(id: UUID, update: ReanchorUpdate) throws {
        try AnnotationStore.reanchorAnnotationRow(id: id, update: update, on: db)
    }

    func markAnnotationOrphaned(id: UUID) throws {
        try AnnotationStore.markAnnotationOrphanedRow(id: id, on: db)
    }

    func markBookAnnotationsNeedsReanchor(calibreID: Int) throws {
        try AnnotationStore.markBookAnnotationsNeedsReanchorRows(calibreID: calibreID, on: db)
    }

    func updateAnnotationAnchorContext(
        id: UUID,
        spineHref: String,
        quotePrefix: String,
        quoteSuffix: String,
        chapterTitle: String?
    ) throws {
        try AnnotationStore.updateAnnotationAnchorContextRow(
            id: id,
            spineHref: spineHref,
            quotePrefix: quotePrefix,
            quoteSuffix: quoteSuffix,
            chapterTitle: chapterTitle,
            on: db
        )
    }

    func updateAnnotationDetails(id: UUID, update: AnnotationDetailsUpdate) throws {
        try AnnotationStore.updateAnnotationDetailsRow(id: id, update: update, on: db)
        notifyMutation(.annotationsDidChange)
    }

    func shiftAnnotationOffsets(
        _ shifts: [(id: UUID, startChar: Int, endChar: Int, quotePrefix: String?, quoteSuffix: String?)]
    ) throws {
        guard !shifts.isEmpty else { return }
        try db.transaction {
            try AnnotationStore.shiftAnnotationOffsetRows(shifts, on: db)
        }
    }

    func deleteAnnotation(id: UUID, calibreID: Int) throws {
        try db.transaction {
            try AnnotationStore.deleteAnnotationRow(id: id, calibreID: calibreID, on: db)
        }
        notifyMutation(.annotationsDidChange)
    }

    func recentAnnotations(limit: Int = 250) throws -> [(annotation: Annotation, calibreID: Int)] {
        try AnnotationStore.fetchRecentAnnotations(limit: limit, on: db)
    }

    func allAnnotations() throws -> [(annotation: Annotation, calibreID: Int)] {
        try AnnotationStore.fetchAllAnnotations(on: db)
    }

    func searchAnnotations(
        query: String,
        scopeCalibreID: Int? = nil,
        scopeSpineIndex: Int? = nil,
        filterType: AnnotationFilterType = .all,
        colorKey: AnnotationColor? = nil
    ) throws -> [(annotation: Annotation, calibreID: Int)] {
        try AnnotationStore.fetchSearchedAnnotations(
            query: query,
            scopeCalibreID: scopeCalibreID,
            scopeSpineIndex: scopeSpineIndex,
            filterType: filterType,
            colorKey: colorKey,
            on: db
        )
    }

    func recentCollectionActivity(limit: Int = 250) throws -> [CollectionActivityEntry] {
        try AnnotationStore.fetchRecentCollectionActivity(limit: limit, on: db)
    }

    nonisolated func annotationCount(for calibreID: Int) async -> Int {
        await annotationStore.annotationCount(for: calibreID)
    }
}
