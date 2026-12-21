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
}
