// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import os

/// Centralized `os.Logger` helper replacing raw `print(` calls across production code.
/// Extracts an optional `[Category]` prefix when no explicit category is supplied.
enum AmbrosiaLog {
    static let subsystem = "com.kyrielie.ambrosia"

    static func debug(_ message: String, category: String? = nil) {
        let resolved = category ?? extractCategory(from: message) ?? "General"
        Logger(subsystem: subsystem, category: resolved).debug("\(message, privacy: .public)")
    }

    static func error(_ message: String, category: String? = nil) {
        let resolved = category ?? extractCategory(from: message) ?? "General"
        Logger(subsystem: subsystem, category: resolved).error("\(message, privacy: .public)")
    }

    private static func extractCategory(from message: String) -> String? {
        guard message.hasPrefix("["),
              let closing = message.firstIndex(of: "]"),
              closing > message.index(after: message.startIndex) else {
            return nil
        }
        let start = message.index(after: message.startIndex)
        return String(message[start..<closing])
    }
}
