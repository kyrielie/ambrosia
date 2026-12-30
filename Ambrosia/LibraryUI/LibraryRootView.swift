// swiftlint:disable file_length type_body_length
import AmbrosiaShared
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Library Root View
//
// Refactored in Phase 2 (Presentation Model & View Controller Unification).
// Declarative presentation shell backed by `LibraryDisplayController`.
// All query planning, pagination offset tracking, series grouping, and
// metadata hydration are managed centrally by `displayController`.

struct LibraryRootView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(LibraryToolbarState.self) private var toolbarState
    @Environment(LibraryDisplayController.self) private var displayController
    @Environment(\.colorScheme) private var systemColorScheme
    @Bindable private var prefs = ReaderPreferences.shared
    @Bindable private var themeStore = ThemePaletteStore.shared

    // MARK: - View Identity & Scroll Position

    @State private var selection: Set<String> = []
    @State private var popoverController = LibraryRowPopoverController()
    @State private var filterRibbonContentHeight: CGFloat = 0

    // MARK: - Resolved Library Colors

    private var effectiveIsDark: Bool {
        switch prefs.libraryAppearanceMode {
        case .system: return systemColorScheme == .dark
        case .light:  return false
        case .dark:   return true
        }
    }

    private var libraryBGColor: Color {
        switch prefs.libraryColorMode {
        case .systemDefault:
            return themeStore.resolvedWindowBackground(isDark: effectiveIsDark)
        case .custom:
            return Color(hex: effectiveIsDark
                         ? prefs.libraryDarkBackgroundColor
                         : prefs.libraryLightBackgroundColor)
                ?? themeStore.resolvedWindowBackground(isDark: effectiveIsDark)
        }
    }

    private var libraryTextColor: Color {
        switch prefs.libraryColorMode {
        case .systemDefault:
            if let hex = themeStore.resolvedSurfaceHexSet(isDark: effectiveIsDark)?.vibrantText,
               let color = Color(hex: hex) {
                return color
            }
            return Color(nsColor: .labelColor)
        case .custom:
            return Color(hex: effectiveIsDark
                         ? prefs.libraryDarkTextColor
                         : prefs.libraryLightTextColor)
                ?? Color(nsColor: .labelColor)
        }
    }

    private var librarySecondaryTextColor: Color {
        switch prefs.libraryColorMode {
        case .systemDefault:
            return themeStore.resolvedSecondaryText(isDark: effectiveIsDark)
        case .custom:
            return libraryTextColor.opacity(0.72)
        }
    }

    var displayCount: Int {
        toolbarState.activeFilterResult?.totalCount ?? displayController.filteredCount ?? session.totalCount
    }

    private var scrollResetKey: String {
        let path = session.library?.root.path ?? ""
        let page = displayController.offsetState.currentPage
        let sort = toolbarState.sortField.rawValue
        let asc = toolbarState.ascending
        let group = toolbarState.groupBySeries
        let search = toolbarState.searchText
        let token = toolbarState.activeFilterResult?.reloadToken ?? ""
        return "\(path)-\(page)-\(sort)-\(asc)-\(group)-\(search)-\(token)"
    }

    private var activeCollectionID: String? {
        let collectionRules = toolbarState.filterExpression.groups.flatMap(\.rules)
            .filter { $0.field == .collection && $0.op == .equals }
        guard collectionRules.count == 1 else { return nil }
        return collectionRules[0].value
    }

    // MARK: - Body & Root Content

    var body: some View {
        attachSheets(to: mainLayout
            .background(libraryBGColor)
            .foregroundStyle(libraryTextColor)
            .tint(themeStore.appAccentPalette == .default ? nil : themeStore.appAccentPalette.primaryColor)
            .preferredColorScheme(prefs.resolvedLibraryColorScheme))
            .onAppear {
                toolbarState.listCommandHandler = handleListCommand
            }
            .onChange(of: selection) { _, newSelection in
                if displayController.selectedItemIDs != newSelection {
                    displayController.selectedItemIDs = newSelection
                }
            }
            .onChange(of: displayController.items) { _, newItems in
                let validIDs = Set(newItems.map(\.id))
                let pruned = selection.intersection(validIDs)
                if pruned != selection {
                    selection = pruned
                }
                if displayController.selectedItemIDs != pruned {
                    displayController.selectedItemIDs = pruned
                }
            }
    }

    private var mainLayout: some View {
        HStack(spacing: 0) {
            if toolbarState.showAO3FilterSidebar {
                AO3FilterSidebarView()
                    .transition(.move(edge: .leading).combined(with: .opacity))
                Divider()
            }
            rootContent
        }
        .animation(.easeInOut(duration: 0.2), value: toolbarState.showAO3FilterSidebar)
    }

    private var rootContent: some View {
        VStack(spacing: 0) {
            Divider()
            if displayController.rebuildDegraded {
                degradedDataBanner
            }
            if let message = displayController.fulltextFailureMessage {
                searchFailureBanner(message: "Full-text search failed: \(message)", canRetry: true)
            } else if let message = session.lastSearchError {
                searchFailureBanner(message: "Search failed: \(message)", canRetry: false)
            }
            let showingHidden = !prefs.hideBlockedBooks && !session.cachedBlockedIDs.isEmpty
            let hasFilterRibbonContent = toolbarState.hasActiveFilter || displayController.activeFullTextPhrase != nil || showingHidden
            if prefs.showFilterRibbon && hasFilterRibbonContent {
                activeFilterChip(
                    count: toolbarState.activeFilterResult?.totalCount,
                    countPending: toolbarState.isFilterCountPending
                )
            }
            if session.isVolumeDisconnected {
                disconnectedVolumeState
            } else if session.isLibraryMissing {
                missingLibraryState
            } else if session.isOpening {
                loadingState
            } else if !session.isOpen {
                emptyLibraryState
            } else if displayController.books.isEmpty && toolbarState.searchText.isEmpty && !toolbarState.hasActiveFilter {
                if displayController.didFinishFirstLoad { emptyBooksState } else { loadingState }
            } else if displayController.items.isEmpty && !displayController.books.isEmpty {
                loadingState
            } else if displayController.books.isEmpty && (toolbarState.hasActiveFilter || !toolbarState.searchText.isEmpty) {
                noResultsState
            } else {
                itemList
            }
            Divider()
            footer
        }
    }

    // MARK: - Status Banners

    private var degradedDataBanner: some View {
        Button {
            displayController.rebuildItems()
        } label: {
            Label("Some library data couldn't load — click to retry", systemImage: "exclamationmark.triangle")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .background(Color.yellow.opacity(0.15))
    }

    private func searchFailureBanner(message: String, canRetry: Bool) -> some View {
        HStack(spacing: 8) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .lineLimit(2)
            Spacer()
            if canRetry {
                Button("Retry") { displayController.retryFailedFulltext() }
                    .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.12))
    }

    // MARK: - Active Filter Chip

    private func activeFilterChip(count: Int?, countPending: Bool) -> some View {
        let completeRules = toolbarState.filterExpression.groups.flatMap(\.rules).filter(\.isComplete)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                    .foregroundStyle(themeStore.appAccentPalette.primaryColor)
                    .font(.caption)
                if countPending {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Filtering…")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(count.map { "\($0) result\($0 == 1 ? "" : "s")" } ?? "Filtered results")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Edit") { toolbarState.showFilterDrawer = true }
                    .buttonStyle(.borderless).font(.caption)
                Button("Clear All") {
                    displayController.clearAllFilters()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
                Button {
                    prefs.showFilterRibbon = false
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Hide Filter Ribbon (⌃⌘F)")
            }
            let hasAnyPill = !completeRules.isEmpty
                || displayController.activeFullTextPhrase != nil
                || toolbarState.pendingFullTextSearch != nil
                || (!prefs.hideBlockedBooks && !session.cachedBlockedIDs.isEmpty)
            if hasAnyPill {
                let flowContent = FlowLayout(spacing: 4) {
                    ForEach(completeRules) { rule in
                        FilterRulePillView(
                            rule: rule,
                            suggestionStore: session.library?.suggestionStore,
                            onRemove: { displayController.removeRule(id: rule.id) },
                            onToggleNegation: { displayController.toggleRuleNegation(id: rule.id) },
                            onConvertToFirstRelationship: { displayController.convertTagRule(id: rule.id, to: .firstRelationship) },
                            onConvertToFirstCharacter: { displayController.convertTagRule(id: rule.id, to: .firstCharacter) },
                            onConvertToTag: { displayController.convertPositionRuleToTag(id: rule.id) },
                            onToggleVariants: { displayController.setRuleVariants(id: rule.id, enabled: $0) },
                            onEditInDrawer: { toolbarState.showFilterDrawer = true },
                            onClearAll: { displayController.clearAllFilters() }
                        )
                    }
                    if let phrase = displayController.activeFullTextPhrase {
                        FullTextPillView(
                            phrase: phrase,
                            onRemove: { displayController.removeFullTextPhrase() }
                        )
                    }
                    if let pending = toolbarState.pendingFullTextSearch {
                        PendingFullTextPillView(
                            phrase: pending.phrase,
                            onCancel: { displayController.cancelPendingFullText() }
                        )
                    }
                    if !prefs.hideBlockedBooks && !session.cachedBlockedIDs.isEmpty {
                        HiddenByRulePillView(
                            count: session.cachedBlockedIDs.count,
                            onReenable: {
                                prefs.hideBlockedBooks = true
                            }
                        )
                    }
                }
                let ribbonAccent: Color = {
                    _ = prefs.libraryAppearanceMode
                    return themeStore.resolvedAccentColor(systemColorScheme: systemColorScheme)
                }()
                let maxRibbonHeight: CGFloat = 78 // 3 rows × 22pt pill height + 2 × 4pt spacing + 2pt stroke padding
                let measuredFlow = flowContent
                    .environment(\.filterPillAccentColor, ribbonAccent)
                    .padding(.vertical, 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { newHeight in
                        if abs(filterRibbonContentHeight - newHeight) > 0.5 {
                            filterRibbonContentHeight = newHeight
                        }
                    }

                if filterRibbonContentHeight > maxRibbonHeight {
                    ScrollView(.vertical, showsIndicators: true) {
                        measuredFlow
                    }
                    .frame(height: maxRibbonHeight)
                } else {
                    measuredFlow
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .filterBarBackground()
        .onDisappear {
            filterRibbonContentHeight = 0
        }
    }

    // MARK: - Item List

    private var listContainerBackground: Color {
        switch prefs.libraryColorMode {
        case .systemDefault:
            return themeStore.resolvedListBackground(isDark: effectiveIsDark)
        case .custom:
            return libraryBGColor
        }
    }

    private var libraryHairlineColor: Color {
        prefs.libraryColorMode == .systemDefault
            ? themeStore.resolvedHairline(isDark: effectiveIsDark)
            : Color(nsColor: .separatorColor)
    }

    private var rowLayoutVersion: Int {
        var hasher = Hasher()
        hasher.combine(themeStore.useInsetCards)
        hasher.combine(themeStore.rowDensity)
        hasher.combine(themeStore.summaryLineLimit)
        hasher.combine(themeStore.maxVisibleTags)
        hasher.combine(themeStore.showRowStats)
        hasher.combine(prefs.hideFanworksTagPill)
        hasher.combine(prefs.correctCalibreAmpEntities)
        hasher.combine(activeCollectionID)
        hasher.combine(session.visibilityVersion)
        return hasher.finalize()
    }

    private var rowContentVersion: Int {
        var hasher = Hasher()
        hasher.combine(rowLayoutVersion)
        hasher.combine(session.collectionVersion)
        hasher.combine(effectiveIsDark)
        hasher.combine(prefs.libraryAppearanceMode)
        hasher.combine(prefs.libraryColorMode)
        hasher.combine(prefs.libraryLightBackgroundColor)
        hasher.combine(prefs.libraryDarkBackgroundColor)
        hasher.combine(prefs.libraryLightTextColor)
        hasher.combine(prefs.libraryDarkTextColor)
        hasher.combine(displayController.rowContentEpoch)
        hasher.combine(themeStore.showCardBorder)
        hasher.combine(themeStore.seedHue)
        hasher.combine(themeStore.tintStrength)
        hasher.combine(themeStore.accentHarmony)
        hasher.combine(themeStore.badgeColorPalette)
        hasher.combine(themeStore.badgePillStyle)
        hasher.combine(themeStore.distinguishPlatonic)
        hasher.combine(themeStore.firstShipMarker)
        hasher.combine(themeStore.showLastOpenedIndicator)
        if themeStore.showLastOpenedIndicator {
            hasher.combine(displayController.lastOpenedBookID)
        }
        return hasher.finalize()
    }

    private var itemList: some View {
        LibraryItemTable(
            items: displayController.items,
            selection: $selection,
            useInsetCards: themeStore.useInsetCards,
            rowDensity: themeStore.rowDensity,
            hairlineColor: libraryHairlineColor,
            layoutVersion: rowLayoutVersion,
            contentVersion: rowContentVersion,
            scrollResetKey: scrollResetKey,
            isActive: toolbarState.viewMode == .list,
            listBackground: listContainerBackground,
            appearance: prefs.resolvedLibraryNSAppearance,
            popoverController: popoverController,
            rowBuilder: { item in
                itemRow(item)
            },
            onOpen: { targets in
                openItems(targets)
            },
            menuProvider: { clicked, selected in
                buildContextMenu(clicked: clicked, selected: selected)
            }
        )
    }

    private func handleListCommand(_ command: LibraryListCommand) {
        let selected = displayController.selectedItems
        guard !selected.isEmpty else { return }
        let targetBooks = selected.flatMap(\.contextBooks)

        switch command {
        case .openSelected:
            openItems(selected)
        case .toggleLike:
            if selected.count == 1, let first = selected.first {
                switch first {
                case .series(let series):
                    if series.isFlaggable { toggleLike(for: series) }
                case .book(let book), .orphanedSeriesEntry(let book, _):
                    toggleLike(for: book)
                }
            } else {
                for item in selected {
                    switch item {
                    case .series(let series):
                        if series.isFlaggable { toggleLike(for: series) }
                    case .book(let book), .orphanedSeriesEntry(let book, _):
                        toggleLike(for: book)
                    }
                }
            }
        case .toggleReadLater:
            if selected.count == 1, let first = selected.first {
                switch first {
                case .series(let series):
                    if series.isFlaggable { toggleReadLater(for: series) }
                case .book(let book), .orphanedSeriesEntry(let book, _):
                    toggleReadLater(for: book)
                }
            } else {
                addToReadLater(targetBooks)
            }
        case .markRead:
            markRead(targetBooks)
        case .skip:
            skip(targetBooks)
        case .addToCollection:
            guard let anchorItem = selected.first else { return }
            showCollectionPickerPopover(for: targetBooks.map(\.id), itemID: anchorItem.id)
        case .showSeriesWorks:
            guard selected.count == 1, case .series(let series) = selected.first else { return }
            popoverController.show(
                SeriesIndexPopoverView(series: series),
                forItemID: selected[0].id,
                session: session,
                colorScheme: prefs.resolvedLibraryColorScheme
            )
        }
    }

    private func openItems(_ targets: [LibraryItem]) {
        for item in targets {
            switch item.readingTarget {
            case .singleBook(let book):
                AppDelegate.shared?.openReaderWindow(book: book)
            case .series(let series):
                AppDelegate.shared?.openReaderWindow(target: .series(series))
            }
        }
    }

    private func showCollectionPickerPopover(for calibreIDs: [Int], itemID: String) {
        let picker = CollectionSearchPickerView(
            calibreIDs: calibreIDs,
            onChange: {
                Task { await displayController.refreshVisibilitySnapshots(resetPage: false) }
            },
            onComplete: {
                popoverController.close()
            }
        )
        popoverController.show(
            picker,
            forItemID: itemID,
            session: session,
            colorScheme: prefs.resolvedLibraryColorScheme
        )
    }

    private func presentBookInfo(for book: CalibreBook) {
        guard let window = AppDelegate.shared?.libraryWindowController?.window ?? NSApp.keyWindow else { return }
        let libraryWC = window.windowController as? LibraryWindowController
        BookInfoPresenter.present(
            book: book,
            ao3Record: nil,
            session: session,
            in: window,
            onFilterTag: libraryWC.map { wc in
                { [weak wc] tag, field in
                    wc?.filterLibraryByTag(tag, field: field)
                }
            },
            onOpenInReader: {
                AppDelegate.shared?.openReaderWindow(book: book)
            }
        )
    }

    private func buildContextMenu(clicked: LibraryItem, selected: [LibraryItem]) -> NSMenu {
        let menu = NSMenu()
        let isMulti = selected.count > 1
        let targetBooks = selected.flatMap(\.contextBooks)

        if !isMulti, case .series(let series) = clicked {
            menu.addItem(ClosureMenuItem(title: "Open Series") {
                AppDelegate.shared?.openReaderWindow(target: .series(series))
            })
            menu.addItem(ClosureMenuItem(title: "Show Individual Works") {
                popoverController.show(
                    SeriesIndexPopoverView(series: series),
                    forItemID: clicked.id,
                    session: session,
                    colorScheme: prefs.resolvedLibraryColorScheme
                )
            })
            menu.addItem(ClosureMenuItem(title: "Reveal in Finder") {
                AppDelegate.shared?.revealInFinder(books: series.works)
            })
            menu.addItem(.separator())

            let likeState = session.seriesLikeState(for: series, collectionID: SystemCollectionID.liked)
            let likeItem = ClosureMenuItem(title: likeState == .full ? "Unlike Series" : "Like Series") {
                toggleLike(for: series)
            }
            likeItem.isEnabled = series.isFlaggable
            menu.addItem(likeItem)

            let rlState = session.seriesLikeState(for: series, collectionID: SystemCollectionID.readLater)
            let rlItem = ClosureMenuItem(
                title: rlState == .full ? "Remove Series from Read Later" : "Add Series to Read Later"
            ) {
                toggleReadLater(for: series)
            }
            rlItem.isEnabled = series.isFlaggable
            menu.addItem(rlItem)

            menu.addItem(ClosureMenuItem(title: "Mark Series as Read") { markRead(series.works) })
            menu.addItem(ClosureMenuItem(title: "Reset Series Reading Progress") { resetProgress(series.works) })
            menu.addItem(ClosureMenuItem(title: "Skip Series") { skip(series.works) })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: "Add to Collection…") {
                showCollectionPickerPopover(for: series.works.map(\.id), itemID: clicked.id)
            })
            if let activeCollectionID {
                menu.addItem(ClosureMenuItem(title: "Remove from Collection") {
                    removeFromCollection(named: activeCollectionID, calibreIDs: series.works.map(\.id))
                })
            }
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: "Export Missing Works Manifest…") {
                SeriesListRow.exportManifest(for: series)
            })
            menu.addItem(ClosureMenuItem(title: "Export Series as Omnibus EPUB 3…") {
                SeriesListRow.exportOmnibus(for: series)
            })
            return menu
        }

        if isMulti {
            menu.addItem(ClosureMenuItem(title: "Open \(selected.count) Items") {
                openItems(selected)
            })
        } else {
            menu.addItem(ClosureMenuItem(title: "Open") {
                open([clicked.primaryBook])
            })
            menu.addItem(ClosureMenuItem(title: "Book Info…") {
                presentBookInfo(for: clicked.primaryBook)
            })
        }
        menu.addItem(ClosureMenuItem(title: "Reveal in Finder") {
            AppDelegate.shared?.revealInFinder(books: targetBooks)
        })
        menu.addItem(.separator())

        if !isMulti {
            let book = clicked.primaryBook
            let isLiked = session.effectiveLikedIDs.contains(book.id)
            let isInReadLater = session.effectiveReadLaterIDs.contains(book.id)
            menu.addItem(ClosureMenuItem(title: isLiked ? "Unlike" : "Like") { toggleLike(for: book) })
            menu.addItem(ClosureMenuItem(title: isInReadLater ? "Remove from Read Later" : "Add to Read Later") {
                toggleReadLater(for: book)
            })
        } else {
            menu.addItem(ClosureMenuItem(title: "Add to Read Later") { addToReadLater(targetBooks) })
        }

        menu.addItem(ClosureMenuItem(title: "Mark as Read") { markRead(targetBooks) })
        menu.addItem(ClosureMenuItem(title: "Reset Reading Progress") { resetProgress(targetBooks) })
        menu.addItem(ClosureMenuItem(title: "Skip") { skip(targetBooks) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Add to Collection…") {
            showCollectionPickerPopover(for: targetBooks.map(\.id), itemID: clicked.id)
        })
        if let activeCollectionID {
            menu.addItem(ClosureMenuItem(title: "Remove from Collection") {
                removeFromCollection(named: activeCollectionID, calibreIDs: targetBooks.map(\.id))
            })
        }

        if !isMulti, let primary = targetBooks.first,
           let blockMenuItem = BlockedMenuBuilder.makeSubmenuItem(
               for: targetBooks,
               ao3Metadata: displayController.ao3Metadata[primary.id],
               session: session
           ) {
            menu.addItem(.separator())
            menu.addItem(blockMenuItem)
        }
        return menu
    }

    @ViewBuilder
    private func itemRow(_ item: LibraryItem) -> some View {
        switch item {
        case .book(let book):
            bookRow(book, warningsOverride: nil, id: item.id)
        case .series(let series):
            seriesRow(series, id: item.id)
        case .orphanedSeriesEntry(let book, let warning):
            bookRow(book, warningsOverride: [warning], id: item.id)
        }
    }

    private var rowCardBackground: Color {
        if prefs.libraryColorMode == .custom {
            return themeStore.useInsetCards
                ? themeStore.resolvedCardBackground(isDark: effectiveIsDark)
                : .clear
        }
        if themeStore.useInsetCards {
            return themeStore.resolvedCardBackground(isDark: effectiveIsDark)
        }
        guard themeStore.hasCustomSurface else {
            return .clear
        }
        return themeStore.resolvedCardBackground(isDark: effectiveIsDark)
    }

    private func bookRow(_ book: CalibreBook, warningsOverride: [SingletonSeriesWarning]?, id: String) -> some View {
        BookListRow(
            book: book,
            bookState: displayController.bookStates[book.id],
            ao3Metadata: displayController.ao3Metadata[book.id],
            ao3ExtractionDiagnostic: displayController.ao3ExtractionDiagnostics[book.id],
            singletonSeriesWarnings: warningsOverride ?? (displayController.singletonSeriesWarnings[book.id] ?? []),
            isLiked: session.effectiveLikedIDs.contains(book.id),
            hideFanworksTagPill: prefs.hideFanworksTagPill,
            correctCalibreAmpEntities: prefs.correctCalibreAmpEntities,
            searchBadge: displayController.searchMatchBadges[book.id],
            onTagTap: { tag, field in
                addTagPillRule(tag: tag, field: field)
            },
            onTagExclude: { tag, field in
                excludeTagPillRule(tag: tag, field: field)
            },
            onTagBlock: { tag, field in
                blockTagPill(tag: tag, field: field)
            },
            onAuthorTap: { author in
                displayController.addOrReplaceRule(FilterRule(field: .authorName, op: .equals, value: author))
            },
            onOpen: { open([book]) },
            isInReadLater: session.effectiveReadLaterIDs.contains(book.id),
            onReadLaterToggle: { toggleReadLater(for: book) },
            onLikeToggle: { toggleLike(for: book) },
            onSkip: { skip([book]) },
            onMarkRead: { markRead([book]) },
            onResetProgress: { resetProgress([book]) },
            onCollectionChanged: {
                CollectionAssignment.didAssign(session: session) {
                    Task { await displayController.refreshVisibilitySnapshots(resetPage: false) }
                }
            },
            activeCollectionID: activeCollectionID,
            onRemoveFromCollection: { collectionName in
                removeFromCollection(named: collectionName, calibreIDs: [book.id])
            },
            displayModel: displayController.displayModel(for: book, hideFanworksTagPill: prefs.hideFanworksTagPill),
            onShowFullDescription: { content in
                popoverController.show(
                    RowDescriptionPopoverView(content: content),
                    forItemID: id,
                    session: session,
                    colorScheme: prefs.resolvedLibraryColorScheme
                )
            },
            onShowCollectionPicker: {
                showCollectionPickerPopover(for: [book.id], itemID: id)
            },
            includeContextMenu: false,
            secondaryTextColor: librarySecondaryTextColor,
            accentColor: themeStore.resolvedAccentColor(isDark: effectiveIsDark),
            likedColor: themeStore.likedColor,
            readLaterColor: themeStore.readLaterColor,
            isLastOpened: themeStore.showLastOpenedIndicator && (book.id == displayController.lastOpenedBookID),
            summaryLineLimit: themeStore.summaryLineLimit,
            maxVisibleTags: themeStore.maxVisibleTags,
            showRowStats: themeStore.showRowStats,
            tagPillStyle: currentTagPillStyle
        )
        .equatable()
        .modifier(RowCardStyleModifier(
            useInsetCards: themeStore.useInsetCards,
            showCardBorder: themeStore.showCardBorder,
            rowDensity: themeStore.rowDensity,
            cornerRadius: ChromeStyleDefaults.insetCardCornerRadius,
            background: rowCardBackground,
            hairlineColor: libraryHairlineColor
        ))
    }

    private func seriesRow(_ series: SeriesGroup, id: String) -> some View {
        SeriesListRow(
            series: series,
            hideFanworksTagPill: prefs.hideFanworksTagPill,
            likeState: session.seriesLikeState(for: series, collectionID: SystemCollectionID.liked),
            onTagTap: { tag, field in
                addTagPillRule(tag: tag, field: field)
            },
            onTagExclude: { tag, field in
                excludeTagPillRule(tag: tag, field: field)
            },
            onTagBlock: { tag, field in
                blockTagPill(tag: tag, field: field)
            },
            onLikeToggle: { toggleLike(for: series) },
            onOpen: { AppDelegate.shared?.openReaderWindow(target: .series(series)) },
            readLaterState: session.seriesLikeState(for: series, collectionID: SystemCollectionID.readLater),
            onReadLaterToggle: { toggleReadLater(for: series) },
            onSkip: { skip(series.works) },
            onMarkRead: { markRead(series.works) },
            onResetProgress: { resetProgress(series.works) },
            onCollectionChanged: {
                CollectionAssignment.didAssign(session: session) {
                    Task { await displayController.refreshVisibilitySnapshots(resetPage: false) }
                }
            },
            activeCollectionID: activeCollectionID,
            onRemoveFromCollection: { collectionName in
                removeFromCollection(named: collectionName, calibreIDs: series.works.map(\.id))
            },
            isSelected: false,
            displayModel: displayController.displayModel(for: series, hideFanworksTagPill: prefs.hideFanworksTagPill),
            onShowIndex: {
                popoverController.show(
                    SeriesIndexPopoverView(series: series),
                    forItemID: id,
                    session: session,
                    colorScheme: prefs.resolvedLibraryColorScheme
                )
            },
            onShowFullDescription: { content in
                popoverController.show(
                    RowDescriptionPopoverView(content: content),
                    forItemID: id,
                    session: session,
                    colorScheme: prefs.resolvedLibraryColorScheme
                )
            },
            onShowCollectionPicker: {
                showCollectionPickerPopover(for: series.works.map(\.id), itemID: id)
            },
            includeContextMenu: false,
            secondaryTextColor: librarySecondaryTextColor,
            likedColor: themeStore.likedColor,
            readLaterColor: themeStore.readLaterColor,
            summaryLineLimit: themeStore.summaryLineLimit,
            maxVisibleTags: themeStore.maxVisibleTags,
            showRowStats: themeStore.showRowStats,
            tagPillStyle: currentTagPillStyle
        )
        .equatable()
        .modifier(RowCardStyleModifier(
            useInsetCards: themeStore.useInsetCards,
            showCardBorder: themeStore.showCardBorder,
            rowDensity: themeStore.rowDensity,
            cornerRadius: ChromeStyleDefaults.insetCardCornerRadius,
            background: rowCardBackground,
            hairlineColor: libraryHairlineColor
        ))
    }

    private var currentTagPillStyle: AO3TagPillStyle {
        AO3TagPillStyle.current(store: themeStore, isDark: effectiveIsDark)
    }

    private func addTagPillRule(tag: String, field: FilterField) {
        guard !LibraryQueryHelpers.hasCompleteRule(
            field: field, value: tag, in: displayController.toolbarState.filterExpression
        ) else { return }
        let rule = FilterRuleFactory.tagPillRule(label: tag, field: field)
        displayController.addOrReplaceRule(rule)
    }

    private func excludeTagPillRule(tag: String, field: FilterField) {
        let baseRule = FilterRuleFactory.tagPillRule(label: tag, field: field)
        let negatedRule = FilterRule(field: baseRule.field, op: .notEquals, value: baseRule.value)
        displayController.addOrReplaceRule(negatedRule)
    }

    private func blockTagPill(tag: String, field: FilterField) {
        let visibilityField: VisibilityRuleField
        switch field {
        case .rating:     visibilityField = .rating
        case .warning:    visibilityField = .warning
        case .authorName: visibilityField = .author
        case .series:     visibilityField = .series
        default:          visibilityField = .tag
        }
        BlockedMenuBuilder.confirmAndAddRule(field: visibilityField, value: tag, session: session)
    }

    // MARK: - Row Actions & Mutations

    private func removeFromCollection(named collectionName: String, calibreIDs: [Int]) {
        CollectionAssignment.removeFromCollection(
            named: collectionName, calibreIDs: calibreIDs, session: session
        ) {
            await displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    private func toggleLike(for book: CalibreBook) {
        CollectionAssignment.toggleLiked(calibreIDs: [book.id], session: session) {
            await displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    private func toggleLike(for series: SeriesGroup) {
        CollectionAssignment.toggleLiked(series: series, session: session) {
            await displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    private func toggleReadLater(for book: CalibreBook) {
        CollectionAssignment.toggleReadLater(calibreIDs: [book.id], session: session) {
            await displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    private func toggleReadLater(for series: SeriesGroup) {
        CollectionAssignment.toggleReadLater(series: series, session: session) {
            await displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    private func open(_ books: [CalibreBook]) {
        for book in books {
            AppDelegate.shared?.openReaderWindow(book: book)
        }
    }

    private func addToReadLater(_ books: [CalibreBook]) {
        let ids = books.map(\.id)
        guard !ids.isEmpty else { return }
        CollectionAssignment.toggleReadLater(
            calibreIDs: ids,
            session: session,
            desiredState: true
        ) {
            await displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    private func skip(_ books: [CalibreBook]) {
        let ids = books.map(\.id)
        guard !ids.isEmpty else { return }
        let targetStore = session.collectionStore
        let prevSkipped = session.cachedSkippedIDs
        let prevExplicitRL = session.explicitReadLaterIDs
        let prevEffectiveRL = session.effectiveReadLaterIDs

        session.cachedSkippedIDs.formUnion(ids)
        session.explicitReadLaterIDs.subtract(ids)
        session.effectiveReadLaterIDs.subtract(ids)
        session.bumpVisibilityVersion()
        session.bumpCollectionVersion()

        Task { @MainActor in
            do {
                try await targetStore?.skip(calibreIDs: ids)
                guard session.collectionStore === targetStore else { return }
                await displayController.refreshVisibilitySnapshots(resetPage: false)
            } catch {
                if session.collectionStore === targetStore {
                    session.cachedSkippedIDs = prevSkipped
                    session.explicitReadLaterIDs = prevExplicitRL
                    session.effectiveReadLaterIDs = prevEffectiveRL
                    session.bumpVisibilityVersion()
                    session.bumpCollectionVersion()
                    await displayController.refreshVisibilitySnapshots(resetPage: false)
                }
                let alert = NSAlert()
                alert.messageText = "Could Not Skip Works"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                await WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    private func markRead(_ books: [CalibreBook]) {
        CollectionAssignment.markRead(calibreIDs: books.map(\.id), session: session) {
            displayController.refreshBookStates()
        }
    }

    private func resetProgress(_ books: [CalibreBook]) {
        CollectionAssignment.resetProgress(calibreIDs: books.map(\.id), session: session) {
            displayController.refreshBookStates()
        }
    }

    // MARK: - Footer & Pagination

    private var footer: some View {
        HStack(spacing: 16) {
            Button {
                displayController.previousPage()
            } label: {
                Label("Previous", systemImage: "chevron.left")
            }
            .disabled(!displayController.hasPreviousPage)
            .buttonStyle(.borderless)
            .help("Previous Page (⌃⌘←)")
            Spacer()
            if session.isOpen {
                HStack(spacing: 10) {
                    if displayController.shouldGroupSeriesRows {
                        if let total = displayController.visibleTotalCount {
                            let totalPages = max(1, Int(ceil(Double(total) / Double(displayController.pageSize))))
                            Text("Page \(displayController.offsetState.currentPage + 1) of \(totalPages)")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            Text("\(displayController.items.count) item\(displayController.items.count == 1 ? "" : "s") on this page")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    } else {
                        let start = displayController.books.isEmpty ? 0 : displayController.offsetState.currentPage * displayController.pageSize + 1
                        let end   = displayController.offsetState.currentPage * displayController.pageSize + displayController.books.count
                        Text("\(start)–\(end) of \(displayController.visibleTotalCount ?? displayCount)").font(.callout).foregroundStyle(.secondary)
                    }
                    let showingHidden = !prefs.hideBlockedBooks && !session.cachedBlockedIDs.isEmpty
                    if !prefs.showFilterRibbon && (toolbarState.hasActiveFilter || displayController.activeFullTextPhrase != nil || showingHidden) {
                        Button {
                            prefs.showFilterRibbon = true
                        } label: {
                            Label("Show Filters", systemImage: "line.3.horizontal.decrease.circle")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help("Show Filter Ribbon (⌃⌘F)")
                    }
                }
            }
            Spacer()
            Button {
                displayController.nextPage()
            } label: {
                HStack(spacing: 4) {
                    Text("Next")
                    Image(systemName: "chevron.right")
                }
            }
            .disabled(!displayController.hasNextPage)
            .buttonStyle(.borderless)
            .help("Next Page (⌃⌘→)")
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(libraryBGColor)
    }

    // MARK: - Empty States

    private var emptyLibraryState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "books.vertical")
                .font(.system(size: 56))
                .foregroundStyle(.tertiary)
            Text("No Library Open")
                .font(.title2.weight(.semibold))
            Text("Open an existing Calibre library or select a folder of EPUB files to get started.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("Open Library…") {
                AppDelegate.shared?.chooseLibraryFolder()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 4)

            let recents = LibraryRegistry.shared.knownPaths.filter { LibraryRegistry.shared.isValid($0) }
            if !recents.isEmpty {
                VStack(spacing: 8) {
                    Text("Recent Libraries")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .padding(.top, 16)

                    ForEach(recents.prefix(3), id: \.self) { path in
                        Button {
                            AppDelegate.shared?.openLibraryAtURL(URL(fileURLWithPath: path))
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder")
                                Text(LibraryRegistry.shared.displayName(for: path))
                            }
                            .font(.callout)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preventInitialButtonFocus()
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: NSURL.self) { item, _ in
                guard let url = item as? URL else { return }
                Task { @MainActor in
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                        AppDelegate.shared?.openLibraryAtURL(url)
                    }
                }
            }
            return true
        }
    }

    private var disconnectedVolumeState: some View {
        let volName = session.disconnectedVolumeName ?? "External Drive"
        return VStack(spacing: 16) {
            Spacer()
            Image(systemName: "externaldrive.badge.xmark")
                .font(.system(size: 56))
                .foregroundStyle(.orange)
            Text("Drive Disconnected")
                .font(.title2.weight(.semibold))
            Text("The library is located on \"\(volName)\" which is currently disconnected. Reconnect the drive to resume reading.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            HStack(spacing: 12) {
                Button("Open Another Library…") {
                    AppDelegate.shared?.chooseLibraryFolder()
                }
                .buttonStyle(.borderedProminent)

                Button("Locate Library…") {
                    locateMissingLibrary()
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preventInitialButtonFocus()
    }

    private var missingLibraryState: some View {
        let libName = session.missingLibraryName ?? "Library"
        let path = session.activePath ?? ""
        return VStack(spacing: 16) {
            Spacer()
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 56))
                .foregroundStyle(.orange)
            Text("Library Not Found")
                .font(.title2.weight(.semibold))
            Text("Ambrosia could not find \"\(libName)\" at:\n\(path)\n\nThe folder may have been moved, renamed, or deleted.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            HStack(spacing: 12) {
                Button("Locate Library…") {
                    locateMissingLibrary()
                }
                .buttonStyle(.borderedProminent)

                Button("Choose Another Library…") {
                    AppDelegate.shared?.chooseLibraryFolder()
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preventInitialButtonFocus()
    }

    private func locateMissingLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Library"
        panel.message = "Locate the moved or renamed library folder."

        let currentPath = session.activePath
        WindowSheetPresenter.presentPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            if let currentPath {
                let oldHash = Ambrosia.libraryHash(for: URL(fileURLWithPath: currentPath))
                do {
                    try LibraryIndexManager.shared.relink(oldHash: oldHash, newLibraryURL: url)
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Could Not Re-link Library"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    WindowSheetPresenter.presentAlert(alert)
                }
            }
            AppDelegate.shared?.openLibraryAtURL(url)
        }
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            Spacer(); ProgressView(); Text("Loading…").foregroundStyle(.secondary); Spacer()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyBooksState: some View {
        let hiddenBySettings = session.totalCount > 0
        return VStack(spacing: 10) {
            Spacer()
            Image(systemName: "books.vertical").font(.system(size: 40)).foregroundStyle(.quaternary)
            Text(hiddenBySettings ? "All works are hidden by your settings" : "This library has no works")
                .font(.title3).foregroundStyle(.secondary)
            if hiddenBySettings {
                Button("Open Library Settings…") { PreferencesWindowController.show(tab: .library) }
            } else {
                Button("Import Books…") { AppDelegate.shared?.importBooksFromPanel() }
                    .buttonStyle(.borderedProminent)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noResultsState: some View {
        let hasActiveFilters = !toolbarState.searchText.isEmpty || !toolbarState.filterExpression.isEmpty
        return VStack(spacing: 10) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(.system(size: 36))
                .foregroundStyle(.quaternary)
            Text("No matching works")
                .font(.title3)
                .foregroundStyle(.secondary)
            if hasActiveFilters {
                Button("Clear Filters") {
                    toolbarState.searchText = ""
                    displayController.clearAllFilters()
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Sheets & Export Presentation

    private func attachSheets<V: View>(to view: V) -> some View {
        view
            .onChange(of: toolbarState.triggerExport) {
                if toolbarState.triggerExport {
                    ExportManager.presentExportPanel(
                        books: displayController.books,
                        session: session,
                        filterResult: toolbarState.activeFilterResult,
                        toolbarState: toolbarState
                    )
                    toolbarState.triggerExport = false
                }
            }
            .onChange(of: toolbarState.triggerAnnotationExport) {
                if toolbarState.triggerAnnotationExport {
                    AnnotationExportManager.presentExportPanel(session: session)
                    toolbarState.triggerAnnotationExport = false
                }
            }
            .onChange(of: toolbarState.triggerEPUBExport) {
                if toolbarState.triggerEPUBExport {
                    toolbarState.triggerEPUBExport = false
                    guard let libraryRoot = session.library?.root else { return }
                    Task { @MainActor in
                        let rows = await ExportManager.buildExportRows(
                            currentPageBooks: displayController.books,
                            session: session,
                            filterResult: toolbarState.activeFilterResult,
                            toolbarState: toolbarState
                        )
                        let count = rows.count
                        guard count > 0 else {
                            let alert = NSAlert()
                            alert.messageText = "Nothing to Export"
                            alert.informativeText = "No matching EPUBs found with the current filter."
                            _ = await WindowSheetPresenter.presentAlert(alert)
                            return
                        }

                        let confirm = NSAlert()
                        confirm.messageText = "Export \(count) EPUB\(count == 1 ? "" : "s")?"
                        confirm.informativeText = "This will copy \(count) EPUB file\(count == 1 ? "" : "s") " +
                            "to a folder you choose. Large libraries may take a minute."
                        confirm.addButton(withTitle: "Export")
                        confirm.addButton(withTitle: "Cancel")
                        guard await WindowSheetPresenter.presentAlert(confirm) == .alertFirstButtonReturn else { return }

                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.canCreateDirectories = true
                        panel.prompt = "Choose Export Folder"
                        guard await WindowSheetPresenter.presentPanel(panel) == .OK, let destination = panel.url else { return }

                        let progressAlert = NSAlert()
                        progressAlert.messageText = "Exporting EPUBs…"
                        progressAlert.informativeText = "Copying 0 of \(count)"
                        let okButton = progressAlert.addButton(withTitle: "OK")
                        okButton.isEnabled = false
                        let cancelButton = progressAlert.addButton(withTitle: "Cancel")
                        let progressBar = NSProgressIndicator()
                        progressBar.style = .bar
                        progressBar.isIndeterminate = false
                        progressBar.minValue = 0
                        progressBar.maxValue = Double(count)
                        progressBar.doubleValue = 0
                        progressBar.frame = NSRect(x: 0, y: 0, width: 300, height: 20)
                        progressAlert.accessoryView = progressBar

                        var exportTask: Task<Void, Never>?
                        let win = AppDelegate.shared?.libraryWindowController?.window ?? NSApp.mainWindow ?? NSApp.keyWindow
                        exportLogger.info("Starting EPUB export UI session. Target window resolved: \(win != nil)")
                        if let win {
                            if let existingSheet = win.attachedSheet {
                                exportLogger.warning("Dismissing pre-existing sheet before attaching export progress sheet")
                                win.endSheet(existingSheet)
                            }
                            progressAlert.beginSheetModal(for: win) { response in
                                if response == .alertSecondButtonReturn {
                                    exportTask?.cancel()
                                }
                                exportLogger.info("Export progress sheet callback invoked (dismissed)")
                            }
                        }
                        let task = Task {
                            let ao3Map = LibraryQueryHelpers.indexed(rows.compactMap { row in
                                row.ao3.map { (row.book.id, $0) }
                            })
                            let seriesEntriesByBook = await LibraryEPUBExportCoordinator.visibleSeriesEntries(
                                for: rows.map(\.book.id),
                                groupBySeries: toolbarState.groupBySeries,
                                session: session
                            )
                            guard !Task.isCancelled else { return }
                            let (copied, skipped) = await ExportManager.exportEPUBs(
                                books: rows.map(\.book),
                                libraryRoot: libraryRoot,
                                options: ExportManager.ExportEPUBsOptions(
                                    destination: destination,
                                    ao3Map: ao3Map,
                                    groupBySeries: toolbarState.groupBySeries,
                                    seriesEntries: seriesEntriesByBook
                                ),
                                progress: { done in
                                    Task { @MainActor in
                                        progressBar.doubleValue = Double(done)
                                        progressAlert.informativeText = "Copying \(done) of \(count)"
                                    }
                                }
                            )
                            guard !Task.isCancelled else { return }

                            await MainActor.run {
                                exportLogger.info("Export completed (\(copied) copied, \(skipped.count) skipped). Updating alert in-place.")
                                if skipped.isEmpty {
                                    progressAlert.messageText = "Export Complete"
                                    let sfx = copied == 1 ? "" : "s"
                                    progressAlert.informativeText = "Successfully exported \(copied) EPUB\(sfx) to:\n\(destination.path)"
                                    progressAlert.alertStyle = .informational
                                } else {
                                    progressAlert.messageText = "Export Finished with Warnings"
                                    let skippedList = skipped.prefix(8).joined(separator: "\n")
                                    let more = skipped.count > 8 ? "\n… and \(skipped.count - 8) more." : ""
                                    let sfx = copied == 1 ? "" : "s"
                                    progressAlert.informativeText = "Copied \(copied) EPUB\(sfx).\n\nCould not copy:\n\(skippedList)\(more)"
                                    progressAlert.alertStyle = .warning
                                }
                                progressBar.isHidden = true
                                cancelButton.isEnabled = false
                                okButton.isEnabled = true
                                okButton.keyEquivalent = "\r"
                            }
                        }
                        exportTask = task
                        await task.value
                    }
                }
            }
    }
}

private struct RowCardStyleModifier: ViewModifier {
    let useInsetCards: Bool
    let showCardBorder: Bool
    let rowDensity: RowDensity
    let cornerRadius: CGFloat
    let background: Color
    let hairlineColor: Color

    func body(content: Content) -> some View {
        let base = content
            .padding(.horizontal, 16)
            .padding(.vertical, rowDensity.rowVerticalPadding)
            .background(background)

        if useInsetCards {
            base
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                .overlay {
                    if showCardBorder {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .stroke(hairlineColor.opacity(0.85), lineWidth: 0.5)
                    }
                }
                .padding(.horizontal, 12)
        } else {
            base
        }
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        self.target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func invoke() {
        handler()
    }
}
