import Foundation
import SQLite

extension AmbrosiaMetaDB {
    func existingAO3MetadataIDs() throws -> Set<Int> {
        try AO3MetadataStore.existingAO3MetadataIDs(on: db)
    }

    func existingBookIndexIDs() throws -> Set<Int> {
        try AO3MetadataStore.existingBookIndexIDs(on: db)
    }

    func attemptedAO3ExtractionIDs() throws -> Set<Int> {
        try AO3MetadataStore.attemptedAO3ExtractionIDs(on: db)
    }

    func existingBookAuthorsIDs() throws -> Set<Int> {
        try AO3MetadataStore.existingBookAuthorsIDs(on: db)
    }

    func bookAuthorMatchIDs(nameFragment: String, op: FilterOperator) throws -> Set<Int> {
        try AO3MetadataStore.bookAuthorMatchIDs(on: db, nameFragment: nameFragment, op: op)
    }

    func calibreIDsWithBookTags() throws -> Set<Int> {
        try AO3MetadataStore.calibreIDsWithBookTags(on: db)
    }

    func bookTagMatchIDs(
        op: FilterOperator,
        terms: [String],
        tagType: String?,
        coverage: Set<Int>? = nil,
        restrictedTo: [Int]? = nil
    ) throws -> Set<Int> {
        try AO3MetadataStore.bookTagMatchIDs(
            on: db,
            op: op,
            terms: terms,
            tagType: tagType,
            coverage: coverage,
            restrictedTo: restrictedTo
        )
    }

    func bookTagMatchIDsBatch(
        op: FilterOperator,
        terms: [String],
        tagType: String?,
        restrictedTo: [Int]?
    ) throws -> Set<Int> {
        try AO3MetadataStore.bookTagMatchIDsBatch(
            on: db,
            op: op,
            terms: terms,
            tagType: tagType,
            restrictedTo: restrictedTo
        )
    }

    func ao3CompletionStatusIDs(_ status: AO3CompletionStatus) throws -> Set<Int> {
        try AO3MetadataStore.ao3CompletionStatusIDs(on: db, status)
    }

    func ao3ExtractionDiagnostics(for calibreIDs: [Int]) throws -> [Int: AO3ExtractionDiagnostic] {
        guard !calibreIDs.isEmpty else { return [:] }
        let missing = calibreIDs.filter { ao3DiagnosticsCache[$0] == nil }
        if !missing.isEmpty {
            let fetched = try fetchAO3ExtractionDiagnostics(for: missing)
            for (id, diagnostic) in fetched { ao3DiagnosticsCache.set(diagnostic, for: id) }
        }
        var result: [Int: AO3ExtractionDiagnostic] = [:]
        for id in calibreIDs {
            if let cached = ao3DiagnosticsCache[id] { result[id] = cached }
        }
        return result
    }

    func fetchAO3ExtractionDiagnostics(for calibreIDs: [Int]) throws -> [Int: AO3ExtractionDiagnostic] {
        try AO3MetadataStore.fetchAO3ExtractionDiagnostics(on: db, for: calibreIDs)
    }

    func pruneResolvedDiagnostics() throws {
        try AO3MetadataStore.pruneResolvedDiagnostics(on: db)
        ao3DiagnosticsCache.removeAll()
    }

    func allAO3Diagnostics(failedOnly: Bool = false) throws -> [AO3ExtractionDiagnostic] {
        try AO3MetadataStore.allAO3Diagnostics(on: db, failedOnly: failedOnly)
    }

    func ao3Metadata(for calibreIDs: [Int]) throws -> [Int: AO3MetadataRecord] {
        guard !calibreIDs.isEmpty else { return [:] }
        let missing = calibreIDs.filter { ao3MetadataCache[$0] == nil }
        if !missing.isEmpty {
            let fetched = try fetchAO3Metadata(for: missing)
            for (id, record) in fetched { ao3MetadataCache.set(record, for: id) }
        }
        var result: [Int: AO3MetadataRecord] = [:]
        for id in calibreIDs {
            if let cached = ao3MetadataCache[id] { result[id] = cached }
        }
        return result
    }

    func fetchAO3Metadata(for calibreIDs: [Int]) throws -> [Int: AO3MetadataRecord] {
        try AO3MetadataStore.fetchAO3Metadata(on: db, for: calibreIDs)
    }

    func ao3Ratings(for calibreIDs: [Int]) throws -> [Int: String] {
        try AO3MetadataStore.ao3Ratings(on: db, for: calibreIDs)
    }

    func insert(_ metadata: AO3MetadataRecord, calibreID: Int) throws {
        try transaction {
            try writeAO3Metadata(metadata, calibreID: calibreID)
            try writeBookAuthors(metadata.authors, calibreID: calibreID)
            try writeBookTags(metadata, calibreID: calibreID)
        }
        invalidateAO3MetadataCaches(for: calibreID)
        bumpVisibilityInputsRevision()
    }

    func writeAO3Metadata(
        _ metadata: AO3MetadataRecord,
        calibreID: Int,
        encoder: JSONEncoder = JSONEncoder(),
        insertStmt: Statement? = nil
    ) throws {
        try AO3MetadataStore.writeAO3MetadataRow(
            on: db,
            metadata: metadata,
            calibreID: calibreID,
            encoder: encoder,
            insertStmt: insertStmt
        )
        ao3DiagnosticsCache.removeValue(forKey: calibreID)
        try invalidateSeriesSeedMarker()
        for entry in metadata.series where !entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let seriesID = try resolveSeriesID(name: entry.name, ao3ID: entry.ao3ID, calibreSeriesID: nil)
            try run(
                """
                INSERT OR REPLACE INTO series_cache
                (calibre_id, series_id, series_index, is_anthology)
                VALUES (?, ?, ?, 0)
                """,
                [calibreID, seriesID, entry.index]
            )
        }
    }

    func writeBookAuthors(
        _ authors: [AO3AuthorEntry],
        calibreID: Int,
        deleteStmt: Statement? = nil,
        insertStmt: Statement? = nil
    ) throws {
        try AO3MetadataStore.writeBookAuthors(
            on: db,
            authors: authors,
            calibreID: calibreID,
            deleteStmt: deleteStmt,
            insertStmt: insertStmt
        )
        bumpVisibilityInputsRevision(persist: insertStmt == nil)
    }

    func writeBookTags(
        _ metadata: AO3MetadataRecord,
        calibreID: Int,
        deleteStmt: Statement? = nil,
        insertStmt: Statement? = nil
    ) throws {
        try AO3MetadataStore.writeBookTags(
            on: db,
            metadata: metadata,
            calibreID: calibreID,
            deleteStmt: deleteStmt,
            insertStmt: insertStmt
        )
        bookTagsRevision &+= 1
        bumpVisibilityInputsRevision(persist: insertStmt == nil)
    }

    func invalidateAO3MetadataCaches(for calibreID: Int) {
        ao3MetadataCache.removeValue(forKey: calibreID)
        seriesEntriesCache.removeValue(forKey: calibreID)
        seriesEntriesByKeyCache.removeAll()
        singletonWarningsCache.removeAll()
    }

    func insert(_ diagnostic: AO3ExtractionDiagnostic) throws {
        try writeAO3Diagnostic(diagnostic)
        ao3DiagnosticsCache.removeValue(forKey: diagnostic.calibreID)
    }

    func writeAO3Diagnostic(_ diagnostic: AO3ExtractionDiagnostic) throws {
        try AO3MetadataStore.writeAO3Diagnostic(on: db, diagnostic: diagnostic)
    }

    func writeBookIndex(_ record: BookIndexRecord, calibreID: Int) throws {
        try AO3MetadataStore.writeBookIndex(on: db, record: record, calibreID: calibreID)
    }

    func invalidateBookIndexCaches(for calibreID: Int) {
        _ = calibreID
    }

    func insertBatch(
        _ records: [(AO3MetadataRecord, Int)],
        diagnostics: [AO3ExtractionDiagnostic],
        indexed: [(BookIndexRecord, Int)] = []
    ) throws {
        try transaction {
            let encoder = JSONEncoder()
            let ao3InsertStmt = try db.prepare(AO3MetadataStore.upsertAO3MetadataSQL)
            let authorDeleteStmt = try db.prepare("DELETE FROM book_authors WHERE calibre_id = ?")
            let authorInsertStmt = try db.prepare(
                """
                INSERT OR REPLACE INTO book_authors
                (calibre_id, name, source, sort_order)
                VALUES (?, ?, ?, ?)
                """
            )
            let tagDeleteStmt = try db.prepare("DELETE FROM book_tags WHERE calibre_id = ?")
            let tagInsertStmt = try db.prepare(
                "INSERT OR REPLACE INTO book_tags (calibre_id, tag_name, tag_type) VALUES (?, ?, ?)"
            )
            for (metadata, calibreID) in records {
                try writeAO3Metadata(metadata, calibreID: calibreID, encoder: encoder, insertStmt: ao3InsertStmt)
                try writeBookAuthors(
                    metadata.authors,
                    calibreID: calibreID,
                    deleteStmt: authorDeleteStmt,
                    insertStmt: authorInsertStmt
                )
                try writeBookTags(
                    metadata,
                    calibreID: calibreID,
                    deleteStmt: tagDeleteStmt,
                    insertStmt: tagInsertStmt
                )
            }
            for diagnostic in diagnostics {
                try writeAO3Diagnostic(diagnostic)
            }
            for (record, calibreID) in indexed {
                try writeBookIndex(record, calibreID: calibreID)
            }
        }
        if !records.isEmpty {
            for (_, calibreID) in records {
                ao3MetadataCache.removeValue(forKey: calibreID)
                seriesEntriesCache.removeValue(forKey: calibreID)
            }
            seriesEntriesByKeyCache.removeAll()
            singletonWarningsCache.removeAll()
            persistVisibilityInputsRevision()
        }
        for diagnostic in diagnostics {
            ao3DiagnosticsCache.removeValue(forKey: diagnostic.calibreID)
        }
        for (_, calibreID) in indexed {
            invalidateBookIndexCaches(for: calibreID)
        }
    }

    func clearAO3Metadata() throws {
        try transaction {
            try run("DELETE FROM ao3_metadata")
            try run("DELETE FROM ao3_extraction_diagnostics")
            try run("DELETE FROM series_cache")
            try run("DELETE FROM book_authors")
            try run("DELETE FROM book_tags")
            try run("DELETE FROM tag_canonical_map")
            try invalidateSeriesSeedMarker()
            try removeLibraryState(LibraryStateKey.extractionScanFingerprint)
            try removeLibraryState(LibraryStateKey.tagCanonicalSeedIdentity)
        }
        bookTagsRevision &+= 1
        bumpVisibilityInputsRevision()
        lastSyncedTagCanonicalRevision = -1
        ao3MetadataCache.removeAll()
        ao3DiagnosticsCache.removeAll()
        seriesEntriesCache.removeAll()
        seriesEntriesByKeyCache.removeAll()
        singletonWarningsCache.removeAll()
        listedNameIndices.removeAll()
        listedRoleCoverageCache.removeAll()
        rawRelationshipCountsCache = nil
        variantRelationshipCountsCache = nil
    }
}
