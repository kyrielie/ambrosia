import AppKit
import Combine
import SwiftUI

// MARK: - LibraryToolbarCoordinator

extension LibraryWindowController {

    // MARK: - Toolbar setup

    func configureToolbar(window: NSWindow) {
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

    var shouldShowFTSToolbarItem: Bool {
        let hasFTS = ReaderPreferences.shared.enableFullTextSearch && (session?.hasFulltextIndex ?? false)
        let hasPassages = session?.hasPassageIndex ?? false
        return hasFTS || hasPassages
    }

    func startObservingFTSAvailability() {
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

    func startObservingViewModeForSidebarToggle() {
        withObservationTracking {
            _ = toolbarState?.viewMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateSidebarToggleVisibility()
                self?.startObservingViewModeForSidebarToggle()
            }
        }
    }

    func updateSidebarToggleVisibility() {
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

    func makeIconItem(_ identifier: NSToolbarItem.Identifier,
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

    func scheduleSearchTextObservation() {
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

    func makeExportMenuItem(_ identifier: NSToolbarItem.Identifier) -> NSMenuToolbarItem {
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

    func makeExportMenu() -> NSMenu {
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

    func refreshExportMenu() {
        exportMenuToolbarItem?.menu = makeExportMenu()
    }

    func makeSortItem(_ identifier: NSToolbarItem.Identifier) -> NSMenuToolbarItem {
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

    static let readerMenuActions: Set<Selector> = [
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
    func toolbarSegmentImage(systemSymbolName: String, accessibilityDescription: String) -> NSImage {
        NSImage(systemSymbolName: systemSymbolName, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(Self.toolbarSymbolConfig) ?? NSImage()
    }

    func makeViewModeItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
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

    func makeTitleItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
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

    func updateCountLabel() {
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

    func startObservingViewMode() {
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

    func syncViewModeSegment() {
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

    func startObservingFilterIconState() {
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

    func startObservingCounts() { scheduleCounting() }

    func scheduleCounting() {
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

}
