// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import Foundation

/// Centralized preferences for desktop widgets, edited exclusively in `WidgetSettingsTab`.
enum WidgetPreferences {
    static var userDefaults: UserDefaults {
        AppEnvironment.isRunningTests
            ? (UserDefaults(suiteName: "com.ambrosia.test-widget-preferences") ?? .standard)
            : .standard
    }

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
    private static let manualRefreshNonceKey = "widget.manualRefreshNonce"

    static var manualRefreshNonce: Int {
        get { max(0, userDefaults.integer(forKey: manualRefreshNonceKey)) }
        set { userDefaults.set(max(0, newValue), forKey: manualRefreshNonceKey) }
    }

    @discardableResult
    static func bumpManualRefreshNonce() -> Int {
        let next = manualRefreshNonce &+ 1
        manualRefreshNonce = next > 0 ? next : 1
        return manualRefreshNonce
    }

    static var libraryScope: WidgetLibraryScope {
        get { WidgetLibraryScope(storageValue: userDefaults.string(forKey: libraryScopeKey)) }
        set { userDefaults.set(newValue.storageValue, forKey: libraryScopeKey) }
    }

    /// Filter expression controlling the Random Books / Discovery widget pool.
    /// Defaults to the Read Later collection when unset.
    static var bookFilter: FilterExpression {
        get {
            if let data = userDefaults.data(forKey: bookFilterKey),
               let decoded = try? JSONDecoder().decode(FilterExpression.self, from: data) {
                return decoded
            }
            return readLaterPreset()
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                userDefaults.set(data, forKey: bookFilterKey)
            }
        }
    }

    static var onThisDayOnly: Bool {
        get { userDefaults.bool(forKey: onThisDayOnlyKey) }
        set { userDefaults.set(newValue, forKey: onThisDayOnlyKey) }
    }

    static var quoteField: WidgetQuoteField {
        get {
            if let raw = userDefaults.string(forKey: quoteFieldKey),
               let field = WidgetQuoteField(rawValue: raw) {
                return field
            }
            return .highlights
        }
        set { userDefaults.set(newValue.rawValue, forKey: quoteFieldKey) }
    }

    /// Filter expression controlling which books are eligible for Summaries and Fulltext quotes.
    /// Defaults to an empty expression (entire eligible library) unless customized.
    static var quoteBookFilter: FilterExpression {
        get {
            if let data = userDefaults.data(forKey: quoteBookFilterKey),
               let decoded = try? JSONDecoder().decode(FilterExpression.self, from: data) {
                return decoded
            }
            return likedPreset()
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                userDefaults.set(data, forKey: quoteBookFilterKey)
            }
        }
    }

    static var tagMode: WidgetTagMode {
        get {
            if let raw = userDefaults.string(forKey: tagModeKey),
               let mode = WidgetTagMode(rawValue: raw) {
                return mode
            }
            return .any
        }
        set { userDefaults.set(newValue.rawValue, forKey: tagModeKey) }
    }

    static var tagMaxWorkCount: Int {
        get {
            let stored = userDefaults.integer(forKey: tagMaxWorkCountKey)
            return stored >= 2 ? min(9_999, stored) : 5
        }
        set {
            userDefaults.set(max(2, min(9_999, newValue)), forKey: tagMaxWorkCountKey)
        }
    }

    static var rotationCadence: WidgetRotationCadence {
        get {
            if let raw = userDefaults.string(forKey: rotationCadenceKey),
               let cadence = WidgetRotationCadence(rawValue: raw) {
                return cadence
            }
            return .daily
        }
        set { userDefaults.set(newValue.rawValue, forKey: rotationCadenceKey) }
    }

    static var sentencePaperStyle: WidgetSentencePaperStyle {
        get {
            if let raw = userDefaults.string(forKey: sentencePaperStyleKey),
               let style = WidgetSentencePaperStyle(rawValue: raw) {
                return style
            }
            return .widgetStyle
        }
        set { userDefaults.set(newValue.rawValue, forKey: sentencePaperStyleKey) }
    }

    static var sentenceFontStyle: WidgetSentenceFontStyle {
        get {
            if let raw = userDefaults.string(forKey: sentenceFontStyleKey),
               let style = WidgetSentenceFontStyle(rawValue: raw) {
                return style
            }
            return .sansSerif
        }
        set { userDefaults.set(newValue.rawValue, forKey: sentenceFontStyleKey) }
    }

    static var sentenceAlignment: WidgetSentenceAlignment {
        get {
            if let raw = userDefaults.string(forKey: sentenceAlignmentKey),
               let alignment = WidgetSentenceAlignment(rawValue: raw) {
                return alignment
            }
            return .leading
        }
        set { userDefaults.set(newValue.rawValue, forKey: sentenceAlignmentKey) }
    }

    static var sentenceTextSize: WidgetSentenceTextSize {
        get {
            if let raw = userDefaults.string(forKey: sentenceTextSizeKey),
               let size = WidgetSentenceTextSize(rawValue: raw) {
                return size
            }
            return .standard
        }
        set { userDefaults.set(newValue.rawValue, forKey: sentenceTextSizeKey) }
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

// MARK: - Widget Rating Ceiling & Style Preferences

enum WidgetRatingCeilingPreference {
    private static let defaultsKey = WidgetAppGroup.ratingCeilingKey

    static var userDefaults: UserDefaults {
        WidgetPreferences.userDefaults
    }

    static func current() -> WidgetRatingCeiling {
        if let raw = userDefaults.string(forKey: defaultsKey),
           let value = WidgetRatingCeiling(rawValue: raw) {
            return value
        }
        return .explicit
    }

    static func set(_ ceiling: WidgetRatingCeiling) {
        userDefaults.set(ceiling.rawValue, forKey: defaultsKey)
    }

    static func currentLevel() -> Int {
        current().level
    }
}

enum WidgetDefaultStylePreference {
    private static let defaultsKey = WidgetAppGroup.defaultStyleKey

    static var userDefaults: UserDefaults {
        WidgetPreferences.userDefaults
    }

    static func current() -> WidgetStyle {
        if let raw = userDefaults.string(forKey: defaultsKey),
           let value = WidgetStyle(rawValue: raw) {
            return value
        }
        return .modern
    }

    static func set(_ style: WidgetStyle) {
        userDefaults.set(style.rawValue, forKey: defaultsKey)
    }
}
