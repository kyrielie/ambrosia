import AppKit
import SwiftUI

/// Presents transient `NSPopover`s anchored to rows in `LibraryItemTable`,
/// keeping popover state out of individual recycled table cells.
@MainActor
final class LibraryRowPopoverController {
    weak var tableView: NSTableView?
    var itemIndexLookup: ((String) -> Int?)?
    private var activePopover: NSPopover?

    func show<Content: View>(
        _ content: Content,
        forItemID itemID: String,
        session: LibrarySession,
        colorScheme: ColorScheme?
    ) {
        activePopover?.close()
        guard let tableView else { return }

        let anchorRect: NSRect
        if let row = itemIndexLookup?(itemID), row >= 0, row < tableView.numberOfRows {
            anchorRect = tableView.rect(ofRow: row)
        } else {
            anchorRect = NSRect(
                x: tableView.visibleRect.midX - 1,
                y: tableView.visibleRect.midY - 1,
                width: 2,
                height: 2
            )
        }

        let popover = NSPopover()
        popover.behavior = .semitransient
        let root = content
            .environment(session)
            .preferredColorScheme(colorScheme)
            .preventInitialButtonFocus()
        popover.contentViewController = NSHostingController(rootView: root)
        activePopover = popover
        popover.show(relativeTo: anchorRect, of: tableView, preferredEdge: .maxX)
    }

    func close() {
        activePopover?.close()
        activePopover = nil
    }
}

/// AppKit `NSTableView`-backed list for library rows with cell reuse,
/// precomputed height caching, native multi-selection, and `NSMenu` support.
struct LibraryItemTable<Row: View>: NSViewRepresentable {
    let items: [LibraryItem]
    @Binding var selection: Set<String>
    let useInsetCards: Bool
    let rowDensity: RowDensity
    let hairlineColor: Color
    let layoutVersion: Int
    let contentVersion: Int
    let scrollResetKey: String
    var isActive: Bool = true
    let listBackground: Color
    let appearance: NSAppearance?
    let popoverController: LibraryRowPopoverController
    let rowBuilder: (LibraryItem) -> Row
    let onOpen: ([LibraryItem]) -> Void
    let menuProvider: (_ clicked: LibraryItem, _ selected: [LibraryItem]) -> NSMenu?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let tableView = LibraryItemNSTableView()
        tableView.headerView = nil
        tableView.allowsMultipleSelection = true
        tableView.selectionHighlightStyle = .regular
        tableView.usesAutomaticRowHeights = false
        tableView.intercellSpacing = NSSize(width: 0, height: useInsetCards ? rowDensity.insetCardSpacing : 0)
        tableView.gridStyleMask = useInsetCards ? [] : .solidHorizontalGridLineMask
        tableView.gridColor = NSColor(hairlineColor)
        tableView.backgroundColor = .clear
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("LibraryItemColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let coordinator = context.coordinator
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        tableView.handler = coordinator
        tableView.target = coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick)

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.appearance = appearance
        tableView.appearance = appearance
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor(listBackground)

        coordinator.tableView = tableView
        coordinator.scrollView = scrollView
        coordinator.startObservingResize(scrollView: scrollView)
        popoverController.tableView = tableView
        popoverController.itemIndexLookup = { [weak coordinator] itemID in
            coordinator?.items.firstIndex(where: { $0.id == itemID })
        }

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let tableView = coordinator.tableView else { return }

        if scrollView.appearance != appearance {
            scrollView.appearance = appearance
        }
        if tableView.appearance != appearance {
            tableView.appearance = appearance
        }
        let desiredBackground = NSColor(listBackground)
        if scrollView.backgroundColor != desiredBackground {
            scrollView.backgroundColor = desiredBackground
            scrollView.needsDisplay = true
        }
        let desiredSpacing = NSSize(width: 0, height: useInsetCards ? rowDensity.insetCardSpacing : 0)
        if tableView.intercellSpacing != desiredSpacing {
            tableView.intercellSpacing = desiredSpacing
        }
        let desiredGrid: NSTableView.GridLineStyle = useInsetCards ? [] : .solidHorizontalGridLineMask
        if tableView.gridStyleMask != desiredGrid {
            tableView.gridStyleMask = desiredGrid
        }
        let desiredGridColor = NSColor(hairlineColor)
        if tableView.gridColor != desiredGridColor {
            tableView.gridColor = desiredGridColor
        }

        let itemsChanged = coordinator.items != items
        let layoutChanged = coordinator.layoutVersion != layoutVersion
        let visualChanged = coordinator.contentVersion != contentVersion

        if !isActive {
            if itemsChanged || layoutChanged || visualChanged {
                coordinator.needsReloadWhenActive = true
            }
            return
        }

        let rawWidth = max(
            tableView.tableColumns.first?.width ?? 0,
            scrollView.contentSize.width
        )
        let pendingActivationReload = coordinator.needsReloadWhenActive

        if rawWidth <= 1 {
            coordinator.items = items
            coordinator.layoutVersion = layoutVersion
            coordinator.contentVersion = contentVersion
            coordinator.measuredWidth = 0
            coordinator.needsReloadWhenActive = true
        } else {
            let width = coordinator.effectiveRowWidth()
            let widthChanged = LibraryItemTableLayoutMath.shouldInvalidateHeights(
                previousWidth: coordinator.measuredWidth,
                newWidth: width
            )

            if itemsChanged || layoutChanged || widthChanged || pendingActivationReload {
                coordinator.items = items
                coordinator.layoutVersion = layoutVersion
                coordinator.contentVersion = contentVersion
                coordinator.measuredWidth = width
                coordinator.needsReloadWhenActive = false
                coordinator.precomputeHeights(width: CGFloat(width))
                tableView.reloadData()
            } else if visualChanged {
                coordinator.contentVersion = contentVersion
                coordinator.reloadVisibleRows()
            }
        }

        coordinator.syncTableSelection(to: selection)

        if coordinator.lastScrollResetKey != scrollResetKey {
            coordinator.lastScrollResetKey = scrollResetKey
            if !items.isEmpty {
                tableView.scrollRowToVisible(0)
            }
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, LibraryItemTableHandling {
        var parent: LibraryItemTable
        weak var tableView: LibraryItemNSTableView?
        weak var scrollView: NSScrollView?

        var items: [LibraryItem] = []
        var layoutVersion: Int = -1
        var contentVersion: Int = -1
        var measuredWidth: Int = 0
        var lastScrollResetKey: String = ""
        var needsReloadWhenActive: Bool = false

        private var heightCache: [HeightCacheKey: CGFloat] = [:]
        private var heightCacheOrder: [HeightCacheKey] = []
        private var measuringHost: NSHostingView<MeasuringRowWrapper<Row>>?
        private var isSyncingSelection = false
        private let resizeObserverBag = AppKitObserverBag()
        private let resizeDebouncer = DebounceTimer(delay: 0.08)
        nonisolated(unsafe) private var cacheRegistryToken: UUID?

        init(_ parent: LibraryItemTable) {
            self.parent = parent
            super.init()
            cacheRegistryToken = CacheRegistry.shared.register(name: "LibraryItemTable") { [weak self] level in
                self?.trimHeightCache(level: level)
            }
        }

        deinit {
            if let token = cacheRegistryToken {
                Task { @MainActor in
                    CacheRegistry.shared.unregister(token)
                }
            }
        }

        func trimHeightCache(level: CacheRegistry.MemoryPressureLevel) {
            heightCache.removeAll(keepingCapacity: false)
            heightCacheOrder.removeAll(keepingCapacity: false)
            if level == .backgroundIdle || level == .critical {
                measuringHost = nil
            }
        }

        func startObservingResize(scrollView: NSScrollView) {
            resizeObserverBag.removeAll()
            scrollView.contentView.postsFrameChangedNotifications = true
            resizeObserverBag.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView.contentView
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleContainerResize()
                }
            }
        }

        func effectiveRowWidth() -> Int {
            LibraryItemTableLayoutMath.quantizedWidth(
                columnWidth: tableView?.tableColumns.first?.width ?? 0,
                contentWidth: scrollView?.contentSize.width ?? tableView?.bounds.width ?? 0
            )
        }

        func handleContainerResize() {
            guard parent.isActive else {
                needsReloadWhenActive = true
                return
            }
            guard !items.isEmpty, let tableView else { return }
            let rawWidth = max(
                tableView.tableColumns.first?.width ?? 0,
                scrollView?.contentSize.width ?? 0
            )
            guard rawWidth > 1 else { return }
            let width = effectiveRowWidth()
            guard LibraryItemTableLayoutMath.shouldInvalidateHeights(
                previousWidth: measuredWidth,
                newWidth: width
            ) else { return }
            if measuredWidth == 0 {
                resizeDebouncer.cancel()
                measuredWidth = width
                precomputeHeights(width: CGFloat(width))
                tableView.reloadData()
                return
            }
            resizeDebouncer.schedule { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let tableView = self.tableView, !self.items.isEmpty else { return }
                    let latestWidth = self.effectiveRowWidth()
                    guard LibraryItemTableLayoutMath.shouldInvalidateHeights(
                        previousWidth: self.measuredWidth,
                        newWidth: latestWidth
                    ) else { return }
                    self.measuredWidth = latestWidth
                    self.precomputeHeights(width: CGFloat(latestWidth))
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0
                        context.allowsImplicitAnimation = false
                        tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<self.items.count))
                    }
                }
            }
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            handleContainerResize()
        }

        func reloadVisibleRows() {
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

        private func measureAndCacheRowHeight(
            for item: LibraryItem,
            width: CGFloat,
            quantizedWidth: Int
        ) -> CGFloat {
            let key = HeightCacheKey(id: item.id, width: quantizedWidth, version: layoutVersion)
            if let cached = heightCache[key] {
                return cached
            }
            let wrapped = MeasuringRowWrapper(width: width, content: parent.rowBuilder(item))
            let host: NSHostingView<MeasuringRowWrapper<Row>>
            if let existing = measuringHost {
                existing.rootView = wrapped
                host = existing
            } else {
                let created = NSHostingView(rootView: wrapped)
                measuringHost = created
                host = created
            }
            host.appearance = parent.appearance
            host.frame = NSRect(x: 0, y: 0, width: width, height: 10_000)
            host.layoutSubtreeIfNeeded()
            let height = max(44, ceil(host.fittingSize.height))
            heightCache[key] = height
            heightCacheOrder.append(key)
            return height
        }

        private func trimHeightCacheIfNeeded() {
            let maxHeightEntries = max(600, items.count * 2)
            if heightCacheOrder.count > maxHeightEntries {
                let overflow = heightCacheOrder.count - maxHeightEntries
                for oldKey in heightCacheOrder.prefix(overflow) {
                    heightCache.removeValue(forKey: oldKey)
                }
                heightCacheOrder.removeFirst(overflow)
            }
        }

        func precomputeHeights(width: CGFloat) {
            guard !items.isEmpty else { return }
            let quantizedWidth = Int(floor(width))
            let overscan = 15
            let targetRange: Range<Int>
            if let tableView, !tableView.visibleRect.isEmpty {
                let visible = tableView.rows(in: tableView.visibleRect)
                if visible.length > 0 {
                    let lo = max(0, visible.location - overscan)
                    let hi = min(items.count, visible.location + visible.length + overscan)
                    targetRange = lo..<hi
                } else {
                    targetRange = 0..<min(items.count, 40)
                }
            } else {
                targetRange = 0..<min(items.count, 40)
            }
            for idx in targetRange {
                _ = measureAndCacheRowHeight(for: items[idx], width: width, quantizedWidth: quantizedWidth)
            }
            trimHeightCacheIfNeeded()
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            items.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row >= 0, row < items.count else { return 80 }
            let width = effectiveRowWidth()
            let key = HeightCacheKey(id: items[row].id, width: width, version: layoutVersion)
            if let cached = heightCache[key] {
                return cached
            }
            let measured = measureAndCacheRowHeight(
                for: items[row],
                width: CGFloat(width),
                quantizedWidth: width
            )
            trimHeightCacheIfNeeded()
            return measured
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < items.count else { return nil }
            let rowView = parent.rowBuilder(items[row])
            let cell: HostingTableCellView<Row>
            if let reused = tableView.makeView(withIdentifier: libraryItemCellIdentifier, owner: nil) as? HostingTableCellView<Row> {
                cell = reused
                cell.update(rootView: rowView)
            } else {
                cell = HostingTableCellView(rootView: rowView)
                cell.identifier = libraryItemCellIdentifier
            }
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelection, let tableView else { return }
            let selectedIDs = Set(tableView.selectedRowIndexes.compactMap { idx in
                (idx >= 0 && idx < items.count) ? items[idx].id : nil
            })
            if parent.selection != selectedIDs {
                isSyncingSelection = true
                parent.selection = selectedIDs
                isSyncingSelection = false
            }
        }

        func syncTableSelection(to selection: Set<String>) {
            guard !isSyncingSelection, let tableView else { return }
            var targetIndexes = IndexSet()
            for (index, item) in items.enumerated() where selection.contains(item.id) {
                targetIndexes.insert(index)
            }
            guard tableView.selectedRowIndexes != targetIndexes else { return }
            isSyncingSelection = true
            tableView.selectRowIndexes(targetIndexes, byExtendingSelection: false)
            isSyncingSelection = false
        }

        @objc func handleDoubleClick() {
            guard let tableView else { return }
            let clicked = tableView.clickedRow
            guard clicked >= 0, clicked < items.count else { return }
            let selected = selectedItems(fallbackRow: clicked)
            parent.onOpen(selected)
        }

        func openSelectedItems() {
            guard let tableView else { return }
            let indexes = tableView.selectedRowIndexes
            let selected = indexes.compactMap { idx in
                (idx >= 0 && idx < items.count) ? items[idx] : nil
            }
            guard !selected.isEmpty else { return }
            parent.onOpen(selected)
        }

        func quickLookSelectedItem() {
            guard let tableView, let window = tableView.window else { return }
            let row = tableView.selectedRow >= 0 ? tableView.selectedRow : (tableView.selectedRowIndexes.first ?? -1)
            guard row >= 0, row < items.count else { return }
            let item = items[row]
            let book: CalibreBook?
            switch item {
            case .book(let selectedBook):                book = selectedBook
            case .series(let selectedSeries):            book = selectedSeries.works.first
            case .orphanedSeriesEntry(let selectedBook, _): book = selectedBook
            }
            guard let book else { return }
            let libraryWC = window.windowController as? LibraryWindowController
            BookInfoPresenter.present(
                book: book,
                ao3Record: nil,
                session: LibraryRouter.shared.session,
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

        func clearSelection() {
            tableView?.deselectAll(nil)
        }

        func updateSelectionForContextClick(row: Int, event: NSEvent) {
            guard let tableView, row >= 0, row < items.count else { return }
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

        func contextMenu(for row: Int) -> NSMenu? {
            guard row >= 0, row < items.count else { return nil }
            let clicked = items[row]
            let selected = selectedItems(fallbackRow: row)
            return parent.menuProvider(clicked, selected)
        }

        private func selectedItems(fallbackRow row: Int) -> [LibraryItem] {
            guard let tableView else { return [items[row]] }
            let indexes = tableView.selectedRowIndexes
            if indexes.contains(row), indexes.count > 1 {
                return indexes.compactMap { idx in
                    (idx >= 0 && idx < items.count) ? items[idx] : nil
                }
            }
            return [items[row]]
        }
    }
}

private let libraryItemCellIdentifier = NSUserInterfaceItemIdentifier("LibraryItemCell")

private struct HeightCacheKey: Hashable {
    let id: String
    let width: Int
    let version: Int
}

@MainActor
protocol LibraryItemTableHandling: AnyObject {
    func updateSelectionForContextClick(row: Int, event: NSEvent)
    func contextMenu(for row: Int) -> NSMenu?
    func openSelectedItems()
    func quickLookSelectedItem()
    func clearSelection()
}

final class LibraryItemNSTableView: NSTableView {
    weak var handler: (any LibraryItemTableHandling)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        handler?.updateSelectionForContextClick(row: row, event: event)
        return handler?.contextMenu(for: row) ?? super.menu(for: event)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 36, 76: // Return / Enter
            if modifiers.contains(.control) {
                showContextMenuForSelectedRow()
            } else {
                handler?.openSelectedItems()
            }
        case 49 where modifiers.isEmpty: // Spacebar -> Open selected item
            handler?.openSelectedItems()
        case 53: // Escape
            handler?.clearSelection()
        case 109 where modifiers.contains(.shift), 110: // Shift+F10 or Menu key
            showContextMenuForSelectedRow()
        default:
            super.keyDown(with: event)
        }
    }

    private func showContextMenuForSelectedRow() {
        let row = selectedRow >= 0 ? selectedRow : (selectedRowIndexes.first ?? -1)
        guard row >= 0, let menu = handler?.contextMenu(for: row) else { return }
        let rowRect = rect(ofRow: row)
        let visible = rowRect.intersection(visibleRect)
        let anchor = visible.isNull
            ? NSPoint(x: bounds.midX, y: visibleRect.midY)
            : NSPoint(x: visible.minX + 24, y: visible.midY)
        menu.popUp(positioning: nil, at: anchor, in: self)
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        true
    }
}

private struct MeasuringRowWrapper<Content: View>: View {
    let width: CGFloat
    let content: Content

    var body: some View {
        content
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private final class HostingTableCellView<Row: View>: NSTableCellView {
    private let hostingView: NSHostingView<Row>

    init(rootView: Row) {
        let host = NSHostingView(rootView: rootView)
        // Invariant 9 (swiftui-appkit-bridging.md): externally constrained NSHostingView
        // must disable intrinsic sizingOptions to avoid layout feedback loops.
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        self.hostingView = host
        super.init(frame: .zero)
        addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(rootView: Row) {
        hostingView.rootView = rootView
    }
}

/// Pure width quantization and resize-invalidation logic for `LibraryItemTable`.
enum LibraryItemTableLayoutMath {
    static let minimumWidth = 200

    static func quantizedWidth(columnWidth: CGFloat, contentWidth: CGFloat) -> Int {
        let raw = columnWidth > 1 ? columnWidth : contentWidth
        guard raw.isFinite, raw > 0 else { return minimumWidth }
        return max(minimumWidth, Int(floor(raw)))
    }

    static func shouldInvalidateHeights(previousWidth: Int, newWidth: Int) -> Bool {
        previousWidth != newWidth
    }
}
