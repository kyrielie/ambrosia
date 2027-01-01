// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension String {
    /// Returns the string trimmed of leading/trailing whitespace and newlines,
    /// or `nil` if the trimmed result is empty.
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private nonisolated(unsafe) static let regexCache: NSCache<NSString, NSRegularExpression> = {
        let cache = NSCache<NSString, NSRegularExpression>()
        cache.countLimit = 128
        return cache
    }()

    /// Clears compiled regex entries under memory pressure or background idle.
    static func clearRegexCache() {
        regexCache.removeAllObjects()
    }

    /// Returns the first capture group (group 1) matching `pattern` in `string`,
    /// or `nil` when the pattern is invalid or does not match.
    static func firstRegexCapture(in string: String, pattern: String) -> String? {
        let key = pattern as NSString
        let regex: NSRegularExpression
        if let cached = regexCache.object(forKey: key) {
            regex = cached
        } else if let compiled = try? NSRegularExpression(pattern: pattern) {
            regexCache.setObject(compiled, forKey: key)
            regex = compiled
        } else {
            return nil
        }
        guard let match = regex.firstMatch(
                  in: string,
                  range: NSRange(string.startIndex..., in: string)
              ),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: string) else {
            return nil
        }
        return String(string[range])
    }
}
