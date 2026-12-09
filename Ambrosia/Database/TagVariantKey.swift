import Foundation

/// Pure Swift Level 1 deterministic tag variant normalizer.
///
/// Converts tag variants (different character order in relationships, parenthetical
/// fandom tags, reader aliases, accents, spacing, suffixes) into a canonical key.
/// Used when `matchVariants == true` on first-listed position and relationship count filters.
public enum TagVariantKey {

    private static let parentheticalRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "\\s*\\([^)]*\\)",
        options: []
    )

    private static let ynRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "(?i)(?<=^|[\\s/&,])y/n(?=[\\s/&,]|$)",
        options: []
    )

    private static let leadingImpliedRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "^implied\\s+",
        options: [.caseInsensitive]
    )

    private static let whitespaceRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "\\s+",
        options: []
    )

    private static func replacing(
        _ regex: NSRegularExpression?,
        in text: String,
        with template: String
    ) -> String {
        guard let regex else { return text }
        return regex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(location: 0, length: text.utf16.count),
            withTemplate: template
        )
    }

    /// Normalizes a tag to its Level 1 canonical variant key.
    public static func key(for tag: String) -> String {
        // Step 1: Fold case, diacritics, and width
        var text = tag.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)

        // Step 2: Remove straight and curly double quotes, collapse whitespace
        text = text.replacingOccurrences(of: "\"", with: "")
                   .replacingOccurrences(of: "“", with: "")
                   .replacingOccurrences(of: "”", with: "")
        text = replacing(whitespaceRegex, in: text, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty else { return "" }

        // Step 3: Strip trailing " - relationship"
        if text.hasSuffix(" - relationship") {
            text = String(text.dropLast(" - relationship".count)).trimmingCharacters(in: .whitespaces)
        }

        // Step 4: Strip trailing "| alias" segment ONLY when text after last '|' contains neither '/' nor '&'
        if let lastPipeIndex = text.lastIndex(of: "|") {
            let afterPipe = text[text.index(after: lastPipeIndex)...]
            if !afterPipe.contains("/") && !afterPipe.contains("&") {
                text = String(text[..<lastPipeIndex]).trimmingCharacters(in: .whitespaces)
            }
        }

        // Step 5: Replace glued token "y/n" with "reader"
        text = replacing(ynRegex, in: text, with: "reader")

        // Step 6: Determine delimiter class
        enum DelimiterClass {
            case slash
            case ampersand
            case none
        }

        let delimiterClass: DelimiterClass
        let delimiterString: String

        if text.contains("/") {
            delimiterClass = .slash
            delimiterString = "/"
        } else if text.contains("&") {
            delimiterClass = .ampersand
            delimiterString = "&"
        } else if text.contains(" x ") {
            delimiterClass = .slash
            delimiterString = " x "
        } else {
            delimiterClass = .none
            delimiterString = ""
        }

        // Step 7: Delimited tags
        if delimiterClass != .none {
            let rawSides = text.components(separatedBy: delimiterString)
            var normalizedSides: [String] = []

            for side in rawSides {
                var cleanSide = side.trimmingCharacters(in: .whitespaces)
                // Remove parenthetical groups
                cleanSide = replacing(parentheticalRegex, in: cleanSide, with: "")
                    .trimmingCharacters(in: .whitespaces)

                // Drop leading word "implied"
                cleanSide = replacing(leadingImpliedRegex, in: cleanSide, with: "")
                    .trimmingCharacters(in: .whitespaces)

                // Map reader aliases
                switch cleanSide {
                case "you", "your name", "female reader", "male reader", "fem!reader":
                    cleanSide = "reader"
                default:
                    break
                }

                if !cleanSide.isEmpty {
                    normalizedSides.append(cleanSide)
                }
            }

            normalizedSides.sort()
            let prefix = delimiterClass == .slash ? "/" : "&"
            let joinChar = delimiterClass == .slash ? "/" : "&"
            return "\(prefix)\(normalizedSides.joined(separator: joinChar))"
        }

        // Step 8: Single-sided tags
        var single = text
        single = replacing(parentheticalRegex, in: single, with: "")
            .trimmingCharacters(in: .whitespaces)

        return single
    }
}
