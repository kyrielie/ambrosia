import Foundation
import XCTest
@testable import Ambrosia

final class WidgetHeatmapAndDeepLinkTests: XCTestCase {
    @MainActor
    func testHeatmapDaysAlignToFixedWeekdayRowsAcrossDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.firstWeekday = 1 // Sunday

        let formatter = ISO8601DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.formatOptions = [.withFullDate]

        let referenceDates = [
            DateComponents(year: 2026, month: 12, day: 6, hour: 12),  // Sunday
            DateComponents(year: 2026, month: 12, day: 9, hour: 12),  // Wednesday
            DateComponents(year: 2026, month: 12, day: 12, hour: 12), // Saturday
            DateComponents(year: 2024, month: 2, day: 29, hour: 12)   // Leap day
        ]

        for comps in referenceDates {
            let now = try XCTUnwrap(calendar.date(from: comps))
            let days = WidgetSnapshotWriter.buildHeatmapDays(history: [], calendar: calendar, now: now)
            XCTAssertEqual(days.count, 84)

            for week in 0..<12 {
                let weekStartDay = try XCTUnwrap(formatter.date(from: days[week * 7].dateISO))
                XCTAssertEqual(
                    calendar.component(.weekday, from: weekStartDay),
                    calendar.firstWeekday,
                    "Column \(week) row 0 must always be firstWeekday"
                )
            }
        }
    }

    @MainActor
    func testRandomReadLaterNeverBypassesRatingCeiling() {
        let ratings: [Int: String?] = [
            1: "Explicit",
            2: "Mature",
            3: "Teen And Up Audiences",
            4: "General Audiences",
            5: nil
        ]

        let generalOnly = DeepLinkRouter.filterEligibleReadLaterIDs(
            bookIDs: [1, 2],
            ratingsByID: ratings,
            ceiling: .general
        )
        XCTAssertTrue(generalOnly.isEmpty, "Must return empty rather than bypassing rating ceiling")

        let teenAndUp = DeepLinkRouter.filterEligibleReadLaterIDs(
            bookIDs: [1, 2, 3, 4, 5],
            ratingsByID: ratings,
            ceiling: .teenAndUp
        )
        XCTAssertEqual(teenAndUp, [3, 4, 5])
    }
}
