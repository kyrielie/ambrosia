import Foundation
@preconcurrency import SQLite

extension AmbrosiaMetaDB {

    // MARK: - Bulk AO3 metadata reads

    struct AO3MetaCacheSnapshot: Sendable {
        let wordCounts: [Int: Int]
        let kudos: [Int: Int]
        let dates: [Int: (published: String?, updated: String?)]
        let crossoverIDs: Set<Int>
        let workIDs: [Int: String]
    }

    nonisolated func allAO3MetaCacheSnapshot() async -> AO3MetaCacheSnapshot {
        await ao3RemoteStatusStore.allAO3MetaCacheSnapshot()
    }

    nonisolated func allAO3WordCounts() async -> [Int: Int] {
        await ao3RemoteStatusStore.allAO3WordCounts()
    }

    nonisolated func allAO3Kudos() async -> [Int: Int] {
        await ao3RemoteStatusStore.allAO3Kudos()
    }

    nonisolated func allAO3Dates() async -> [Int: (published: String?, updated: String?)] {
        await ao3RemoteStatusStore.allAO3Dates()
    }

    nonisolated func allAO3WorkIDs() async -> [Int: String] {
        await ao3RemoteStatusStore.allAO3WorkIDs()
    }

    struct VisibilityAO3MetadataRow: Sendable {
        let calibreID: Int
        let workID: String?
        let authors: [AO3AuthorEntry]
        let fandoms: [String]
        let relationships: [String]
        let characters: [String]
        let additionalTags: [String]
        let categories: [String]
        let rating: String?
        let warnings: [String]
    }

    nonisolated func allVisibilityMetadata() async -> (ao3ByID: [Int: VisibilityAO3MetadataRow], seriesByID: [Int: [String]]) {
        await ao3RemoteStatusStore.allVisibilityMetadata()
    }

    func freeformTagCounts(
        allowedBookIDs: Set<Int>,
        minWorkCount: Int? = nil,
        maxWorkCount: Int? = nil,
        orderByRandom: Bool = false,
        limit: Int = 200
    ) throws -> [(tag: String, count: Int)] {
        try AO3RemoteStatusStore.freeformTagCounts(
            on: db,
            allowedBookIDs: allowedBookIDs,
            minWorkCount: minWorkCount,
            maxWorkCount: maxWorkCount,
            orderByRandom: orderByRandom,
            limit: limit
        )
    }
}

// MARK: - Remote AO3 Status & Nectar Metadata-Only Import

struct AO3RemoteStatus: Sendable, Equatable {
    let chapterCurrent: Int?
    let chapterTotal: Int?
    let wordCount: Int?
    let isComplete: Bool?
    let updatedDate: String?
    let checkedAt: Date
    let source: String
}

struct OutdatedEPUBRecord: Identifiable, Sendable, Equatable {
    var id: Int { calibreID }
    let calibreID: Int
    let ao3WorkID: String?
    let storyURL: String?
    let localChapterCurrent: Int?
    let localChapterTotal: Int?
    let localWordCount: Int?
    let localIsComplete: Bool
    let localUpdatedDate: String?
    let remoteChapterCurrent: Int?
    let remoteChapterTotal: Int?
    let remoteWordCount: Int?
    let remoteIsComplete: Bool?
    let remoteUpdatedDate: String?
    let remoteCheckedAt: Date?
    let remoteSource: String?

    var canonicalAO3URL: String? {
        if let storyURL, !storyURL.isEmpty { return storyURL }
        if let ao3WorkID, !ao3WorkID.isEmpty { return "https://archiveofourown.org/works/\(ao3WorkID)" }
        return nil
    }
}

struct NectarMetadataImportResult: Sendable, Equatable {
    let updatedBooksCount: Int
    let backfilledFieldsCount: Int
    let outdatedEPUBsDetectedCount: Int
    let skippedCount: Int
}

extension AmbrosiaMetaDB {

    struct AO3ComparisonSnapshot: Sendable, Equatable {
        let chapterCurrent: Int?
        let wordCount: Int?
        let isComplete: Bool?
        let updatedDate: String?
    }

    nonisolated static func isOutdatedAgainstRemote(
        local: AO3ComparisonSnapshot,
        remote: AO3ComparisonSnapshot
    ) -> Bool {
        AO3RemoteStatusStore.isOutdatedAgainstRemote(local: local, remote: remote)
    }

    func fetchOutdatedEPUBs() throws -> [OutdatedEPUBRecord] {
        try AO3RemoteStatusStore.fetchOutdatedEPUBs(on: db)
    }

    func outdatedEPUBCount() throws -> Int {
        try fetchOutdatedEPUBs().count
    }

    @discardableResult
    func applyNectarMetadataUpdate(
        calibreID: Int,
        work: NectarBackupImporter.ImportedWork,
        checkedAt: Date,
        source: String = "nectar-backup"
    ) throws -> (backfilledFields: Int, isOutdated: Bool) {
        let outcome = try AO3RemoteStatusStore.writeNectarMetadataUpdate(
            on: db,
            calibreID: calibreID,
            work: work,
            checkedAt: checkedAt,
            source: source
        )
        try writeBookTags(outcome.recordForBookTags, calibreID: calibreID)
        invalidateAO3MetadataCaches(for: calibreID)
        return (outcome.backfilledFields, outcome.isOutdated)
    }

    func applyNectarMetadataBatch(
        _ items: [(calibreID: Int, work: NectarBackupImporter.ImportedWork)],
        checkedAt: Date,
        source: String = "nectar-backup"
    ) throws -> NectarMetadataImportResult {
        var updatedBooks = 0
        var totalBackfilled = 0
        var outdatedDetected = 0
        var skipped = 0

        try transaction {
            for item in items {
                let outcome = try applyNectarMetadataUpdate(
                    calibreID: item.calibreID,
                    work: item.work,
                    checkedAt: checkedAt,
                    source: source
                )
                if outcome.backfilledFields > 0 || item.work.chapterCurrent != nil || item.work.wordCount != nil || item.work.isComplete != nil {
                    updatedBooks += 1
                } else {
                    skipped += 1
                }
                totalBackfilled += outcome.backfilledFields
                if outcome.isOutdated {
                    outdatedDetected += 1
                }
            }
        }
        return NectarMetadataImportResult(
            updatedBooksCount: updatedBooks,
            backfilledFieldsCount: totalBackfilled,
            outdatedEPUBsDetectedCount: outdatedDetected,
            skippedCount: skipped
        )
    }
}
