// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

@MainActor
final class LibraryHealthViewModelTests: XCTestCase {

    func testWIPAgeFilterBucketsAndNilDate() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let daysAgo: (Int) -> Date = { days in
            now.addingTimeInterval(TimeInterval(-days * 86_400))
        }

        XCTAssertTrue(WIPAgeFilter.all.matches(date: nil, now: now))
        XCTAssertFalse(WIPAgeFilter.overOneYear.matches(date: nil, now: now))

        XCTAssertTrue(WIPAgeFilter.underOneMonth.matches(date: daysAgo(15), now: now))
        XCTAssertFalse(WIPAgeFilter.underOneMonth.matches(date: daysAgo(35), now: now))

        XCTAssertTrue(WIPAgeFilter.underThreeMonths.matches(date: daysAgo(60), now: now))
        XCTAssertFalse(WIPAgeFilter.underThreeMonths.matches(date: daysAgo(95), now: now))

        XCTAssertTrue(WIPAgeFilter.underSixMonths.matches(date: daysAgo(120), now: now))
        XCTAssertFalse(WIPAgeFilter.underSixMonths.matches(date: daysAgo(185), now: now))

        XCTAssertTrue(WIPAgeFilter.underOneYear.matches(date: daysAgo(300), now: now))
        XCTAssertFalse(WIPAgeFilter.underOneYear.matches(date: daysAgo(370), now: now))

        XCTAssertTrue(WIPAgeFilter.overSixMonths.matches(date: daysAgo(180), now: now))
        XCTAssertFalse(WIPAgeFilter.overSixMonths.matches(date: daysAgo(179), now: now))

        XCTAssertTrue(WIPAgeFilter.overOneYear.matches(date: daysAgo(365), now: now))
        XCTAssertTrue(WIPAgeFilter.overTwoYears.matches(date: daysAgo(730), now: now))
        XCTAssertFalse(WIPAgeFilter.overTwoYears.matches(date: daysAgo(400), now: now))
    }

    func testFilteredClustersAndReclaimableMetrics() {
        let vm = LibraryHealthViewModel()
        let exactWinner = makeEntry(id: 1, title: "Alpha Story", authors: ["Author A"], bytes: 500, tier: nil)
        let exactLoser = makeEntry(id: 2, title: "Alpha Story", authors: ["Author A"], bytes: 500, tier: .exactFileMatch)
        let contentWinner = makeEntry(id: 3, title: "Beta Tale", authors: ["Author B"], bytes: 700, tier: nil)
        let contentLoser = makeEntry(id: 4, title: "Beta Tale", authors: ["Author B"], bytes: 650, tier: .contentMatch)
        let editionWinner = makeEntry(id: 5, title: "Gamma Saga", authors: ["Author C"], bytes: 900, tier: nil)
        let editionLoser = makeEntry(id: 6, title: "Gamma Saga", authors: ["Author C"], bytes: 800, tier: .differentEdition)

        vm.clusters = [
            AO3DuplicateCluster(workID: "1001", title: "Alpha Story", winnerID: 1, loserIDs: [2], entries: [exactWinner, exactLoser]),
            AO3DuplicateCluster(workID: "2002", title: "Beta Tale", winnerID: 3, loserIDs: [4], entries: [contentWinner, contentLoser]),
            AO3DuplicateCluster(workID: "3003", title: "Gamma Saga", winnerID: 5, loserIDs: [6], entries: [editionWinner, editionLoser])
        ]

        XCTAssertEqual(vm.exactMatchLoserCount, 1)
        XCTAssertEqual(vm.contentMatchLoserCount, 1)
        XCTAssertEqual(vm.reclaimableExactBytes, 500)

        vm.duplicateFilter = .exactSHA
        XCTAssertEqual(vm.filteredClusters.map(\.workID), ["1001"])

        vm.duplicateFilter = .contentZIP
        XCTAssertEqual(vm.filteredClusters.map(\.workID), ["2002"])

        vm.duplicateFilter = .differentEdition
        XCTAssertEqual(vm.filteredClusters.map(\.workID), ["3003"])

        vm.duplicateFilter = .all
        vm.duplicateSearchText = "author b"
        XCTAssertEqual(vm.filteredClusters.map(\.workID), ["2002"])

        vm.duplicateSearchText = "3003"
        XCTAssertEqual(vm.filteredClusters.map(\.workID), ["3003"])
    }

    func testFilteredWIPsRespectsDismissedSkippedDateBasisAndSearch() {
        let vm = LibraryHealthViewModel()
        let twoYearsAgo = Date().addingTimeInterval(-800 * 86_400)
        let recent = Date().addingTimeInterval(-10 * 86_400)

        vm.staleWIPs = [
            StaleWIPItem(
                calibreID: 1, workID: "w1", title: "Forgotten Epic", authors: ["Writer One"],
                chapterCurrent: 3, chapterTotal: 10, wordCount: 15_000,
                updatedDate: twoYearsAgo, publishedDate: twoYearsAgo, dateAdded: recent,
                isSkipped: false, isReadLater: true, readPercent: 0.0, isDismissed: false
            ),
            StaleWIPItem(
                calibreID: 2, workID: "w2", title: "Skipped Draft", authors: ["Writer Two"],
                chapterCurrent: 1, chapterTotal: nil, wordCount: 4_000,
                updatedDate: twoYearsAgo, publishedDate: twoYearsAgo, dateAdded: twoYearsAgo,
                isSkipped: true, isReadLater: false, readPercent: 0.5, isDismissed: false
            ),
            StaleWIPItem(
                calibreID: 3, workID: "w3", title: "Dismissed Fic", authors: ["Writer Three"],
                chapterCurrent: 2, chapterTotal: 5, wordCount: 8_000,
                updatedDate: twoYearsAgo, publishedDate: twoYearsAgo, dateAdded: twoYearsAgo,
                isSkipped: false, isReadLater: false, readPercent: 0.0, isDismissed: true
            )
        ]

        vm.wipAgeFilter = .overOneYear
        vm.wipDateBasis = .ao3Updated
        vm.wipHideSkipped = true
        vm.wipShowDismissed = false
        XCTAssertEqual(vm.filteredWIPs.map(\.calibreID), [1])

        vm.wipHideSkipped = false
        vm.wipShowDismissed = true
        XCTAssertEqual(vm.filteredWIPs.map(\.calibreID), [1, 2, 3])

        vm.wipOnlyStartedOrReadLater = true
        XCTAssertEqual(vm.filteredWIPs.map(\.calibreID), [1, 2])

        vm.wipDateBasis = .calibreDateAdded
        XCTAssertEqual(vm.filteredWIPs.map(\.calibreID), [2])

        vm.wipSearchText = "writer two"
        XCTAssertEqual(vm.filteredWIPs.map(\.calibreID), [2])
    }

    func testFilteredGapReportsInfixPrefixAndSearch() {
        let vm = LibraryHealthViewModel()
        vm.gapReports = [
            SeriesGapReport(
                seriesKey: "ao3:1", seriesName: "Infix Trilogy", ao3SeriesID: "1",
                authors: ["Alice"], presentIndices: [1, 3], missingIndices: [2],
                totalKnownParts: 3, items: []
            ),
            SeriesGapReport(
                seriesKey: "ao3:2", seriesName: "Prefix Cycle", ao3SeriesID: "2",
                authors: ["Bob"], presentIndices: [2, 3], missingIndices: [1],
                totalKnownParts: 3, items: []
            )
        ]

        vm.gapFilter = .infixOnly
        XCTAssertEqual(vm.filteredGapReports.map(\.seriesKey), ["ao3:1"])

        vm.gapFilter = .prefixOnly
        XCTAssertEqual(vm.filteredGapReports.map(\.seriesKey), ["ao3:2"])

        vm.gapFilter = .all
        vm.gapSearchText = "alice"
        XCTAssertEqual(vm.filteredGapReports.map(\.seriesKey), ["ao3:1"])
    }

    func testFilteredSequelChecksAndUnlinkedSeries() {
        let vm = LibraryHealthViewModel()
        vm.unlinkedSeriesItems = [
            UnlinkedSeriesItem(
                calibreID: 10, workID: "w10", title: "Orphan Work", authors: ["Dana"],
                seriesEntries: [AO3MetadataRecord.SeriesEntry(name: "Hidden Arc", index: 1, ao3ID: "99")]
            )
        ]
        vm.sequelCheckItems = [
            SequelCheckSeriesItem(
                seriesKey: "ao3:10", seriesName: "Finished Duo", ao3SeriesID: "10",
                authors: ["Eve"], presentCount: 2, presentWorkIDs: ["1", "2"],
                latestCalibreID: 2, latestTitle: "Part 2",
                isLatestComplete: true, isFinishedReading: true, isDismissed: false
            ),
            SequelCheckSeriesItem(
                seriesKey: "ao3:11", seriesName: "Unread Duo", ao3SeriesID: "11",
                authors: ["Frank"], presentCount: 2, presentWorkIDs: ["3", "4"],
                latestCalibreID: 4, latestTitle: "Part 2",
                isLatestComplete: true, isFinishedReading: false, isDismissed: true
            )
        ]

        vm.sequelSearchText = "hidden arc"
        XCTAssertEqual(vm.filteredUnlinkedSeries.map(\.calibreID), [10])

        vm.sequelSearchText = ""
        vm.sequelShowDismissed = false
        XCTAssertEqual(vm.filteredSequelChecks.map(\.seriesKey), ["ao3:10"])

        vm.sequelShowDismissed = true
        vm.sequelOnlyFinishedReading = true
        XCTAssertEqual(vm.filteredSequelChecks.map(\.seriesKey), ["ao3:10"])
    }

    private func makeEntry(
        id: Int,
        title: String,
        authors: [String],
        bytes: Int64?,
        tier: DuplicateMatchTier?
    ) -> AO3DuplicateEntry {
        AO3DuplicateEntry(
            calibreID: id,
            isWinner: tier == nil,
            title: title,
            authors: authors,
            wordCount: 10_000,
            chapterCurrent: 3,
            chapterTotal: 3,
            publishedDate: "2024-01-01",
            updatedDate: "2024-02-01",
            readPercent: 0.0,
            readingTimeSeconds: 0,
            annotationCount: 0,
            epubPath: nil,
            dateAdded: nil,
            fileSizeBytes: bytes,
            matchTier: tier
        )
    }

    func testWordCountDeltaAndStrictlySupersededGuardsExtraWords() {
        let winner = AO3DuplicateEntry(
            calibreID: 10, isWinner: true, title: "Work", authors: ["Author"],
            wordCount: 50_000, chapterCurrent: 12, chapterTotal: 12,
            publishedDate: nil, updatedDate: nil, readPercent: 0, readingTimeSeconds: 0,
            annotationCount: 0, epubPath: nil, dateAdded: nil, fileSizeBytes: 500_000, matchTier: nil
        )
        let smallerDraft = AO3DuplicateEntry(
            calibreID: 9, isWinner: false, title: "Work", authors: ["Author"],
            wordCount: 38_000, chapterCurrent: 10, chapterTotal: 12,
            publishedDate: nil, updatedDate: nil, readPercent: 0, readingTimeSeconds: 0,
            annotationCount: 0, epubPath: nil, dateAdded: nil, fileSizeBytes: 400_000, matchTier: .differentEdition
        )
        let longerCopy = AO3DuplicateEntry(
            calibreID: 11, isWinner: false, title: "Work", authors: ["Author"],
            wordCount: 51_200, chapterCurrent: 12, chapterTotal: 12,
            publishedDate: nil, updatedDate: nil, readPercent: 0, readingTimeSeconds: 0,
            annotationCount: 0, epubPath: nil, dateAdded: nil, fileSizeBytes: 510_000, matchTier: .differentEdition
        )

        XCTAssertEqual(LibraryHealthViewModel.wordCountDelta(for: smallerDraft, relativeTo: winner), -12_000)
        XCTAssertEqual(LibraryHealthViewModel.wordCountDelta(for: longerCopy, relativeTo: winner), 1_200)
        XCTAssertTrue(LibraryHealthViewModel.isStrictlySuperseded(entry: smallerDraft, by: winner))
        XCTAssertFalse(
            LibraryHealthViewModel.isStrictlySuperseded(entry: longerCopy, by: winner),
            "Duplicate with more words than winner must never be auto-selected for batch cleanup"
        )
    }

    func testMinimalDiskSavingsThresholdClassification() {
        let vm = LibraryHealthViewModel()
        let smallEntry = makeEntry(id: 2, title: "Small", authors: ["A"], bytes: 10 * 1024 * 1024, tier: .exactFileMatch)
        let winner = makeEntry(id: 1, title: "Small", authors: ["A"], bytes: 10 * 1024 * 1024, tier: nil)
        vm.clusters = [AO3DuplicateCluster(workID: "100", title: "Small", winnerID: 1, loserIDs: [2], entries: [winner, smallEntry])]
        XCTAssertTrue(vm.isMinimalDiskSavings)

        let hugeEntry = makeEntry(id: 3, title: "Huge", authors: ["A"], bytes: 60 * 1024 * 1024, tier: .exactFileMatch)
        vm.clusters = [AO3DuplicateCluster(workID: "101", title: "Huge", winnerID: 1, loserIDs: [3], entries: [winner, hugeEntry])]
        XCTAssertFalse(vm.isMinimalDiskSavings)
    }

    func testPartialSelectionExportTargetsAcrossTabs() {
        let vm = LibraryHealthViewModel()
        let twoYearsAgo = Date().addingTimeInterval(-800 * 86_400)
        vm.staleWIPs = [
            StaleWIPItem(
                calibreID: 1, workID: "101", title: "Alpha", authors: ["A"],
                chapterCurrent: 2, chapterTotal: 4, wordCount: 5_000,
                updatedDate: twoYearsAgo, publishedDate: twoYearsAgo, dateAdded: twoYearsAgo,
                isSkipped: false, isReadLater: false, readPercent: 0, isDismissed: false
            ),
            StaleWIPItem(
                calibreID: 2, workID: "102", title: "Beta", authors: ["B"],
                chapterCurrent: 3, chapterTotal: 6, wordCount: 9_000,
                updatedDate: twoYearsAgo, publishedDate: twoYearsAgo, dateAdded: twoYearsAgo,
                isSkipped: false, isReadLater: false, readPercent: 0, isDismissed: false
            )
        ]
        XCTAssertEqual(vm.exportTargetWIPs.map(\.calibreID), [1, 2])
        vm.toggleWIPSelection(2)
        XCTAssertEqual(vm.selectedWIPCountInFilter, 1)
        XCTAssertEqual(vm.exportTargetWIPs.map(\.calibreID), [2])
        vm.clearWIPSelection()
        XCTAssertEqual(vm.exportTargetWIPs.map(\.calibreID), [1, 2])

        vm.gapReports = [
            SeriesGapReport(
                seriesKey: "ao3:1", seriesName: "Series One", ao3SeriesID: "1",
                authors: ["A"], presentIndices: [1, 3], missingIndices: [2],
                totalKnownParts: 3, items: []
            ),
            SeriesGapReport(
                seriesKey: "ao3:2", seriesName: "Series Two", ao3SeriesID: "2",
                authors: ["B"], presentIndices: [2, 3], missingIndices: [1],
                totalKnownParts: 3, items: []
            )
        ]
        XCTAssertEqual(vm.exportTargetGapReports.map(\.seriesKey), ["ao3:1", "ao3:2"])
        vm.toggleGapSelection("ao3:1")
        XCTAssertEqual(vm.exportTargetGapReports.map(\.seriesKey), ["ao3:1"])

        vm.sequelCheckItems = [
            SequelCheckSeriesItem(
                seriesKey: "ao3:10", seriesName: "Done One", ao3SeriesID: "10",
                authors: ["C"], presentCount: 2, presentWorkIDs: ["1", "2"],
                latestCalibreID: 2, latestTitle: "Part 2",
                isLatestComplete: true, isFinishedReading: true, isDismissed: false
            ),
            SequelCheckSeriesItem(
                seriesKey: "ao3:11", seriesName: "Done Two", ao3SeriesID: "11",
                authors: ["D"], presentCount: 3, presentWorkIDs: ["3", "4", "5"],
                latestCalibreID: 5, latestTitle: "Part 3",
                isLatestComplete: true, isFinishedReading: true, isDismissed: false
            )
        ]
        vm.toggleSequelSelection("ao3:11")
        XCTAssertEqual(vm.exportTargetSequelChecks.map(\.seriesKey), ["ao3:11"])
    }

    func testStaleWIPsCSVAndUniqueSeriesLinksExport() {
        let vm = LibraryHealthViewModel()
        let now = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01
        let updated = Date(timeIntervalSince1970: 1_704_067_200) // 2024-01-01 (~2.0y)
        let sharedSeries = AO3MetadataRecord.SeriesEntry(name: "Harbor, Chronicles", index: 1, ao3ID: "3104922")
        let items = [
            StaleWIPItem(
                calibreID: 1, workID: "51822014", title: "Title, \"Quoted\"", authors: ["Author A"],
                chapterCurrent: 4, chapterTotal: 8, wordCount: 20_000,
                updatedDate: updated, publishedDate: updated, dateAdded: updated,
                isSkipped: false, isReadLater: true, readPercent: 0.25, isDismissed: false,
                seriesEntries: [sharedSeries]
            ),
            StaleWIPItem(
                calibreID: 2, workID: nil, title: "Sparse Work", authors: ["Author B"],
                chapterCurrent: nil, chapterTotal: nil, wordCount: nil,
                updatedDate: nil, publishedDate: nil, dateAdded: nil,
                isSkipped: true, isReadLater: false, readPercent: 0, isDismissed: false,
                seriesEntries: [sharedSeries]
            )
        ]

        let csv = vm.buildStaleWIPsCSV(items: items, now: now)
        let lines = csv.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("years_since_update,date_added,missing_metadata_fields"))
        XCTAssertTrue(lines[1].contains("\"Title, \"\"Quoted\"\"\""))
        XCTAssertTrue(lines[1].contains("https://archiveofourown.org/series/3104922"))
        XCTAssertTrue(lines[1].contains(",2024-01-01,2.0,2024-01-01,0,true,false"))
        XCTAssertTrue(lines[2].hasSuffix(",4,false,true"))

        let seriesExport = vm.buildStaleWIPsSeriesLinks(items: items)
        XCTAssertEqual(seriesExport.uniqueCount, 1)
        XCTAssertEqual(seriesExport.lines.filter { $0.hasPrefix("https://") }, ["https://archiveofourown.org/series/3104922"])
    }

    func testSeriesGapsAndSequelsCSVExportColumns() {
        let vm = LibraryHealthViewModel()
        let now = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01
        let updated = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 (~1.0y)
        let report = SeriesGapReport(
            seriesKey: "ao3:3104922", seriesName: "The Harbor Chronicles", ao3SeriesID: "3104922",
            authors: ["saltline"], presentIndices: [1, 2, 4], missingIndices: [3],
            totalKnownParts: 4, items: []
        )
        vm.gapExportMetaByKey[report.seriesKey] = SeriesGapExportMeta(
            latestUpdatedDate: updated,
            latestDateAdded: updated,
            totalWords: 84_300
        )

        let gapCSV = vm.buildSeriesGapsCSV(reports: [report], now: now)
        let gapLines = gapCSV.split(separator: "\n").map(String.init)
        XCTAssertEqual(gapLines.count, 2)
        XCTAssertEqual(
            gapLines[0],
            "series_name,authors,ao3_series_id,series_url,gap_type,local_parts_count,"
                + "expected_parts_count,missing_count,missing_parts,latest_ao3_updated,"
                + "years_since_update,latest_date_added,total_words"
        )
        XCTAssertTrue(gapLines[1].contains(",infix,3,4,1,3,2025-01-01,1.0,2025-01-01,84300"))

        let sequel = SequelCheckSeriesItem(
            seriesKey: "ao3:4102938", seriesName: "Almanac Series", ao3SeriesID: "4102938",
            authors: ["maren_k"], presentCount: 2, presentWorkIDs: ["100", "200"],
            latestCalibreID: 20, latestTitle: "Part Two",
            isLatestComplete: true, isFinishedReading: true, isDismissed: false,
            latestUpdatedDate: updated
        )
        let sequelCSV = vm.buildSequelChecksCSV(items: [sequel], now: now)
        let sequelLines = sequelCSV.split(separator: "\n").map(String.init)
        XCTAssertEqual(sequelLines.count, 2)
        XCTAssertTrue(sequelLines[0].contains("latest_ao3_updated,years_since_update,finished_reading,latest_complete"))
        XCTAssertTrue(sequelLines[1].contains(",200,2025-01-01,1.0,true,true"))
    }
}
