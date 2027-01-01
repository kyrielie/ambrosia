// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Database-driver-agnostic SQL bind parameter for hostless query builders.
public enum SQLParameter: Sendable, Equatable, Hashable {
    case text(String)
    case int(Int64)
    case double(Double)
    case null
}

/// A SQL clause fragment paired with its positional bind parameters.
public struct SQLFragment: Sendable, Equatable {
    public let sql: String
    public let args: [SQLParameter]

    public init(sql: String, args: [SQLParameter] = []) {
        self.sql = sql
        self.args = args
    }

    /// Escapes SQL LIKE wildcards (`%`, `_`, and `\`) using a backslash escape.
    public static func escapeLikePattern(_ pattern: String) -> String {
        pattern
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
