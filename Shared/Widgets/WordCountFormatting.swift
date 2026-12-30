import Foundation

/// Display formatting for word counts in library rows, the email sidebar,
/// full-text result cards, and desktop widgets.
public enum WordCountFormatting {

    /// "850 words", "12.3k words", "1.25M words".
    public static func label(_ count: Int) -> String {
        "\(compact(count)) words"
    }

    /// "850", "12.3k", "1.25M".
    public static func compact(_ count: Int) -> String {
        switch count {
        case ..<1_000:
            return "\(count)"
        case 1_000..<1_000_000:
            return String(format: "%.1fk", Double(count) / 1_000)
        default:
            return String(format: "%.2fM", Double(count) / 1_000_000)
        }
    }

    /// Tighter precision for compact chart bars, widgets, and summary pills: "850", "12k", "1.2M".
    public static func short(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.0fk", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    /// Tighter precision with unit suffix: "850 words", "12k words", "1.2M words".
    public static func shortLabel(_ count: Int) -> String {
        "\(short(count)) words"
    }

    /// "850 kudos", "1.2k kudos".
    public static func kudosLabel(_ count: Int) -> String {
        count >= 1_000 ? String(format: "%.1fk kudos", Double(count) / 1_000) : "\(count) kudos"
    }
}
