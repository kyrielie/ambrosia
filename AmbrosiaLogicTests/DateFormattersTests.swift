// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import Foundation
import XCTest

final class DateFormattersTests: XCTestCase {

    func testISO8601RoundTripWithoutFractionalSeconds() {
        let original = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01T00:00:00Z
        let formatted = DateFormatters.iso8601String(from: original)
        XCTAssertEqual(formatted, "2025-01-01T00:00:00Z")

        let parsed = DateFormatters.parseISO8601(formatted)
        XCTAssertEqual(parsed, original)
    }

    func testISO8601ParsesFractionalSeconds() {
        let parsed = DateFormatters.parseISO8601("2025-06-15T12:30:45.123Z")
        XCTAssertNotNil(parsed)
        if let parsed {
            XCTAssertEqual(DateFormatters.utcDateString(from: parsed), "2025-06-15")
        }
    }

    func testUTCDateStringUsesUTCZeroOffset() {
        let epoch = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(DateFormatters.utcDateString(from: epoch), "1970-01-01")
    }

    func testParseISO8601ReturnsNilForInvalidInput() {
        XCTAssertNil(DateFormatters.parseISO8601(""))
        XCTAssertNil(DateFormatters.parseISO8601("not-a-date"))
    }
}
