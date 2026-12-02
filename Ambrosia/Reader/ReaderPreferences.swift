import Foundation
import AppKit
import Combine
import Observation
import SwiftUI

// MARK: - LibraryColorMode

/// Controls how the library background and text colours are determined.
enum LibraryColorMode: String, CaseIterable, Identifiable {
    case systemDefault  // NSColor.windowBackgroundColor (default)
    case accentColor    // subtle system accent colour tint
    case custom          // user picks separate light/dark colour pairs

    var id: String { rawValue }
    var label: String {
        switch self {
        case .systemDefault: return "System Default"
        case .accentColor:   return "Use Accent Color"
        case .custom:        return "Custom"
        }
    }
}

// MARK: - LibraryAppearanceMode

/// Whether the library follows the system appearance or is locked to light/dark.
enum LibraryAppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "Follow System"
        case .light:  return "Always Light"
        case .dark:   return "Always Dark"
        }
    }
}

// MARK: - PreferredReaderOption

/// The reader application used to open EPUB books.
enum PreferredReaderOption: String, CaseIterable, Identifiable {
    case inbuilt
    case systemDefault
    case customApp

    var id: String { rawValue }
    var label: String {
        switch self {
        case .inbuilt:       return "Inbuilt Ambrosia Reader"
        case .systemDefault: return "System Default Application"
        case .customApp:     return "Custom Application…"
        }
    }
}

// MARK: - AO3WorkLayoutOrder

/// The order in which AO3 metadata (tags/preface), title, author, and summary/notes are presented.
enum AO3WorkLayoutOrder: String, CaseIterable, Identifiable {
    case ao3Web
    case titleFirst
    case ao3EPUB

    var id: String { rawValue }
    var label: String {
        switch self {
        case .ao3Web: return "Tags Before Title (AO3 Web Order)"
        case .titleFirst: return "Title First (Title, Tags, Summary)"
        case .ao3EPUB: return "AO3 EPUB Order (Title, Link, Tags, Title)"
        }
    }
}

// MARK: - ThemeTextAlignment

public enum ThemeTextAlignment: String, Codable, CaseIterable, Identifiable {
    case book
    case left
    case justify

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .book: return "Book Default"
        case .left: return "Left"
        case .justify: return "Justified"
        }
    }
    public var cssValue: String {
        switch self {
        case .book: return "inherit"
        case .left: return "left"
        case .justify: return "justify"
        }
    }
}

// MARK: - ParagraphIndentMode

public enum ParagraphIndentMode: String, Codable, CaseIterable, Identifiable {
    case bookDefault = "default"
    case none = "none"
    case indented = "indented"

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .bookDefault: return "Book Default"
        case .none: return "None (0em)"
        case .indented: return "Indented"
        }
    }
}

// MARK: - LibraryColorScheme

/// The colour pair applied to the library background and text.
struct LibraryColorScheme: Equatable {
    var backgroundColor: String   // "#RRGGBB"
    var textColor: String
}

// MARK: - PreferenceChangeKind

/// Distinguishes preference changes that can be applied to an already-loaded
/// reader document by mutating CSS variables in place (`.cosmetic`) from ones
/// that require a full `reloadHTML()`/`loadSpineItem(...)` (`.structural`).
/// `keyBindings` and `contextMenu` are read by neither `css(paginated:)` nor
/// any reload path, so they intentionally send neither case.
enum PreferenceChangeKind: Equatable {
    case cosmetic
    case structural
}

// MARK: - ReaderPreferences

/// User-configurable reading and library preferences, all UserDefaults-backed.
@Observable
final class ReaderPreferences: ObservableObject {

    static let shared = ReaderPreferences()

    public let userDefaults: UserDefaults

    /// Fired once per cosmetic or structural preference change.
    /// `ReaderViewController.subscribeToPreferences()` sinks on
    /// this so cosmetic changes can take the live CSS-variable path
    /// instead of a full reload.
    let preferenceChangeKind = PassthroughSubject<PreferenceChangeKind, Never>()
    let readingModeDidChange = PassthroughSubject<ReadingMode, Never>()

    // MARK: - Reader appearance

    var fontFamily: String {
        didSet {
            userDefaults.set(fontFamily, forKey: Keys.fontFamily)
            preferenceChangeKind.send(.cosmetic)
        }
    }
    var fontSize: Int {
        didSet {
            userDefaults.set(fontSize, forKey: Keys.fontSize)
            preferenceChangeKind.send(.cosmetic)
        }
    }
    var lineHeight: Double {
        didSet {
            userDefaults.set(lineHeight, forKey: Keys.lineHeight)
            preferenceChangeKind.send(.cosmetic)
        }
    }
    var paragraphSpacing: Double {
        didSet {
            userDefaults.set(paragraphSpacing, forKey: Keys.paragraphSpacing)
            preferenceChangeKind.send(.cosmetic)
        }
    }
    var maxWidth: Int {
        didSet {
            userDefaults.set(maxWidth, forKey: Keys.maxWidth)
            preferenceChangeKind.send(.cosmetic)
        }
    }
    private var suppressCosmeticBroadcast = false
    var readerBackgroundColor: String {
        didSet {
            userDefaults.set(readerBackgroundColor, forKey: Keys.readerBackgroundColor)
            if !suppressCosmeticBroadcast { preferenceChangeKind.send(.cosmetic) }
        }
    }
    var readerTextColor: String {
        didSet {
            userDefaults.set(readerTextColor, forKey: Keys.readerTextColor)
            if !suppressCosmeticBroadcast { preferenceChangeKind.send(.cosmetic) }
        }
    }
    var paddingH: Int {
        didSet {
            userDefaults.set(paddingH, forKey: Keys.paddingH)
            preferenceChangeKind.send(.cosmetic)
        }
    }
    var paddingV: Int {
        didSet {
            userDefaults.set(paddingV, forKey: Keys.paddingV)
            preferenceChangeKind.send(.cosmetic)
        }
    }
    var allowReaderLinkClicks: Bool {
        didSet {
            userDefaults.set(allowReaderLinkClicks, forKey: Keys.allowReaderLinkClicks)
            preferenceChangeKind.send(.cosmetic)
        }
    }
    var appearanceMode: AppearanceMode {
        didSet {
            userDefaults.set(appearanceMode.rawValue, forKey: Keys.appearanceMode)
            updateEffectiveColors()
        }
    }
    var selectedTheme: ReaderTheme {
        didSet {
            userDefaults.set(selectedTheme.rawValue, forKey: Keys.selectedTheme)
            updateEffectiveColors()
        }
    }
    var highlightPalette: HighlightPalette {
        didSet {
            userDefaults.set(highlightPalette.rawValue, forKey: Keys.highlightPalette)
            preferenceChangeKind.send(.cosmetic)
        }
    }
    var textAlignment: ThemeTextAlignment {
        didSet {
            userDefaults.set(textAlignment.rawValue, forKey: Keys.textAlignment)
            preferenceChangeKind.send(.cosmetic)
        }
    }
    var paragraphIndent: Double? {
        didSet {
            if let paragraphIndent {
                userDefaults.set(paragraphIndent, forKey: Keys.paragraphIndent)
            } else {
                userDefaults.removeObject(forKey: Keys.paragraphIndent)
            }
            preferenceChangeKind.send(.cosmetic)
        }
    }
    var paragraphIndentMode: ParagraphIndentMode {
        get {
            guard let indent = paragraphIndent else { return .bookDefault }
            return indent == 0.0 ? .none : .indented
        }
        set {
            switch newValue {
            case .bookDefault:
                paragraphIndent = nil
            case .none:
                paragraphIndent = 0.0
            case .indented:
                if let current = paragraphIndent, current > 0.0 {
                    paragraphIndent = current
                } else {
                    paragraphIndent = 1.5
                }
            }
        }
    }
    public var effectiveIsDark: Bool {
        switch appearanceMode {
        case .system:
            return NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        case .light:
            return false
        case .dark:
            return true
        }
    }
    public func updateEffectiveColors() {
        let isDark = effectiveIsDark
        let set = selectedTheme.colorSet(for: isDark)
        suppressCosmeticBroadcast = true
        readerBackgroundColor = set.background
        readerTextColor = set.text
        suppressCosmeticBroadcast = false
        preferenceChangeKind.send(.cosmetic)
    }
    /// Trims leading whitespace used as fake indents (space, tab, NBSP, en/em
    /// and ideographic space). Structural, not cosmetic: it is applied by
    /// `EPUBParser.stripLeadingIndentWhitespaceDOM` when the HTML is built, so
    /// toggling needs a full reloadHTML(). It deletes text, so character
    /// offsets differ between on and off.
    var removeParagraphIndents: Bool {
        didSet {
            userDefaults.set(removeParagraphIndents, forKey: Keys.removeParagraphIndents)
            preferenceChangeKind.send(.structural)
        }
    }
    /// Collapses blank spacer paragraphs (a `<p>` holding only whitespace,
    /// `&nbsp;` or `<br>`) to zero height. Structural, like
    /// `removeParagraphIndents`: it changes the built HTML (an
    /// `ambrosia-spacer` class on those `<p>` elements, see
    /// `EPUBParser.markSpacerParagraphsDOM`). No text is removed, so
    /// character offsets are identical with the toggle on or off.
    var collapseSpacerParagraphs: Bool {
        didSet {
            userDefaults.set(collapseSpacerParagraphs, forKey: Keys.collapseSpacerParagraphs)
            preferenceChangeKind.send(.structural)
        }
    }
    /// Hides only AO3's stock invitation-to-comment Afterword page. Custom
    /// Afterwords and chapter end notes remain visible. Structural because it
    /// changes the generated reader HTML.
    var showStandardAO3Afterword: Bool {
        didSet {
            userDefaults.set(showStandardAO3Afterword, forKey: Keys.showStandardAO3Afterword)
            preferenceChangeKind.send(.structural)
        }
    }
    var colsPerScreen: ColsPerScreen {
        didSet {
            userDefaults.set(colsPerScreen.rawValue, forKey: Keys.colsPerScreen)
            preferenceChangeKind.send(.structural)
        }
    }
    var ao3WorkLayoutOrder: AO3WorkLayoutOrder {
        didSet {
            userDefaults.set(ao3WorkLayoutOrder.rawValue, forKey: Keys.ao3WorkLayoutOrder)
            preferenceChangeKind.send(.structural)
        }
    }
    /// When true (default), opening a book from a `fulltext:` search — or
    /// changing the search text while a book from that search is open —
    /// automatically shows the reader's Find bar and populates it with the
    /// search phrase (see `EmailLibraryViewController.applyFullTextPhraseToLocalFind`).
    /// Some readers find this intrusive (e.g. short/common phrases producing
    /// a wall of highlights, or wanting to read without the find bar taking
    /// up screen space), so it's user-toggleable rather than always-on.
    var autoOpenFindBarForFullTextSearch: Bool {
        didSet {
            userDefaults.set(autoOpenFindBarForFullTextSearch, forKey: Keys.autoOpenFindBarForFullTextSearch)
        }
    }

    // MARK: - Search engines & feature toggles

    var enableFullTextSearch: Bool {
        didSet {
            userDefaults.set(enableFullTextSearch, forKey: Keys.enableFullTextSearch)
        }
    }
    var enableSemanticSearch: Bool {
        didSet {
            userDefaults.set(enableSemanticSearch, forKey: Keys.enableSemanticSearch)
        }
    }

    // MARK: - Search sorting

    var defaultSearchSortToRelevance: Bool {
        didSet {
            userDefaults.set(defaultSearchSortToRelevance, forKey: Keys.defaultSearchSortToRelevance)
        }
    }

    // MARK: - EPUB Export

    var enableAdvancedEPUBExport: Bool {
        didSet {
            userDefaults.set(enableAdvancedEPUBExport, forKey: Keys.enableAdvancedEPUBExport)
        }
    }

    // MARK: - Reader application choice

    var preferredReader: PreferredReaderOption {
        didSet {
            userDefaults.set(preferredReader.rawValue, forKey: Keys.preferredReader)
        }
    }
    var customReaderAppPath: String {
        didSet {
            userDefaults.set(customReaderAppPath, forKey: Keys.customReaderAppPath)
        }
    }
    var customReaderAppName: String {
        guard !customReaderAppPath.isEmpty else { return "" }
        let url = URL(fileURLWithPath: customReaderAppPath)
        let name = url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? url.lastPathComponent : name
    }

    // MARK: - Library appearance — colour mode

    var libraryColorMode: LibraryColorMode {
        didSet { userDefaults.set(libraryColorMode.rawValue, forKey: Keys.libraryColorMode) }
    }

    var libraryAppearanceMode: LibraryAppearanceMode {
        didSet { userDefaults.set(libraryAppearanceMode.rawValue, forKey: Keys.libraryAppearanceMode) }
    }

    // Custom light/dark colour pairs (used when libraryColorMode == .custom)
    var libraryLightBackgroundColor: String {
        didSet { userDefaults.set(libraryLightBackgroundColor, forKey: Keys.libraryLightBG) }
    }
    var libraryDarkBackgroundColor: String {
        didSet { userDefaults.set(libraryDarkBackgroundColor, forKey: Keys.libraryDarkBG) }
    }
    var libraryLightTextColor: String {
        didSet { userDefaults.set(libraryLightTextColor, forKey: Keys.libraryLightText) }
    }
    var libraryDarkTextColor: String {
        didSet { userDefaults.set(libraryDarkTextColor, forKey: Keys.libraryDarkText) }
    }
    var showSkippedCollection: Bool {
        didSet { userDefaults.set(showSkippedCollection, forKey: Keys.showSkippedCollection) }
    }
    var hideFanworksTagPill: Bool {
        didSet { userDefaults.set(hideFanworksTagPill, forKey: Keys.hideFanworksTagPill) }
    }
    var correctCalibreAmpEntities: Bool {
        didSet { userDefaults.set(correctCalibreAmpEntities, forKey: Keys.correctCalibreAmpEntities) }
    }
    var hideNonAO3PublisherBooks: Bool {
        didSet { userDefaults.set(hideNonAO3PublisherBooks, forKey: Keys.hideNonAO3PublisherBooks) }
    }
    /// Hides books whose Calibre description was written by the EPUB-merge plugin
    /// (see `CalibreBook.isDescriptionAnthology`) — i.e. merged/anthology files —
    /// from the library list entirely, separate from the existing series-grouping
    /// exclusion (which only keeps them out of grouped series rows, not out of the
    /// library altogether).
    var hideAnthologyBooks: Bool {
        didSet { userDefaults.set(hideAnthologyBooks, forKey: Keys.hideAnthologyBooks) }
    }
    /// Hides the non-winning copy of a Calibre duplicate — two rows for the
    /// same AO3 work (same `ao3_work_id`, different `calibre_id`), which
    /// happens when a work gets re-downloaded/re-imported. The more recently
    /// updated copy is kept (falling back to published date, then an
    /// arbitrary but stable tiebreak); the rest are hidden from the library
    /// list, search, series grouping, and feeds. See `DuplicateBookDetector`.
    /// Never silent by default — surfaced as its own toggle next to
    /// `hideNonAO3PublisherBooks` so the user knows books are being hidden.
    var hideDuplicateBooks: Bool {
        didSet { userDefaults.set(hideDuplicateBooks, forKey: Keys.hideDuplicateBooks) }
    }
    var emailPillsShowCollections: Bool {
        didSet { userDefaults.set(emailPillsShowCollections, forKey: Keys.emailPillsShowCollections) }
    }

    // MARK: - Feed server
    //
    // feedServerEnableDailyStory / feedServerExcludedCollectionIDs are
    // per-library settings. They're namespaced by `activeFeedNamespace`
    // (the target library's `libraryHash`) so that excluding "Skipped" in
    // one library doesn't silently exclude it in every other library, and
    // switching libraries doesn't drag along the wrong collection-ID set.
    // Call `reloadFeedPrefs(forLibraryHash:)` whenever the active library
    // changes (LibrarySession.open()/close() do this).

    private var activeFeedNamespace: String = ""

    private func feedKey(_ base: String) -> String {
        activeFeedNamespace.isEmpty ? base : "\(base).\(activeFeedNamespace)"
    }

    /// Whether the random daily-story feed (/feed/random-daily.xml) is enabled
    /// for the currently active library. Off by default.
    var feedServerEnableDailyStory: Bool {
        didSet { userDefaults.set(feedServerEnableDailyStory, forKey: feedKey(Keys.feedServerEnableDailyStory)) }
    }

    /// Collection IDs excluded from the RSS feed server, for the currently
    /// active library. Stored as a comma-delimited string to match the
    /// pattern used by other multi-value prefs.
    var feedServerExcludedCollectionIDs: Set<String> {
        didSet {
            userDefaults.set(
                feedServerExcludedCollectionIDs.sorted().joined(separator: ","),
                forKey: feedKey(Keys.feedServerExcludedCollectionIDs)
            )
        }
    }

    /// If true, reopening a library whose feed server was running when the
    /// app last quit will automatically restart it (see
    /// `LibrarySession.open()`). Off by default — restarting a server that
    /// broadcasts on the LAN without the user re-confirming each launch
    /// would be a quiet posture change.
    var feedServerAutoRestart: Bool {
        didSet { userDefaults.set(feedServerAutoRestart, forKey: Keys.feedServerAutoRestart) }
    }

    /// Re-point the per-library feed prefs at a new library and reload their
    /// values from UserDefaults under that library's namespace. Pass nil
    /// when no library is open (falls back to the global/legacy key).
    func reloadFeedPrefs(forLibraryHash hash: String?) {
        activeFeedNamespace = hash ?? ""
        let ud = userDefaults
        feedServerEnableDailyStory = ud.object(forKey: feedKey(Keys.feedServerEnableDailyStory)) != nil
            ? ud.bool(forKey: feedKey(Keys.feedServerEnableDailyStory))
            : false
        if let storedExcluded = ud.string(forKey: feedKey(Keys.feedServerExcludedCollectionIDs)) {
            feedServerExcludedCollectionIDs = storedExcluded.isEmpty
                ? []
                : Set(storedExcluded.split(separator: ",").map(String.init))
        } else {
            // No stored value for this library yet — apply the default
            // exclusion set and persist it immediately. LocalFeedServer
            // reads this UserDefaults key directly (not through this
            // property), so the default must be written here, not just
            // held in memory, or the server won't see it until the user
            // toggles a collection.
            let defaults = Defaults.feedServerExcludedCollectionIDs
            feedServerExcludedCollectionIDs = defaults
            ud.set(defaults.sorted().joined(separator: ","), forKey: feedKey(Keys.feedServerExcludedCollectionIDs))
        }
    }

    var resolvedLibraryNSAppearance: NSAppearance? {
        switch libraryAppearanceMode {
        case .system:
            return nil
        case .light:
            return NSAppearance(named: .aqua)
        case .dark:
            return NSAppearance(named: .darkAqua)
        }
    }

    var resolvedLibraryColorScheme: ColorScheme? {
        switch libraryAppearanceMode {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }

    func toggleLibraryAppearance() {
        switch libraryAppearanceMode {
        case .system:
            let isSystemDark = NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            libraryAppearanceMode = isSystemDark ? .light : .dark
        case .light:
            libraryAppearanceMode = .dark
        case .dark:
            libraryAppearanceMode = .light
        }
    }

    // MARK: - Reading mode

    var defaultReadingMode: ReadingMode {
        didSet {
            userDefaults.set(defaultReadingMode.rawValue, forKey: Keys.defaultReadingMode)
            readingModeDidChange.send(defaultReadingMode)
        }
    }

    // MARK: - Library grouping

    /// Mirrors the exact same `"groupBySeries"` raw `UserDefaults` key that
    /// `LibraryToolbarState` reads/writes directly. This is intentionally the
    /// same storage, not a new key — `LibraryRootView`'s existing
    /// `UserDefaults.didChangeNotification` bridge already keeps the two in
    /// sync for free. Do not migrate this to a new key or add a second sync
    /// mechanism.
    var groupBySeries: Bool {
        didSet { userDefaults.set(groupBySeries, forKey: Keys.groupBySeries) }
    }

    /// Context menu configuration — not persisted.
    var contextMenu: ContextMenuPreferences = ContextMenuPreferences()

    // MARK: - Keyboard shortcuts

    /// Actions absent from this dictionary are unbound. `showTOCSidebar`
    /// deliberately ships unbound by default (it had no shortcut before
    /// Pass A) rather than being given one now — a mixed "some actions have
    /// no default shortcut" state is fine as long as it's a deliberate
    /// choice, which this comment is recording it as.
    var keyBindings: [RebindableAction: KeyBinding] {
        didSet {
            if let data = try? JSONEncoder().encode(keyBindings) {
                userDefaults.set(data, forKey: Keys.keyBindings)
            }
        }
    }

    /// A user-named background/text colour pair, saved from the reader's
    /// custom `ColorPicker`s. Deliberately separate from `ReaderTheme` (the
    /// fixed built-in enum) rather than a unification of the two — both
    /// coexist and render side by side in `themePresetRow`.
    struct SavedTheme: Codable, Identifiable, Equatable {
        let id: UUID
        var name: String
        var bg: String   // "#RRGGBB", same hex string shape as readerBackgroundColor
        var fg: String
    }

    /// User-authored data (closer to `CollectionStore` collections than to a
    /// single-value preference), so it's deliberately NOT part of
    /// `isReaderCustomized`/`resetReaderToDefaults()` — there's no "default"
    /// saved-theme list to reset to.
    var savedThemes: [SavedTheme] {
        didSet {
            if let data = try? JSONEncoder().encode(savedThemes) {
                userDefaults.set(data, forKey: Keys.savedThemes)
            }
        }
    }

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
        static let colsPerScreen               = ColsPerScreen.one
        static let autoOpenFindBarForFullTextSearch = true
        static let enableFullTextSearch        = true
        static let enableSemanticSearch        = true
        static let defaultSearchSortToRelevance = true
        static let enableAdvancedEPUBExport    = false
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
            .toggleReadingMode: KeyBinding(character: "m", modifiers: [.command, .shift]),
            .addAnnotation: KeyBinding(character: "d", modifiers: [.command]),
            .showAnnotationSidebar: KeyBinding(character: "b", modifiers: [.command]),
            .showTOCSidebar: KeyBinding(character: "t", modifiers: [.command]),
            .toggleFindBar: KeyBinding(character: "f", modifiers: [.command]),
            .findNext: KeyBinding(character: "g", modifiers: [.command]),
            .findPrevious: KeyBinding(character: "g", modifiers: [.command, .shift]),
            .likeCurrentWork: KeyBinding(character: "l", modifiers: [.command, .option]),
            .readLaterCurrentWork: KeyBinding(character: "r", modifiers: [.command, .option])
        ]
    }

    private enum Keys {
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
        static let colsPerScreen               = "rp.colsPerScreen"
        static let autoOpenFindBarForFullTextSearch = "rp.autoOpenFindBarForFullTextSearch"
        static let enableFullTextSearch        = "rp.enableFullTextSearch"
        static let enableSemanticSearch        = "rp.enableSemanticSearch"
        static let defaultSearchSortToRelevance = "rp.defaultSearchSortToRelevance"
        static let enableAdvancedEPUBExport    = "rp.enableAdvancedEPUBExport"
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
        static let emailPillsShowCollections   = "rp.emailPillsShowCollections"
        static let feedServerEnableDailyStory  = "rp.feedServerEnableDailyStory"
        static let feedServerExcludedCollectionIDs = "rp.feedServerExcludedCollectionIDs"
        static let feedServerAutoRestart       = "rp.feedServerAutoRestart"
        // Deliberately the same literal key `LibraryToolbarState` already uses —
        // not a new namespaced key. See the `groupBySeries` property comment.
        static let groupBySeries               = "groupBySeries"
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

    init(userDefaults: UserDefaults? = nil) {
        let ud: UserDefaults
        if let userDefaults {
            ud = userDefaults
        } else if AppEnvironment.isRunningTests {
            ud = UserDefaults(suiteName: "com.ambrosia.test-reader-preferences") ?? .standard
        } else {
            ud = .standard
        }
        self.userDefaults = ud
        fontFamily   = ud.string(forKey: Keys.fontFamily)  ?? Defaults.fontFamily
        fontSize     = ud.integer(forKey: Keys.fontSize).nonZero  ?? Defaults.fontSize
        lineHeight   = ud.double(forKey: Keys.lineHeight).nonZero  ?? Defaults.lineHeight
        paragraphSpacing = ud.object(forKey: Keys.paragraphSpacing) != nil
            ? ud.double(forKey: Keys.paragraphSpacing)
            : Defaults.paragraphSpacing
        maxWidth     = ud.integer(forKey: Keys.maxWidth).nonZero   ?? Defaults.maxWidth
        paddingH     = ud.object(forKey: Keys.paddingH) != nil ? ud.integer(forKey: Keys.paddingH) : Defaults.paddingH
        paddingV     = ud.object(forKey: Keys.paddingV) != nil ? ud.integer(forKey: Keys.paddingV) : Defaults.paddingV
        allowReaderLinkClicks = ud.object(forKey: Keys.allowReaderLinkClicks) != nil
            ? ud.bool(forKey: Keys.allowReaderLinkClicks)
            : Defaults.allowReaderLinkClicks
        removeParagraphIndents = ud.object(forKey: Keys.removeParagraphIndents) != nil
            ? ud.bool(forKey: Keys.removeParagraphIndents)
            : Defaults.removeParagraphIndents
        collapseSpacerParagraphs = ud.object(forKey: Keys.collapseSpacerParagraphs) != nil
            ? ud.bool(forKey: Keys.collapseSpacerParagraphs)
            : Defaults.collapseSpacerParagraphs
        showStandardAO3Afterword = ud.object(forKey: Keys.showStandardAO3Afterword) != nil
            ? ud.bool(forKey: Keys.showStandardAO3Afterword)
            : Defaults.showStandardAO3Afterword
        let rawCols = ud.integer(forKey: Keys.colsPerScreen).nonZero
        colsPerScreen = rawCols.flatMap(ColsPerScreen.init(rawValue:)) ?? Defaults.colsPerScreen
        autoOpenFindBarForFullTextSearch = ud.object(forKey: Keys.autoOpenFindBarForFullTextSearch) != nil
            ? ud.bool(forKey: Keys.autoOpenFindBarForFullTextSearch)
            : Defaults.autoOpenFindBarForFullTextSearch
        enableFullTextSearch = ud.object(forKey: Keys.enableFullTextSearch) != nil
            ? ud.bool(forKey: Keys.enableFullTextSearch)
            : Defaults.enableFullTextSearch
        enableSemanticSearch = ud.object(forKey: Keys.enableSemanticSearch) != nil
            ? ud.bool(forKey: Keys.enableSemanticSearch)
            : Defaults.enableSemanticSearch
        defaultSearchSortToRelevance = ud.object(forKey: Keys.defaultSearchSortToRelevance) != nil
            ? ud.bool(forKey: Keys.defaultSearchSortToRelevance)
            : Defaults.defaultSearchSortToRelevance
        enableAdvancedEPUBExport = ud.object(forKey: Keys.enableAdvancedEPUBExport) != nil
            ? ud.bool(forKey: Keys.enableAdvancedEPUBExport)
            : Defaults.enableAdvancedEPUBExport
        let rawAO3Order = ud.string(forKey: Keys.ao3WorkLayoutOrder) ?? Defaults.ao3WorkLayoutOrder.rawValue
        ao3WorkLayoutOrder = AO3WorkLayoutOrder(rawValue: rawAO3Order) ?? Defaults.ao3WorkLayoutOrder

        let rawAppearanceMode = ud.string(forKey: Keys.appearanceMode) ?? Defaults.appearanceMode.rawValue
        appearanceMode = AppearanceMode(rawValue: rawAppearanceMode) ?? Defaults.appearanceMode

        let rawSelectedTheme = ud.string(forKey: Keys.selectedTheme) ?? Defaults.selectedTheme.rawValue
        selectedTheme = ReaderTheme(rawValue: rawSelectedTheme) ?? Defaults.selectedTheme

        if ud.object(forKey: Keys.highlightPalette) != nil {
            highlightPalette = HighlightPalette(rawValue: ud.integer(forKey: Keys.highlightPalette)) ?? Defaults.highlightPalette
        } else {
            highlightPalette = Defaults.highlightPalette
        }

        let rawTextAlignment = ud.string(forKey: Keys.textAlignment) ?? Defaults.textAlignment.rawValue
        textAlignment = ThemeTextAlignment(rawValue: rawTextAlignment) ?? Defaults.textAlignment

        paragraphIndent = ud.object(forKey: Keys.paragraphIndent) as? Double

        readerBackgroundColor = ud.string(forKey: Keys.readerBackgroundColor) ?? Defaults.readerBackgroundColor
        readerTextColor = ud.string(forKey: Keys.readerTextColor) ?? Defaults.readerTextColor

        // Library colour mode
        let rawColorMode = ud.string(forKey: Keys.libraryColorMode) ?? Defaults.libraryColorMode.rawValue
        libraryColorMode = LibraryColorMode(rawValue: rawColorMode) ?? Defaults.libraryColorMode

        let rawAppearance = ud.string(forKey: Keys.libraryAppearanceMode) ?? Defaults.libraryAppearanceMode.rawValue
        libraryAppearanceMode = LibraryAppearanceMode(rawValue: rawAppearance) ?? Defaults.libraryAppearanceMode

        libraryLightBackgroundColor = ud.string(forKey: Keys.libraryLightBG) ?? Defaults.libraryLightBackgroundColor
        libraryLightTextColor       = ud.string(forKey: Keys.libraryLightText) ?? Defaults.libraryLightTextColor
        libraryDarkBackgroundColor  = ud.string(forKey: Keys.libraryDarkBG) ?? Defaults.libraryDarkBackgroundColor
        libraryDarkTextColor        = ud.string(forKey: Keys.libraryDarkText) ?? Defaults.libraryDarkTextColor
        showSkippedCollection = ud.object(forKey: Keys.showSkippedCollection) != nil
            ? ud.bool(forKey: Keys.showSkippedCollection)
            : Defaults.showSkippedCollection
        hideFanworksTagPill = ud.object(forKey: Keys.hideFanworksTagPill) != nil
            ? ud.bool(forKey: Keys.hideFanworksTagPill)
            : Defaults.hideFanworksTagPill
        correctCalibreAmpEntities = ud.object(forKey: Keys.correctCalibreAmpEntities) != nil
            ? ud.bool(forKey: Keys.correctCalibreAmpEntities)
            : Defaults.correctCalibreAmpEntities
        hideNonAO3PublisherBooks = ud.object(forKey: Keys.hideNonAO3PublisherBooks) != nil
            ? ud.bool(forKey: Keys.hideNonAO3PublisherBooks)
            : Defaults.hideNonAO3PublisherBooks
        hideAnthologyBooks = ud.object(forKey: Keys.hideAnthologyBooks) != nil
            ? ud.bool(forKey: Keys.hideAnthologyBooks)
            : Defaults.hideAnthologyBooks
        hideDuplicateBooks = ud.object(forKey: Keys.hideDuplicateBooks) != nil
            ? ud.bool(forKey: Keys.hideDuplicateBooks)
            : Defaults.hideDuplicateBooks
        emailPillsShowCollections = ud.object(forKey: Keys.emailPillsShowCollections) != nil
            ? ud.bool(forKey: Keys.emailPillsShowCollections)
            : Defaults.emailPillsShowCollections

        // Loaded unnamespaced at init (no library open yet); LibrarySession calls
        // reloadFeedPrefs(forLibraryHash:) once a library is opened or closed.
        feedServerEnableDailyStory = ud.object(forKey: Keys.feedServerEnableDailyStory) != nil
            ? ud.bool(forKey: Keys.feedServerEnableDailyStory)
            : false
        if let storedExcluded = ud.string(forKey: Keys.feedServerExcludedCollectionIDs) {
            feedServerExcludedCollectionIDs = storedExcluded.isEmpty
                ? []
                : Set(storedExcluded.split(separator: ",").map(String.init))
        } else {
            let defaults = Defaults.feedServerExcludedCollectionIDs
            feedServerExcludedCollectionIDs = defaults
            ud.set(defaults.sorted().joined(separator: ","), forKey: Keys.feedServerExcludedCollectionIDs)
        }
        feedServerAutoRestart = ud.object(forKey: Keys.feedServerAutoRestart) != nil
            ? ud.bool(forKey: Keys.feedServerAutoRestart)
            : false

        groupBySeries = ud.object(forKey: Keys.groupBySeries) != nil
            ? ud.bool(forKey: Keys.groupBySeries)
            : Defaults.groupBySeries

        let rawMode = ud.string(forKey: Keys.defaultReadingMode) ?? Defaults.defaultReadingMode.rawValue
        defaultReadingMode = ReadingMode(rawValue: rawMode) ?? .scroll

        if let rawReader = ud.string(forKey: Keys.preferredReader),
           let option = PreferredReaderOption(rawValue: rawReader) {
            preferredReader = option
        } else {
            preferredReader = Defaults.preferredReader
        }
        customReaderAppPath = ud.string(forKey: Keys.customReaderAppPath) ?? Defaults.customReaderAppPath

        if let data = ud.data(forKey: Keys.keyBindings),
           let decoded = try? JSONDecoder().decode([RebindableAction: KeyBinding].self, from: data) {
            var merged = Defaults.keyBindings
            for (key, val) in decoded {
                merged[key] = val
            }
            keyBindings = merged
        } else {
            keyBindings = Defaults.keyBindings
        }

        if let data = ud.data(forKey: Keys.savedThemes),
           let decoded = try? JSONDecoder().decode([SavedTheme].self, from: data) {
            savedThemes = decoded
        } else {
            savedThemes = []
        }
    }

    // MARK: - CSS (reader only)

    /// Which *optional* rules `css(paginated:)` emitted into a built document.
    ///
    /// `css(paginated:)` only writes the `p { text-align }` and
    /// `p { text-indent }` rules when the preference is non-default
    /// (`textAlignment != .book`, `paragraphIndent != nil`); the live cosmetic
    /// path (`ReaderViewController.applyCosmeticCSSUpdate`) can only rewrite
    /// the `:root` variables those rules read. So a value change that moves a
    /// rule from absent to present (or back) cannot be applied live: the
    /// variable updates but the rule does not exist. The reader records the
    /// gate each time it builds a document and does a full reload when the
    /// current gate differs. Changes that keep the gate unchanged (for
    /// example indent 1.5em to 2em, or Left to Justified) stay live.
    struct CSSRuleGate: Equatable {
        var customAlignment: Bool
        var customIndent: Bool
    }

    /// The gate `css(paginated:)` would emit for the current preferences.
    var cssRuleGate: CSSRuleGate {
        CSSRuleGate(customAlignment: textAlignment != .book, customIndent: paragraphIndent != nil)
    }

    var css: String {
        css(paginated: false)
    }

    /// Emits just the *contents* of the `:root { ... }` block (no braces) for
    /// the cosmetic properties `css(paginated:)` drives via CSS variables:
    /// fontFamily, fontSize, lineHeight, readerBackgroundColor,
    /// readerTextColor, paddingH, paddingV, maxWidth, allowReaderLinkClicks.
    /// `ReaderViewController.applyCosmeticCSSUpdate()` writes this into a
    /// standalone `<style id="ambrosia-vars">` element without needing the
    /// rest of the stylesheet reinjected.
    /// `textAlignment` and `paragraphIndent` appear here only as variables;
    /// the `p` rules that read them exist only when `cssRuleGate` says so
    /// (see `CSSRuleGate`). `removeParagraphIndents` is not a variable: it
    /// changes the built HTML (`EPUBParser.stripLeadingIndentWhitespaceDOM`).
    var cssVariableDeclarations: String {
        let theme = activeTheme ?? (ReaderTheme.current(bg: readerBackgroundColor, fg: readerTextColor) ?? .parchment)
        let paragraphIndentVar = paragraphIndent.map { "--ambrosia-paragraph-indent: \($0)em;" } ?? ""
        let isDark = effectiveIsDark
        let hlHexSet = highlightPalette.hexSet(isDark: isDark)
        let hlOpacity = isDark ? "82%" : "72%"
        return """
        --ambrosia-font-family: \(fontFamily);
        --ambrosia-font-size: \(fontSize)px;
        --ambrosia-line-height: \(lineHeight);
        --ambrosia-paragraph-spacing: \(paragraphSpacing)em;
        --ambrosia-bg: \(readerBackgroundColor);
        --ambrosia-text: \(readerTextColor);
        --ambrosia-text-align: \(textAlignment.cssValue);
        \(paragraphIndentVar)
        --ambrosia-padding-h: \(paddingH)px;
        --ambrosia-padding-v: \(paddingV)px;
        --ambrosia-max-width: \(maxWidth)px;
        --ambrosia-link-pointer-events: \(allowReaderLinkClicks ? "auto" : "none");
        --ao3-preface-border-color: \(theme.prefaceBorderColor);
        --ao3-preface-background-color: \(theme.prefaceBackgroundColor);
        --ao3-preface-text-color: \(readerTextColor);
        --ao3-preface-label-color: \(theme.prefaceLabelColor);
        --ambrosia-hl-yellow: \(hlHexSet.yellow);
        --ambrosia-hl-red: \(hlHexSet.red);
        --ambrosia-hl-green: \(hlHexSet.green);
        --ambrosia-hl-blue: \(hlHexSet.blue);
        --ambrosia-hl-purple: \(hlHexSet.purple);
        --ambrosia-hl-opacity: \(hlOpacity);
        """
    }

    /// - Parameter paginated: When true, omits body padding — paginated mode
    ///   applies its own page-margin padding via `paginatedColumnCSS`'s body
    ///   rule (with `!important`), and would otherwise fight with this rule
    ///   for the same property. This is a reading-mode concern, not a
    ///   live-updatable preference, so it stays a parameter here rather than
    ///   folding into `cssVariableDeclarations` (mode switches are already a
    ///   full reload per Invariant 7) — the `bodyPadding` literal below is
    ///   substituted directly into the rule rather than driven by a CSS
    ///   variable, since it never needs to change without a full reload.
    func css(paginated: Bool) -> String { // swiftlint:disable:this function_body_length
        // Body padding is intentionally NOT one of the CSS variables in
        // `cssVariableDeclarations`: whether it's 0 or paddingV/paddingH
        // depends on reading mode, not on any live-updatable preference, and
        // reading-mode switches already go through a full reload (Invariant
        // 7). Substituting it directly here keeps that reload path
        // unchanged; the cosmetic live-update path never touches this rule.
        let bodyPadding = paginated ? "0" : "var(--ambrosia-padding-v) var(--ambrosia-padding-h)"
        let textAlignRule = textAlignment != .book
            ? "text-align: var(--ambrosia-text-align); -webkit-text-align: var(--ambrosia-text-align); text-justify: inter-word;"
            : ""
        let textIndentRule = paragraphIndent != nil
            ? "text-indent: var(--ambrosia-paragraph-indent);"
            : ""
        return """
        /* === Ambrosia user preferences === */
        :root {
            \(cssVariableDeclarations)
        }
        html, body {
            background-color: var(--ambrosia-bg);
            color: var(--ambrosia-text);
        }
        body {
            font-family: var(--ambrosia-font-family);
            font-size: var(--ambrosia-font-size);
            line-height: var(--ambrosia-line-height);
            max-width: var(--ambrosia-max-width);
            margin: 0 auto;
            padding: \(bodyPadding);
            -webkit-font-smoothing: antialiased;
            word-wrap: break-word;
        }
        img  { max-width: 100%; height: auto; display: block; margin: 1em auto; }
        p {
            margin-top: 0;
            margin-bottom: var(--ambrosia-paragraph-spacing);
            \(textAlignRule)
            \(textIndentRule)
        }
        p.ambrosia-spacer, div.ambrosia-spacer {
            margin-top: 0 !important;
            margin-bottom: 0 !important;
            padding-top: 0 !important;
            padding-bottom: 0 !important;
            height: 0 !important;
            min-height: 0 !important;
            line-height: 0 !important;
            font-size: 0 !important;
            overflow: hidden !important;
        }
        a    { color: inherit; text-decoration: underline; pointer-events: var(--ambrosia-link-pointer-events); cursor: pointer; }
        em, i { font-style: italic; }
        strong, b { font-weight: bold; }
        h1, h2, h3, h4, h5, h6 { font-weight: bold; margin: 1em 0 0.5em; line-height: 1.2; }
        mark.ambrosia-highlight {
            background-color: color-mix(in srgb, var(--ambrosia-hl-yellow, #FFCC00) var(--ambrosia-hl-opacity, 72%), transparent);
            color: inherit;
            border-radius: 0.15em;
            padding: min(0.1em, max(0em, (var(--ambrosia-line-height, 1.4) - 1) * 0.5em)) 0.05em;
            -webkit-box-decoration-break: clone;
            box-decoration-break: clone;
            line-height: inherit;
            cursor: pointer;
        }
        mark.ambrosia-highlight[data-annotation-color="yellow"] {
            background-color: color-mix(in srgb, var(--ambrosia-hl-yellow, #FFCC00) var(--ambrosia-hl-opacity, 72%), transparent);
        }
        mark.ambrosia-highlight[data-annotation-color="red"] {
            background-color: color-mix(in srgb, var(--ambrosia-hl-red, #FF3B30) var(--ambrosia-hl-opacity, 72%), transparent);
        }
        mark.ambrosia-highlight[data-annotation-color="green"] {
            background-color: color-mix(in srgb, var(--ambrosia-hl-green, #34C759) var(--ambrosia-hl-opacity, 72%), transparent);
        }
        mark.ambrosia-highlight[data-annotation-color="blue"] {
            background-color: color-mix(in srgb, var(--ambrosia-hl-blue, #007AFF) var(--ambrosia-hl-opacity, 72%), transparent);
        }
        mark.ambrosia-highlight[data-annotation-color="purple"] {
            background-color: color-mix(in srgb, var(--ambrosia-hl-purple, #AF52DE) var(--ambrosia-hl-opacity, 72%), transparent);
        }
        mark.ambrosia-highlight[data-overlap="underline"] {
            background-color: transparent !important;
            padding: 0;
            text-decoration: underline;
            text-decoration-thickness: 2px;
            text-underline-offset: 2px;
            text-decoration-color: var(--ambrosia-hl-yellow, #FFCC00);
        }
        mark.ambrosia-highlight[data-overlap="underline"][data-annotation-color="red"] {
            text-decoration-color: var(--ambrosia-hl-red, #FF3B30);
        }
        mark.ambrosia-highlight[data-overlap="underline"][data-annotation-color="green"] {
            text-decoration-color: var(--ambrosia-hl-green, #34C759);
        }
        mark.ambrosia-highlight[data-overlap="underline"][data-annotation-color="blue"] {
            text-decoration-color: var(--ambrosia-hl-blue, #007AFF);
        }
        mark.ambrosia-highlight[data-overlap="underline"][data-annotation-color="purple"] {
            text-decoration-color: var(--ambrosia-hl-purple, #AF52DE);
        }
        @keyframes ambrosia-highlight-flash {
            0% { box-shadow: 0 0 0 3px rgba(10, 132, 255, 0.6); }
            100% { box-shadow: 0 0 0 3px transparent; }
        }
        mark.ambrosia-highlight.ambrosia-highlight-flash,
        span.ambrosia-edit-only.ambrosia-highlight-flash {
            animation: ambrosia-highlight-flash 1.5s ease-out;
        }
        span.ambrosia-edit-only {
            cursor: pointer;
        }
        h1 { font-size: 1.6em; } h2 { font-size: 1.4em; } h3 { font-size: 1.2em; }
        table { border-collapse: collapse; width: 100%; margin: 1em 0; }
        td, th { border: 1px solid currentColor; padding: 0.4em 0.6em; }
        hr { border: none; border-top: 1px solid currentColor; opacity: 0.3; margin: 1.5em 0; }
        code, pre { font-family: "SF Mono", Menlo, monospace; font-size: 0.9em; }
        pre { overflow-x: auto; padding: 1em; background: rgba(128,128,128,0.1); border-radius: 4px; }
        div, section, article { float: none !important; position: static !important; }
        nav[epub\\:type="toc"], nav[epub\\:type="landmarks"] { display: none; }

        /* === AO3 & Calibre tailored styling (Reversi style) === */
        body[class] {
            margin-left: auto;
            margin-right: auto;
        }

        /* AO3 Preface Metadata Card */
        #preface,
        #preface.ao3-preface-card,
        #ao3Preface,
        #ao3SyntheticPreface {
            display: block;
            margin: 0 0 2em 0;
            padding: 1.25em 1.25em 0.8em;
            border: 1px solid var(--ao3-preface-border-color);
            border-radius: 6px;
            box-shadow: 1px 1px 4px rgba(0, 0, 0, 0.08);
            background-color: var(--ao3-preface-background-color);
            color: var(--ao3-preface-text-color);
            font-size: 0.95em;
            line-height: 1.5;
        }

        #preface .message,
        #preface.ao3-preface-card .message {
            margin: 0 0 1em 0;
            padding-bottom: 0.75em;
            border-bottom: 1px solid var(--ao3-preface-border-color);
            font-size: 1.05em;
            line-height: 1.4;
        }

        #preface .message b,
        #preface.ao3-preface-card .message b {
            display: block;
            font-size: 1.3em;
            font-weight: 700;
            line-height: 1.25;
            margin-bottom: 0.3em;
        }

        #preface dl.tags,
        #preface.ao3-preface-card dl.tags {
            display: block;
            margin: 0;
            line-height: 1.5;
        }

        #preface dt,
        #preface.ao3-preface-card dt {
            font-weight: 700;
            color: var(--ao3-preface-label-color);
            display: inline;
            margin-right: 0.35em;
        }

        #preface dd,
        #preface.ao3-preface-card dd {
            display: inline;
            margin: 0 1em 0 0;
        }

        #preface dd:not(.wide),
        #preface.ao3-preface-card dd:not(.wide) {
            display: inline-block;
            max-width: 100%;
            vertical-align: top;
        }

        #preface dd:not(.wide)::after,
        #preface.ao3-preface-card dd:not(.wide)::after {
            content: "\\200B";
        }

        #preface dt.wide,
        #preface.ao3-preface-card dt.wide {
            display: block;
            margin-top: 0.7em;
            margin-bottom: 0.15em;
        }

        #preface dd.wide,
        #preface.ao3-preface-card dd.wide {
            display: block;
            margin: 0 0 0.7em 0;
        }

        #preface dl.tags > :first-child,
        #preface.ao3-preface-card dl.tags > :first-child {
            margin-top: 0;
        }

        /* AO3 Replacement Title Page (Spine 1) */
        .ao3-title-page {
            margin: 2em auto;
            max-width: 44em;
            padding: 0 0.5em;
        }

        .ao3-title-page .ao3-work-title {
            font-size: 2em;
            font-weight: 600;
            line-height: 1.2;
            text-align: center;
            margin: 0.5em 0 0.25em;
            border: none;
        }

        .ao3-title-page .ao3-work-byline {
            font-size: 1.15em;
            font-weight: 700;
            text-align: center;
            margin: 0 0 1.8em;
            opacity: 0.9;
        }

        .ao3-title-page .ao3-work-byline a {
            text-decoration: underline;
            text-underline-offset: 0.15em;
        }

        .ao3-title-page .ao3-title-divider {
            border-bottom: 1px solid var(--ao3-preface-border-color);
            margin: 1.5em auto;
            width: 60%;
        }

        .ao3-title-page .ao3-section-heading {
            font-size: 1.15em;
            font-weight: 700;
            margin: 1.2em 0 0.4em;
            padding-bottom: 0.25em;
            border-bottom: 1px solid var(--ao3-preface-border-color);
            line-height: 1.2;
        }

        .ao3-title-page blockquote.userstuff {
            margin: 0.6em 0 1.2em;
            padding: 0.3em 1em;
            border-left: 3px solid var(--ao3-preface-border-color);
            font-style: normal;
            background-color: transparent;
            border-radius: 0 4px 4px 0;
        }

        .ao3-work-summary blockquote.userstuff,
        .ao3-work-notes blockquote.userstuff {
            border-left: 0;
        }

        #afterword blockquote {
            border-left: 0;
        }

        #afterword .ambrosia-afterword-endnotes-heading {
            font-size: 1.4em;
            font-weight: 700;
            margin: 1em 0 0.5em;
            line-height: 1.2;
        }

        blockquote, .summary, .notes {
            margin: 1.2em 0;
            padding: 0.6em 1em;
            border-left: 3px solid var(--ao3-preface-border-color);
            opacity: 0.95;
            background: transparent;
            border-radius: 0 4px 4px 0;
        }
        .ao3-endmatter {
            margin-top: 3em;
            padding-top: 1.5em;
            opacity: 0.85;
            font-size: 0.95em;
        }

        /* In grouped reading, the next work begins with a clear separator.
           The previous work's endmatter no longer draws a second competing rule. */
        .ambrosia-series-break + .ambrosia-work {
            border-top: 2px solid currentColor;
            margin-top: 2.5em;
            padding-top: 1.5em;
        }
        .ambrosia-series-break:first-child + .ambrosia-work {
            border-top: 0;
            margin-top: 0;
            padding-top: 0;
        }
        """
    }

    // MARK: - Paginated column CSS
    //
    // Column layout CSS injected into the HTML string BEFORE loadHTMLString is
    // called (see ReaderViewController.loadSpineItem), never via evaluateJavaScript
    // after load. This is what eliminates the scroll-mode flash and the race with
    // BaseStyles.css. See build plan invariant 2.
    //
    // Columns are placed on :root (`html`), not `body`: `html` is simultaneously
    // the column container and the scroll container, so window.scrollX maps
    // directly to column position with no overflow propagation through ancestors.
    // `body` is a plain child with `max-width: none`, which defeats the maxWidth
    // cap from `css(paginated:)` that would otherwise clip columns to a narrow
    // centred strip. See build plan invariant 3.
    func paginatedColumnCSS(viewportWidth: CGFloat, viewportHeight: CGFloat) -> String {
        let colsPerScreen = self.colsPerScreen.rawValue
        let marginH = CGFloat(paddingH)     // page left/right margin
        let marginV = CGFloat(paddingV)     // top/bottom padding inside body

        let vw = Int(viewportWidth.rounded())
        let vh = Int(viewportHeight.rounded())
        let marginHInt = Int(marginH.rounded())

        // colWidth/colGap used to be computed by dividing `vw` (the full
        // viewport) directly. That was the actual bug behind the "page 2's
        // left margin looks 2x" symptom: the horizontal margin was applied
        // as body's own padding-left/right, but body is the block that gets
        // FRAGMENTED into columns, and a fragmented block's own padding at
        // internal column breaks is exactly the kind of thing WebKit doesn't
        // handle the way naive CSS-fragmentation-spec reading suggests —
        // empirically it does not cleanly apply body's padding once at the
        // true start/end of the whole flow; interior column boundaries pick
        // up extra inset from it. Top/bottom padding didn't show this because
        // it's orthogonal to the fragmentation axis (every column shares the
        // same vertical span within the row), which is exactly why the
        // vertical margins were fine while only the horizontal ones drifted.
        //
        // Fix: move the horizontal margin OFF body entirely and onto `html`
        // (the multicol container) instead. Container-level padding is
        // unambiguous — it only ever shows at the true first column's left
        // edge and the true last column's right edge, never at interior
        // column breaks. All interior spacing then comes purely from
        // column-gap (blank space, no box involved, so nothing to be
        // ambiguous about). Because html's own padding reduces its CONTENT
        // box once (not per screen), colWidth/colGap must divide
        // `vw - 2*marginH` (html's content box), not `vw` directly — dividing
        // `vw` itself here would double-subtract the margin.
        let availableWidth = vw - 2 * marginHInt

        var colGap = max(1, Int((marginH * 2).rounded()))
        let colWidth: Int
        if colsPerScreen <= 1 {
            colWidth = availableWidth
        } else {
            let raw = availableWidth + colGap
            let overhang = raw % colsPerScreen
            if overhang != 0 { colGap += colsPerScreen - overhang }
            colWidth = (availableWidth + colGap) / colsPerScreen - colGap
        }

        // maxWidth in single-column mode: cap and center the rendered text
        // within the (unchanged) column box via body's own max-width + auto
        // margin, rather than touching html's column-width/padding. `html`
        // remains the column container and keeps exactly the geometry it had
        // before (colWidth == availableWidth, same padding), so the
        // scrollWidth/colAndGap math in ambrosiaColumnCount/ambrosiaCurrentColumn
        // (Task 1) is completely unaffected — this only changes how content
        // renders inside each already-correctly-sized column. Multi-column
        // screens are never capped: the point there is filling the screen
        // with multiple reading columns, not narrow centered text.
        let capSingleColumn = colsPerScreen <= 1 && maxWidth < availableWidth
        let bodyWidthCSS = capSingleColumn
            ? "max-width: \(maxWidth)px !important; margin: 0 auto !important;"
            : "max-width: none !important; margin: 0 !important;"

        #if DEBUG
        let colTotal = colWidth * colsPerScreen + colGap * (colsPerScreen - 1)
        let pitch = colWidth + colGap
        print("""
        [Pagination] requested: vw=\(vw) vh=\(vh) marginH=\(marginHInt) \
        availableWidth=\(availableWidth) colsPerScreen=\(colsPerScreen) \
        colWidth=\(colWidth) colGap=\(colGap) colTotal=\(colTotal) pitch=\(pitch) \
        capSingleColumn=\(capSingleColumn) maxWidth=\(maxWidth)
        """)
        #endif

        return """
        /* === Ambrosia paginated layout === */
        html {
            /* :root is the column container and the scroll container.
               Horizontal margin lives here (container-level padding — applies
               once, at the true first/last column edge only). */
            width: \(vw)px !important;
            height: \(vh)px !important;
            max-width: \(vw)px !important;
            max-height: \(vh)px !important;
            min-width: \(vw)px !important;
            min-height: \(vh)px !important;
            padding-left: \(marginHInt)px !important;
            padding-right: \(marginHInt)px !important;
            padding-top: \(Int(marginV))px !important;
            padding-bottom: \(Int(marginV))px !important;
            column-width: \(colWidth)px !important;
            column-gap: \(colGap)px !important;
            column-fill: auto !important;
            overflow-x: scroll !important;
            overflow-y: hidden !important;
            scrollbar-width: none !important;
            box-sizing: border-box !important;
        }
        html::-webkit-scrollbar { display: none !important; }
        body {
            /* body is a normal child; it must NOT be the column container,
               and must NOT carry padding on either axis — see comments above.
               Horizontal margin comes from column-gap + html's padding;
               vertical margin comes from html's padding-top/bottom, which
               (unlike body's) is not subject to box-decoration-break:slice
               dropping it from interior pages, since html itself is the
               container, not a fragmented box. Its own max-width/margin
               (bodyWidthCSS) only crops/centers the rendered text within
               each already-sized column; it does not change column geometry. */
            width: 100% !important;
            \(bodyWidthCSS)
            height: auto !important;
            overflow: visible !important;
            box-sizing: border-box !important;
        }
        /* Prevent the first element from creating a blank leading column */
        body > *:first-child,
        body > div:first-child > *:first-child {
            break-before: avoid !important;
        }
        /* AO3 preface metadata (tag lists, "Additional Tags" runs, dl/dd blocks,
           and tables) can contain long comma-separated inline content. CSS
           multi-column columns are only as wide as column-width *requests* —
           an unbreakable run of content wider than that forces the browser to
           widen just that one column to fit it, which throws off every column
           boundary after it (JS assumes a uniform pitch). Force wrapping
           everywhere so no element can be wider than its column. */
        * {
            max-width: 100% !important;
            overflow-wrap: break-word !important;
            word-break: break-word !important;
        }
        *:not(pre):not(code) {
            white-space: normal !important;
        }
        table {
            table-layout: fixed !important;
            width: 100% !important;
        }
        """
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
            || emailPillsShowCollections != Defaults.emailPillsShowCollections
            || groupBySeries != Defaults.groupBySeries
            || enableFullTextSearch != Defaults.enableFullTextSearch
            || enableSemanticSearch != Defaults.enableSemanticSearch
            || correctCalibreAmpEntities != Defaults.correctCalibreAmpEntities
            || defaultSearchSortToRelevance != Defaults.defaultSearchSortToRelevance
            || enableAdvancedEPUBExport != Defaults.enableAdvancedEPUBExport
    }

    func resetReaderToDefaults() {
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
        emailPillsShowCollections   = Defaults.emailPillsShowCollections
        groupBySeries               = Defaults.groupBySeries
        enableFullTextSearch        = Defaults.enableFullTextSearch
        enableSemanticSearch        = Defaults.enableSemanticSearch
        correctCalibreAmpEntities   = Defaults.correctCalibreAmpEntities
        defaultSearchSortToRelevance = Defaults.defaultSearchSortToRelevance
        enableAdvancedEPUBExport    = Defaults.enableAdvancedEPUBExport
    }
}

// MARK: - Helpers

private extension Int {
    var nonZero: Int? { self == 0 ? nil : self }
}
private extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}
