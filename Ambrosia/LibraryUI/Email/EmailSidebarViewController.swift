import AppKit
import SwiftUI

// MARK: - EmailSidebarViewController
//
// Left pane of the email split view.
//
// Layout (top to bottom):
//   ┌──────────────────────┐
//   │  NSScrollView        │  fills all space
//   │  └─ NSTableView      │  title / author / stats / series info / AO3 pills / progress
//   └──────────────────────┘
//
// No per-row SwiftData access — bookStates dict is populated by the parent.

final class EmailSidebarViewController: NSViewController,
                                        NSTableViewDataSource,
                                        NSTableViewDelegate {

    // MARK: - Callbacks (set by parent before viewDidLoad)

    var onSelect: ((ReadingTarget?) -> Void)?
    var onOpen: ((ReadingTarget) -> Void)?
    var onLoadMore: (() -> Void)?
    var onEditFilter: (() -> Void)?
    var onClearFilter: (() -> Void)?
    var onContextMenuSetLiked: (([CalibreBook], Bool) -> Void)?
    var onContextMenuSkip: (([CalibreBook]) -> Void)?
    var onContextMenuMarkRead: (([CalibreBook]) -> Void)?
    var onContextMenuResetProgress: (([CalibreBook]) -> Void)?
    var onContextMenuOpen: (([CalibreBook]) -> Void)?
    var onContextMenuReadLater: (([CalibreBook]) -> Void)?
    var onContextMenuCollectionPicker: (([CalibreBook], NSView, NSRect) -> Void)?
    var onContextMenuRemoveFromCollection: (([CalibreBook], String) -> Void)?
    var onToggleLiked: (([CalibreBook]) -> Void)?
    var onToggleReadLater: (([CalibreBook]) -> Void)?
    var onToggleSeriesLiked: ((SeriesGroup) -> Void)?
    var onToggleSeriesReadLater: ((SeriesGroup) -> Void)?

    // MARK: - Dependencies

    var toolbarState: LibraryToolbarState?

    // MARK: - Data (set externally; didSet triggers reload)

    var books: [CalibreBook]    = [] { didSet { items = books.map { .book($0) } } }
    var items: [LibraryItem]    = [] { didSet { if !isApplyingSnapshot { reloadItemsPreservingSingleSelection(from: oldValue) } } }
    var bookStates: [Int: BookState] = [:] { didSet { if !isApplyingSnapshot { reloadVisibleRows() } } }
    var ao3Metadata: [Int: AO3MetadataRecord] = [:] { didSet { if !isApplyingSnapshot { reloadVisibleRows() } } }
    var likedIDs: Set<Int> = [] { didSet { if !isApplyingSnapshot { reloadVisibleRows() } } }
    var readLaterIDs: Set<Int> = [] { didSet { if !isApplyingSnapshot { reloadVisibleRows() } } }
    var likedSeriesFlags: [Int: SeriesCollectionFlag] = [:] { didSet { if !isApplyingSnapshot { reloadVisibleRows() } } }
    var readLaterSeriesFlags: [Int: SeriesCollectionFlag] = [:] { didSet { if !isApplyingSnapshot { reloadVisibleRows() } } }
    var searchMatchBadges: [Int: SearchMatchBadge] = [:] { didSet { if !isApplyingSnapshot { reloadVisibleRows() } } }
    /// Collection snapshot for building context menu submenus. Key = name, value = member calibreIDs.
    var collectionMembership: [String: Set<Int>] = [:] { didSet { if !isApplyingSnapshot { reloadVisibleRows() } } }
    /// The single collection ID the current filter is scoped to, if any — mirrors
    /// `LibraryRootView.activeCollectionID`. Non-nil only when exactly one complete
    /// `.collection` filter rule is active. Controls whether "Remove from Collection"
    /// appears in the context menu (set by the parent EmailLibraryViewController).
    var activeCollectionID: String?

    private var isApplyingSnapshot = false

    struct Snapshot {
        let items: [LibraryItem]
        let bookStates: [Int: BookState]
        let ao3Metadata: [Int: AO3MetadataRecord]
        let searchMatchBadges: [Int: SearchMatchBadge]
        let likedIDs: Set<Int>
        let readLaterIDs: Set<Int>
        let likedSeriesFlags: [Int: SeriesCollectionFlag]
        let readLaterSeriesFlags: [Int: SeriesCollectionFlag]
        let collectionMembership: [String: Set<Int>]
        let rebuildDegraded: Bool
        let activeCollectionID: String?
    }

    func applySnapshot(_ snapshot: Snapshot) {
        let oldItems = self.items
        let oldBookStates = self.bookStates
        let oldAO3Metadata = self.ao3Metadata
        let oldSearchMatchBadges = self.searchMatchBadges
        let oldLikedIDs = self.likedIDs
        let oldReadLaterIDs = self.readLaterIDs
        let oldLikedSeriesFlags = self.likedSeriesFlags
        let oldReadLaterSeriesFlags = self.readLaterSeriesFlags
        let oldCollectionMembership = self.collectionMembership
        let oldActiveCollectionID = self.activeCollectionID
        let structureChanged = EmailSidebarNavigationLogic.shouldReloadRowStructure(
            oldIDs: oldItems.map(\.id),
            newIDs: snapshot.items.map(\.id)
        )
        isApplyingSnapshot = true
        self.items = snapshot.items
        self.bookStates = snapshot.bookStates
        self.ao3Metadata = snapshot.ao3Metadata
        self.searchMatchBadges = snapshot.searchMatchBadges
        self.likedIDs = snapshot.likedIDs
        self.readLaterIDs = snapshot.readLaterIDs
        self.likedSeriesFlags = snapshot.likedSeriesFlags
        self.readLaterSeriesFlags = snapshot.readLaterSeriesFlags
        self.collectionMembership = snapshot.collectionMembership
        self.rebuildDegraded = snapshot.rebuildDegraded
        self.activeCollectionID = snapshot.activeCollectionID
        isApplyingSnapshot = false
        if snapshot.items.count > oldItems.count {
            hasTriggeredLoadMore = false
        }
        if structureChanged {
            reloadItemsPreservingSingleSelection(from: oldItems)
            reloadVisibleRows()
            return
        }
        let nonFlagVisualChanged = oldBookStates != snapshot.bookStates
            || oldAO3Metadata != snapshot.ao3Metadata
            || oldSearchMatchBadges != snapshot.searchMatchBadges
            || oldCollectionMembership != snapshot.collectionMembership
            || oldActiveCollectionID != snapshot.activeCollectionID
        if nonFlagVisualChanged {
            reloadVisibleRows()
            return
        }
        let flagsChanged = oldLikedIDs != snapshot.likedIDs
            || oldReadLaterIDs != snapshot.readLaterIDs
            || oldLikedSeriesFlags != snapshot.likedSeriesFlags
            || oldReadLaterSeriesFlags != snapshot.readLaterSeriesFlags
        if flagsChanged {
            reloadVisibleRowsWithChangedFlags(
                oldLikedIDs: oldLikedIDs,
                oldReadLaterIDs: oldReadLaterIDs,
                oldLikedSeriesFlags: oldLikedSeriesFlags,
                oldReadLaterSeriesFlags: oldReadLaterSeriesFlags
            )
        }
    }

    // MARK: - Private

    private var tableView: NSTableView!
    private var scrollView: NSScrollView!
    private var hasTriggeredLoadMore = false
    private var isRestoringSelection = false
    nonisolated(unsafe) private var themeObservers: [NSObjectProtocol] = []

    // MARK: - Degraded-data banner (Finding 12 follow-up)
    //
    // rebuildSidebarItems in EmailLibraryViewController has the identical
    // silent-catch pattern LibraryRootView's rebuildItems had before plan2
    // Finding 12 — five `try? await metaDB....` calls falling back to empty
    // data with no signal at all (not even a #if DEBUG print). This mirrors
    // LibraryRootView's fix on the AppKit side: a thin dismissible banner
    // above the sidebar list, toggled by the parent view controller.
    var onRetryTapped: (() -> Void)?
    var rebuildDegraded: Bool = false {
        didSet {
            guard isViewLoaded else { return }
            degradedBannerHeightConstraint?.constant = rebuildDegraded ? 28 : 0
            degradedBanner?.isHidden = !rebuildDegraded
        }
    }
    private var degradedBanner: NSView!
    private var degradedBannerHeightConstraint: NSLayoutConstraint!

    @objc private func retryButtonClicked() {
        onRetryTapped?()
    }

    // MARK: - Lifecycle

    override func loadView() {
        let container = NSView()

        let tv = SidebarTableView()
        tableView = tv
        tv.sidebarVC = self
        tableView.dataSource = self
        tableView.delegate   = self
        tableView.headerView = nil
        tableView.allowsMultipleSelection = true
        tableView.selectionHighlightStyle = .regular
        tableView.rowHeight  = 109
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.usesAutomaticRowHeights = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("BookColumn"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.target       = self
        tableView.doubleAction = #selector(handleDoubleClick)

        scrollView = NSScrollView()
        scrollView.documentView        = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers  = true
        scrollView.borderType          = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scrollView)

        let banner = NSView()
        banner.translatesAutoresizingMaskIntoConstraints = false
        banner.wantsLayer = true
        banner.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.15).cgColor
        banner.isHidden = true
        degradedBanner = banner

        let label = NSTextField(labelWithString: "Some library data couldn't load")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false

        let retryButton = NSButton(title: "Retry", target: self, action: #selector(retryButtonClicked))
        retryButton.bezelStyle = .inline
        retryButton.controlSize = .small
        retryButton.translatesAutoresizingMaskIntoConstraints = false

        banner.addSubview(label)
        banner.addSubview(retryButton)
        container.addSubview(banner)

        let heightConstraint = banner.heightAnchor.constraint(equalToConstant: 0)
        degradedBannerHeightConstraint = heightConstraint

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollDidChange),
            name: NSScrollView.didLiveScrollNotification, object: scrollView
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollDidChange),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )

        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: container.topAnchor),
            banner.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            heightConstraint,
            label.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            retryButton.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -8),
            retryButton.centerYAnchor.constraint(equalTo: banner.centerYAnchor),

            scrollView.topAnchor.constraint(equalTo: banner.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        view = container
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.tableColumns.first?.width = tableView.bounds.width

        themeObservers = [
            Notification.Name.badgePaletteDidChange,
            .appAccentDidChange,
            .surfacePaletteDidChange,
            NSColor.systemColorsDidChangeNotification
        ].map { name in
            NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reloadAppearance()
                }
            }
        }
    }

    func reloadAppearance() {
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let store = ThemePaletteStore.shared
        tableView?.intercellSpacing = NSSize(
            width: 0,
            height: store.rowDensity.emailSidebarIntercellSpacing
        )
        tableView?.gridStyleMask = .solidHorizontalGridLineMask
        if let hexSet = store.resolvedSurfaceHexSet(isDark: isDark),
           let bgColor = NSColor(cssHex: hexSet.sidebarBackground) ?? NSColor(cssHex: hexSet.listBackground) {
            tableView?.backgroundColor = bgColor
            tableView?.gridColor = NSColor(cssHex: hexSet.hairline) ?? .separatorColor
            scrollView?.drawsBackground = true
            scrollView?.backgroundColor = bgColor
        } else {
            tableView?.backgroundColor = .controlBackgroundColor
            tableView?.gridColor = .separatorColor
            scrollView?.drawsBackground = true
            scrollView?.backgroundColor = .controlBackgroundColor
        }
        view.needsDisplay = true
        scrollView?.needsDisplay = true
        tableView?.reloadData()
        tableView?.needsDisplay = true
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    // MARK: - NSTableViewDelegate

    func tableView(_ tableView: NSTableView,
                   viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("EmailBookCell")
        let cell: EmailBookCellView
        if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? EmailBookCellView {
            cell = reused
        } else {
            cell = EmailBookCellView()
            cell.identifier = id
        }
        let item = items[row]
        let readPercent: Double
        if case .series(let series) = item, !series.works.isEmpty {
            let total = series.works.reduce(0.0) { $0 + (bookStates[$1.id]?.totalReadPercent ?? 0) }
            readPercent = total / Double(series.works.count)
        } else {
            readPercent = bookStates[item.primaryBook.id]?.totalReadPercent ?? 0
        }
        cell.configure(
            content: EmailBookCellView.RowContent(
                item: item,
                readPercent: readPercent,
                ao3Metadata: ao3Metadata[item.primaryBook.id],
                isLiked: likedIDs.contains(item.primaryBook.id),
                isInReadLater: readLaterIDs.contains(item.primaryBook.id),
                collectionPills: manualCollectionPills(for: item),
                showCollectionPills: ReaderPreferences.shared.emailPillsShowCollections,
                searchBadge: searchMatchBadges[item.primaryBook.id],
                likeState: seriesState(item, flags: likedSeriesFlags, effectiveIDs: likedIDs),
                readLaterState: seriesState(item, flags: readLaterSeriesFlags, effectiveIDs: readLaterIDs)
            ),
            onToggleLiked: { [weak self] item in
                if case .series(let series) = item {
                    self?.onToggleSeriesLiked?(series)
                } else {
                    self?.onToggleLiked?(item.contextBooks)
                }
            },
            onToggleReadLater: { [weak self] item in
                if case .series(let series) = item {
                    self?.onToggleSeriesReadLater?(series)
                } else {
                    self?.onToggleReadLater?(item.contextBooks)
                }
            }
        )
        return cell
    }

    private func seriesState(_ item: LibraryItem, flags: [Int: SeriesCollectionFlag], effectiveIDs: Set<Int>) -> SeriesLikeState? {
        guard case .series(let series) = item else { return nil }
        let memberIDs = Set(series.works.map(\.id))
        if let seriesID = series.seriesID, let flag = flags[seriesID] {
            return SeriesPressPlanner.state(flagIsSet: true, exclusions: flag.exclusions,
                                            memberIDs: memberIDs, effectiveIDs: effectiveIDs)
        }
        return SeriesPressPlanner.state(flagIsSet: false, exclusions: [], memberIDs: memberIDs, effectiveIDs: effectiveIDs)
    }

    private func manualCollectionPills(for item: LibraryItem) -> [String] {
        let ids = Set(item.contextBooks.map(\.id))
        return collectionMembership.compactMap { name, members in
            guard !Self.systemCollectionNames.contains(name),
                  !ids.isDisjoint(with: members) else { return nil }
            return name
        }.sorted()
    }

    private func hasManualCollectionPills(for item: LibraryItem) -> Bool {
        let contextBooks = item.contextBooks
        for (name, members) in collectionMembership {
            guard !Self.systemCollectionNames.contains(name) else { continue }
            for book in contextBooks where members.contains(book.id) {
                return true
            }
        }
        return false
    }

    private static let systemCollectionNames: Set<String> = [
        "Liked", "Read Later", "Skipped", "Finished", "In Progress", "Has Annotations",
        SystemCollectionID.seriesOrMergedName
    ]

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard row >= 0, row < items.count else { return 109 }
        let item = items[row]
        let meta = ao3Metadata[item.primaryBook.id]
        let hasSearchBadge = searchMatchBadges[item.primaryBook.id] != nil
        let hasPills: Bool
        if hasSearchBadge {
            hasPills = true
        } else if ReaderPreferences.shared.emailPillsShowCollections {
            hasPills = hasManualCollectionPills(for: item)
        } else {
            hasPills = EmailBookCellView.hasMetadataPills(for: item, ao3Metadata: meta)
        }
        return EmailBookCellView.rowHeight(for: item, ao3Metadata: meta, hasPills: hasPills)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isRestoringSelection else { return }
        onSelect?(singleSelectedTarget())
        triggerLoadMoreIfNearEnd(selectedRow: tableView.selectedRow)
    }

    @objc private func handleDoubleClick() {
        let row = tableView.clickedRow
        guard row >= 0, row < items.count else { return }
        onOpen?(items[row].readingTarget)
    }

    // MARK: - Scroll pagination

    @objc private func scrollDidChange(_ notification: Notification) {
        let clip = scrollView.contentView
        guard let doc = scrollView.documentView else { return }
        let visBottom = clip.documentVisibleRect.maxY
        let docHeight = doc.frame.height
        guard EmailSidebarNavigationLogic.shouldTriggerLoadMoreForScroll(
            visibleMaxY: visBottom,
            documentHeight: docHeight
        ) else { return }
        requestLoadMoreIfReady()
    }

    private func triggerLoadMoreIfNearEnd(selectedRow: Int) {
        guard EmailSidebarNavigationLogic.shouldTriggerLoadMoreForSelection(
            selectedRow: selectedRow,
            totalCount: items.count
        ) else { return }
        requestLoadMoreIfReady()
    }

    private func requestLoadMoreIfReady() {
        guard !hasTriggeredLoadMore else { return }
        hasTriggeredLoadMore = true
        onLoadMore?()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            self?.hasTriggeredLoadMore = false
        }
    }

    // MARK: - Context menu (called by SidebarTableView on right-click)

    func contextMenu(for row: Int) -> NSMenu? {
        guard row >= 0, row < items.count else { return nil }
        let book = items[row].primaryBook
        let selectedBooks = contextBooks(fallbackRow: row)
        let isBulk = selectedBooks.count > 1

        let menu = NSMenu()

        // Open
        let openItem = NSMenuItem(title: isBulk ? "Open Selected" : "Open", action: #selector(contextOpen(_:)), keyEquivalent: "")
        openItem.target = self
        openItem.representedObject = selectedBooks
        menu.addItem(openItem)

        // Book Info (single item)
        if !isBulk {
            let infoItem = NSMenuItem(title: "Book Info…", action: #selector(contextBookInfo(_:)), keyEquivalent: "")
            infoItem.target = self
            infoItem.representedObject = book
            menu.addItem(infoItem)
        }

        // Reveal in Finder
        let revealTitle = isBulk ? "Reveal Selected in Finder" : "Reveal in Finder"
        let revealItem = NSMenuItem(title: revealTitle, action: #selector(contextRevealInFinder(_:)), keyEquivalent: "")
        revealItem.target = self
        revealItem.representedObject = selectedBooks
        menu.addItem(revealItem)

        menu.addItem(.separator())

        // Like / Unlike & Read Later (series-aware when right-clicking a single grouped series)
        if !isBulk, case .series(let series) = items[row] {
            if series.isFlaggable {
                let seriesLiked = series.seriesID.map { likedSeriesFlags[$0] != nil } ?? false
                let likeItem = NSMenuItem(
                    title: seriesLiked ? "Unlike Series" : "Like Series",
                    action: #selector(contextToggleSeriesLiked(_:)),
                    keyEquivalent: ""
                )
                likeItem.target = self
                likeItem.representedObject = series
                menu.addItem(likeItem)

                let seriesReadLater = series.seriesID.map { readLaterSeriesFlags[$0] != nil } ?? false
                let readLaterItem = NSMenuItem(
                    title: seriesReadLater ? "Remove Series from Read Later" : "Add Series to Read Later",
                    action: #selector(contextToggleSeriesReadLater(_:)),
                    keyEquivalent: ""
                )
                readLaterItem.target = self
                readLaterItem.representedObject = series
                menu.addItem(readLaterItem)
            }
        } else {
            if isBulk {
                let likeItem = NSMenuItem(title: "Like Selected", action: #selector(contextLike(_:)), keyEquivalent: "")
                likeItem.target = self
                likeItem.representedObject = ["books": selectedBooks, "liked": true] as [String: Any]
                menu.addItem(likeItem)
                let unlikeItem = NSMenuItem(title: "Unlike Selected", action: #selector(contextLike(_:)), keyEquivalent: "")
                unlikeItem.target = self
                unlikeItem.representedObject = ["books": selectedBooks, "liked": false] as [String: Any]
                menu.addItem(unlikeItem)
            } else {
                let likeTitle = likedIDs.contains(book.id) ? "Unlike" : "Like"
                let likeItem  = NSMenuItem(title: likeTitle, action: #selector(contextLike(_:)), keyEquivalent: "")
                likeItem.target = self
                likeItem.representedObject = ["books": selectedBooks, "liked": !likedIDs.contains(book.id)] as [String: Any]
                menu.addItem(likeItem)
            }

            let singleReadLaterTitle = readLaterIDs.contains(book.id) ? "Remove from Read Later" : "Add to Read Later"
            let readLaterItem = NSMenuItem(
                title: isBulk ? "Add Selected to Read Later" : singleReadLaterTitle,
                action: #selector(contextReadLater(_:)),
                keyEquivalent: ""
            )
            readLaterItem.target = self
            readLaterItem.representedObject = selectedBooks
            menu.addItem(readLaterItem)
        }

        let markReadItem = NSMenuItem(title: isBulk ? "Mark Selected as Read" : "Mark as Read", action: #selector(contextMarkRead(_:)), keyEquivalent: "")
        markReadItem.target = self
        markReadItem.representedObject = selectedBooks
        menu.addItem(markReadItem)

        let resetItem = NSMenuItem(title: "Reset Reading Progress", action: #selector(contextResetProgress(_:)), keyEquivalent: "")
        resetItem.target = self
        resetItem.representedObject = selectedBooks
        menu.addItem(resetItem)

        let skipItem = NSMenuItem(title: isBulk ? "Skip Selected" : "Skip", action: #selector(contextSkip(_:)), keyEquivalent: "")
        skipItem.target = self
        skipItem.representedObject = selectedBooks
        menu.addItem(skipItem)

        menu.addItem(.separator())

        let collectionItem = NSMenuItem(title: "Add to Collection…", action: #selector(contextShowCollectionPicker(_:)), keyEquivalent: "")
        collectionItem.target = self
        collectionItem.representedObject = ["books": selectedBooks, "row": row] as [String: Any]
        menu.addItem(collectionItem)

        if let activeCollectionID {
            let removeItem = NSMenuItem(title: "Remove from Collection", action: #selector(contextRemoveFromCollection(_:)), keyEquivalent: "")
            removeItem.target = self
            removeItem.representedObject = ["books": selectedBooks, "collectionID": activeCollectionID] as [String: Any]
            menu.addItem(removeItem)
        }

        if !isBulk,
           let blockMenuItem = BlockedMenuBuilder.makeSubmenuItem(
               for: selectedBooks,
               ao3Metadata: ao3Metadata[book.id],
               session: AppDelegate.shared?.session
           ) {
            menu.addItem(.separator())
            menu.addItem(blockMenuItem)
        }

        return menu
    }

    @objc private func contextOpen(_ sender: NSMenuItem) {
        guard let books = sender.representedObject as? [CalibreBook] else { return }
        onContextMenuOpen?(books)
    }

    @objc private func contextBookInfo(_ sender: NSMenuItem) {
        guard let book = sender.representedObject as? CalibreBook,
              let window = view.window else { return }
        let libraryWC = window.windowController as? LibraryWindowController
        BookInfoPresenter.present(
            book: book,
            ao3Record: ao3Metadata[book.id],
            session: AppDelegate.shared?.session,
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

    @objc private func contextRevealInFinder(_ sender: NSMenuItem) {
        guard let books = sender.representedObject as? [CalibreBook] else { return }
        AppDelegate.shared?.revealInFinder(books: books)
    }

    @objc private func contextLike(_ sender: NSMenuItem) {
        guard let dict = sender.representedObject as? [String: Any],
              let books = dict["books"] as? [CalibreBook],
              let liked = dict["liked"] as? Bool else { return }
        onContextMenuSetLiked?(books, liked)
    }

    @objc private func contextSkip(_ sender: NSMenuItem) {
        guard let books = sender.representedObject as? [CalibreBook] else { return }
        onContextMenuSkip?(books)
    }

    @objc private func contextMarkRead(_ sender: NSMenuItem) {
        guard let books = sender.representedObject as? [CalibreBook] else { return }
        onContextMenuMarkRead?(books)
    }

    @objc private func contextResetProgress(_ sender: NSMenuItem) {
        guard let books = sender.representedObject as? [CalibreBook] else { return }
        onContextMenuResetProgress?(books)
    }

    @objc private func contextReadLater(_ sender: NSMenuItem) {
        guard let books = sender.representedObject as? [CalibreBook] else { return }
        onContextMenuReadLater?(books)
    }

    @objc private func contextToggleSeriesLiked(_ sender: NSMenuItem) {
        guard let series = sender.representedObject as? SeriesGroup else { return }
        onToggleSeriesLiked?(series)
    }

    @objc private func contextToggleSeriesReadLater(_ sender: NSMenuItem) {
        guard let series = sender.representedObject as? SeriesGroup else { return }
        onToggleSeriesReadLater?(series)
    }

    @objc private func contextShowCollectionPicker(_ sender: NSMenuItem) {
        guard let dict = sender.representedObject as? [String: Any],
              let books = dict["books"] as? [CalibreBook],
              let row = dict["row"] as? Int,
              row >= 0,
              row < tableView.numberOfRows else { return }
        onContextMenuCollectionPicker?(books, tableView, tableView.rect(ofRow: row))
    }

    @objc private func contextRemoveFromCollection(_ sender: NSMenuItem) {
        guard let dict = sender.representedObject as? [String: Any],
              let books = dict["books"] as? [CalibreBook],
              let collectionID = dict["collectionID"] as? String else { return }
        onContextMenuRemoveFromCollection?(books, collectionID)
    }

    func updateSelectionForContextClick(row: Int, event: NSEvent) {
        guard row >= 0, row < items.count else { return }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.command) {
            if tableView.selectedRowIndexes.contains(row) {
                tableView.deselectRow(row)
            } else {
                tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: true)
            }
        } else if modifiers.contains(.shift), tableView.selectedRow >= 0 {
            let lower = min(tableView.selectedRow, row)
            let upper = max(tableView.selectedRow, row)
            tableView.selectRowIndexes(IndexSet(integersIn: lower...upper), byExtendingSelection: false)
        } else if !tableView.selectedRowIndexes.contains(row) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    private func contextBooks(fallbackRow row: Int) -> [CalibreBook] {
        let selected = tableView.selectedRowIndexes.compactMap { idx in
            idx >= 0 && idx < items.count ? items[idx].contextBooks : nil
        }.flatMap { $0 }
        return selected.isEmpty ? items[row].contextBooks : selected
    }

    private func reloadItemsPreservingSingleSelection(from oldItems: [LibraryItem]) {
        guard let tableView else { return }
        let selectedIndexes = tableView.selectedRowIndexes
        let selectedItem: LibraryItem? = selectedIndexes.count == 1
            ? selectedIndexes.compactMap { idx in idx >= 0 && idx < oldItems.count ? oldItems[idx] : nil }.first
            : nil

        isRestoringSelection = true
        tableView.reloadData()
        tableView.deselectAll(nil)

        if let restoredIndex = EmailSidebarNavigationLogic.restoredRowIndex(
            forSelectedItemID: selectedItem?.id,
            fallbackPrimaryBookID: selectedItem?.primaryBook.id,
            in: items
        ) {
            tableView.selectRowIndexes(IndexSet(integer: restoredIndex), byExtendingSelection: false)
        }
        isRestoringSelection = false

        onSelect?(singleSelectedTarget())
    }

    private func singleSelectedTarget() -> ReadingTarget? {
        let indexes = tableView.selectedRowIndexes
        guard indexes.count == 1, let row = indexes.first, row >= 0, row < items.count else {
            return nil
        }
        return items[row].readingTarget
    }

    private func reloadVisibleRows() {
        guard let tableView else { return }
        let visibleRows = tableView.rows(in: tableView.visibleRect)
        guard visibleRows.location != NSNotFound,
              visibleRows.length > 0,
              visibleRows.location >= 0,
              visibleRows.location < tableView.numberOfRows,
              tableView.numberOfColumns > 0 else { return }
        let upperBound = min(visibleRows.location + visibleRows.length, tableView.numberOfRows)
        guard upperBound > visibleRows.location else { return }
        tableView.reloadData(
            forRowIndexes: IndexSet(integersIn: visibleRows.location..<upperBound),
            columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns)
        )
    }

    private func reloadVisibleRowsWithChangedFlags(
        oldLikedIDs: Set<Int>,
        oldReadLaterIDs: Set<Int>,
        oldLikedSeriesFlags: [Int: SeriesCollectionFlag],
        oldReadLaterSeriesFlags: [Int: SeriesCollectionFlag]
    ) {
        guard let tableView else { return }
        let visibleRows = tableView.rows(in: tableView.visibleRect)
        guard visibleRows.location != NSNotFound,
              visibleRows.length > 0,
              visibleRows.location >= 0,
              visibleRows.location < tableView.numberOfRows,
              tableView.numberOfColumns > 0 else { return }
        let upperBound = min(visibleRows.location + visibleRows.length, min(tableView.numberOfRows, items.count))
        guard upperBound > visibleRows.location else { return }
        var changed = IndexSet()
        for row in visibleRows.location..<upperBound {
            let item = items[row]
            let primaryID = item.primaryBook.id
            let likedChanged = oldLikedIDs.contains(primaryID) != likedIDs.contains(primaryID)
            let readLaterChanged = oldReadLaterIDs.contains(primaryID) != readLaterIDs.contains(primaryID)
            let seriesLikeChanged = seriesState(item, flags: oldLikedSeriesFlags, effectiveIDs: oldLikedIDs)
                != seriesState(item, flags: likedSeriesFlags, effectiveIDs: likedIDs)
            let seriesReadLaterChanged = seriesState(item, flags: oldReadLaterSeriesFlags, effectiveIDs: oldReadLaterIDs)
                != seriesState(item, flags: readLaterSeriesFlags, effectiveIDs: readLaterIDs)
            if likedChanged || readLaterChanged || seriesLikeChanged || seriesReadLaterChanged {
                changed.insert(row)
            }
        }
        guard !changed.isEmpty else { return }
        tableView.reloadData(
            forRowIndexes: changed,
            columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns)
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        themeObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }
}

// MARK: - SidebarTableView
//
// NSTableView subclass that forwards right-clicks to the sidebar VC so it can
// build a context menu from the clicked row — matching the list-view context menu.

extension EmailSidebarViewController {
    /// Selects and scrolls to the row representing `calibreID` (either a standalone book
    /// row or a grouped series row containing that work) without re-triggering `onSelect`.
    func selectRow(containingBookID calibreID: Int) {
        guard let row = EmailSidebarNavigationLogic.rowIndex(containingBookID: calibreID, in: items) else {
            return
        }
        isRestoringSelection = true
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
        isRestoringSelection = false
        triggerLoadMoreIfNearEnd(selectedRow: row)
    }

    /// Moves keyboard selection by `delta` (+1 down, -1 up) with safe clamping and
    /// grouped-series compatibility when no row is currently selected.
    func stepSelection(by delta: Int) {
        guard let targetRow = EmailSidebarNavigationLogic.steppedRowIndex(
            from: tableView.selectedRow,
            delta: delta,
            totalCount: items.count
        ) else { return }
        tableView.selectRowIndexes(IndexSet(integer: targetRow), byExtendingSelection: false)
        tableView.scrollRowToVisible(targetRow)
    }

    func openSelectedItemInReader() {
        let rows = tableView.selectedRowIndexes
        guard !rows.isEmpty else { return }
        for row in rows where row >= 0 && row < items.count {
            switch items[row] {
            case .book(let book):
                AppDelegate.shared?.openReaderWindow(book: book)
            case .series(let series):
                AppDelegate.shared?.openReaderWindow(target: .series(series))
            case .orphanedSeriesEntry(let book, _):
                AppDelegate.shared?.openReaderWindow(book: book)
            }
        }
    }

    func quickLookSelectedItem() {
        guard let window = view.window else { return }
        let row = tableView.selectedRow
        guard row >= 0, row < items.count else { return }
        let book: CalibreBook?
        switch items[row] {
        case .book(let selectedBook):                book = selectedBook
        case .series(let selectedSeries):            book = selectedSeries.works.first
        case .orphanedSeriesEntry(let selectedBook, _): book = selectedBook
        }
        guard let book else { return }
        let libraryWC = window.windowController as? LibraryWindowController
        BookInfoPresenter.present(
            book: book,
            ao3Record: ao3Metadata[book.id],
            session: AppDelegate.shared?.session,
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
}

final class SidebarTableView: NSTableView {
    weak var sidebarVC: EmailSidebarViewController?

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row   = self.row(at: point)
        sidebarVC?.updateSelectionForContextClick(row: row, event: event)
        return sidebarVC?.contextMenu(for: row) ?? super.menu(for: event)
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        true
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 36 where modifiers.isEmpty, 76 where modifiers.isEmpty: // Return / Enter -> Open in Reader
            sidebarVC?.openSelectedItemInReader()
        case 36 where modifiers == .control, 76 where modifiers == .control,
             109 where modifiers == .shift, 110 where modifiers.isEmpty: // Ctrl+Return / Shift+F10 / Menu
            openContextMenuForSelectedRow()
        case 49 where modifiers.isEmpty: // Spacebar -> Open in Reader
            sidebarVC?.openSelectedItemInReader()
        case 125 where modifiers.isEmpty: // Down Arrow -> Next row (including grouped series)
            sidebarVC?.stepSelection(by: 1)
        case 126 where modifiers.isEmpty: // Up Arrow -> Previous row (including grouped series)
            sidebarVC?.stepSelection(by: -1)
        case 115 where modifiers.isEmpty: // Home -> First row
            if let vc = sidebarVC, !vc.items.isEmpty {
                selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                scrollRowToVisible(0)
            }
        case 119 where modifiers.isEmpty: // End -> Last row
            if let vc = sidebarVC, !vc.items.isEmpty {
                let last = vc.items.count - 1
                selectRowIndexes(IndexSet(integer: last), byExtendingSelection: false)
                scrollRowToVisible(last)
            }
        case 53 where modifiers.isEmpty: // Escape -> Clear selection
            deselectAll(nil)
        default:
            super.keyDown(with: event)
        }
    }

    private func openContextMenuForSelectedRow() {
        let row = selectedRow
        guard row >= 0, let menu = sidebarVC?.contextMenu(for: row) else { return }
        let rowRect = rect(ofRow: row)
        menu.popUp(positioning: nil, at: NSPoint(x: rowRect.minX + 20, y: rowRect.midY), in: self)
    }
}

// MARK: - EmailSidebarNavigationLogic

/// Pure navigation and pagination decision helpers for `EmailSidebarViewController`.
enum EmailSidebarNavigationLogic {
    static func shouldReloadRowStructure(oldIDs: [String], newIDs: [String]) -> Bool {
        oldIDs != newIDs
    }

    struct RowIdentity: Equatable {
        let itemID: String
        let primaryBookID: Int
    }

    static func restoredRowIndex(
        forSelectedItemID selectedItemID: String?,
        fallbackPrimaryBookID: Int?,
        in items: [LibraryItem]
    ) -> Int? {
        restoredRowIndex(
            forSelectedItemID: selectedItemID,
            fallbackPrimaryBookID: fallbackPrimaryBookID,
            in: items.map { RowIdentity(itemID: $0.id, primaryBookID: $0.primaryBook.id) }
        )
    }

    static func restoredRowIndex(
        forSelectedItemID selectedItemID: String?,
        fallbackPrimaryBookID: Int?,
        in rows: [RowIdentity]
    ) -> Int? {
        if let selectedItemID, let exactIndex = rows.firstIndex(where: { $0.itemID == selectedItemID }) {
            return exactIndex
        }
        if let fallbackPrimaryBookID {
            return rows.firstIndex(where: { $0.primaryBookID == fallbackPrimaryBookID })
        }
        return nil
    }

    static func shouldTriggerLoadMoreForSelection(
        selectedRow: Int,
        totalCount: Int,
        threshold: Int = 5
    ) -> Bool {
        guard totalCount > 0, selectedRow >= 0 else { return false }
        return selectedRow >= max(0, totalCount - threshold)
    }

    static func shouldTriggerLoadMoreForScroll(
        visibleMaxY: CGFloat,
        documentHeight: CGFloat,
        threshold: CGFloat = 150
    ) -> Bool {
        documentHeight > 0 && visibleMaxY >= documentHeight - threshold
    }

    /// Computes the next clamped row index for keyboard arrow navigation (`delta == +1` or `-1`).
    /// When no row is selected (`currentRow < 0`), Down selects row 0 and Up selects the last row.
    static func steppedRowIndex(from currentRow: Int, delta: Int, totalCount: Int) -> Int? {
        guard totalCount > 0, delta != 0 else { return nil }
        if currentRow < 0 {
            return delta > 0 ? 0 : (totalCount - 1)
        }
        return min(max(0, currentRow + delta), totalCount - 1)
    }

    /// Locates the row matching `calibreID`, checking standalone books first and then
    /// grouped series rows whose member works contain `calibreID`.
    static func rowIndex(containingBookID calibreID: Int, in items: [LibraryItem]) -> Int? {
        if let exact = items.firstIndex(where: { item in
            if case .book(let book) = item { return book.id == calibreID }
            return false
        }) {
            return exact
        }
        return items.firstIndex(where: { item in
            if case .series(let series) = item {
                return series.works.contains(where: { $0.id == calibreID })
            }
            return false
        })
    }
}
