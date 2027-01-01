// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Loads Stale WIP, Series Gap, Unlinked Series, and Sequel Check reports
/// and persists dismissal toggles for Library Health.
@MainActor
enum LibraryHealthSeriesAndWIPsLoader {

    struct SeriesHealthResult {
        let unlinkedSeriesItems: [UnlinkedSeriesItem]
        let gapReports: [SeriesGapReport]
        let gapExportMetaByKey: [String: SeriesGapExportMeta]
        let sequelCheckItems: [SequelCheckSeriesItem]
    }

    // swiftlint:disable:next function_parameter_count
    static func loadStaleWIPs(
        snapshots: [AmbrosiaMetaDB.AO3HealthSnapshot],
        ao3BookIDs: Set<Int>,
        wipDismissals: Set<String>,
        includeNonAO3Works: Bool,
        library: CalibreLibrary,
        metaDB: AmbrosiaMetaDB,
        readLaterIDs: Set<Int>
    ) async -> [StaleWIPItem] {
        let wipSnaps = snapshots.filter {
            $0.isComplete == false && (includeNonAO3Works || ao3BookIDs.contains($0.calibreID))
        }
        let wipIDs = wipSnaps.map(\.calibreID)
        guard !wipIDs.isEmpty else {
            return []
        }

        let books = await library.bookSummaries(for: wipIDs)
        let booksByID = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
        let datesAdded = await library.fetchDateAdded(for: wipIDs)
        let statesByID = await metaDB.readingHistoryStore.bookStates(for: wipIDs)
        let skippedIDs = await metaDB.maintenanceStore.effectiveCollectionBookIDs(collectionID: SystemCollectionID.skipped)

        var items: [StaleWIPItem] = []
        items.reserveCapacity(wipSnaps.count)
        for snap in wipSnaps {
            guard let book = booksByID[snap.calibreID] else { continue }
            let upd = snap.updatedDate.flatMap { parseISODate($0) }
            let pub = snap.publishedDate.flatMap { parseISODate($0) }
            items.append(StaleWIPItem(
                calibreID: snap.calibreID,
                workID: snap.workID,
                title: book.displayTitle,
                authors: book.authors,
                chapterCurrent: snap.chapterCurrent,
                chapterTotal: snap.chapterTotal,
                wordCount: snap.wordCount ?? book.wordCount,
                updatedDate: upd,
                publishedDate: pub,
                dateAdded: datesAdded[snap.calibreID],
                isSkipped: skippedIDs.contains(snap.calibreID),
                isReadLater: readLaterIDs.contains(snap.calibreID),
                readPercent: statesByID[snap.calibreID]?.totalReadPercent ?? 0,
                isDismissed: wipDismissals.contains("\(snap.calibreID)"),
                seriesEntries: snap.series
            ))
        }
        items.sort { ($0.updatedDate ?? $0.publishedDate ?? .distantPast) < ($1.updatedDate ?? $1.publishedDate ?? .distantPast) }
        return items
    }

    static func loadSeriesHealth(
        inputs: LibraryHealthViewModel.SeriesHealthInputs,
        includeNonAO3Works: Bool,
        library: CalibreLibrary,
        metaDB: AmbrosiaMetaDB
    ) async -> SeriesHealthResult {
        let snapshots = inputs.snapshots
        let ao3BookIDs = inputs.ao3BookIDs
        let anthologyIDs = inputs.anthologyIDs
        let calibreSeriesBookIDs = inputs.calibreSeriesBookIDs
        let sequelDismissals = inputs.sequelDismissals
        let snapshotByID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.calibreID, $0) })

        // Unlinked local series
        let unlinkedSnaps = snapshots.filter {
            !$0.series.isEmpty
                && !calibreSeriesBookIDs.contains($0.calibreID)
                && (includeNonAO3Works || ao3BookIDs.contains($0.calibreID))
        }
        let unlinkedIDs = unlinkedSnaps.map(\.calibreID)
        let unlinkedBooks = unlinkedIDs.isEmpty ? [] : await library.bookSummaries(for: unlinkedIDs)
        let unlinkedByID = Dictionary(uniqueKeysWithValues: unlinkedBooks.map { ($0.id, $0) })
        let unlinkedSeriesItems: [UnlinkedSeriesItem] = unlinkedSnaps.compactMap { snap in
            guard let book = unlinkedByID[snap.calibreID] else { return nil }
            return UnlinkedSeriesItem(
                calibreID: snap.calibreID,
                workID: snap.workID,
                title: book.displayTitle,
                authors: book.authors,
                seriesEntries: snap.series
            )
        }

        // Series gaps & sequel queue
        let rawEntries = await metaDB.ao3MetadataStore.allSeriesCacheEntries()
        let allEntries = includeNonAO3Works
            ? rawEntries
            : rawEntries.filter { ao3BookIDs.contains($0.calibreID) || ($0.ao3SeriesID?.isEmpty == false) }
        let allSeriesIDs = Array(Set(allEntries.map(\.calibreID)))
        guard !allSeriesIDs.isEmpty else {
            return SeriesHealthResult(
                unlinkedSeriesItems: unlinkedSeriesItems,
                gapReports: [],
                gapExportMetaByKey: [:],
                sequelCheckItems: []
            )
        }

        let seriesBooks = await library.bookSummaries(for: allSeriesIDs)
        let seriesDatesAdded = await library.fetchDateAdded(for: allSeriesIDs)
        let booksByID = Dictionary(uniqueKeysWithValues: seriesBooks.map { ($0.id, $0) })
        var metaByID: [Int: AO3MetadataRecord] = [:]
        metaByID.reserveCapacity(allSeriesIDs.count)
        for id in allSeriesIDs {
            guard let snap = snapshotByID[id] else { continue }
            metaByID[id] = AO3MetadataRecord(
                storyURL: nil,
                workID: snap.workID,
                authors: [],
                kudosCount: nil,
                wordCount: snap.wordCount,
                chapterCurrent: snap.chapterCurrent,
                chapterTotal: snap.chapterTotal,
                isComplete: snap.isComplete ?? false,
                language: nil,
                publishedDate: snap.publishedDate,
                updatedDate: snap.updatedDate,
                fandoms: [],
                relationships: [],
                characters: [],
                additionalTags: [],
                categories: [],
                ao3Collections: [],
                series: snap.series,
                rating: nil,
                warnings: [],
                extractedAt: snap.extractedAt,
                isRestricted: nil
            )
        }
        let statesByID = await metaDB.readingHistoryStore.bookStates(for: allSeriesIDs)
        let duplicateLoserIDs = await library.duplicateLoserBookIDs()
        let finishedIDs = await metaDB.maintenanceStore.effectiveCollectionBookIDs(collectionID: SystemCollectionID.finished)
        let groups = buildSeriesGroups(
            allEntries: allEntries,
            byID: booksByID,
            seriesMetadata: metaByID,
            anthologyIDs: anthologyIDs,
            duplicateLoserIDs: duplicateLoserIDs
        )

        var reports: [SeriesGapReport] = []
        var gapMeta: [String: SeriesGapExportMeta] = [:]
        var sequels: [SequelCheckSeriesItem] = []

        for (_, group) in groups {
            let report = SeriesGapAnalyzer.analyze(series: group, metadataByID: metaByID)
            if !report.missingIndices.isEmpty {
                reports.append(report)
                let latestUpdated = group.works.compactMap { work -> Date? in
                    guard let snap = snapshotByID[work.id] else { return nil }
                    return (snap.updatedDate ?? snap.publishedDate).flatMap { parseISODate($0) }
                }.max()
                let latestAdded = group.works.compactMap { seriesDatesAdded[$0.id] }.max()
                let totalWords = group.works.reduce(0) { acc, work in
                    acc + (snapshotByID[work.id]?.wordCount ?? work.wordCount ?? 0)
                }
                gapMeta[report.seriesKey] = SeriesGapExportMeta(
                    latestUpdatedDate: latestUpdated,
                    latestDateAdded: latestAdded,
                    totalWords: totalWords
                )
            }
            if let ao3SID = report.ao3SeriesID, !ao3SID.isEmpty, let latestWork = group.works.last {
                let latestSnap = snapshotByID[latestWork.id]
                let isComplete = latestSnap?.isComplete ?? false
                let isFinished = (statesByID[latestWork.id]?.totalReadPercent ?? 0) >= 0.9
                    || finishedIDs.contains(latestWork.id)
                if isComplete || isFinished {
                    let presentWorkIDs = group.works.compactMap { work -> String? in
                        guard let wid = snapshotByID[work.id]?.workID, !wid.isEmpty else { return nil }
                        return wid
                    }
                    let latestUpdated = (latestSnap?.updatedDate ?? latestSnap?.publishedDate).flatMap { parseISODate($0) }
                    sequels.append(SequelCheckSeriesItem(
                        seriesKey: group.seriesKey,
                        seriesName: group.seriesName,
                        ao3SeriesID: ao3SID,
                        authors: group.allAuthors,
                        presentCount: group.works.count,
                        presentWorkIDs: presentWorkIDs,
                        latestCalibreID: latestWork.id,
                        latestTitle: latestWork.displayTitle,
                        isLatestComplete: isComplete,
                        isFinishedReading: isFinished,
                        isDismissed: sequelDismissals.contains(group.seriesKey),
                        latestUpdatedDate: latestUpdated
                    ))
                }
            }
        }

        return SeriesHealthResult(
            unlinkedSeriesItems: unlinkedSeriesItems,
            gapReports: reports.sorted { $0.coverageFraction > $1.coverageFraction },
            gapExportMetaByKey: gapMeta,
            sequelCheckItems: sequels.sorted {
                $0.seriesName.localizedCaseInsensitiveCompare($1.seriesName) == .orderedAscending
            }
        )
    }

    static func toggleDismissal(
        kind: String,
        targetKey: String,
        isCurrentlyDismissed: Bool,
        metaDB: AmbrosiaMetaDB
    ) async throws {
        if isCurrentlyDismissed {
            try await metaDB.maintenanceStore.undismissMaintenanceItem(kind: kind, targetKey: targetKey)
        } else {
            try await metaDB.maintenanceStore.dismissMaintenanceItem(kind: kind, targetKey: targetKey)
        }
    }
}
