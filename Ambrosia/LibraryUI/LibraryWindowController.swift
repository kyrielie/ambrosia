import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Toolbar item identifiers

extension NSToolbarItem.Identifier {
    static let librarySearch        = NSToolbarItem.Identifier("ambrosia.library.search")
    static let libraryFTSSearch     = NSToolbarItem.Identifier("ambrosia.library.ftsSearch")
    static let libraryFilter        = NSToolbarItem.Identifier("ambrosia.library.filter")
    static let libraryAO3Filter     = NSToolbarItem.Identifier("ambrosia.library.ao3filter")
    static let librarySort          = NSToolbarItem.Identifier("ambrosia.library.sort")
    static let libraryCollections   = NSToolbarItem.Identifier("ambrosia.library.collections")
    static let libraryReadingGoal   = NSToolbarItem.Identifier("ambrosia.library.readinggoal")
    static let libraryActivity      = NSToolbarItem.Identifier("ambrosia.library.activity")
    static let libraryExport        = NSToolbarItem.Identifier("ambrosia.library.export")
    static let libraryViewMode      = NSToolbarItem.Identifier("ambrosia.library.viewmode")
    static let libraryTitle         = NSToolbarItem.Identifier("ambrosia.library.title")
    static let librarySidebarToggle = NSToolbarItem.Identifier("ambrosia.library.sidebartoggle")
}

// MARK: - LibraryWindowController

class LibraryWindowController: NSWindowController, NSToolbarDelegate, NSSearchFieldDelegate, NSMenuDelegate, NSMenuItemValidation {

    /// Shared symbol config for every toolbar glyph, including the view-mode
    /// segmented control, so all icons render at the same weight/size instead
    /// of the segmented control picking up AppKit's default (thinner/smaller)
    /// rendering. Sized to 13pt for standard macOS toolbar balance.
    static let toolbarSymbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)

    weak var toolbarState: LibraryToolbarState?

    /// Exposes `toolbarState` to call sites outside this class — currently
    /// only `AmbrosiaApp.swift`'s `.commands` closure, which has no other way
    /// to reach the active window's toolbar state for the
    /// `View → Open AO3 Style Filter` menu command.
    var toolbarStateForCommands: LibraryToolbarState? { toolbarState }
    weak var session: LibrarySession?
    var viewModeControl: NSSegmentedControl?
    var sortMenuToolbarItem: NSMenuToolbarItem?
    var exportMenuToolbarItem: NSMenuToolbarItem?
    var ficCountLabel: NSTextField?
    var ficCountProgress: AccentIndeterminateBarView?
    var readCountLabel: NSTextField?
    var appearanceCancellable: AnyCancellable?
    nonisolated(unsafe) var windowMoveResizeObservers: [NSObjectProtocol] = []

    // The search toolbar item — kept strongly so we can anchor the popover.
    var searchToolbarItem: NSSearchToolbarItem?

    // MARK: - Suggestion panel
    //
    // A non-activating NSPanel child window replaces NSPopover because
    // NSPopover.show() transfers key focus away from the search field, causing
    // keystrokes to be dropped while the suggestion list is visible.
    //
    // NSPanel with .nonactivatingPanel style mask never takes key focus, so the
    // user can keep typing while suggestions update — the same mechanism used by
    // Xcode's completion list and Spotlight's suggestion area.
    //
    // The panel is positioned from the visible toolbar item view when possible,
    // falling back to the search field. The toolbar item frame is the stable
    // anchor after customization and overflow relayouts.

    var suggestionPanel: NSPanel?
    var suggestionHostingVC: NSHostingController<SearchSuggestionsView>?
    var currentSuggestionSections: [SuggestionSection] = []
    var currentSuggestionHasTrailingWarning: Bool = false
    var selectedSuggestionIndex: Int?
    nonisolated(unsafe) var suggestionMouseMonitor: Any?
    nonisolated(unsafe) var searchDismissMouseMonitor: Any?
    var filterToolbarItem: NSToolbarItem?
    let suggestionDebouncer = DebounceTimer(delay: 0.2)
    var suggestionTask: Task<Void, Never>?
    var searchCommitTask: Task<Void, Never>?
    static let countFormatter: NumberFormatter = {
        let fmt = NumberFormatter()
        fmt.numberStyle = .decimal
        return fmt
    }()
    var suggestionGeneration: Int = 0

    // MARK: - Init

    init(session: LibrarySession) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Ambrosia"
        window.titleVisibility = .hidden
        window.toolbarStyle    = .unified
        window.minSize = NSSize(width: 700, height: 500)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        // Finding 1: restore window position/size across launches via the
        // standard AppKit mechanism. setFrameAutosaveName must be set before
        // the window is shown; center() only runs as a fallback the first
        // time there's no saved frame to restore.
        window.setFrameAutosaveName("AmbrosiaLibraryWindow")
        if !window.setFrameUsingName("AmbrosiaLibraryWindow") {
            window.center()
        }
        super.init(window: window)

        let libraryVC = LibraryViewController(
            session: session
        )
        window.contentViewController = libraryVC

        self.session    = session
        toolbarState    = libraryVC.toolbarState
        configureToolbar(window: window)
        applyLibraryAppearance()
        startObservingAppearance()
        startObservingCounts()
        startObservingFTSAvailability()
        startObservingFilterIconState()
        startObservingFilterDrawer()
        startObservingViewMode()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    nonisolated(unsafe) var surfacePaletteObserver: NSObjectProtocol?
    nonisolated(unsafe) var effectiveAppearanceObservation: NSKeyValueObservation?

    deinit {
        effectiveAppearanceObservation?.invalidate()
        if let surfacePaletteObserver {
            NotificationCenter.default.removeObserver(surfacePaletteObserver)
        }
        suggestionTask?.cancel()
        searchCommitTask?.cancel()
        suggestionDebouncer.cancel()
        removeSuggestionMouseMonitor()
        removeSearchDismissMouseMonitor()
        removeWindowMoveResizeObservers()
    }

    // MARK: - Appearance

    func applyLibraryAppearance() {
        let appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
        window?.appearance = appearance
        window?.contentView?.appearance = appearance
        suggestionPanel?.appearance = appearance
        applyLibraryTitlebarTint()
    }

    func resolvedLibraryIsDark() -> Bool {
        switch ReaderPreferences.shared.libraryAppearanceMode {
        case .light:
            return false
        case .dark:
            return true
        case .system:
            let appearance = NSApp.effectiveAppearance
            return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    func applyLibraryTitlebarTint() {
        guard let window else { return }
        let store = ThemePaletteStore.shared
        let isDark = resolvedLibraryIsDark()
        if store.tintLibraryTitlebar,
           store.hasCustomSurface,
           let hexSet = store.resolvedSurfaceHexSet(isDark: isDark),
           let color = NSColor(cssHex: hexSet.toolbarBackground) {
            window.titlebarAppearsTransparent = true
            window.backgroundColor = color
            if let searchField = searchToolbarItem?.searchField {
                searchField.drawsBackground = true
                searchField.backgroundColor = NSColor(cssHex: hexSet.searchFieldBackground)
            }
        } else {
            window.titlebarAppearsTransparent = false
            window.backgroundColor = .windowBackgroundColor
            if let searchField = searchToolbarItem?.searchField {
                searchField.drawsBackground = false
                searchField.backgroundColor = nil
            }
        }
    }

    func startObservingAppearance() {
        withObservationTracking {
            _ = ReaderPreferences.shared.libraryAppearanceMode
            _ = ReaderPreferences.shared.libraryColorMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.applyLibraryAppearance()
                self?.startObservingAppearance()
            }
        }
        if surfacePaletteObserver == nil {
            surfacePaletteObserver = NotificationCenter.default.addObserver(
                forName: .surfacePaletteDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.applyLibraryTitlebarTint()
                }
            }
        }
        if effectiveAppearanceObservation == nil {
            effectiveAppearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.applyLibraryTitlebarTint()
                }
            }
        }
    }

    // MARK: - Other toolbar actions

    @objc func openFTSSearch() {
        FTSSearchResultsWindowController.show()
    }

    @objc func toggleFilter() {
        toolbarState?.showFilterDrawer = true
    }

    @objc func clearAllFilters() {
        if let lvc = libraryViewController ?? (contentViewController as? LibraryViewController) {
            lvc.displayController.clearAllFilters()
        } else {
            toolbarState?.filterExpression = FilterExpression()
            toolbarState?.activeFilterResult = nil
            toolbarState?.clearPendingFullTextSearch()
            toolbarState?.cancelLibraryFilterApplication()
        }
    }

    @objc func showFailedExtractions() {
        if let lvc = contentViewController as? LibraryViewController {
            lvc.displayController.addOrReplaceRule(
                FilterRule(field: .collection, op: .equals, value: SystemCollectionID.failedExtractionName)
            )
        }
    }
    @objc func toggleAO3FilterWindow() {
        guard let window,
              let toolbarState,
              let session,
              let metaDB = session.metaDB,
              let library = session.library,
              let lvc = libraryViewController ?? (contentViewController as? LibraryViewController) else { return }

        if toolbarState.showAO3FilterSidebar {
            toolbarState.showAO3FilterSidebar = false
        }

        AO3FilterPopupWindowController.toggle(
            anchorWindow: window,
            toolbarState: toolbarState,
            displayController: lvc.displayController,
            dependencies: AO3FilterPopupWindowController.LibraryDependencies(
                metaDB: metaDB,
                library: library,
                ftsLibrary: session.ftsLibrary,
                collectionStore: session.collectionStore
            ),
            visibilityVersion: session.visibilityVersion
        )
    }

    /// In email mode this collapses/expands the split-view sidebar via
    /// `toggleEmailSidebar`. Disabled in List and Activity modes.
    @objc func triggerSidebarToggle() {
        guard toolbarState?.viewMode == .email else { return }
        toolbarState?.toggleEmailSidebar.toggle()
    }

    @objc func performSidebarToggleFromMenu() {
        triggerSidebarToggle()
    }

    @objc func performFindAction(_ sender: Any?) {
        if toolbarState?.viewMode == .email, let currentReaderVC {
            currentReaderVC.performFindAction(sender)
        } else {
            focusSearchField(sender)
        }
    }

    @objc func focusSearchField(_ sender: Any?) {
        guard let searchField = searchToolbarItem?.searchField,
              let window = self.window else { return }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(searchField)
    }

    @objc func focusLibraryList(selectFirstIfEmpty: Bool = true) {
        guard let window = self.window,
              let rootView = contentViewController?.view,
              let tableView = Self.firstDescendantTableView(in: rootView) else { return }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(tableView)
        if selectFirstIfEmpty && tableView.selectedRowIndexes.isEmpty && tableView.numberOfRows > 0 {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
    }

    private static func firstDescendantTableView(in view: NSView) -> NSTableView? {
        if let tableView = view as? NSTableView, !tableView.isHiddenOrHasHiddenAncestor {
            return tableView
        }
        for subview in view.subviews {
            if let found = firstDescendantTableView(in: subview) {
                return found
            }
        }
        return nil
    }

    var libraryViewController: LibraryViewController? {
        window?.contentViewController as? LibraryViewController
    }

    var currentReaderVC: ReaderViewController? {
        libraryViewController?.currentReaderVC
    }

    var currentSelectedBook: CalibreBook? {
        switch toolbarState?.viewMode {
        case .email:
            return currentReaderVC?.activeBook ?? libraryViewController?.activeEmailVC?.selectedBook
        case .list:
            return libraryViewController?.displayController.selectedBook
        case nil:
            return nil
        }
    }

    @objc func showBookInfoAction(_ sender: Any?) {
        showBookInfoSheet()
    }

    func filterLibraryByTag(_ tag: String, field: FilterField) {
        guard let displayController = libraryViewController?.displayController else { return }
        guard !LibraryQueryHelpers.hasCompleteRule(
            field: field,
            value: tag,
            in: displayController.toolbarState.filterExpression
        ) else { return }
        let rule = FilterRuleFactory.tagPillRule(label: tag, field: field)
        displayController.addOrReplaceRule(rule)
    }

    func showBookInfoSheet() {
        guard let window = self.window,
              let currentBook = currentSelectedBook else { return }
        BookInfoPresenter.present(
            book: currentBook,
            ao3Record: currentReaderVC?.activeAO3Metadata,
            session: session,
            in: window,
            onFilterTag: { [weak self] tag, field in
                self?.filterLibraryByTag(tag, field: field)
            },
            onOpenInReader: {
                LibraryRouter.shared.openReaderWindow(book: currentBook)
            }
        )
    }

    /// Called by the Show Annotations menu item (⌘B) when the library window is key.
    @objc func showEmailAnnotationSidebar(_ sender: Any?) {
        if let emailVC = libraryViewController?.activeEmailVC {
            emailVC.showEmailAnnotationSidebar(sender)
        } else {
            toolbarState?.emailReaderSidebarMode = .annotations
            toolbarState?.showEmailReaderSidebar.toggle()
        }
    }

    @objc func showTOCInEmailSidebar(_ sender: Any?) {
        if let emailVC = libraryViewController?.activeEmailVC {
            emailVC.showTOCInEmailSidebar(sender)
        } else {
            toolbarState?.emailReaderSidebarMode = .tableOfContents
            toolbarState?.showEmailReaderSidebar.toggle()
        }
    }

    @objc func showEmailInfoSidebar(_ sender: Any?) {
        if let emailVC = libraryViewController?.activeEmailVC {
            emailVC.showEmailInfoSidebar(sender)
        } else {
            toolbarState?.emailReaderSidebarMode = .info
            toolbarState?.showEmailReaderSidebar.toggle()
        }
    }

}
