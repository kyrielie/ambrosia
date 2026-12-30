import Foundation

/// Strips HTML tags from a string without touching the main thread.
/// Used during import to pre-compute plain-text versions of HTML fields.
///
/// Strategy:
/// 1. Fast regex strip — handles the common case (AO3 paragraph HTML).
/// 2. Does NOT use NSAttributedString — that requires the main thread
///    and is too slow to call per-book during a background import.
enum HTMLStripper {

    /// Caches stripped output keyed by the raw HTML input. `CalibreBook` is a
    /// plain struct with no stored cache slot of its own (see its header
    /// comment — "no SwiftData, no faulting"), so `displayComment` and
    /// `isDescriptionAnthology` are computed properties that would otherwise
    /// redo this multi-regex strip on every access: once per row every time
    /// it scrolls back into view in a SwiftUI `List` (rows are destroyed and
    /// recreated, not just hidden), and once per book on every
    /// `LibraryVisibilityPolicy.filter(_ books:)` pass when the
    /// anthology-hiding toggle is on. NSCache is thread-safe and evicts under
    /// memory pressure, so this is safe to hit from both the main-actor UI
    /// path and CalibreLibrary's background query path.
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 250
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

    static func clearCache() {
        cache.removeAllObjects()
    }

    /// Returns plain text with HTML tags removed and entities decoded.
    static func strip(_ html: String) -> String {
        guard !html.isEmpty else { return "" }

        // Fast path for plain text without markup or HTML entities.
        if !html.contains("<") && !html.contains("&") {
            let collapsed = html.contains("\n\n\n")
                ? html.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
                : html
            return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let key = html as NSString
        if let cached = cache.object(forKey: key) {
            return cached as String
        }

        // Replace common block tags with newlines before stripping
        var result = html
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "</div>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "</li>", with: "\n", options: .caseInsensitive)

        // Strip all remaining tags
        result = result.replacingOccurrences(
            of: "<[^>]+>",
            with: "",
            options: .regularExpression
        )

        // Decode common HTML entities in a single pass
        result = decodeHTMLEntities(result)

        // Collapse runs of whitespace/newlines
        result = result
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        cache.setObject(result as NSString, forKey: key, cost: result.utf8.count)
        return result
    }

    private static let entityRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"&(#\d+|#[xX][0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]*);"#
    )

    private static let namedEntities: [String: String] = [
        "amp": "&",
        "lt": "<",
        "gt": ">",
        "quot": "\"",
        "apos": "'",
        "nbsp": " ",
        "mdash": "\u{2014}",
        "ndash": "\u{2013}",
        "hellip": "\u{2026}",
        "lsquo": "\u{2018}",
        "rsquo": "\u{2019}",
        "ldquo": "\u{201C}",
        "rdquo": "\u{201D}",
        "bull": "\u{2022}",
        "middot": "\u{00B7}",
        "times": "\u{00D7}",
        "copy": "\u{00A9}",
        "reg": "\u{00AE}",
        "trade": "\u{2122}",
        "ensp": "\u{2002}",
        "emsp": "\u{2003}",
        "thinsp": "\u{2009}"
    ]

    private static func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&"), let regex = entityRegex else { return text }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }

        var output = ""
        output.reserveCapacity(text.count)
        var cursor = 0

        for match in matches {
            let fullRange = match.range
            if fullRange.location > cursor {
                output += nsText.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
            }
            let token = nsText.substring(with: match.range(at: 1))
            if let decoded = decodeEntityToken(token) {
                output += decoded
            } else {
                output += nsText.substring(with: fullRange)
            }
            cursor = fullRange.location + fullRange.length
        }

        if cursor < nsText.length {
            output += nsText.substring(from: cursor)
        }
        return output
    }

    private static func decodeEntityToken(_ token: String) -> String? {
        if token.hasPrefix("#x") || token.hasPrefix("#X") {
            let hex = String(token.dropFirst(2))
            guard let codePoint = UInt32(hex, radix: 16), codePoint > 0 else { return nil }
            if codePoint == 0x200B { return "" }
            guard let scalar = UnicodeScalar(codePoint) else { return nil }
            return String(scalar)
        }
        if token.hasPrefix("#") {
            let dec = String(token.dropFirst(1))
            guard let codePoint = UInt32(dec, radix: 10), codePoint > 0 else { return nil }
            if codePoint == 8203 { return "" }
            guard let scalar = UnicodeScalar(codePoint) else { return nil }
            return String(scalar)
        }
        return namedEntities[token]
    }
}

/// Single source of truth for detecting Calibre EPUB-merge-plugin anthology comments.
/// Used by both `CalibreBook.isDescriptionAnthology` (already HTML-stripped, single book)
/// and `CalibreLibrary.anthologyBookIDs()` (raw HTML from a SQL prefilter, many books),
/// so the two checks can never drift apart again.
enum AnthologyDetector {

    /// True if `strippedComment` (already run through `HTMLStripper.strip`) is an
    /// anthology/merge comment written by Calibre's EPUB-merge plugin.
    /// Deliberately an exact prefix match (not a loose "contains 'anthology'" check)
    /// to avoid misfiring on real works whose own description happens to mention
    /// the word "anthology".
    static func isAnthology(strippedComment: String) -> Bool {
        guard !strippedComment.isEmpty else { return false }
        let trimmed = strippedComment.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: "Anthology containing:", options: [.caseInsensitive, .anchored]) != nil
    }

    /// Convenience for callers holding raw (unstripped) HTML comment text.
    static func isAnthology(rawComment: String) -> Bool {
        isAnthology(strippedComment: HTMLStripper.strip(rawComment))
    }
}
