import Foundation
import XCTest
@testable import Ambrosia

final class WidgetDiscoveryPoolTests: XCTestCase {
    @MainActor
    func testAnniversaryWorksComputesYearsAgoAndRespectsRatingCeiling() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))

        let generalBook = CalibreBook(
            id: 1,
            title: "Anniversary Fic",
            series: nil,
            seriesIndex: nil,
            wordCount: 12000,
            kudos: 100,
            publishedDate: cal.date(from: DateComponents(year: 2022, month: 12, day: 9)),
            publisher: "Archive of Our Own",
            relativePath: "author/book1"
        )
        let explicitBook = CalibreBook(
            id: 2,
            title: "Explicit Anniversary",
            series: nil,
            seriesIndex: nil,
            wordCount: 15000,
            kudos: 50,
            publishedDate: cal.date(from: DateComponents(year: 2021, month: 12, day: 9)),
            publisher: "Archive of Our Own",
            relativePath: "author/book2"
        )

        let ao3ByID: [Int: AO3MetadataRecord] = [
            2: AO3MetadataRecord(
                storyURL: nil,
                workID: "200",
                authors: [],
                kudosCount: 50,
                wordCount: 15000,
                chapterCurrent: 1,
                chapterTotal: 1,
                isComplete: true,
                language: "English",
                publishedDate: "2021-12-09",
                updatedDate: nil,
                fandoms: ["Fandom"],
                relationships: [],
                characters: [],
                additionalTags: [],
                categories: ["Gen"],
                ao3Collections: [],
                series: [],
                rating: "Explicit",
                warnings: [],
                extractedAt: "2026-12-09T00:00:00Z",
                isRestricted: false
            )
        ]

        let map = WidgetSnapshotWriter.buildAnniversaryWorks(
            books: [generalBook, explicitBook],
            ao3ByID: ao3ByID,
            options: WidgetSnapshotWriter.AnniversaryBuildOptions(
                calendar: cal,
                now: now,
                libraryHash: "lib1",
                windowDays: 30,
                ratingCeilingLevel: WidgetRatingCeiling.teenAndUp.level
            )
        )

        let todayPool = WidgetSnapshotWriter.resolveAnniversaryPool(from: map, calendar: cal, now: now)
        XCTAssertEqual(todayPool.count, 1)
        XCTAssertEqual(todayPool.first?.calibreID, 1)
        XCTAssertEqual(todayPool.first?.yearsAgo, 4)
    }

    @MainActor
    func testAnniversaryFallbackResolvesNearbyDay() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))

        let nearbyItem = WidgetWorkItem(
            calibreID: 9,
            libraryHash: "lib1",
            title: "Nearby",
            author: "Auth",
            primaryFandom: "Fandom",
            wordCount: 5000,
            readPercent: 0,
            lastOpenedDate: nil,
            yearsAgo: 3,
            anniversaryKind: "published"
        )
        let resolved = WidgetSnapshotWriter.resolveAnniversaryPool(
            from: ["12-11": [nearbyItem]],
            calendar: cal,
            now: now
        )
        XCTAssertEqual(resolved.map(\.calibreID), [9])
    }
}
