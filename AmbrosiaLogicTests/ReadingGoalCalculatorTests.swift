// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import Foundation
import XCTest

final class ReadingGoalCalculatorTests: XCTestCase {

    func testTotalWordsIgnoresNilEntries() {
        XCTAssertEqual(ReadingGoalCalculator.totalWords(from: [1_200, nil, 800, nil]), 2_000)
        XCTAssertEqual(ReadingGoalCalculator.totalWords(from: []), 0)
    }

    func testTotalActiveHoursClampsNegativeDurations() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let intervals: [(start: Date, end: Date)] = [
            (start: start, end: start.addingTimeInterval(3_600)),
            (start: start, end: start.addingTimeInterval(1_800)),
            (start: start, end: start.addingTimeInterval(-600))
        ]
        XCTAssertEqual(ReadingGoalCalculator.totalActiveHours(from: intervals), 1.5, accuracy: 1e-6)
    }

    func testMonthlyWordBreakdownFiltersToTargetYear() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let jan2026 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 1, day: 15)))
        let jan2026b = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 1, day: 20)))
        let mar2026 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 5)))
        let dec2025 = try XCTUnwrap(cal.date(from: DateComponents(year: 2025, month: 12, day: 31)))

        let breakdown = ReadingGoalCalculator.monthlyWordBreakdown(
            entries: [
                (date: jan2026, words: 5_000),
                (date: jan2026b, words: 3_000),
                (date: mar2026, words: 12_000),
                (date: dec2025, words: 9_000)
            ],
            year: 2026,
            calendar: cal
        )
        XCTAssertEqual(breakdown[1], 8_000)
        XCTAssertEqual(breakdown[3], 12_000)
        XCTAssertNil(breakdown[12])
    }

    func testPresetPeriodSpansExpectedCalendarMonths() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let ref = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 1, day: 18)))
        let period = ReadingGoalCalculator.presetPeriod(months: 3, referenceDate: ref, calendar: cal)
        XCTAssertEqual(cal.component(.year, from: period.start), 2026)
        XCTAssertEqual(cal.component(.month, from: period.start), 1)
        XCTAssertEqual(cal.component(.day, from: period.start), 1)
        XCTAssertEqual(cal.component(.month, from: period.end), 3)
        XCTAssertEqual(cal.component(.day, from: period.end), 31)
    }
}
