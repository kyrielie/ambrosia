// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Thread-safe, allocation-free date formatting helpers for hot-path parsers and exporters.
enum DateFormatters {
    private static let iso8601Style = Date.ISO8601FormatStyle()
    private static let iso8601FractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// Formats a date as UTC ISO-8601 (`YYYY-MM-DDTHH:MM:SSZ`).
    static func iso8601String(from date: Date = Date()) -> String {
        iso8601Style.format(date)
    }

    /// Formats a date as UTC `YYYY-MM-DD`.
    static func utcDateString(from date: Date = Date()) -> String {
        String(iso8601Style.format(date).prefix(10))
    }

    /// Parses an ISO-8601 timestamp with or without fractional seconds.
    static func parseISO8601(_ string: String) -> Date? {
        if let parsed = try? iso8601Style.parse(string) {
            return parsed
        }
        return try? iso8601FractionalStyle.parse(string)
    }
}
