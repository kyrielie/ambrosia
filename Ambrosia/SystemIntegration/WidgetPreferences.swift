// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Centralized preferences for desktop widgets, edited exclusively in `WidgetSettingsTab`.
enum WidgetPreferences {
    private static let libraryScopeKey = "widget.libraryScope"
    private static let bookFilterKey = "widget.bookFilterJSON"
    private static let onThisDayOnlyKey = "widget.onThisDayOnly"
    private static let quoteFieldKey = "widget.quoteField"
    private static let quoteBookFilterKey = "widget.quoteBookFilterJSON"
    private static let tagModeKey = "widget.tagMode"
    private static let tagMaxWorkCountKey = "widget.tagMaxWorkCount"
    private static let rotationCadenceKey = "widget.rotationCadence"
    private static let sentencePaperStyleKey = "widget.sentencePaperStyle"
    private static let sentenceFontStyleKey = "widget.sentenceFontStyle"
    private static let sentenceAlignmentKey = "widget.sentenceAlignment"
    private static let sentenceTextSizeKey = "widget.sentenceTextSize"

    static var libraryScope: WidgetLibraryScope {
        get { WidgetLibraryScope(storageValue: UserDefaults.standard.string(forKey: libraryScopeKey)) }
        set { UserDefaults.standard.set(newValue.storageValue, forKey: libraryScopeKey) }
    }

    /// Filter expression controlling the Random Books / Discovery widget pool.
    /// Defaults to the Read Later collection when unset.
    static var bookFilter: FilterExpression {
        get {
            if let data = UserDefaults.standard.data(forKey: bookFilterKey),
               let decoded = try? JSONDecoder().decode(FilterExpression.self, from: data) {
                return decoded
            }
            return readLaterPreset()
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: bookFilterKey)
            }
        }
    }

    static var onThisDayOnly: Bool {
        get { UserDefaults.standard.bool(forKey: onThisDayOnlyKey) }
        set { UserDefaults.standard.set(newValue, forKey: onThisDayOnlyKey) }
    }

    static var quoteField: WidgetQuoteField {
        get {
            if let raw = UserDefaults.standard.string(forKey: quoteFieldKey),
               let field = WidgetQuoteField(rawValue: raw) {
                return field
            }
            return .highlights
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: quoteFieldKey) }
    }

    /// Filter expression controlling which books are eligible for Summaries and Fulltext quotes.
    /// Defaults to an empty expression (entire eligible library) unless customized.
    static var quoteBookFilter: FilterExpression {
        get {
            if let data = UserDefaults.standard.data(forKey: quoteBookFilterKey),
               let decoded = try? JSONDecoder().decode(FilterExpression.self, from: data) {
                return decoded
            }
            return likedPreset()
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: quoteBookFilterKey)
            }
        }
    }

    static var tagMode: WidgetTagMode {
        get {
            if let raw = UserDefaults.standard.string(forKey: tagModeKey),
               let mode = WidgetTagMode(rawValue: raw) {
                return mode
            }
            return .any
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: tagModeKey) }
    }

    static var tagMaxWorkCount: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: tagMaxWorkCountKey)
            return stored >= 2 ? min(9_999, stored) : 5
        }
        set {
            UserDefaults.standard.set(max(2, min(9_999, newValue)), forKey: tagMaxWorkCountKey)
        }
    }

    static var rotationCadence: WidgetRotationCadence {
        get {
            if let raw = UserDefaults.standard.string(forKey: rotationCadenceKey),
               let cadence = WidgetRotationCadence(rawValue: raw) {
                return cadence
            }
            return .daily
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: rotationCadenceKey) }
    }

    static var sentencePaperStyle: WidgetSentencePaperStyle {
        get {
            if let raw = UserDefaults.standard.string(forKey: sentencePaperStyleKey),
               let style = WidgetSentencePaperStyle(rawValue: raw) {
                return style
            }
            return .matchReader
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: sentencePaperStyleKey) }
    }

    static var sentenceFontStyle: WidgetSentenceFontStyle {
        get {
            if let raw = UserDefaults.standard.string(forKey: sentenceFontStyleKey),
               let style = WidgetSentenceFontStyle(rawValue: raw) {
                return style
            }
            return .matchReader
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: sentenceFontStyleKey) }
    }

    static var sentenceAlignment: WidgetSentenceAlignment {
        get {
            if let raw = UserDefaults.standard.string(forKey: sentenceAlignmentKey),
               let alignment = WidgetSentenceAlignment(rawValue: raw) {
                return alignment
            }
            return .matchReader
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: sentenceAlignmentKey) }
    }

    static var sentenceTextSize: WidgetSentenceTextSize {
        get {
            if let raw = UserDefaults.standard.string(forKey: sentenceTextSizeKey),
               let size = WidgetSentenceTextSize(rawValue: raw) {
                return size
            }
            return .standard
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: sentenceTextSizeKey) }
    }

    // MARK: - Presets

    static func readLaterPreset() -> FilterExpression {
        var expr = FilterExpression()
        expr.groups = [
            FilterGroup(
                rules: [FilterRule(field: .collection, op: .equals, value: "Read Later")],
                conjunction: .and
            )
        ]
        return expr
    }

    static func likedPreset() -> FilterExpression {
        var expr = FilterExpression()
        expr.groups = [
            FilterGroup(
                rules: [FilterRule(field: .collection, op: .equals, value: "Liked")],
                conjunction: .and
            )
        ]
        return expr
    }

    static func completeOnlyPreset() -> FilterExpression {
        var expr = FilterExpression()
        expr.groups = [
            FilterGroup(
                rules: [FilterRule(field: .status, op: .equals, value: "Complete")],
                conjunction: .and
            )
        ]
        return expr
    }

    static func entireLibraryPreset() -> FilterExpression {
        FilterExpression()
    }
}
