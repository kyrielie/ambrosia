// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure correlated EXISTS / NOT EXISTS subquery builders for Calibre's
/// many-to-many author, series, and tag link tables.
public enum CalibreFilterSQLBuilder {

    public static func authorFragment(op: FilterOperator, value: String) -> SQLFragment? {
        let matcher: String
        let args: [SQLParameter]
        let negated: Bool
        switch op {
        case .contains:
            let escaped = SQLFragment.escapeLikePattern(value.lowercased())
            matcher = "LOWER(a2.name) LIKE ? ESCAPE '\\'"
            args = [.text("%\(escaped)%")]
            negated = false
        case .notContains:
            let escaped = SQLFragment.escapeLikePattern(value.lowercased())
            matcher = "LOWER(a2.name) LIKE ? ESCAPE '\\'"
            args = [.text("%\(escaped)%")]
            negated = true
        case .equals:
            matcher = "LOWER(a2.name) = ?"
            args = [.text(value.lowercased())]
            negated = false
        case .notEquals:
            matcher = "LOWER(a2.name) = ?"
            args = [.text(value.lowercased())]
            negated = true
        case .startsWith:
            let escaped = SQLFragment.escapeLikePattern(value.lowercased())
            matcher = "LOWER(a2.name) LIKE ? ESCAPE '\\'"
            args = [.text("\(escaped)%")]
            negated = false
        case .matchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            matcher = "a2.name REGEXP ?"
            args = [.text("(?i)\\b\(escaped)\\b")]
            negated = false
        case .notMatchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            matcher = "a2.name REGEXP ?"
            args = [.text("(?i)\\b\(escaped)\\b")]
            negated = true
        case .matchesRegex:
            matcher = "a2.name REGEXP ?"
            args = [.text(value)]
            negated = false
        case .notMatchesRegex:
            matcher = "a2.name REGEXP ?"
            args = [.text(value)]
            negated = true
        case .ratingAtMost, .ratingAtLeast:
            return nil
        }
        let sub = """
            SELECT 1 FROM books_authors_link bal2
            JOIN authors a2 ON a2.id = bal2.author
            WHERE bal2.book = b.id AND \(matcher)
            """
        return SQLFragment(sql: negated ? "NOT EXISTS (\(sub))" : "EXISTS (\(sub))", args: args)
    }

    public static func seriesFragment(op: FilterOperator, value: String) -> SQLFragment? {
        let matcher: String
        let args: [SQLParameter]
        let negated: Bool
        switch op {
        case .contains:
            let escaped = SQLFragment.escapeLikePattern(value.lowercased())
            matcher = "LOWER(s2.name) LIKE ? ESCAPE '\\'"
            args = [.text("%\(escaped)%")]
            negated = false
        case .notContains:
            let escaped = SQLFragment.escapeLikePattern(value.lowercased())
            matcher = "LOWER(s2.name) LIKE ? ESCAPE '\\'"
            args = [.text("%\(escaped)%")]
            negated = true
        case .equals:
            matcher = "LOWER(s2.name) = ?"
            args = [.text(value.lowercased())]
            negated = false
        case .notEquals:
            matcher = "LOWER(s2.name) = ?"
            args = [.text(value.lowercased())]
            negated = true
        case .startsWith:
            let escaped = SQLFragment.escapeLikePattern(value.lowercased())
            matcher = "LOWER(s2.name) LIKE ? ESCAPE '\\'"
            args = [.text("\(escaped)%")]
            negated = false
        case .matchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            matcher = "s2.name REGEXP ?"
            args = [.text("(?i)\\b\(escaped)\\b")]
            negated = false
        case .notMatchesWord:
            let escaped = NSRegularExpression.escapedPattern(for: value)
            matcher = "s2.name REGEXP ?"
            args = [.text("(?i)\\b\(escaped)\\b")]
            negated = true
        case .matchesRegex:
            matcher = "s2.name REGEXP ?"
            args = [.text(value)]
            negated = false
        case .notMatchesRegex:
            matcher = "s2.name REGEXP ?"
            args = [.text(value)]
            negated = true
        case .ratingAtMost, .ratingAtLeast:
            return nil
        }
        let sub = """
            SELECT 1 FROM books_series_link bsl2
            JOIN series s2 ON s2.id = bsl2.series
            WHERE bsl2.book = b.id AND \(matcher)
            """
        return SQLFragment(sql: negated ? "NOT EXISTS (\(sub))" : "EXISTS (\(sub))", args: args)
    }

    public static func tagFragment(
        matcher: String,
        args: [SQLParameter],
        negated: Bool
    ) -> SQLFragment? {
        guard !matcher.isEmpty else { return nil }
        if negated {
            return SQLFragment(
                sql: "NOT EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND (\(matcher)))",
                args: args
            )
        }
        return SQLFragment(
            sql: "EXISTS (SELECT 1 FROM books_tags_link btl2 JOIN tags t2 ON t2.id = btl2.tag WHERE btl2.book = b.id AND (\(matcher)))",
            args: args
        )
    }
}
