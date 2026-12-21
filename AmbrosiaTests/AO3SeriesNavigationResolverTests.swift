// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class AO3SeriesNavigationResolverTests: XCTestCase {

    private func entry(
        calibreID: Int,
        seriesName: String,
        seriesIndex: Int,
        ao3SeriesID: String? = "1001",
        isAnthology: Bool = false,
        seriesKey: String? = nil
    ) -> SeriesCacheEntry {
        SeriesCacheEntry(
            seriesID: 1,
            calibreID: calibreID,
            seriesName: seriesName,
            seriesIndex: seriesIndex,
            ao3SeriesID: ao3SeriesID,
            isAnthology: isAnthology,
            calibreSeriesID: nil,
            seriesKey: seriesKey ?? seriesName.lowercased()
        )
    }

    func testResolvesMultiSeriesIndependentlyAndDetectsGaps() {
        let allEntries = [
            entry(calibreID: 10, seriesName: "Alpha Arc", seriesIndex: 1, ao3SeriesID: "111", seriesKey: "alpha"),
            entry(calibreID: 20, seriesName: "Alpha Arc", seriesIndex: 2, ao3SeriesID: "111", seriesKey: "alpha"),
            entry(calibreID: 30, seriesName: "Alpha Arc", seriesIndex: 4, ao3SeriesID: "111", seriesKey: "alpha"),
            entry(calibreID: 20, seriesName: "Beta Side", seriesIndex: 1, ao3SeriesID: "222", seriesKey: "beta"),
            entry(calibreID: 40, seriesName: "Beta Side", seriesIndex: 2, ao3SeriesID: "222", seriesKey: "beta")
        ]
        let own = allEntries.filter { $0.calibreID == 20 }
        let titles = [10: "Part One", 20: "Part Two", 30: "Part Four", 40: "Side Sequel"]

        let resolved = AO3SeriesNavigationResolver.resolve(
            currentCalibreID: 20,
            memberships: own,
            allSeriesEntries: allEntries,
            titlesByCalibreID: titles
        )

        XCTAssertEqual(resolved.count, 2)
        let alpha = resolved[0]
        XCTAssertEqual(alpha.seriesName, "Alpha Arc")
        XCTAssertEqual(alpha.previousWork?.calibreID, 10)
        XCTAssertEqual(alpha.nextWork?.calibreID, 30)
        XCTAssertFalse(alpha.hasGapBefore)
        XCTAssertTrue(alpha.hasGapAfter)

        let beta = resolved[1]
        XCTAssertEqual(beta.seriesName, "Beta Side")
        XCTAssertNil(beta.previousWork)
        XCTAssertEqual(beta.nextWork?.calibreID, 40)
        XCTAssertFalse(beta.hasGapBefore)
        XCTAssertFalse(beta.hasGapAfter)
    }

    func testPrefersNonDuplicateLoserAndSkipsAnthologies() {
        let allEntries = [
            entry(calibreID: 1, seriesName: "Chronicle", seriesIndex: 1, seriesKey: "chronicle"),
            entry(calibreID: 2, seriesName: "Chronicle", seriesIndex: 2, seriesKey: "chronicle"),
            entry(calibreID: 3, seriesName: "Chronicle", seriesIndex: 2, seriesKey: "chronicle"),
            entry(calibreID: 99, seriesName: "Chronicle", seriesIndex: 2, isAnthology: true, seriesKey: "chronicle")
        ]
        let own = [allEntries[0]]
        let resolved = AO3SeriesNavigationResolver.resolve(
            currentCalibreID: 1,
            memberships: own,
            allSeriesEntries: allEntries,
            titlesByCalibreID: [1: "Start", 2: "Dup Copy", 3: "Canonical Copy"],
            duplicateLosers: [2]
        )

        XCTAssertEqual(resolved.first?.nextWork?.calibreID, 3)
        XCTAssertEqual(resolved.first?.nextWork?.title, "Canonical Copy")
    }

    func testBuildSeriesNavigationHTMLRendersPreviousCenterAndNextLinks() {
        let nav = AO3SeriesNavigationEntry(
            seriesName: "Harbor & Tide",
            ao3SeriesID: "5544",
            currentPartIndex: 2,
            totalLocalParts: 3,
            previousWork: AO3SeriesAdjacentWork(calibreID: 101, title: "Low Tide", partIndex: 1),
            nextWork: AO3SeriesAdjacentWork(calibreID: 103, title: "High Tide", partIndex: 3),
            firstWork: nil,
            hasGapBefore: false,
            hasGapAfter: false
        )

        let html = AO3PrefaceCardBuilder.buildSeriesNavigationHTML(entries: [nav])
        XCTAssertTrue(html.contains("ambrosia://book/101"))
        XCTAssertTrue(html.contains("ambrosia://book/103"))
        XCTAssertTrue(html.contains("https://archiveofourown.org/series/5544"))
        XCTAssertTrue(html.contains("Harbor &amp; Tide"))
    }
}
