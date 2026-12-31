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
    @Environment(LibrarySession.self) var session
    @Environment(LibraryToolbarState.self) var toolbarState
    @Environment(LibraryDisplayController.self) var displayController
    @Environment(\.colorScheme) private var systemColorScheme
    @Bindable var prefs = ReaderPreferences.shared
    @Bindable private var themeStore = ThemePaletteStore.shared

    // MARK: - View Identity & Scroll Position

    @State var selection: Set<String> = []
    @State var popoverController = LibraryRowPopoverController()
    @State var filterRibbonContentHeight: CGFloat = 0

    // MARK: - Resolved Library Colors

    var effectiveIsDark: Bool {
        switch prefs.libraryAppearanceMode {
        case .system: return systemColorScheme == .dark
        case .light:  return false
        case .dark:   return true
        }
    }

    var libraryBGColor: Color {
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

    var libraryTextColor: Color {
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

    var librarySecondaryTextColor: Color {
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

    var scrollResetKey: String {
        let path = session.library?.root.path ?? ""
        let page = displayController.offsetState.currentPage
        let sort = toolbarState.sortField.rawValue
        let asc = toolbarState.ascending
        let group = toolbarState.groupBySeries
        let search = toolbarState.searchText
        let token = toolbarState.activeFilterResult?.reloadToken ?? ""
        return "\(path)-\(page)-\(sort)-\(asc)-\(group)-\(search)-\(token)"
    }

    var activeCollectionID: String? {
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

    var mainLayout: some View {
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

    var rootContent: some View {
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

    var degradedDataBanner: some View {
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

    func searchFailureBanner(message: String, canRetry: Bool) -> some View {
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

    func activeFilterChip(count: Int?, countPending: Bool) -> some View {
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

    var listContainerBackground: Color {
        switch prefs.libraryColorMode {
        case .systemDefault:
            return themeStore.resolvedListBackground(isDark: effectiveIsDark)
        case .custom:
            return libraryBGColor
        }
    }

    var libraryHairlineColor: Color {
        prefs.libraryColorMode == .systemDefault
            ? themeStore.resolvedHairline(isDark: effectiveIsDark)
            : Color(nsColor: .separatorColor)
    }

    var rowLayoutVersion: Int {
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

    var rowContentVersion: Int {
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

    var itemList: some View {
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

    func handleListCommand(_ command: LibraryListCommand) {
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

    func openItems(_ targets: [LibraryItem]) {
        for item in targets {
            switch item.readingTarget {
            case .singleBook(let book):
                LibraryRouter.shared.openReaderWindow(book: book)
            case .series(let series):
                LibraryRouter.shared.openReaderWindow(target: .series(series))
            }
        }
    }

    func showCollectionPickerPopover(for calibreIDs: [Int], itemID: String) {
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

    func presentBookInfo(for book: CalibreBook) {
        guard let window = LibraryRouter.shared.libraryWindowController?.window ?? NSApp.keyWindow else { return }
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
                LibraryRouter.shared.openReaderWindow(book: book)
            }
        )
    }

    func buildContextMenu(clicked: LibraryItem, selected: [LibraryItem]) -> NSMenu {
        let menu = NSMenu()
        let isMulti = selected.count > 1
        let targetBooks = selected.flatMap(\.contextBooks)

        if !isMulti, case .series(let series) = clicked {
            menu.addItem(ClosureMenuItem(title: "Open Series") {
                LibraryRouter.shared.openReaderWindow(target: .series(series))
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
                LibraryRouter.shared.revealInFinder(books: series.works)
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
            LibraryRouter.shared.revealInFinder(books: targetBooks)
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
    func itemRow(_ item: LibraryItem) -> some View {
        switch item {
        case .book(let book):
            bookRow(book, warningsOverride: nil, id: item.id)
        case .series(let series):
            seriesRow(series, id: item.id)
        case .orphanedSeriesEntry(let book, let warning):
            bookRow(book, warningsOverride: [warning], id: item.id)
        }
    }

    var rowCardBackground: Color {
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

    func bookRow(_ book: CalibreBook, warningsOverride: [SingletonSeriesWarning]?, id: String) -> some View {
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

    func seriesRow(_ series: SeriesGroup, id: String) -> some View {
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
            onOpen: { LibraryRouter.shared.openReaderWindow(target: .series(series)) },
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

    var currentTagPillStyle: AO3TagPillStyle {
        AO3TagPillStyle.current(store: themeStore, isDark: effectiveIsDark)
    }

    func addTagPillRule(tag: String, field: FilterField) {
        guard !LibraryQueryHelpers.hasCompleteRule(
            field: field, value: tag, in: displayController.toolbarState.filterExpression
        ) else { return }
        let rule = FilterRuleFactory.tagPillRule(label: tag, field: field)
        displayController.addOrReplaceRule(rule)
    }

    func excludeTagPillRule(tag: String, field: FilterField) {
        let baseRule = FilterRuleFactory.tagPillRule(label: tag, field: field)
        let negatedRule = FilterRule(field: baseRule.field, op: .notEquals, value: baseRule.value)
        displayController.addOrReplaceRule(negatedRule)
    }

    func blockTagPill(tag: String, field: FilterField) {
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

}
