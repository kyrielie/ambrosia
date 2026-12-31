// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI

extension ReaderPreferences {
    // MARK: - Defaults

    enum Defaults {
        static let fontFamily                  = "\"Iowan Old Style\", Georgia, serif"
        static let fontSize                    = 18
        static let lineHeight                  = 1.7
        static let paragraphSpacing            = 0.8
        static let maxWidth                    = 680
        static let readerBackgroundColor       = "#FFFDF6"
        static let readerTextColor             = "#1A1A1A"
        static let paddingH                    = 24
        static let paddingV                    = 32
        static let allowReaderLinkClicks       = false
        static let removeParagraphIndents      = false
        static let collapseSpacerParagraphs    = false
        static let showStandardAO3Afterword    = false
        static let showChapterCommentLinks     = true
        static let colsPerScreen               = ColsPerScreen.one
        static let autoOpenFindBarForFullTextSearch = true
        static let enableFullTextSearch        = true
        static let enableSemanticSearch        = true
        static let defaultSearchSortToRelevance = true
        static let libraryColorMode            = LibraryColorMode.systemDefault
        static let libraryAppearanceMode       = LibraryAppearanceMode.system
        static let libraryLightBackgroundColor = "#FFFFFF"
        static let libraryDarkBackgroundColor  = "#1E1E1E"
        static let libraryLightTextColor       = "#1A1A1A"
        static let libraryDarkTextColor        = "#EBEBF0"
        static let showSkippedCollection       = false
        static let hideFanworksTagPill         = true
        static let correctCalibreAmpEntities   = true
        static let hideNonAO3PublisherBooks    = false
        static let hideAnthologyBooks          = true
        static let hideDuplicateBooks          = true
        static let hideBlockedBooks            = true
        static let keepInteractedWorksVisible  = true
        static let emailPillsShowCollections   = false
        // Default set of system collections excluded from RSS/JSON feed
        // publishing. Applied whenever no per-library exclusion value has
        // ever been stored (see reloadFeedPrefs/init) — these are reading-
        // state or app-generated groupings, not curated collections someone
        // would want broadcast on the local network by default.
        static let feedServerExcludedCollectionIDs: Set<String> = [
            SystemCollectionID.skipped,
            SystemCollectionID.finished,
            SystemCollectionID.inProgress,
            SystemCollectionID.hasAnnotations,
            SystemCollectionID.seriesOrMerged
        ]
        static let groupBySeries               = false
        static let showFilterRibbon            = true
        static let defaultReadingMode          = ReadingMode.scroll
        static let ao3WorkLayoutOrder          = AO3WorkLayoutOrder.ao3Web
        static let preferredReader             = PreferredReaderOption.inbuilt
        static let customReaderAppPath         = ""
        static let appearanceMode              = AppearanceMode.system
        static let selectedTheme               = ReaderTheme.parchment
        static let highlightPalette            = HighlightPalette.default
        static let textAlignment               = ThemeTextAlignment.book
        static let paragraphIndent: Double?    = nil

        static let keyBindings: [RebindableAction: KeyBinding] = [
            // Reader shortcuts
            .getInfo: KeyBinding(character: "i", modifiers: [.command]),
            .toggleReadingMode: KeyBinding(character: "m", modifiers: [.command, .shift]),
            .addAnnotation: KeyBinding(character: "d", modifiers: [.command]),
            .showAnnotationSidebar: KeyBinding(character: "b", modifiers: [.command]),
            .showTOCSidebar: KeyBinding(character: "t", modifiers: [.command]),
            .toggleFindBar: KeyBinding(character: "f", modifiers: [.command]),
            .findNext: KeyBinding(character: "g", modifiers: [.command]),
            .findPrevious: KeyBinding(character: "g", modifiers: [.command, .shift]),
            .likeCurrentWork: KeyBinding(character: "l", modifiers: [.command, .option]),
            .readLaterCurrentWork: KeyBinding(character: "r", modifiers: [.command, .option]),
            .readerNextPage: KeyBinding(character: "\u{f703}", modifiers: [.command]),
            .readerPreviousPage: KeyBinding(character: "\u{f702}", modifiers: [.command]),
            .nextChapter: KeyBinding(character: "]", modifiers: [.command]),
            .previousChapter: KeyBinding(character: "[", modifiers: [.command]),
            .beginningOfWork: KeyBinding(character: "[", modifiers: [.command, .option]),
            .endOfWork: KeyBinding(character: "]", modifiers: [.command, .option]),
            .increaseFontSize: KeyBinding(character: "=", modifiers: [.command]),
            .decreaseFontSize: KeyBinding(character: "-", modifiers: [.command]),
            .resetFontSize: KeyBinding(character: "0", modifiers: [.command]),

            // Library, File & Window shortcuts
            .libraryToggleLike: KeyBinding(character: "l", modifiers: [.command, .shift]),
            .libraryToggleReadLater: KeyBinding(character: "b", modifiers: [.command, .shift]),
            .libraryMarkAsRead: KeyBinding(character: "m", modifiers: [.command, .shift]),
            .librarySkip: KeyBinding(character: "k", modifiers: [.command, .shift]),
            .libraryAddToCollection: KeyBinding(character: "c", modifiers: [.command, .option]),
            .libraryShowSeriesWorks: KeyBinding(character: "s", modifiers: [.command, .shift]),
            .openCollections: KeyBinding(character: "c", modifiers: [.command, .shift]),
            .openActivity: KeyBinding(character: "y", modifiers: [.command]),
            .openAnnotationsBrowser: KeyBinding(character: "a", modifiers: [.command, .shift]),
            .openLibraryHealth: KeyBinding(character: "d", modifiers: [.command, .shift]),
            .searchLibraryBodyText: KeyBinding(character: "f", modifiers: [.command, .shift]),
            .openInExternalReader: KeyBinding(character: "o", modifiers: [.command, .shift]),
            .revealInFinder: KeyBinding(character: "r", modifiers: [.command, .option]),
            .showMainLibrary: KeyBinding(character: "0", modifiers: [.command, .option]),

            // View & Navigation shortcuts
            .viewListMode: KeyBinding(character: "1", modifiers: [.command]),
            .viewSplitMode: KeyBinding(character: "2", modifiers: [.command]),
            .toggleDarkLightMode: KeyBinding(character: "t", modifiers: [.command, .control]),
            .reloadLibrary: KeyBinding(character: "r", modifiers: [.command]),
            .clearAllFilters: KeyBinding(character: "\u{8}", modifiers: [.command, .option]),
            .toggleSidebar: KeyBinding(character: "s", modifiers: [.command, .option]),
            .toggleAO3Filter: KeyBinding(character: "f", modifiers: [.command, .option]),
            .toggleAdvancedFilterDrawer: KeyBinding(character: "d", modifiers: [.command, .option]),
            .showFilterRibbon: KeyBinding(character: "f", modifiers: [.command, .control]),
            .focusLibraryList: KeyBinding(character: "l", modifiers: [.command]),
            .libraryPreviousPage: KeyBinding(character: "\u{f702}", modifiers: [.command, .control]),
            .libraryNextPage: KeyBinding(character: "\u{f703}", modifiers: [.command, .control]),
            .groupBySeries: KeyBinding(character: "g", modifiers: [.command, .option])
        ]
    }

    enum Keys {
        static let fontFamily                  = "rp.fontFamily"
        static let fontSize                    = "rp.fontSize"
        static let lineHeight                  = "rp.lineHeight"
        static let paragraphSpacing            = "rp.paragraphSpacing"
        static let maxWidth                    = "rp.maxWidth"
        static let readerBackgroundColor       = "rp.readerBackgroundColor"
        static let readerTextColor             = "rp.readerTextColor"
        static let paddingH                    = "rp.paddingH"
        static let paddingV                    = "rp.paddingV"
        static let allowReaderLinkClicks       = "rp.allowReaderLinkClicks"
        static let removeParagraphIndents      = "rp.removeParagraphIndents"
        static let collapseSpacerParagraphs    = "rp.collapseSpacerParagraphs"
        static let showStandardAO3Afterword    = "rp.showStandardAO3Afterword"
        static let showChapterCommentLinks     = "rp.showChapterCommentLinks"
        static let colsPerScreen               = "rp.colsPerScreen"
        static let autoOpenFindBarForFullTextSearch = "rp.autoOpenFindBarForFullTextSearch"
        static let enableFullTextSearch        = "rp.enableFullTextSearch"
        static let enableSemanticSearch        = "rp.enableSemanticSearch"
        static let defaultSearchSortToRelevance = "rp.defaultSearchSortToRelevance"
        static let libraryColorMode            = "rp.libraryColorMode"
        static let libraryAppearanceMode       = "rp.libraryAppearanceMode"
        static let libraryLightBG              = "rp.libraryLightBG"
        static let libraryDarkBG               = "rp.libraryDarkBG"
        static let libraryLightText            = "rp.libraryLightText"
        static let libraryDarkText             = "rp.libraryDarkText"
        static let showSkippedCollection       = "rp.showSkippedCollection"
        static let hideFanworksTagPill         = "rp.hideFanworksTagPill"
        static let correctCalibreAmpEntities   = "rp.correctCalibreAmpEntities"
        static let hideNonAO3PublisherBooks    = "rp.hideNonAO3PublisherBooks"
        static let hideAnthologyBooks          = "rp.hideAnthologyBooks"
        static let hideDuplicateBooks          = "rp.hideDuplicateBooks"
        static let hideBlockedBooks            = "rp.hideBlacklistedBooks"
        static let keepInteractedWorksVisible  = "rp.keepInteractedWorksVisible"
        static let emailPillsShowCollections   = "rp.emailPillsShowCollections"
        static let feedServerEnableDailyStory  = "rp.feedServerEnableDailyStory"
        static let feedServerExcludedCollectionIDs = "rp.feedServerExcludedCollectionIDs"
        static let feedServerAutoRestart       = "rp.feedServerAutoRestart"
        // Deliberately the same literal key `LibraryToolbarState` already uses —
        // not a new namespaced key. See the `groupBySeries` property comment.
        static let groupBySeries               = "groupBySeries"
        static let showFilterRibbon            = "rp.showFilterRibbon"
        static let defaultReadingMode          = "rp.defaultReadingMode"
        static let ao3WorkLayoutOrder          = "rp.ao3WorkLayoutOrder"
        static let preferredReader             = "rp.preferredReader"
        static let customReaderAppPath         = "rp.customReaderAppPath"
        static let appearanceMode              = "rp.appearanceMode"
        static let selectedTheme               = "rp.selectedTheme"
        static let highlightPalette            = "rp.highlightPalette"
        static let textAlignment               = "rp.textAlignment"
        static let paragraphIndent             = "rp.paragraphIndent"
        static let keyBindings                 = "rp.keyBindings"
        static let savedThemes                 = "rp.savedThemes"
    }

    // MARK: - Font presets

    struct FontPreset: Identifiable {
        let id: String
        let label: String
        let cssStack: String
    }

    static let fontPresets: [FontPreset] = [
        FontPreset(id: "iowan", label: "Iowan Old Style", cssStack: "\"Iowan Old Style\", Georgia, serif"),
        FontPreset(id: "newyork", label: "New York", cssStack: "\"New York\", Georgia, serif"),
        FontPreset(id: "georgia", label: "Georgia", cssStack: "Georgia, serif"),
        FontPreset(id: "palatino", label: "Palatino", cssStack: "Palatino, \"Palatino Linotype\", serif"),
        FontPreset(id: "times", label: "Times New Roman", cssStack: "\"Times New Roman\", Times, serif"),
        FontPreset(id: "charter", label: "Charter", cssStack: "Charter, Georgia, serif"),
        FontPreset(id: "system", label: "System (SF Pro)", cssStack: "-apple-system, sans-serif"),
        FontPreset(id: "avenir", label: "Avenir Next", cssStack: "\"Avenir Next\", Avenir, sans-serif"),
        FontPreset(id: "seravek", label: "Seravek", cssStack: "Seravek, \"Gill Sans\", sans-serif"),
        FontPreset(id: "courier", label: "Courier New", cssStack: "\"Courier New\", Courier, monospace")
    ]

    /// Returns the display label for the currently selected font family.
    var displayFontFamily: String {
        if let match = Self.fontPresets.first(where: { $0.cssStack == fontFamily }) {
            return match.label
        }
        return fontFamily
            .components(separatedBy: ",").first?
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            ?? fontFamily
    }

    // MARK: - Reset

    /// Mirrors CotEditor's `isRestorable` pattern (Finding 8): true only when at
    /// least one reader setting differs from its default, so the reset button
    /// is inert rather than an always-live destructive action.
    var isReaderCustomized: Bool {
        fontFamily != Defaults.fontFamily
            || fontSize != Defaults.fontSize
            || lineHeight != Defaults.lineHeight
            || paragraphSpacing != Defaults.paragraphSpacing
            || maxWidth != Defaults.maxWidth
            || readerBackgroundColor != Defaults.readerBackgroundColor
            || readerTextColor != Defaults.readerTextColor
            || paddingH != Defaults.paddingH
            || paddingV != Defaults.paddingV
            || allowReaderLinkClicks != Defaults.allowReaderLinkClicks
            || removeParagraphIndents != Defaults.removeParagraphIndents
            || collapseSpacerParagraphs != Defaults.collapseSpacerParagraphs
            || showStandardAO3Afterword != Defaults.showStandardAO3Afterword
            || showChapterCommentLinks != Defaults.showChapterCommentLinks
            || colsPerScreen != Defaults.colsPerScreen
            || autoOpenFindBarForFullTextSearch != Defaults.autoOpenFindBarForFullTextSearch
            || defaultReadingMode != Defaults.defaultReadingMode
            || ao3WorkLayoutOrder != Defaults.ao3WorkLayoutOrder
            || preferredReader != Defaults.preferredReader
            || customReaderAppPath != Defaults.customReaderAppPath
            || appearanceMode != Defaults.appearanceMode
            || selectedTheme != Defaults.selectedTheme
            || textAlignment != Defaults.textAlignment
            || paragraphIndent != Defaults.paragraphIndent
            || highlightPalette != Defaults.highlightPalette
            || keyBindings != Defaults.keyBindings
    }

    var isLibraryCustomized: Bool {
        libraryColorMode != Defaults.libraryColorMode
            || libraryAppearanceMode != Defaults.libraryAppearanceMode
            || libraryLightBackgroundColor != Defaults.libraryLightBackgroundColor
            || libraryDarkBackgroundColor != Defaults.libraryDarkBackgroundColor
            || libraryLightTextColor != Defaults.libraryLightTextColor
            || libraryDarkTextColor != Defaults.libraryDarkTextColor
            || showSkippedCollection != Defaults.showSkippedCollection
            || hideFanworksTagPill != Defaults.hideFanworksTagPill
            || hideNonAO3PublisherBooks != Defaults.hideNonAO3PublisherBooks
            || hideAnthologyBooks != Defaults.hideAnthologyBooks
            || hideDuplicateBooks != Defaults.hideDuplicateBooks
            || hideBlockedBooks != Defaults.hideBlockedBooks
            || keepInteractedWorksVisible != Defaults.keepInteractedWorksVisible
            || emailPillsShowCollections != Defaults.emailPillsShowCollections
            || groupBySeries != Defaults.groupBySeries
            || showFilterRibbon != Defaults.showFilterRibbon
            || enableFullTextSearch != Defaults.enableFullTextSearch
            || enableSemanticSearch != Defaults.enableSemanticSearch
            || correctCalibreAmpEntities != Defaults.correctCalibreAmpEntities
            || defaultSearchSortToRelevance != Defaults.defaultSearchSortToRelevance
    }

    func resetReaderToDefaults() {
        suppressCosmeticBroadcast = true
        defer {
            suppressCosmeticBroadcast = false
            preferenceChangeKind.send(.structural)
        }
        fontFamily            = Defaults.fontFamily
        fontSize              = Defaults.fontSize
        lineHeight            = Defaults.lineHeight
        paragraphSpacing      = Defaults.paragraphSpacing
        maxWidth              = Defaults.maxWidth
        readerBackgroundColor = Defaults.readerBackgroundColor
        readerTextColor       = Defaults.readerTextColor
        paddingH              = Defaults.paddingH
        paddingV              = Defaults.paddingV
        allowReaderLinkClicks = Defaults.allowReaderLinkClicks
        removeParagraphIndents = Defaults.removeParagraphIndents
        collapseSpacerParagraphs = Defaults.collapseSpacerParagraphs
        showStandardAO3Afterword = Defaults.showStandardAO3Afterword
        showChapterCommentLinks = Defaults.showChapterCommentLinks
        colsPerScreen          = Defaults.colsPerScreen
        autoOpenFindBarForFullTextSearch = Defaults.autoOpenFindBarForFullTextSearch
        defaultReadingMode    = Defaults.defaultReadingMode
        ao3WorkLayoutOrder    = Defaults.ao3WorkLayoutOrder
        preferredReader       = Defaults.preferredReader
        customReaderAppPath   = Defaults.customReaderAppPath
        appearanceMode        = Defaults.appearanceMode
        selectedTheme         = Defaults.selectedTheme
        textAlignment         = Defaults.textAlignment
        paragraphIndent       = Defaults.paragraphIndent
        highlightPalette      = Defaults.highlightPalette
        keyBindings           = Defaults.keyBindings
    }

    /// Resets only `keyBindings`, independent of the rest of the Reader tab's
    /// "Restore Defaults" (which would also reset fonts, colors, etc.) — the
    /// Shortcuts tab has its own scoped restore button.
    func resetReaderShortcutsToDefaults() {
        keyBindings = Defaults.keyBindings
    }

    /// Exposed so `ShortcutsTab` can disable its own restore button without
    /// reaching into the private `Defaults` enum.
    static var defaultKeyBindingsForReset: [RebindableAction: KeyBinding] {
        Defaults.keyBindings
    }

    public static var defaultFontSize: Int { Defaults.fontSize }
    public static var defaultLineHeight: Double { Defaults.lineHeight }
    public static var defaultParagraphSpacing: Double { Defaults.paragraphSpacing }
    public static var defaultParagraphIndent: Double { 1.5 }
    public static var defaultMaxWidth: Int { Defaults.maxWidth }
    public static var defaultPaddingH: Int { Defaults.paddingH }
    public static var defaultPaddingV: Int { Defaults.paddingV }

    func resetLibraryToDefaults() {
        libraryColorMode            = Defaults.libraryColorMode
        libraryAppearanceMode       = Defaults.libraryAppearanceMode
        libraryLightBackgroundColor = Defaults.libraryLightBackgroundColor
        libraryDarkBackgroundColor  = Defaults.libraryDarkBackgroundColor
        libraryLightTextColor       = Defaults.libraryLightTextColor
        libraryDarkTextColor        = Defaults.libraryDarkTextColor
        showSkippedCollection       = Defaults.showSkippedCollection
        hideFanworksTagPill         = Defaults.hideFanworksTagPill
        hideNonAO3PublisherBooks    = Defaults.hideNonAO3PublisherBooks
        hideAnthologyBooks          = Defaults.hideAnthologyBooks
        hideDuplicateBooks          = Defaults.hideDuplicateBooks
        hideBlockedBooks            = Defaults.hideBlockedBooks
        keepInteractedWorksVisible  = Defaults.keepInteractedWorksVisible
        emailPillsShowCollections   = Defaults.emailPillsShowCollections
        groupBySeries               = Defaults.groupBySeries
        showFilterRibbon            = Defaults.showFilterRibbon
        enableFullTextSearch        = Defaults.enableFullTextSearch
        enableSemanticSearch        = Defaults.enableSemanticSearch
        correctCalibreAmpEntities   = Defaults.correctCalibreAmpEntities
        defaultSearchSortToRelevance = Defaults.defaultSearchSortToRelevance
    }
}
