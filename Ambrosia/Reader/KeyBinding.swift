import Foundation
import AppKit

// MARK: - KeyBinding

/// A single rebindable keyboard shortcut: one character plus a set of
/// modifier keys. Not scoped `private`: needed by `ReaderPreferences`,
/// `AmbrosiaApp`/`AppDelegate` (to read live values for `NSMenuItem`), and
/// `ShortcutsTab`/`ShortcutRecorderView` (per Invariant 16).
struct KeyBinding: Codable, Equatable {
    /// Single lowercase character (or AppKit function-key scalar), e.g. "d", "m", "f".
    var character: String
    var modifiers: Set<ModifierKey>

    /// Human-readable form, e.g. "⌘⇧M", for display in the recorder UI and
    /// validation-rejection messages.
    var displayString: String {
        let modifierGlyphs = ModifierKey.allCases
            .filter { modifiers.contains($0) }
            .map(\.glyph)
            .joined()
        return modifierGlyphs + Self.displayCharacter(for: character)
    }

    private static func displayCharacter(for raw: String) -> String {
        switch raw {
        case "\u{8}", "\u{7f}": return "⌫"
        case "\u{f728}":         return "⌦"
        case "\u{f702}":         return "←"
        case "\u{f703}":         return "→"
        case "\u{f700}":         return "↑"
        case "\u{f701}":         return "↓"
        case "\r", "\n":        return "↩"
        case "\t":               return "⇥"
        case " ":                 return "Space"
        default:                  return raw.uppercased()
        }
    }

    var keyEquivalentModifierMask: NSEvent.ModifierFlags {
        modifiers.reduce(into: []) { $0.insert($1.nsFlag) }
    }

    init(character: String, modifiers: Set<ModifierKey>) {
        self.character = character
        self.modifiers = modifiers
    }

    init?(event: NSEvent) {
        guard let character = event.charactersIgnoringModifiers?.lowercased(), !character.isEmpty else {
            return nil
        }
        var modifiers: Set<ModifierKey> = []
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        self.character = character
        self.modifiers = modifiers
    }
}

enum ModifierKey: String, Codable, CaseIterable, Hashable {
    case command, shift, option, control

    var nsFlag: NSEvent.ModifierFlags {
        switch self {
        case .command: return .command
        case .shift:   return .shift
        case .option:  return .option
        case .control: return .control
        }
    }

    /// Display order matches macOS's conventional modifier glyph ordering:
    /// control, option, shift, command.
    static var allCases: [ModifierKey] { [.control, .option, .shift, .command] }

    var glyph: String {
        switch self {
        case .control: return "⌃"
        case .option:  return "⌥"
        case .shift:   return "⇧"
        case .command: return "⌘"
        }
    }
}

// MARK: - ShortcutSection & ShortcutScope

enum ShortcutSection: String, CaseIterable, Identifiable {
    case reader
    case library
    case view

    var id: String { rawValue }

    var title: String {
        switch self {
        case .reader:  return "Reader Shortcuts"
        case .library: return "Library Shortcuts"
        case .view:    return "View & Navigation Shortcuts"
        }
    }

    var systemImage: String {
        switch self {
        case .reader:  return "book.pages"
        case .library: return "books.vertical"
        case .view:    return "sidebar.left"
        }
    }

    var actions: [RebindableAction] {
        RebindableAction.allCases.filter { $0.section == self }
    }
}

/// Scope used during collision validation. Reader-only and Library-only
/// actions can coexist on the same shortcut (for example Shift+Cmd+M for
/// Toggle Reading Mode in Reader vs. Mark as Read in Library), whereas
/// global actions conflict with every scope.
enum ShortcutScope: Equatable {
    case reader
    case library
    case global

    func conflicts(with other: ShortcutScope) -> Bool {
        if self == .global || other == .global { return true }
        return self == other
    }
}

// MARK: - RebindableAction

/// Every menu action whose shortcut can be changed from the Shortcuts
/// preferences tab.
enum RebindableAction: String, CaseIterable, Codable, Hashable {
    // Reader menu & Reader find actions
    case getInfo
    case toggleReadingMode
    case addAnnotation
    case showAnnotationSidebar
    case showTOCSidebar
    case toggleFindBar
    case findNext
    case findPrevious
    case likeCurrentWork
    case readLaterCurrentWork
    case readerNextPage
    case readerPreviousPage
    case nextChapter
    case previousChapter
    case beginningOfWork
    case endOfWork
    case increaseFontSize
    case decreaseFontSize
    case resetFontSize

    // Library, File & Window actions
    case libraryToggleLike
    case libraryToggleReadLater
    case libraryMarkAsRead
    case librarySkip
    case libraryAddToCollection
    case libraryShowSeriesWorks
    case openCollections
    case openActivity
    case openAnnotationsBrowser
    case openLibraryHealth
    case searchLibraryBodyText
    case openInExternalReader
    case revealInFinder
    case showMainLibrary

    // View menu actions
    case viewListMode
    case viewSplitMode
    case toggleDarkLightMode
    case reloadLibrary
    case clearAllFilters
    case toggleSidebar
    case toggleAO3Filter
    case toggleAdvancedFilterDrawer
    case showFilterRibbon
    case focusLibraryList
    case libraryPreviousPage
    case libraryNextPage
    case groupBySeries

    var section: ShortcutSection {
        switch self {
        case .getInfo, .toggleReadingMode, .addAnnotation, .showAnnotationSidebar,
             .showTOCSidebar, .toggleFindBar, .findNext, .findPrevious,
             .likeCurrentWork, .readLaterCurrentWork, .readerNextPage,
             .readerPreviousPage, .nextChapter, .previousChapter,
             .beginningOfWork, .endOfWork, .increaseFontSize, .decreaseFontSize,
             .resetFontSize:
            return .reader
        case .libraryToggleLike, .libraryToggleReadLater, .libraryMarkAsRead,
             .librarySkip, .libraryAddToCollection, .libraryShowSeriesWorks,
             .openCollections, .openActivity, .openAnnotationsBrowser,
             .openLibraryHealth, .searchLibraryBodyText, .openInExternalReader,
             .revealInFinder, .showMainLibrary:
            return .library
        case .viewListMode, .viewSplitMode, .toggleDarkLightMode, .reloadLibrary,
             .clearAllFilters, .toggleSidebar, .toggleAO3Filter,
             .toggleAdvancedFilterDrawer, .showFilterRibbon, .focusLibraryList,
             .libraryPreviousPage, .libraryNextPage, .groupBySeries:
            return .view
        }
    }

    var scope: ShortcutScope {
        switch self {
        case .toggleReadingMode, .addAnnotation, .showAnnotationSidebar,
             .showTOCSidebar, .toggleFindBar, .findNext, .findPrevious,
             .likeCurrentWork, .readLaterCurrentWork, .readerNextPage,
             .readerPreviousPage, .nextChapter, .previousChapter,
             .beginningOfWork, .endOfWork, .increaseFontSize, .decreaseFontSize,
             .resetFontSize:
            return .reader
        case .libraryToggleLike, .libraryToggleReadLater, .libraryMarkAsRead,
             .librarySkip, .libraryAddToCollection, .libraryShowSeriesWorks,
             .revealInFinder, .clearAllFilters, .toggleSidebar, .toggleAO3Filter,
             .toggleAdvancedFilterDrawer, .focusLibraryList,
             .libraryPreviousPage, .libraryNextPage:
            return .library
        case .getInfo, .openCollections, .openActivity, .openAnnotationsBrowser,
             .openLibraryHealth, .searchLibraryBodyText, .openInExternalReader,
             .showMainLibrary, .viewListMode, .viewSplitMode,
             .toggleDarkLightMode, .reloadLibrary, .showFilterRibbon,
             .groupBySeries:
            return .global
        }
    }

    /// Top-level menu title in `NSApp.mainMenu` that owns this action.
    var menuTitle: String {
        switch self {
        case .findNext, .findPrevious, .searchLibraryBodyText:
            return "Edit"
        case .openInExternalReader, .revealInFinder:
            return "File"
        case .showMainLibrary:
            return "Window"
        case .viewListMode, .viewSplitMode, .toggleDarkLightMode, .reloadLibrary,
             .clearAllFilters, .toggleSidebar, .toggleAO3Filter,
             .toggleAdvancedFilterDrawer, .showFilterRibbon, .focusLibraryList,
             .libraryPreviousPage, .libraryNextPage, .groupBySeries:
            return "View"
        case .libraryToggleLike, .libraryToggleReadLater, .libraryMarkAsRead,
             .librarySkip, .libraryAddToCollection, .libraryShowSeriesWorks,
             .openCollections, .openActivity, .openAnnotationsBrowser,
             .openLibraryHealth:
            return "Library"
        case .getInfo, .toggleReadingMode, .addAnnotation, .showAnnotationSidebar,
             .showTOCSidebar, .toggleFindBar, .likeCurrentWork,
             .readLaterCurrentWork, .readerNextPage, .readerPreviousPage,
             .nextChapter, .previousChapter, .beginningOfWork, .endOfWork,
             .increaseFontSize, .decreaseFontSize, .resetFontSize:
            return "Reader"
        }
    }

    /// Human-readable name displayed in Settings > Shortcuts and conflict alerts.
    var displayName: String {
        switch self {
        case .getInfo:                    return "Get Info…"
        case .toggleReadingMode:          return "Toggle Reading Mode"
        case .addAnnotation:              return "Add Annotation"
        case .showAnnotationSidebar:      return "Show Annotations"
        case .showTOCSidebar:             return "Show Table of Contents"
        case .toggleFindBar:              return "Toggle Find Bar"
        case .findNext:                   return "Find Next"
        case .findPrevious:               return "Find Previous"
        case .likeCurrentWork:            return "Like This Work"
        case .readLaterCurrentWork:       return "Add to Read Later"
        case .readerNextPage:             return "Next Page (Reader)"
        case .readerPreviousPage:         return "Previous Page (Reader)"
        case .nextChapter:                return "Next Chapter"
        case .previousChapter:            return "Previous Chapter"
        case .beginningOfWork:            return "Beginning of Work"
        case .endOfWork:                  return "End of Work"
        case .increaseFontSize:           return "Increase Font Size"
        case .decreaseFontSize:           return "Decrease Font Size"
        case .resetFontSize:              return "Reset Font Size"
        case .libraryToggleLike:          return "Toggle Like"
        case .libraryToggleReadLater:     return "Toggle Read Later"
        case .libraryMarkAsRead:          return "Mark as Read"
        case .librarySkip:                return "Skip"
        case .libraryAddToCollection:     return "Add to Collection…"
        case .libraryShowSeriesWorks:     return "Show Series Works"
        case .openCollections:            return "Collections…"
        case .openActivity:               return "Activity…"
        case .openAnnotationsBrowser:     return "Browse All Annotations…"
        case .openLibraryHealth:          return "Library Health & File Management…"
        case .searchLibraryBodyText:      return "Search Library Body Text…"
        case .openInExternalReader:       return "Open in External Reader"
        case .revealInFinder:             return "Reveal in Finder"
        case .showMainLibrary:            return "Main Library"
        case .viewListMode:               return "List View"
        case .viewSplitMode:              return "Split Reading View"
        case .toggleDarkLightMode:        return "Toggle Dark/Light Mode"
        case .reloadLibrary:              return "Reload Library"
        case .clearAllFilters:            return "Clear All Filters"
        case .toggleSidebar:              return "Toggle Sidebar"
        case .toggleAO3Filter:            return "Toggle AO3 Style Filter"
        case .toggleAdvancedFilterDrawer: return "Toggle Advanced Filter Drawer"
        case .showFilterRibbon:           return "Show Filter Ribbon"
        case .focusLibraryList:           return "Focus Library List"
        case .libraryPreviousPage:        return "Previous Page (Library)"
        case .libraryNextPage:            return "Next Page (Library)"
        case .groupBySeries:              return "Group by Series"
        }
    }

    /// Exact `NSMenuItem.title` values matched inside `menuTitle` during live sync.
    var menuItemTitles: [String] {
        switch self {
        case .likeCurrentWork:
            return ["Like This Work", "Unlike This Work"]
        case .readLaterCurrentWork:
            return ["Add to Read Later", "Remove from Read Later"]
        case .readerNextPage, .libraryNextPage:
            return ["Next Page"]
        case .readerPreviousPage, .libraryPreviousPage:
            return ["Previous Page"]
        default:
            return [displayName]
        }
    }
}

// MARK: - Validation

enum ValidationResult: Equatable {
    case valid
    case reservedBySystem(combo: String)
    case collidesWith(action: RebindableAction)

    var isValid: Bool {
        if case .valid = self { return true }
        return false
    }

    var rejectionMessage: String? {
        switch self {
        case .valid:
            return nil
        case .reservedBySystem(let combo):
            return "\(combo) is reserved and can't be rebound."
        case .collidesWith(let action):
            return "That combination is already used by \(action.displayName)."
        }
    }
}

/// Reserved combinations that can never be assigned to a `RebindableAction`,
/// whether because they are universal system/clipboard expectations (Cmd+C/V/
/// X/Z/Shift+Cmd+Z) or non-rebindable app commands (Cmd+, for Preferences,
/// Cmd+O for Open Library, Cmd+W/Q/M for standard macOS window commands).
private let reservedBindings: [KeyBinding] = [
    KeyBinding(character: "c", modifiers: [.command]),
    KeyBinding(character: "v", modifiers: [.command]),
    KeyBinding(character: "x", modifiers: [.command]),
    KeyBinding(character: "z", modifiers: [.command]),
    KeyBinding(character: "z", modifiers: [.command, .shift]),
    KeyBinding(character: ",", modifiers: [.command]),
    KeyBinding(character: "o", modifiers: [.command]),
    KeyBinding(character: "w", modifiers: [.command]),
    KeyBinding(character: "q", modifiers: [.command]),
    KeyBinding(character: "m", modifiers: [.command])
]

/// Pure, UI/NSEvent-free so it's unit-testable alongside
/// `LibraryVisibilityPolicyTests`.
func validate(
    _ binding: KeyBinding,
    for action: RebindableAction,
    against current: [RebindableAction: KeyBinding]
) -> ValidationResult {
    if let reserved = reservedBindings.first(where: { $0 == binding }) {
        return .reservedBySystem(combo: reserved.displayString)
    }
    if let collision = current.first(where: {
        $0.key != action && $0.value == binding && $0.key.scope.conflicts(with: action.scope)
    }) {
        return .collidesWith(action: collision.key)
    }
    return .valid
}
