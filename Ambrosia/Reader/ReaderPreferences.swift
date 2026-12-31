import Foundation
import AppKit
import Combine
import Observation
import os
import SwiftUI

// MARK: - ReaderPreferences

/// User-configurable reading and library preferences, all UserDefaults-backed.
@MainActor
@Observable
final class ReaderPreferences {

    static let shared = ReaderPreferences(syncsGlobalSnapshot: true)

    private nonisolated static let correctAmpSnapshotLock = OSAllocatedUnfairLock(
        initialState: Defaults.correctCalibreAmpEntities
    )

    /// Thread-safe, nonisolated snapshot of `shared.correctCalibreAmpEntities`
    /// for pure model helpers such as `CalibreBook.displayTitle` and `displayComment`.
    nonisolated static var correctCalibreAmpEntitiesSnapshot: Bool {
        correctAmpSnapshotLock.withLock { $0 }
    }

    @ObservationIgnored private let syncsGlobalSnapshot: Bool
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
    var suppressCosmeticBroadcast = false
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
        let set: ThemeColorSet
        if selectedTheme == .matchLibrary && Thread.isMainThread {
            set = MainActor.assumeIsolated {
                selectedTheme.resolvedColorSet(isDark: isDark)
            }
        } else {
            set = selectedTheme.colorSet(for: isDark)
        }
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
    var showChapterCommentLinks: Bool {
        didSet {
            userDefaults.set(showChapterCommentLinks, forKey: Keys.showChapterCommentLinks)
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
        didSet {
            userDefaults.set(correctCalibreAmpEntities, forKey: Keys.correctCalibreAmpEntities)
            if syncsGlobalSnapshot {
                let value = correctCalibreAmpEntities
                Self.correctAmpSnapshotLock.withLock { $0 = value }
            }
        }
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
    var hideBlockedBooks: Bool {
        didSet { userDefaults.set(hideBlockedBooks, forKey: Keys.hideBlockedBooks) }
    }
    var keepInteractedWorksVisible: Bool {
        didSet { userDefaults.set(keepInteractedWorksVisible, forKey: Keys.keepInteractedWorksVisible) }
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

    var resolvedReaderNSAppearance: NSAppearance? {
        switch appearanceMode {
        case .system:
            return nil
        case .light:
            return NSAppearance(named: .aqua)
        case .dark:
            return NSAppearance(named: .darkAqua)
        }
    }

    var resolvedReaderColorScheme: ColorScheme? {
        switch appearanceMode {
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

    var showFilterRibbon: Bool {
        didSet { userDefaults.set(showFilterRibbon, forKey: Keys.showFilterRibbon) }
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

    init(userDefaults: UserDefaults? = nil, syncsGlobalSnapshot: Bool = false) {
        self.syncsGlobalSnapshot = syncsGlobalSnapshot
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
        showChapterCommentLinks = ud.object(forKey: Keys.showChapterCommentLinks) != nil
            ? ud.bool(forKey: Keys.showChapterCommentLinks)
            : Defaults.showChapterCommentLinks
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
        let rawAO3Order = ud.string(forKey: Keys.ao3WorkLayoutOrder) ?? Defaults.ao3WorkLayoutOrder.rawValue
        ao3WorkLayoutOrder = AO3WorkLayoutOrder(rawValue: rawAO3Order) ?? Defaults.ao3WorkLayoutOrder

        let rawAppearanceMode = ud.string(forKey: Keys.appearanceMode) ?? Defaults.appearanceMode.rawValue
        appearanceMode = AppearanceMode(rawValue: rawAppearanceMode) ?? Defaults.appearanceMode

        let rawSelectedTheme = ud.string(forKey: Keys.selectedTheme) ?? Defaults.selectedTheme.rawValue
        selectedTheme = ReaderTheme.fromStoredRawValue(rawSelectedTheme)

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
        let initialCorrectAmp = ud.object(forKey: Keys.correctCalibreAmpEntities) != nil
            ? ud.bool(forKey: Keys.correctCalibreAmpEntities)
            : Defaults.correctCalibreAmpEntities
        correctCalibreAmpEntities = initialCorrectAmp
        if syncsGlobalSnapshot {
            Self.correctAmpSnapshotLock.withLock { $0 = initialCorrectAmp }
        }
        hideNonAO3PublisherBooks = ud.object(forKey: Keys.hideNonAO3PublisherBooks) != nil
            ? ud.bool(forKey: Keys.hideNonAO3PublisherBooks)
            : Defaults.hideNonAO3PublisherBooks
        hideAnthologyBooks = ud.object(forKey: Keys.hideAnthologyBooks) != nil
            ? ud.bool(forKey: Keys.hideAnthologyBooks)
            : Defaults.hideAnthologyBooks
        hideDuplicateBooks = ud.object(forKey: Keys.hideDuplicateBooks) != nil
            ? ud.bool(forKey: Keys.hideDuplicateBooks)
            : Defaults.hideDuplicateBooks
        hideBlockedBooks = ud.object(forKey: Keys.hideBlockedBooks) != nil
            ? ud.bool(forKey: Keys.hideBlockedBooks)
            : Defaults.hideBlockedBooks
        keepInteractedWorksVisible = ud.object(forKey: Keys.keepInteractedWorksVisible) != nil
            ? ud.bool(forKey: Keys.keepInteractedWorksVisible)
            : Defaults.keepInteractedWorksVisible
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

        showFilterRibbon = ud.object(forKey: Keys.showFilterRibbon) != nil
            ? ud.bool(forKey: Keys.showFilterRibbon)
            : Defaults.showFilterRibbon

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

}

// MARK: - Helpers

private extension Int {
    var nonZero: Int? { self == 0 ? nil : self }
}
private extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}
