import AmbrosiaShared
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
            XCTAssertEqual(days.count, WidgetAppGroup.heatmapDayCount)

            for week in 0..<WidgetAppGroup.heatmapWeekCount {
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

    @MainActor
    func testHeatmapMonthTicksAlignToMonthTransitions() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.firstWeekday = 1

        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12)))
        let days = WidgetSnapshotWriter.buildHeatmapDays(history: [], calendar: calendar, now: now)
        let ticks = WidgetHeatmapLayout.monthTicks(for: days, weekCount: WidgetAppGroup.heatmapWeekCount, calendar: calendar)

        XCTAssertGreaterThanOrEqual(ticks.count, 3)
        for tick in ticks {
            let weekDate = days[tick.weekIndex * 7].dateISO
            let parts = weekDate.split(separator: "-")
            let month = try XCTUnwrap(Int(parts[1]))
            XCTAssertEqual(tick.label, calendar.shortMonthSymbols[month - 1])
        }
    }

    func testWidgetFormattingDuration() {
        XCTAssertEqual(WidgetFormatting.duration(minutes: 45), "45m")
        XCTAssertEqual(WidgetFormatting.duration(minutes: 60), "1h")
        XCTAssertEqual(WidgetFormatting.duration(minutes: 135), "2h 15m")
        XCTAssertEqual(WidgetFormatting.duration(minutes: 0), "0m")
    }
}
