// swiftlint:disable file_length type_body_length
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
    private static let toolbarSymbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)

    private weak var toolbarState: LibraryToolbarState?

    /// Exposes `toolbarState` to call sites outside this class — currently
    /// only `AmbrosiaApp.swift`'s `.commands` closure, which has no other way
    /// to reach the active window's toolbar state for the
    /// `View → Open AO3 Style Filter` menu command.
    var toolbarStateForCommands: LibraryToolbarState? { toolbarState }
    private weak var session: LibrarySession?
    private var viewModeControl: NSSegmentedControl?
    private var sortMenuToolbarItem: NSMenuToolbarItem?
    private var exportMenuToolbarItem: NSMenuToolbarItem?
    private var ficCountLabel: NSTextField?
    private var ficCountProgress: AccentIndeterminateBarView?
    private var readCountLabel: NSTextField?
    private var appearanceCancellable: AnyCancellable?
    nonisolated(unsafe) private var windowMoveResizeObservers: [NSObjectProtocol] = []

    // The search toolbar item — kept strongly so we can anchor the popover.
    private var searchToolbarItem: NSSearchToolbarItem?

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

    private var suggestionPanel: NSPanel?
    private var suggestionHostingVC: NSHostingController<SearchSuggestionsView>?
    private var currentSuggestionSections: [SuggestionSection] = []
    private var currentSuggestionHasTrailingWarning: Bool = false
    private var selectedSuggestionIndex: Int?
    nonisolated(unsafe) private var suggestionMouseMonitor: Any?
    nonisolated(unsafe) private var searchDismissMouseMonitor: Any?
    private var filterToolbarItem: NSToolbarItem?
    private let suggestionDebouncer = DebounceTimer(delay: 0.2)
    private var suggestionTask: Task<Void, Never>?
    private var searchCommitTask: Task<Void, Never>?
    private static let countFormatter: NumberFormatter = {
        let fmt = NumberFormatter()
        fmt.numberStyle = .decimal
        return fmt
    }()
    private var suggestionGeneration: Int = 0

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

    nonisolated(unsafe) private var surfacePaletteObserver: NSObjectProtocol?
    nonisolated(unsafe) private var effectiveAppearanceObservation: NSKeyValueObservation?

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

    private func applyLibraryAppearance() {
        let appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
        window?.appearance = appearance
        window?.contentView?.appearance = appearance
        suggestionPanel?.appearance = appearance
        applyLibraryTitlebarTint()
    }

    private func resolvedLibraryIsDark() -> Bool {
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

    private func applyLibraryTitlebarTint() {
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

    private func startObservingAppearance() {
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

    // MARK: - Toolbar setup

    private func configureToolbar(window: NSWindow) {
        let toolbar = NSToolbar(identifier: "LibraryToolbar6")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration  = true
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        updateSidebarToggleVisibility()
        updateFTSSearchToolbarItemVisibility()
        startObservingViewModeForSidebarToggle()
        installWindowMoveResizeObservers(for: window)
        installSearchDismissMouseMonitor()
        scheduleSearchTextObservation()
    }

    // MARK: - NSToolbarDelegate

    private var shouldShowFTSToolbarItem: Bool {
        let hasFTS = ReaderPreferences.shared.enableFullTextSearch && (session?.hasFulltextIndex ?? false)
        let hasPassages = session?.hasPassageIndex ?? false
        return hasFTS || hasPassages
    }

    private func startObservingFTSAvailability() {
        withObservationTracking {
            _ = ReaderPreferences.shared.enableFullTextSearch
            _ = ReaderPreferences.shared.enableSemanticSearch
            _ = session?.activePath
            _ = session?.hasFulltextIndex
            _ = session?.hasSemanticIndex
            _ = session?.passageDB
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateFTSSearchToolbarItemVisibility()
                self?.startObservingFTSAvailability()
            }
        }
    }

    func updateFTSSearchToolbarItemVisibility() {
        guard let toolbar = window?.toolbar else { return }
        let shouldShow = shouldShowFTSToolbarItem
        let isCurrentlyPresent = toolbar.items.contains { $0.itemIdentifier == .libraryFTSSearch }

        if shouldShow && !isCurrentlyPresent {
            if let searchIndex = toolbar.items.firstIndex(where: { $0.itemIdentifier == .librarySearch }) {
                toolbar.insertItem(withItemIdentifier: .libraryFTSSearch, at: searchIndex + 1)
            } else if let filterIndex = toolbar.items.firstIndex(where: { $0.itemIdentifier == .libraryFilter }) {
                toolbar.insertItem(withItemIdentifier: .libraryFTSSearch, at: filterIndex)
            } else {
                toolbar.insertItem(withItemIdentifier: .libraryFTSSearch, at: toolbar.items.count)
            }
        } else if !shouldShow && isCurrentlyPresent {
            if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .libraryFTSSearch }) {
                toolbar.removeItem(at: index)
            }
        }
    }

    private func startObservingViewModeForSidebarToggle() {
        withObservationTracking {
            _ = toolbarState?.viewMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateSidebarToggleVisibility()
                self?.startObservingViewModeForSidebarToggle()
            }
        }
    }

    private func updateSidebarToggleVisibility() {
        guard let toolbar = window?.toolbar else { return }
        let shouldShow = toolbarState?.viewMode == .email
        let existingIndex = toolbar.items.firstIndex { $0.itemIdentifier == .librarySidebarToggle }

        if shouldShow && existingIndex == nil {
            toolbar.insertItem(withItemIdentifier: .librarySidebarToggle, at: 0)
        } else if !shouldShow, let index = existingIndex {
            toolbar.removeItem(at: index)
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var items: [NSToolbarItem.Identifier] = []
        if toolbarState?.viewMode == .email {
            items.append(.librarySidebarToggle)
        }
        items.append(contentsOf: [.libraryTitle, .librarySearch])
        if shouldShowFTSToolbarItem {
            items.append(.libraryFTSSearch)
        }
        items.append(contentsOf: [
            .libraryFilter, .libraryAO3Filter, .librarySort,
            .flexibleSpace,
            .libraryCollections, .libraryActivity, .libraryViewMode
        ])
        return items
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.librarySidebarToggle, .librarySearch, .libraryFTSSearch, .libraryFilter, .libraryAO3Filter, .librarySort,
         .libraryCollections, .libraryReadingGoal, .libraryActivity, .libraryExport,
         .libraryViewMode, .libraryTitle,
         .space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch identifier {

        case .librarySearch:
            let item = NSSearchToolbarItem(itemIdentifier: identifier)
            item.toolTip = "Search library (see Help ▸ Search & Keyboard Reference for syntax)"
            item.resignsFirstResponderWithCancel = false
            item.searchField.delegate = self
            item.searchField.placeholderString = "Search"
            // Action fires on every keypress — we debounce manually in the delegate
            item.searchField.target = self
            item.searchField.action = #selector(searchFieldChanged(_:))
            searchToolbarItem = item
            applyLibraryTitlebarTint()
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.repositionSuggestionPanelIfNeeded() } }
            return item

        case .libraryFTSSearch:
            return makeIconItem(identifier, label: "Search Body Text",
                                image: "doc.text.magnifyingglass",
                                action: #selector(openFTSSearch))

        case .librarySidebarToggle:
            return makeIconItem(identifier, label: "Sidebar",
                                image: "sidebar.left", action: #selector(triggerSidebarToggle))

        case .libraryTitle:
            return makeTitleItem(identifier)

        case .libraryFilter:
            let symbol = (toolbarState?.hasActiveFilter ?? false)
                ? "line.3.horizontal.decrease.circle.fill"
                : "line.3.horizontal.decrease.circle"
            let item = makeIconItem(identifier, label: "Filter",
                                    image: symbol,
                                    action: #selector(toggleFilter))
            filterToolbarItem = item
            return item

        case .libraryAO3Filter:
            let item = makeIconItem(identifier, label: "AO3 Filter",
                                    image: "slider.horizontal.3",
                                    action: #selector(toggleAO3FilterWindow))
            item.toolTip = "AO3 Style Filter (⌥⌘F)"
            return item

        case .librarySort:
            return makeSortItem(identifier)

        case .libraryCollections:
            return makeIconItem(identifier, label: "Collections",
                                image: "books.vertical", action: #selector(showCollections))

        case .libraryReadingGoal:
            return makeIconItem(identifier, label: "Goal",
                                image: "target", action: #selector(showReadingGoal))

        case .libraryActivity:
            let item = makeIconItem(identifier, label: "Activity",
                                    image: "clock.arrow.circlepath", action: #selector(showActivity))
            item.toolTip = "Activity (⌘Y)"
            return item

        case .libraryExport:
            return makeExportMenuItem(identifier)

        case .libraryViewMode:
            return makeViewModeItem(identifier)

        default:
            return nil
        }
    }

    // MARK: - Item builders

    private func makeIconItem(_ identifier: NSToolbarItem.Identifier,
                              label: String, image: String,
                              action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label   = label
        item.toolTip = label
        item.image  = NSImage(systemSymbolName: image, accessibilityDescription: label)?
            .withSymbolConfiguration(Self.toolbarSymbolConfig)
        item.target = self
        item.action = action
        return item
    }

    private func scheduleSearchTextObservation() {
        withObservationTracking {
            _ = toolbarState?.searchText
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self, let toolbarState = self.toolbarState else { return }
                if self.searchToolbarItem?.searchField.stringValue != toolbarState.searchText {
                    self.searchToolbarItem?.searchField.stringValue = toolbarState.searchText
                }
                self.scheduleSearchTextObservation()
            }
        }
    }

    private func makeExportMenuItem(_ identifier: NSToolbarItem.Identifier) -> NSMenuToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: identifier)
        item.label   = "Export"
        item.toolTip = "Export library"
        item.image = NSImage(systemSymbolName: "square.and.arrow.up",
                             accessibilityDescription: "Export")?.withSymbolConfiguration(Self.toolbarSymbolConfig)
        item.showsIndicator = true
        item.menu = makeExportMenu()
        exportMenuToolbarItem = item
        return item
    }

    private func makeExportMenu() -> NSMenu {
        let menu = NSMenu()

        let csvItem = NSMenuItem(title: "Export CSV…", action: #selector(triggerCSVExport), keyEquivalent: "")
        csvItem.target = self
        menu.addItem(csvItem)

        let epubItem = NSMenuItem(title: "Export EPUBs…", action: #selector(triggerEPUBExport), keyEquivalent: "")
        epubItem.target = self
        menu.addItem(epubItem)

        let annotationItem = NSMenuItem(title: "Export Annotations…", action: #selector(triggerAnnotationExport), keyEquivalent: "")
        annotationItem.target = self
        menu.addItem(annotationItem)

        menu.addItem(NSMenuItem.separator())

        let feedItem = NSMenuItem(title: "RSS Feed Server…", action: #selector(showRSSPanel), keyEquivalent: "")
        feedItem.target = self
        menu.addItem(feedItem)

        return menu
    }

    private func refreshExportMenu() {
        exportMenuToolbarItem?.menu = makeExportMenu()
    }

    private func makeSortItem(_ identifier: NSToolbarItem.Identifier) -> NSMenuToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: identifier)
        item.label   = "Sort"
        item.toolTip = "Sort order"
        item.image = NSImage(systemSymbolName: "arrow.up.arrow.down",
                             accessibilityDescription: "Sort")?.withSymbolConfiguration(Self.toolbarSymbolConfig)
        item.showsIndicator = true

        let menu = NSMenu()
        for field in SortField.userFacingCases {
            let mi = NSMenuItem(title: field.label,
                                action: #selector(sortMenuItemSelected(_:)),
                                keyEquivalent: "")
            mi.target = self
            mi.representedObject = field
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        let reshuffleItem = NSMenuItem(title: "Reshuffle", action: #selector(reshuffleSort), keyEquivalent: "")
        reshuffleItem.target = self
        menu.addItem(reshuffleItem)
        menu.addItem(.separator())
        let asc  = NSMenuItem(title: "Ascending", action: #selector(setSortAscending), keyEquivalent: "")
        let desc = NSMenuItem(title: "Descending", action: #selector(setSortDescending), keyEquivalent: "")
        asc.target  = self
        desc.target = self
        menu.addItem(asc)
        menu.addItem(desc)
        menu.delegate = self
        item.menu = menu
        sortMenuToolbarItem = item
        return item
    }

    // MARK: - NSMenuDelegate (sort menu)

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === sortMenuToolbarItem?.menu else { return }
        let current = toolbarState?.sortField
        let isRandom = current == .random
        let hasKudos = session?.hasKudosData ?? false
        let hasSearch = !(searchToolbarItem?.searchField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
            || !(toolbarState?.searchText.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
            || (toolbarState?.hasActiveFilter ?? false)

        for item in menu.items {
            if let field = item.representedObject as? SortField {
                item.state = (field == current) ? .on : .off
                if field == .kudos {
                    item.isEnabled = hasKudos
                    item.toolTip = hasKudos ? nil : "No kudos data available for this library"
                } else if field == .relevance {
                    item.isHidden = !hasSearch
                    item.isEnabled = hasSearch
                    item.toolTip = hasSearch ? "Sort by relevance to current search" : nil
                }
            }
        }
        // Enable/disable Ascending/Descending based on whether sort is random
        for item in menu.items where item.action == #selector(setSortAscending) || item.action == #selector(setSortDescending) {
            item.isEnabled = !isRandom
        }
    }

    // MARK: - NSToolbarItemValidation

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.itemIdentifier == .libraryFTSSearch {
            return shouldShowFTSToolbarItem
        }
        if item.itemIdentifier == .librarySidebarToggle {
            return toolbarState?.viewMode == .email
        }
        return true
    }

    // MARK: - NSMenuItemValidation

    private static let readerMenuActions: Set<Selector> = [
        #selector(showBookInfoAction(_:)),
        #selector(toggleLikeCurrentWork(_:)),
        #selector(toggleReadLaterCurrentWork(_:)),
        #selector(goToPreviousPageAction(_:)),
        #selector(goToNextPageAction(_:)),
        #selector(previousChapterAction(_:)),
        #selector(nextChapterAction(_:)),
        #selector(toggleFindBarAction(_:)),
        #selector(findNextAction(_:)),
        #selector(findPreviousAction(_:)),
        #selector(addAnnotation(_:)),
        #selector(toggleReadingMode(_:)),
        #selector(goToBeginningOfWorkAction(_:)),
        #selector(goToEndOfWorkAction(_:))
    ]

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(openFTSSearch) {
            return shouldShowFTSToolbarItem
        }
        if menuItem.action == #selector(reshuffleSort) {
            return toolbarState?.sortField == .random
        }
        guard let action = menuItem.action else { return true }
        if Self.readerMenuActions.contains(action) {
            guard toolbarState?.viewMode == .email, let currentReaderVC else {
                return false
            }
            if action == #selector(goToPreviousPageAction(_:)) {
                return currentReaderVC.canGoPrevious
            }
            if action == #selector(goToNextPageAction(_:)) {
                return currentReaderVC.canGoNext
            }
            if action == #selector(previousChapterAction(_:)) {
                return currentReaderVC.canGoPreviousChapter
            }
            if action == #selector(nextChapterAction(_:)) {
                return currentReaderVC.canGoNextChapter
            }
            return true
        }
        return true
    }

    /// SF Symbol images never legitimately fail to resolve for the fixed,
    /// known-good names used in this app, but `NSImage(systemSymbolName:)`
    /// and `withSymbolConfiguration` are still Optional APIs (symbol
    /// availability does vary across macOS versions). Falls back to a blank
    /// image rather than force-unwrapping, matching this file's other
    /// toolbar-image call sites (see `makeButtonItem`).
    private func toolbarSegmentImage(systemSymbolName: String, accessibilityDescription: String) -> NSImage {
        NSImage(systemSymbolName: systemSymbolName, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(Self.toolbarSymbolConfig) ?? NSImage()
    }

    private func makeViewModeItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let seg = NSSegmentedControl(
            images: [
                toolbarSegmentImage(systemSymbolName: "list.bullet", accessibilityDescription: "List View"),
                toolbarSegmentImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "Split Reading View")
            ],
            trackingMode: .selectOne,
            target: self,
            action: #selector(viewModeSegmentChanged(_:))
        )
        seg.setToolTip("List View", forSegment: 0)
        seg.setToolTip("Split Reading View", forSegment: 1)
        seg.selectedSegment = 0
        viewModeControl = seg
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "View"
        item.view  = seg
        return item
    }

    private func makeTitleItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let ficLabel = NSTextField(labelWithString: "")
        ficLabel.font      = NSFont.systemFont(ofSize: 12, weight: .semibold)
        ficLabel.textColor = .labelColor
        ficLabel.alignment = .left
        ficLabel.setContentHuggingPriority(.required, for: .vertical)
        ficLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        let progress = AccentIndeterminateBarView()
        progress.isHidden = true
        progress.setAccessibilityLabel("Updating library results")
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.heightAnchor.constraint(equalToConstant: 4).isActive = true

        let stack = NSStackView(views: [ficLabel, progress])
        stack.orientation = .vertical
        stack.alignment   = .leading
        stack.spacing     = 1
        stack.setHuggingPriority(.required, for: .vertical)
        stack.setContentCompressionResistancePriority(.required, for: .vertical)
        stack.frame = NSRect(x: 0, y: 0, width: 140, height: 28)

        ficCountLabel = ficLabel
        ficCountProgress = progress
        progress.widthAnchor.constraint(equalToConstant: 120).isActive = true
        updateCountLabel()

        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Library"
        item.view  = stack
        stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        stack.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive    = true
        return item
    }

    private func updateCountLabel() {
        guard let ts = toolbarState, let sess = session else { return }
        let isApplying = ts.isApplyingLibraryFilter || ts.pendingFullTextSearch != nil || ts.isFilterCountPending
        ficCountLabel?.isHidden = isApplying
        ficCountProgress?.isHidden = !isApplying
        if isApplying {
            ficCountProgress?.startAnimation(nil)
            return
        }
        ficCountProgress?.stopAnimation(nil)
        if let status = sess.extractionProgress.statusText {
            ficCountLabel?.stringValue = status
            return
        }
        let count: Int
        if let result = ts.activeFilterResult {
            guard let knownCount = result.totalCount else {
                // isFilterCountPending above already covers the normal
                // "count not back yet" case; this is just a defensive
                // fallback so we never render stale placeholder text.
                ficCountProgress?.isHidden = false
                ficCountProgress?.startAnimation(nil)
                ficCountLabel?.isHidden = true
                return
            }
            count = knownCount
        } else {
            count = sess.totalCount
        }
        let formatted = Self.countFormatter.string(from: NSNumber(value: count)) ?? "\(count)"
        ficCountLabel?.stringValue = count == 1 ? "1 work" : "\(formatted) works"
    }

    private func startObservingViewMode() {
        syncViewModeSegment()
        withObservationTracking {
            _ = toolbarState?.viewMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncViewModeSegment()
                self.startObservingViewMode()
            }
        }
    }

    private func syncViewModeSegment() {
        guard let mode = toolbarState?.viewMode else { return }
        let segment: Int
        switch mode {
        case .list: segment = 0
        case .email: segment = 1
        }
        if viewModeControl?.selectedSegment != segment {
            viewModeControl?.selectedSegment = segment
        }
    }

    private func startObservingFilterIconState() {
        withObservationTracking {
            _ = toolbarState?.hasActiveFilter
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let active = self.toolbarState?.hasActiveFilter ?? false
                let symbol = active
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
                self.filterToolbarItem?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Filter")?
                    .withSymbolConfiguration(Self.toolbarSymbolConfig)
                self.startObservingFilterIconState()
            }
        }
    }

    private func startObservingCounts() { scheduleCounting() }

    private func scheduleCounting() {
        withObservationTracking {
            _ = toolbarState?.activeFilterResult?.totalCount
            _ = toolbarState?.activeFilterResult?.isSQLBacked
            _ = toolbarState?.isApplyingLibraryFilter
            _ = toolbarState?.pendingFullTextSearch
            _ = session?.totalCount
            _ = session?.extractionProgress.completed
            _ = session?.extractionProgress.total
            _ = session?.extractionProgress.isRunning
        } onChange: {
            Task { @MainActor [weak self] in
                self?.updateCountLabel()
                self?.scheduleCounting()
            }
        }
    }

    // MARK: - NSSearchFieldDelegate

    /// Called on every keypress via the field's action (target/action set above).
    /// The field text is a draft until Return or a suggestion is selected.
    /// `toolbarState.searchText` is the committed query observed by the list,
    /// so writing each edit there starts result paging while the user types.
    @objc private func searchFieldChanged(_ sender: NSSearchField) {
        let text = sender.stringValue
        if text.isEmpty {
            closeSuggestionPanel()
            // Clearing the field is an explicit request to clear the committed
            // search; nonempty draft text remains uncommitted until Return or
            // an autocomplete row is chosen.
            toolbarState?.searchText = ""
        } else {
            suggestionDebouncer.schedule { [weak self] in
                self?.refreshSuggestions(for: text)
            }
        }
    }

    /// Called when the user presses Return in the search field.
    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        let flatSuggestions = currentSuggestionSections.flatMap(\.suggestions)
        let panelOpen = suggestionPanel?.isVisible == true && !flatSuggestions.isEmpty

        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if panelOpen, let idx = selectedSuggestionIndex, flatSuggestions.indices.contains(idx) {
                commitSuggestion(flatSuggestions[idx])
                return true
            }
            commitCurrentSearchText()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if suggestionPanel?.isVisible == true {
                closeSuggestionPanel()
                return true
            }
            return false  // let NSSearchToolbarItem handle the Cancel button normally
        }
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            if panelOpen {
                let next = selectedSuggestionIndex.map { ($0 + 1) % flatSuggestions.count } ?? 0
                selectedSuggestionIndex = next
                refreshSuggestionPanelView()
                return true
            }
            focusLibraryList(selectFirstIfEmpty: true)
            return true
        }
        if commandSelector == #selector(NSResponder.moveUp(_:)), panelOpen {
            let prev = selectedSuggestionIndex.map { ($0 - 1 + flatSuggestions.count) % flatSuggestions.count } ?? (flatSuggestions.count - 1)
            selectedSuggestionIndex = prev
            refreshSuggestionPanelView()
            return true
        }
        return false
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        if sender.stringValue.trimmingCharacters(in: .whitespaces).isEmpty && !(toolbarState?.hasActiveFilter ?? false) {
            toolbarState?.clearRelevanceSortIfNeeded()
        }
        // Delay so a panel row click fires before we close.
        // mouseUp on the NSPanel row arrives ~50 ms after endSearching.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.closeSuggestionPanel()
        }
    }

    // MARK: - Commit: search text → filter rule or live search

    /// Called when the user presses Return. If the text is a recognised scoped
    /// filter prefix the whole value is committed as a FilterRule and the field
    /// is cleared. Otherwise the text stays in the field for live title/fulltext search.
    private func commitCurrentSearchText() {
        guard let field = searchToolbarItem?.searchField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { closeSuggestionPanel(); return }

        let metaDB = session?.metaDB

        // Multi-token scoped search check (e.g. "author:Alice tag:Romance")
        let multiQuery = SearchQueryParser.parseMultiToken(text)
        let totalScopedCount = multiQuery.tagTerms.count + multiQuery.authorTerms.count
            + multiQuery.titleTerms.count + multiQuery.seriesTerms.count + multiQuery.statusTerms.count

        searchCommitTask?.cancel()
        if totalScopedCount > 1 && multiQuery.plainTerms.isEmpty {
            let committedText = text
            searchCommitTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let rules = await multiQuery.asFilterRules { tag in
                    if let metaDB {
                        return await metaDB.canonicalTerm(for: tag)
                    }
                    return tag
                }
                guard !Task.isCancelled,
                      session?.metaDB === metaDB,
                      self.searchToolbarItem?.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == committedText else {
                    return
                }
                if !rules.isEmpty {
                    self.toolbarState?.suppressNextSearchTextReload()
                    self.clearSearchField()
                    for rule in rules {
                        self.commitFilterRule(rule)
                    }
                }
                self.focusLibraryList(selectFirstIfEmpty: false)
                self.closeSuggestionPanel()
            }
            return
        }

        let query = SearchQueryParser.parse(text)

        // If the query is a single tag term, resolve the canonical form before
        // building the FilterRule. This was previously done synchronously inside
        // asSingleFilterRule via AO3TagSearchResolver (Invariant 10 violation).
        if query.tagTerms.count == 1, let metaDB {
            let committedText = text
            searchCommitTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let resolved = await metaDB.canonicalTerm(for: query.tagTerms[0])
                guard !Task.isCancelled,
                      session?.metaDB === metaDB,
                      self.searchToolbarItem?.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == committedText else {
                    return
                }
                if let rule = query.asSingleFilterRule(resolvedTagTerm: resolved) {
                    LibraryFilterDebug.log("commit.scopedSearch", [
                        "field": rule.field.rawValue,
                        "op": rule.op.rawValue,
                        "value": rule.value
                    ])
                    self.toolbarState?.suppressNextSearchTextReload()
                    self.clearSearchField()
                    self.commitFilterRule(rule)
                }
                self.focusLibraryList(selectFirstIfEmpty: false)
                self.closeSuggestionPanel()
            }
            return
        }

        if let rule = query.asSingleFilterRule() {
            // Scoped token: add as filter rule and clear the search field
            LibraryFilterDebug.log("commit.scopedSearch", [
                "field": rule.field.rawValue,
                "op": rule.op.rawValue,
                "value": rule.value
            ])
            toolbarState?.suppressNextSearchTextReload()
            clearSearchField()
            commitFilterRule(rule)
        } else {
            // Plain text, semantic, or fulltext: commit the draft query.
            toolbarState?.searchText = text
        }

        closeSuggestionPanel()
        focusLibraryList(selectFirstIfEmpty: false)
    }

    /// Commits a suggestion row tap: always produces a filter rule and clears the field.
    private func commitSuggestion(_ suggestion: SearchSuggestion) {
        if suggestion.kind == .semantic {
            let semanticQuery = FilterRuleFactory.semanticQueryString(for: suggestion.value)
            searchToolbarItem?.searchField.stringValue = semanticQuery
            toolbarState?.searchText = semanticQuery
            focusLibraryList(selectFirstIfEmpty: false)
            closeSuggestionPanel()
            return
        }

        searchCommitTask?.cancel()
        let metaDB = session?.metaDB
        searchCommitTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let rule = await FilterRuleFactory.rule(for: suggestion, metaDB: metaDB) else { return }
            guard !Task.isCancelled, session?.metaDB === metaDB else { return }
            LibraryFilterDebug.log("commit.suggestion", [
                "kind": "\(suggestion.kind)",
                "value": suggestion.value,
                "field": rule.field.rawValue,
                "op": rule.op.rawValue
            ])
            self.toolbarState?.suppressNextSearchTextReload()
            self.clearSearchField()
            self.commitFilterRule(rule)
            self.focusLibraryList(selectFirstIfEmpty: false)
            self.closeSuggestionPanel()
        }
    }

    /// Delivers a FilterRule to the active content view via the registered handler.
    private func commitFilterRule(_ rule: FilterRule) {
        toolbarState?.filterCommitHandler?(rule)
    }

    private func clearSearchField() {
        searchCommitTask?.cancel()
        searchCommitTask = nil
        searchToolbarItem?.searchField.stringValue = ""
        toolbarState?.searchText = ""
    }

    // MARK: - Suggestion panel

    private func refreshSuggestions(for text: String) {
        suggestionTask?.cancel()
        guard let library = session?.library else { closeSuggestionPanel(); return }
        let hasTrailingPrefixWarning = SearchQueryParser.parse(text).hasTrailingPrefixWarning
        let hasFulltext = shouldShowFTSToolbarItem
        let hasSemantic = ReaderPreferences.shared.enableSemanticSearch && (session?.hasSemanticIndex ?? false)
        suggestionGeneration += 1
        let gen = suggestionGeneration
        suggestionTask = Task { @MainActor [weak self] in
            let sections = await computeSectionedSuggestions(
                for: text,
                library: library,
                hasFulltext: hasFulltext,
                hasSemantic: hasSemantic
            )
            guard !Task.isCancelled, let self, gen == self.suggestionGeneration else { return }
            if sections.allSatisfy({ $0.suggestions.isEmpty }) && !hasTrailingPrefixWarning {
                self.closeSuggestionPanel()
            } else {
                self.showSuggestionPanel(sections: sections, hasTrailingPrefixWarning: hasTrailingPrefixWarning)
            }
        }
    }

    private func refreshSuggestionPanelView() {
        guard let vc = suggestionHostingVC else { return }
        vc.rootView = SearchSuggestionsView(
            sections: currentSuggestionSections,
            showsTrailingPrefixWarning: currentSuggestionHasTrailingWarning,
            selectedIndex: selectedSuggestionIndex
        ) { [weak self] suggestion in
            self?.commitSuggestion(suggestion)
        }
    }

    private func showSuggestionPanel(sections: [SuggestionSection], hasTrailingPrefixWarning: Bool = false) {
        guard let searchField = searchToolbarItem?.searchField,
              let parentWindow = window else { return }

        currentSuggestionSections = sections
        currentSuggestionHasTrailingWarning = hasTrailingPrefixWarning
        selectedSuggestionIndex = nil

        let view = SearchSuggestionsView(
            sections: sections,
            showsTrailingPrefixWarning: hasTrailingPrefixWarning,
            selectedIndex: selectedSuggestionIndex
        ) { [weak self] suggestion in
            self?.commitSuggestion(suggestion)
        }

        // Update content in-place if already visible — avoids flicker on each keystroke.
        if let panel = suggestionPanel, panel.isVisible, let vc = suggestionHostingVC {
            vc.rootView = view
            DispatchQueue.main.async { [weak self, weak panel] in
                MainActor.assumeIsolated {
                    guard let panel else { return }
                    self?.repositionPanel(panel)
                }
            }
            return
        }

        // Build hosting controller
        let vc = NSHostingController(rootView: view)
        vc.view.frame = NSRect(x: 0, y: 0, width: 320, height: 200)
        vc.view.layoutSubtreeIfNeeded()
        let fittingSize = vc.sizeThatFits(in: NSSize(width: 360, height: 600))

        // NSPanel with .nonactivatingPanel never steals key focus.
        // The search field stays first responder throughout the suggestion lifecycle.
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: fittingSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
        panel.contentViewController = vc
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu

        // No layer clipping needed — the SwiftUI content draws its own
        // rounded-rectangle background with material and border.
        vc.view.wantsLayer = true
        vc.view.layer?.backgroundColor = CGColor.clear

        suggestionHostingVC = vc
        suggestionPanel = panel

        repositionPanel(panel)

        // Attach as child so it follows the parent window and hides on miniaturise.
        parentWindow.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        installSuggestionMouseMonitor()

        // Restore first responder. orderFront can shift the key window on first show.
        // After makeFirstResponder, NSSearchField selects-all by default — move the
        // insertion point to end of string so the next keystroke appends rather than
        // replacing the whole query.
        parentWindow.makeFirstResponder(searchField)
        if let editor = searchField.currentEditor() {
            let end = (searchField.stringValue as NSString).length
            editor.selectedRange = NSRange(location: end, length: 0)
        }
    }

    /// Positions the panel immediately below the visible search toolbar item.
    private func repositionPanel(_ panel: NSPanel) {
        guard let anchor = searchPanelAnchorView(),
              let anchorWindow = anchor.window else { return }
        anchor.layoutSubtreeIfNeeded()
        anchorWindow.layoutIfNeeded()
        let anchorFrameInWindow = anchor.convert(anchor.bounds, to: nil)
        let anchorFrameOnScreen = anchorWindow.convertToScreen(anchorFrameInWindow)
        let size: NSSize
        if let vc = suggestionHostingVC {
            let fitting = vc.sizeThatFits(in: NSSize(width: 360, height: 600))
            size = NSSize(width: max(fitting.width, anchorFrameOnScreen.width), height: fitting.height)
        } else {
            size = NSSize(width: max(panel.frame.width, anchorFrameOnScreen.width), height: panel.frame.height)
        }
        // Fall back to the screen under the anchor's own point rather than
        // NSScreen.main (the key screen), since anchorWindow.screen can be
        // transiently nil independent of which screen the anchor is
        // actually on.
        let screenFrame = anchorWindow.screen?.visibleFrame
            ?? Self.screen(containing: anchorFrameOnScreen.origin)?.visibleFrame
            ?? anchorFrameOnScreen
        let proposedX = anchorFrameOnScreen.minX
        let clampedX = min(max(proposedX, screenFrame.minX), max(screenFrame.minX, screenFrame.maxX - size.width))

        // Prefer the panel below the anchor (standard autocomplete UX). If
        // there isn't ~size.height of room below, flip it above the anchor
        // instead of clamping into overlap with the anchor itself. Only
        // clamp into the screen's vertical bounds as a last resort, when
        // neither placement fully fits (a screen shorter than the panel).
        let belowY = anchorFrameOnScreen.minY - size.height - 4
        let aboveY = anchorFrameOnScreen.maxY + 4
        let y: CGFloat
        if belowY >= screenFrame.minY {
            y = belowY
        } else if aboveY + size.height <= screenFrame.maxY {
            y = aboveY
        } else {
            y = min(max(belowY, screenFrame.minY), max(screenFrame.minY, screenFrame.maxY - size.height))
        }
        let origin = NSPoint(x: clampedX, y: y)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// The screen whose frame contains the given point, if any.
    private static func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    }

    private func searchPanelAnchorView() -> NSView? {
        if let searchField = searchToolbarItem?.searchField,
           let toolbarItemView = searchField.superview,
           toolbarItemView.window != nil {
            return toolbarItemView
        }
        if let searchField = searchToolbarItem?.searchField, searchField.window != nil {
            return searchField
        }
        return nil
    }

    private func repositionSuggestionPanelIfNeeded() {
        guard let panel = suggestionPanel, panel.isVisible else { return }
        repositionPanel(panel)
    }

    private func installWindowMoveResizeObservers(for window: NSWindow) {
        removeWindowMoveResizeObservers()
        let center = NotificationCenter.default
        let notifications: [Notification.Name] = [
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification
        ]
        windowMoveResizeObservers = notifications.map { name in
            center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.repositionSuggestionPanelIfNeeded() }
            }
        }
    }

    nonisolated private func removeWindowMoveResizeObservers() {
        let center = NotificationCenter.default
        windowMoveResizeObservers.forEach { center.removeObserver($0) }
        windowMoveResizeObservers = []
    }

    private func closeSuggestionPanel() {
        suggestionTask?.cancel()
        suggestionTask = nil
        if let panel = suggestionPanel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        suggestionPanel = nil
        suggestionHostingVC = nil
        removeSuggestionMouseMonitor()
    }

    private func installSuggestionMouseMonitor() {
        guard suggestionMouseMonitor == nil else { return }
        suggestionMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.suggestionPanel != nil else { return event }
            if self.eventHitsSearchSuggestions(event) {
                return event
            }
            self.closeSuggestionPanel()
            return event
        }
    }

    nonisolated private func removeSuggestionMouseMonitor() {
        if let monitor = suggestionMouseMonitor {
            NSEvent.removeMonitor(monitor)
            suggestionMouseMonitor = nil
        }
    }

    private func installSearchDismissMouseMonitor() {
        guard searchDismissMouseMonitor == nil else { return }
        searchDismissMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self,
                  let window = self.window,
                  event.window === window,
                  let searchField = self.searchToolbarItem?.searchField else {
                return event
            }
            let editor = searchField.currentEditor()
            let isSearchFocused = (window.firstResponder === searchField) || (editor != nil && window.firstResponder === editor)
            guard isSearchFocused else { return event }

            if self.eventHitsSearchSuggestions(event) {
                return event
            }
            window.makeFirstResponder(nil)
            return event
        }
    }

    nonisolated private func removeSearchDismissMouseMonitor() {
        if let monitor = searchDismissMouseMonitor {
            NSEvent.removeMonitor(monitor)
            searchDismissMouseMonitor = nil
        }
    }

    private func eventHitsSearchSuggestions(_ event: NSEvent) -> Bool {
        if event.window === suggestionPanel {
            return true
        }
        guard let searchField = searchToolbarItem?.searchField,
              event.window === searchField.window else {
            return false
        }
        let point = searchField.convert(event.locationInWindow, from: nil)
        return searchField.bounds.contains(point)
    }

    // MARK: - Other toolbar actions

    @objc private func openFTSSearch() {
        FTSSearchResultsWindowController.show()
    }

    @objc private func toggleFilter() {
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
                AppDelegate.shared?.openReaderWindow(book: currentBook)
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

    // MARK: - Embedded Reader Action Forwarding

    @objc func toggleReadingMode(_ sender: Any?) {
        currentReaderVC?.toggleReadingMode(sender)
    }

    @objc func addAnnotation(_ sender: Any?) {
        currentReaderVC?.addAnnotation(sender)
    }

    @objc func toggleFindBarAction(_ sender: Any?) {
        currentReaderVC?.toggleFindBarAction(sender)
    }

    @objc func findNextAction(_ sender: Any?) {
        currentReaderVC?.findNextAction(sender)
    }

    @objc func findPreviousAction(_ sender: Any?) {
        currentReaderVC?.findPreviousAction(sender)
    }

    @objc func toggleLikeCurrentWork(_ sender: Any?) {
        if let currentReaderVC {
            currentReaderVC.toggleLikeCurrentWork(sender)
        } else if let book = currentSelectedBook, let session {
            CollectionAssignment.toggleLiked(calibreIDs: [book.id], session: session)
        }
    }

    @objc func toggleReadLaterCurrentWork(_ sender: Any?) {
        if let currentReaderVC {
            currentReaderVC.toggleReadLaterCurrentWork(sender)
        } else if let book = currentSelectedBook, let session {
            CollectionAssignment.toggleReadLater(calibreIDs: [book.id], session: session)
        }
    }

    @objc func goToNextPageAction(_ sender: Any?) {
        currentReaderVC?.goToNextPageAction(sender)
    }

    @objc func goToPreviousPageAction(_ sender: Any?) {
        currentReaderVC?.goToPreviousPageAction(sender)
    }

    @objc func nextChapterAction(_ sender: Any?) {
        currentReaderVC?.nextChapterAction(sender)
    }

    @objc func previousChapterAction(_ sender: Any?) {
        currentReaderVC?.previousChapterAction(sender)
    }

    @objc func goToBeginningOfWorkAction(_ sender: Any?) {
        currentReaderVC?.goToBeginningOfWorkAction(sender)
    }

    @objc func goToEndOfWorkAction(_ sender: Any?) {
        currentReaderVC?.goToEndOfWorkAction(sender)
    }

    @objc func showCollections() { showCollectionsSheet() }
    @objc func showReadingGoal() { showReadingGoalSheet() }
    @objc func showActivity() { showActivityWindow() }
    @objc func showErrorLog() { showErrorLogSheet() }

    private func startObservingFilterDrawer() {
        withObservationTracking {
            _ = toolbarState?.showFilterDrawer
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.toolbarState?.showFilterDrawer == true {
                    self.showFilterDrawerSheet()
                } else {
                    self.dismissAttachedSheet()
                }
                self.startObservingFilterDrawer()
            }
        }
    }

    @MainActor
    func showFilterDrawerSheet() {
        guard let toolbarState,
              let session,
              let displayController = libraryViewController?.displayController else { return }
        presentSwiftUISheet(
            FilterDrawerView(
                expression: Binding(
                    get: { toolbarState.filterExpression },
                    set: { toolbarState.filterExpression = $0 }
                ),
                onApply: {
                    displayController.applyFilterRules()
                },
                onClear: {
                    if toolbarState.filterExpression.hasCompleteRules {
                        displayController.applyFilterRules()
                    } else {
                        displayController.clearAllFilters()
                    }
                },
                onDismiss: { [weak self] in
                    self?.toolbarState?.showFilterDrawer = false
                    self?.dismissAttachedSheet()
                }
            )
            .environment(toolbarState)
            .environment(session),
            onEnd: { [weak self] in
                self?.toolbarState?.showFilterDrawer = false
            }
        )
    }

    @MainActor
    func showCollectionsSheet() {
        guard let session else { return }
        CollectionsWindowController.show(session: session) { [weak self] collectionName in
            guard let self else { return }
            let lvc = self.libraryViewController ?? (self.contentViewController as? LibraryViewController)
            lvc?.displayController.addOrReplaceRule(
                FilterRule(field: .collection, op: .equals, value: collectionName)
            )
        }
    }

    @MainActor
    func showReadingGoalSheet() {
        guard let session else { return }
        ReadingGoalWindowController.show(session: session)
    }

    @MainActor
    func showActivityWindow() {
        guard let session else { return }
        ActivityWindowController.show(
            session: session,
            onApplySearch: { [weak self] searchText, filterExpression in
                guard let self, let toolbarState = self.toolbarState else { return }
                toolbarState.searchText = searchText
                toolbarState.filterExpression = filterExpression
                let lvc = self.libraryViewController ?? (self.contentViewController as? LibraryViewController)
                lvc?.displayController.applyFilterRules()
                self.window?.makeKeyAndOrderFront(nil)
            },
            onFilterTag: { [weak self] tagValue, field in
                guard let self else { return }
                let lvc = self.libraryViewController ?? (self.contentViewController as? LibraryViewController)
                lvc?.displayController.addOrReplaceRule(
                    FilterRule(field: field, op: .equals, value: tagValue)
                )
                self.window?.makeKeyAndOrderFront(nil)
            }
        )
    }

    @MainActor
    func showErrorLogSheet() {
        guard let session else { return }
        presentSwiftUISheet(
            ErrorLogView(
                onDismiss: { [weak self] in
                    self?.dismissAttachedSheet()
                }
            )
            .environment(session)
        )
    }
    @objc func triggerCSVExport() { toolbarState?.triggerExport      = true }
    @objc func triggerEPUBExport() { toolbarState?.triggerEPUBExport  = true }
    @objc func triggerAnnotationExport() { toolbarState?.triggerAnnotationExport = true }
    @objc func showDuplicateManager() {
        LibraryHealthWindowController.show(tab: .duplicates)
    }

    @objc func showLibraryHealth() {
        LibraryHealthWindowController.show()
    }
    @objc func showRSSPanel() {
        guard let session else { return }

        if session.feedServer?.isRunning == true {
            // Server already running — go straight to Manage Feeds.
            guard let feedServer = session.feedServer else { return }
            showManageFeedsSheet(feedServer: feedServer)
        } else {
            // Show the warning/confirmation sheet before starting.
            showRSSWarningSheet()
        }
    }

    @MainActor
    private func showRSSWarningSheet() {
        presentSwiftUISheet(
            RSSPublishWarningView(
                onPublish: { [weak self] in
                    guard let self, let session = self.session else { return }
                    self.dismissAttachedSheet()
                    Task { @MainActor in
                        await session.startFeedServerAndWaitUntilListening()
                        guard let feedServer = session.feedServer else { return }
                        self.showManageFeedsSheet(feedServer: feedServer)
                    }
                },
                onCancel: { [weak self] in
                    self?.dismissAttachedSheet()
                }
            )
        )
    }

    @MainActor
    private func showManageFeedsSheet(feedServer: LocalFeedServer) {
        Task { @MainActor [weak self] in
            let collections = await feedServer.collectionList()
            guard let self, self.window?.isVisible == true, self.window?.attachedSheet == nil else { return }
            let baseURL = feedServer.localNetworkURLSync ?? "http://localhost:\(feedServer.port)"
            let libHash = self.session?.activePath.map { libraryHash(for: URL(fileURLWithPath: $0)) } ?? ""
            let snapshot = CurrentSearchSnapshot.load(libraryHash: libHash)

            self.presentSwiftUISheet(
                ManageFeedsView(
                    collections: collections,
                    baseURL: baseURL,
                    hasSearchSnapshot: snapshot != nil,
                    snapshotLabel: snapshot?.label,
                    onPublishSearch: { [weak self] in
                        Task { await self?.publishCurrentSearchSnapshot() }
                    },
                    onExportOPML: { [weak self] anchorView in
                        guard let self else { return }
                        self.exportOPML(feedServer: feedServer, anchorView: anchorView)
                    },
                    onSaveOPML: { [weak self] in
                        guard let self else { return }
                        self.saveOPML(feedServer: feedServer)
                    },
                    onStopServer: { [weak self] in
                        self?.dismissAttachedSheet()
                        self?.session?.stopFeedServer()
                        self?.refreshExportMenu()
                    },
                    onDone: { [weak self] in
                        self?.dismissAttachedSheet()
                    }
                )
            )
        }
    }

    /// Builds the calibre IDs and label for the current search, writing a
    /// frozen snapshot to UserDefaults so `/feed/search.xml` serves it.
    /// Called from ManageFeedsView when the user clicks "Publish Current Search".
    private func publishCurrentSearchSnapshot() async {
        guard let session else { return }
        let label: String
        if let ts = toolbarState, !ts.searchText.isEmpty {
            label = ts.searchText
        } else if let ts = toolbarState, ts.filterExpression.hasCompleteRules {
            label = FilterSummary.humanReadable(expression: ts.filterExpression)
        } else {
            label = "All books"
        }
        let ids: [Int]
        if let result = toolbarState?.activeFilterResult {
            if result.isSQLBacked {
                let searchQuery = toolbarState?.searchText.isEmpty == false
                    ? SearchQueryParser.parse(toolbarState?.searchText ?? "")
                    : SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: [])
                ids = await session.library?.fetchAllMatchingIDs(query: searchQuery, filter: toolbarState?.filterExpression, restrictIDs: nil) ?? []
            } else {
                ids = result.calibreIDs
            }
        } else {
            let searchQuery = toolbarState?.searchText.isEmpty == false
                ? SearchQueryParser.parse(toolbarState?.searchText ?? "")
                : SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: [])
            ids = await session.library?.fetchAllMatchingIDs(query: searchQuery, filter: nil, restrictIDs: nil) ?? []
        }
        let libHash = session.activePath.map { libraryHash(for: URL(fileURLWithPath: $0)) } ?? ""
        // §SeriesGrouping Phase 3: this is the same fetchAllMatchingIDs raw
        // result the paging methods used to publish ungrouped — a match on
        // a non-leading series member would previously publish that one
        // book with no series context, instead of the whole series. Expand
        // it the same way Phase 1 does for the in-app paging paths, so
        // /feed/search.xml's grouping (in groupedDisplayUnits) has the full
        // membership to work with once it also switches to this ID set's
        // expanded form.
        let expandedIDs = await SeriesMatchExpansion.expand(
            matchedIDs: ids,
            shouldGroupSeriesRows: toolbarState?.groupBySeries ?? false,
            filter: toolbarState?.filterExpression,
            library: session.library,
            metaDB: session.metaDB
        )
        CurrentSearchSnapshot.publish(calibreIDs: expandedIDs, label: label, libraryHash: libHash)
    }

    /// Exports all collection feeds (plus the daily-story and current-search
    /// feeds, when applicable) as an OPML file and presents the system share
    /// sheet so the user can AirDrop, email, or otherwise send it.
    ///
    /// `anchorView` is the actual "Share OPML…" `NSButton` (see
    /// `OPMLShareAnchorButton` in RSSPublishView.swift) — anchoring to the
    /// Manage Feeds sheet's whole content view previously positioned the
    /// popover at the sheet's corner instead of over the button; anchoring to
    /// the button itself fixes the position while keeping the earlier fix
    /// (using the sheet's own view, not `self.window`'s, so the picker
    /// doesn't render beneath the active sheet).
    @MainActor
    private func exportOPML(feedServer: LocalFeedServer, anchorView: NSView) {
        Task { @MainActor in
            guard let tmp = await writeOPMLToTemporaryFile(feedServer: feedServer) else { return }
            let picker = NSSharingServicePicker(items: [tmp as NSURL])
            picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        }
    }

    /// Exports all collection feeds as an OPML file via a save panel, so the
    /// user can put it wherever they like on disk without going through the
    /// system share sheet at all.
    @MainActor
    private func saveOPML(feedServer: LocalFeedServer) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "opml") ?? .xml]
        panel.nameFieldStringValue = "ambrosia-feeds.opml"
        panel.message = "Choose a location to save the OPML export."
        panel.prompt = "Save"

        guard let sheetWindow = window?.attachedSheet else {
            panel.begin { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                Task { @MainActor in await self?.writeOPML(feedServer: feedServer, to: url) }
            }
            return
        }
        panel.beginSheetModal(for: sheetWindow) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await self?.writeOPML(feedServer: feedServer, to: url) }
        }
    }

    /// Shared OPML-generation + write-with-alert-on-failure, used by both
    /// `saveOPML` (writes directly to the user-chosen `url`) and `exportOPML`
    /// (writes to a temp file first, since the share sheet needs a file URL).
    /// Returns `true` on success.
    @discardableResult
    @MainActor
    private func writeOPML(feedServer: LocalFeedServer, to url: URL) async -> Bool {
        let baseURL = feedServer.localNetworkURLSync ?? "http://localhost:\(feedServer.port)"
        let opml = await feedServer.generateOPML(baseURL: baseURL)
        do {
            try opml.write(to: url, atomically: true, encoding: .utf8)
            return true
        } catch {
            #if DEBUG
            print("OPML export failed: \(error)")
            #endif
            let alert = NSAlert()
            alert.messageText = "Export Failed"
            alert.informativeText = "The OPML file could not be written: \(error.localizedDescription)"
            _ = await WindowSheetPresenter.presentAlert(alert, for: window)
            return false
        }
    }

    @MainActor
    private func writeOPMLToTemporaryFile(feedServer: LocalFeedServer) async -> URL? {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-feeds.opml")
        return await writeOPML(feedServer: feedServer, to: tmp) ? tmp : nil
    }

    @objc private func reshuffleSort() {
        Task { @MainActor [weak self] in
            await self?.session?.library?.reshuffleRandom()
            // Toggle reshuffleToken to trigger reload in both views
            self?.toolbarState?.reshuffleToken.toggle()
        }
    }

    @objc private func sortMenuItemSelected(_ sender: NSMenuItem) {
        guard let field = sender.representedObject as? SortField else { return }
        toolbarState?.sortField = field
    }
    @objc private func setSortAscending() { toolbarState?.ascending = true  }
    @objc private func setSortDescending() { toolbarState?.ascending = false }

    @objc private func viewModeSegmentChanged(_ sender: NSSegmentedControl) {
        switch sender.selectedSegment {
        case 1:  toolbarState?.viewMode = .email
        default: toolbarState?.viewMode = .list
        }
    }
}
