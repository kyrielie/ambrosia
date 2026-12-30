import AmbrosiaShared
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

    @MainActor
    func testDeepCutsExcludesPopularLongTagsAndKeepsRareTags() {
        let raw: [(tag: String, count: Int)] = [
            ("Alternate Universe - Canon Divergence", 342),
            ("Eventual Happy Ending With Lots Of Pining", 120),
            ("Slow Burn", 45),
            ("Specific Harbor Lighthouse Metaphor", 2),
            ("Rare Teacup Motif", 1),
            ("Blocked Rare Tag", 1)
        ]

        let filtered = WidgetSnapshotWriter.filterFreeformTags(
            raw,
            mode: .deepCuts,
            blockedTags: ["blocked rare tag"],
            libraryHash: "lib1"
        )

        XCTAssertEqual(filtered.map(\.tag), ["Specific Harbor Lighthouse Metaphor", "Rare Teacup Motif"])
        XCTAssertTrue(filtered.allSatisfy { $0.workCount <= 2 })
    }

    func testSaltedSeedDecouplesMediumAndLargePlainSentence() {
        let baseSeed = WidgetSelectionMath.dailySeed(for: Date(timeIntervalSince1970: 1_765_324_800))
        let mediumKey = WidgetAppGroup.sentenceCursorKey(family: "medium", slot: 1)
        let largeKey = WidgetAppGroup.sentenceCursorKey(family: "large", slot: 1)
        let mediumSlot2Key = WidgetAppGroup.sentenceCursorKey(family: "medium", slot: 2)

        let mediumSeed = WidgetSelectionMath.saltedSeed(baseSeed: baseSeed, salt: mediumKey)
        let largeSeed = WidgetSelectionMath.saltedSeed(baseSeed: baseSeed, salt: largeKey)
        let mediumSlot2Seed = WidgetSelectionMath.saltedSeed(baseSeed: baseSeed, salt: mediumSlot2Key)

        XCTAssertNotEqual(mediumSeed, largeSeed)
        XCTAssertNotEqual(mediumSeed, mediumSlot2Seed)
        XCTAssertEqual(mediumSeed, WidgetSelectionMath.saltedSeed(baseSeed: baseSeed, salt: mediumKey))
    }

    func testBadgeRoleHexesAndStyledTagsRoundTrip() throws {
        let item = WidgetWorkItem(
            calibreID: 42,
            libraryHash: "lib1",
            title: "Saltwater",
            author: "meridian_ink",
            primaryFandom: "Good Omens",
            wordCount: 54_000,
            readPercent: 64,
            lastOpenedDate: nil,
            tags: ["Slow Burn"],
            styledTags: [
                WidgetStyledTag(label: "Good Omens", role: .fandom),
                WidgetStyledTag(label: "Aziraphale/Crowley", role: .relationship),
                WidgetStyledTag(label: "Slow Burn", role: .freeform)
            ]
        )
        let data = try JSONEncoder().encode(item)
        let decoded = try JSONDecoder().decode(WidgetWorkItem.self, from: data)
        XCTAssertEqual(decoded.styledTags.count, 3)
        XCTAssertEqual(decoded.styledTags.first?.role, .fandom)
    }

    @MainActor
    func testSelectAnniversaryCandidateIDsScansBeyond240BookCap() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15)) ?? Date()

        // 500 books where only IDs 401, 402, 403 match the anniversary window
        let allIDs = Array(1...500)
        let ao3Dates: [Int: (published: String?, updated: String?)] = [
            401: ("2023-06-15", nil),
            402: (nil, "2024-06-16"),
            404: ("2026-06-15", nil), // Same year: should be excluded
            12: ("2022-01-01", nil)   // Outside window: should be excluded
        ]
        let calibrePubdates: [Int: String] = [
            403: "2021-06-14"
        ]

        let candidates = WidgetSnapshotWriter.selectAnniversaryCandidateIDs(
            from: allIDs,
            ao3Dates: ao3Dates,
            calibrePubdates: calibrePubdates,
            calendar: calendar,
            now: now,
            windowDays: 30
        )

        XCTAssertEqual(candidates, [401, 402, 403])
    }

    func testDailySeedIsMonotonicAcrossLeapYearAndYearBoundary() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let feb28 = calendar.date(from: DateComponents(year: 2024, month: 2, day: 28)) ?? Date()
        let feb29 = calendar.date(from: DateComponents(year: 2024, month: 2, day: 29)) ?? Date()
        let mar01 = calendar.date(from: DateComponents(year: 2024, month: 3, day: 1)) ?? Date()
        let dec31 = calendar.date(from: DateComponents(year: 2024, month: 12, day: 31)) ?? Date()
        let jan01 = calendar.date(from: DateComponents(year: 2025, month: 1, day: 1)) ?? Date()

        let s1 = WidgetSelectionMath.dailySeed(for: feb28, calendar: calendar)
        let s2 = WidgetSelectionMath.dailySeed(for: feb29, calendar: calendar)
        let s3 = WidgetSelectionMath.dailySeed(for: mar01, calendar: calendar)
        let s4 = WidgetSelectionMath.dailySeed(for: dec31, calendar: calendar)
        let s5 = WidgetSelectionMath.dailySeed(for: jan01, calendar: calendar)

        XCTAssertLessThan(s1, s2)
        XCTAssertLessThan(s2, s3)
        XCTAssertLessThan(s3, s4)
        XCTAssertLessThan(s4, s5)
    }

    func testTimelineScheduleHandlesDSTTransitionWithoutDuplicates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        // Spring-forward day in US Eastern (2026-03-08)
        let springDay = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1, minute: 30)) ?? Date()
        let schedule = WidgetSelectionMath.timelineSchedule(from: springDay, cadence: .every4Hours, calendar: calendar)

        XCTAssertFalse(schedule.entryDates.isEmpty)
        for pair in zip(schedule.entryDates, schedule.entryDates.dropFirst()) {
            XCTAssertLessThan(pair.0, pair.1)
        }
        XCTAssertGreaterThanOrEqual(schedule.reloadAfter, schedule.entryDates.last ?? springDay)
    }
}
