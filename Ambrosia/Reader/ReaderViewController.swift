import AmbrosiaShared
import AppKit
import WebKit
import SwiftUI
import Combine

struct LocalReaderFindState: Equatable {
    var query: String = ""
    var matchCurrent: Int = 0
    var matchTotal: Int = 0
    var isVisible: Bool = false
}

// MARK: - ReaderViewController
//
// Hosts the main visible WKWebView for reading.
// Supports two modes: .scroll and .paginated.
//
// PAGINATION ARCHITECTURE (CSS columns):
//   In paginated mode the full merged HTML document is loaded once into the
//   single visible WKWebView, just like scroll mode. Pagination is provided
//   entirely by the browser's CSS multi-column layout engine:
//
//     body { column-width: <vw>px; column-gap: 0; height: <vh>px; overflow: hidden; }
//
//   One CSS column == one page. "Turning a page" == setting scrollLeft.
//   No hidden measurement WebView. No DOM slicing. No per-page loadHTMLString.
//   No character-offset translation layer.
//
//   The UTF-16 TreeWalker offset contract is fully preserved: the DOM is never
//   modified, so all annotation/highlight offsets remain valid unchanged.
//
// Annotation flow:
//   mouseup → highlightAdded → store pendingAnnotation (NO UI shown)
//   "Add Annotation…" menu item → addAnnotationFromSelection() → present popover
//   ⌘D → savePointAnnotationAtCurrentPosition() → immediate save + sentence preview
//
// Find bar: ⌘F / ⌘G / ⇧⌘G. Uses WKFindConfiguration (macOS 13+).
//
// Message handlers (all registered at construction time):
//   positionUpdate, pageAction, highlightAdded, highlightTapped

struct ReaderPageProgress {
    let mode: ReadingMode
    let currentColumn: Int
    let totalColumns: Int
    let currentSpineIndex: Int
    let totalSpineCount: Int
    let totalPercent: Double

    var displayText: String {
        switch mode {
        case .paginated:
            if totalColumns > 0 {
                return "\(currentColumn + 1) / \(totalColumns)"
            } else if totalSpineCount > 1 {
                return "Ch. \(currentSpineIndex + 1) / \(totalSpineCount)"
            } else {
                return "\(Int((totalPercent * 100).rounded()))%"
            }
        case .scroll:
            let pct = Int((totalPercent * 100).rounded())
            return "\(pct)%"
        }
    }
}

class ReaderViewController: NSViewController {

    // MARK: - Dependencies

    let target: ReadingTarget
    let book: CalibreBook
    let hostContext: ReaderHostContext
    var preferences: ReaderPreferences { hostContext.preferences }
    var themePaletteStore: ThemePaletteStore { hostContext.themePaletteStore }
    var onReaderContentReady: (() -> Void)?
    var isReaderContentReady: Bool {
        get { sessionState.document.isReaderContentReady }
        set { sessionState.document.isReaderContentReady = newValue }
    }
    var didPaginatedSpineLoadForCurrentLoad: Bool {
        get { sessionState.document.didPaginatedSpineLoadForCurrentLoad }
        set { sessionState.document.didPaginatedSpineLoadForCurrentLoad = newValue }
    }

    // MARK: - Private: reader state

    var webView: ReaderMenuWebView!
    var webViewDelegateProxy: ReaderWebViewDelegateProxy?
    var errorHostingView: NSView?
    /// One EPUBParser per work in the reading target, in ReadingTarget order.
    /// A `.singleBook` target has exactly one entry. Populated once by
    /// loadEPUB(); never mutated after (EPUBParser is a struct, so "the
    /// active work" is selected by index via `spineMap`, not by swapping a
    /// class reference). See ambrosia_series_fix_plan.md Task 2a.
    var workParsers: [EPUBParser] {
        get { sessionState.document.workParsers }
        set { sessionState.document.workParsers = newValue }
    }
    var workImageBaseURLs: [URL] {
        get { sessionState.document.workImageBaseURLs }
        set { sessionState.document.workImageBaseURLs = newValue }
    }
    var workAO3Records: [AO3MetadataRecord?] {
        get { sessionState.document.workAO3Records }
        set { sessionState.document.workAO3Records = newValue }
    }
    /// Flattens workParsers' spines into one global ordering. Rebuilt once,
    /// whenever workParsers changes (i.e. in loadEPUB()).
    var spineMap: SeriesSpineMap {
        get { sessionState.document.spineMap }
        set { sessionState.document.spineMap = newValue }
    }
    let archivePool = EPUBArchivePool()
    var cachedGlobalTOC: [TOCPanelEntry]? {
        get { sessionState.document.cachedGlobalTOC }
        set { sessionState.document.cachedGlobalTOC = newValue }
    }
    var lastCosmeticGeometryKey: String? {
        get { sessionState.viewport.lastCosmeticGeometryKey }
        set { sessionState.viewport.lastCosmeticGeometryKey = newValue }
    }
    /// Optional host callback (used by Email Split View) to open another local work in place
    /// instead of spawning a detached reader window when clicking AO3 or inline series links.
    var onRequestOpenLocalBook: ((CalibreBook) -> Void)?
    /// The EPUBParser for whichever work currently owns `currentSpineIndex`
    /// (paginated mode: the one spine item currently loaded; scroll mode:
    /// used only for link-navigation lookups against the active work).
    var parser: EPUBParser? {
        guard let ref = spineMap.ref(atGlobalIndex: currentSpineIndex),
              workParsers.indices.contains(ref.workIndex) else {
            return workParsers.first
        }
        return workParsers[ref.workIndex]
    }
    /// AO3 metadata for the primary book, fetched asynchronously after the
    /// parser loads. Threaded into mergedHTML for endmatter emission.
    var ao3Record: AO3MetadataRecord? {
        get { sessionState.document.ao3Record }
        set { sessionState.document.ao3Record = newValue }
    }

    let sessionState = ReaderSessionState()
    let taskSlots = NamedTaskSlotRegistry()
    lazy var coordinator = ReaderCoordinator(
        target: target,
        book: book,
        state: sessionState,
        hostContext: hostContext,
        taskSlots: taskSlots
    )
    var surfaceCommandPort: WebViewSurfaceCommandPort?
    let inputMonitor = ReaderInputMonitor()
    lazy var annotationCoordinator = ReaderAnnotationCoordinator(
        metaDB: hostContext.metaDB,
        libraryPath: hostContext.libraryPath,
        backupManager: hostContext.annotationBackupManager
    )

    var currentMode: ReadingMode {
        get { sessionState.currentMode }
        set { sessionState.currentMode = newValue }
    }
    var currentColumn: Int {
        get { sessionState.currentColumn }
        set { sessionState.currentColumn = newValue }
    }
    var totalColumns: Int {
        get { sessionState.totalColumns }
        set { sessionState.totalColumns = newValue }
    }
    var currentHTML: String {
        get { sessionState.currentHTML }
        set { sessionState.currentHTML = newValue }
    }

    var currentSpineIndex: Int {
        get { sessionState.currentSpineIndex }
        set {
            guard sessionState.currentSpineIndex != newValue else { return }
            sessionState.currentSpineIndex = newValue
            refreshTOCSidebarIfVisible()
        }
    }
    var pendingAnnotationJump: Annotation? {
        get { annotationCoordinator.pendingAnnotationJump }
        set { annotationCoordinator.pendingAnnotationJump = newValue }
    }
    /// Set when an in-book link (TOC chapter, footnote) targets a fragment in
    /// a spine item other than the one currently loaded. Consumed once from
    /// PaginationEngine.spineDidLoad after the target spine finishes loading.
    var pendingLinkFragment: String? {
        get { sessionState.viewport.pendingLinkFragment }
        set { sessionState.viewport.pendingLinkFragment = newValue }
    }
    var paginationEngine: PaginationEngine?

    var isLayoutReady: Bool {
        get { sessionState.isLayoutReady }
        set { sessionState.isLayoutReady = newValue }
    }
    var pendingSpineLoad: (index: Int, restorePosition: RestorePosition)? {
        get { sessionState.pendingSpineLoad }
        set { sessionState.pendingSpineLoad = newValue }
    }
    var pendingRestorePosition: RestorePosition {
        get { sessionState.pendingRestorePosition }
        set { sessionState.pendingRestorePosition = newValue }
    }

    // Resize debounce
    let resizeDebounce = DebounceTimer(delay: 0.3)
    var lastPaginatedViewportSize: CGSize? {
        get { sessionState.viewport.lastPaginatedViewportSize }
        set { sessionState.viewport.lastPaginatedViewportSize = newValue }
    }
    var lastInjectedHighlightSignature: [String] {
        get { sessionState.highlights.lastInjectedSignature }
        set { sessionState.highlights.lastInjectedSignature = newValue }
    }
    var hasInjectedHighlightsForCurrentLoad: Bool {
        get { sessionState.highlights.hasInjectedForCurrentLoad }
        set { sessionState.highlights.hasInjectedForCurrentLoad = newValue }
    }
    var annotationPersistence: AnnotationPersistence { annotationCoordinator.persistence }

    // Annotation sidebar
    var sidebarPanel: NSPanel?
    var sidebarHostingView: NSHostingView<AnnotationSidebarView>?
    let sidebarObserverBag = AppKitObserverBag()
    var sidebarAppearanceSync: AmbrosiaWindowAppearanceSync?

    // Table of contents sidebar
    var tocPanel: NSPanel?
    var tocHostingView: NSHostingView<TOCSidebarView>?
    let tocObserverBag = AppKitObserverBag()
    var tocAppearanceSync: AmbrosiaWindowAppearanceSync?

    // Pending annotation captured at mouseup
    var pendingAnnotation: Annotation? {
        get { annotationCoordinator.pendingAnnotation }
        set { annotationCoordinator.pendingAnnotation = newValue }
    }
    var pendingCursorX: CGFloat {
        get { annotationCoordinator.pendingCursorX }
        set { annotationCoordinator.pendingCursorX = newValue }
    }
    var pendingCursorY: CGFloat {
        get { annotationCoordinator.pendingCursorY }
        set { annotationCoordinator.pendingCursorY = newValue }
    }
    var pendingMenuAnchorPoint: CGPoint? {
        get { annotationCoordinator.pendingMenuAnchorPoint }
        set { annotationCoordinator.pendingMenuAnchorPoint = newValue }
    }

    // Active popovers
    var annotationPopover: NSPopover?

    // Search bar
    var searchBarVC: SearchBarViewController?
    var pendingSearchTerm: String? {
        get { sessionState.find.pendingSearchTerm }
        set { sessionState.find.pendingSearchTerm = newValue }
    }
    var pendingSearchOffset: Int? {
        get { sessionState.find.pendingSearchOffset }
        set { sessionState.find.pendingSearchOffset = newValue }
    }

    // Preferences subscription
    var prefsCancellables: Set<AnyCancellable> = []
    let preferencesReloadDebounce = DebounceTimer(delay: 0.15)
    let cosmeticCSSDebounce = DebounceTimer(delay: 0.06)
    /// Optional CSS rules present in the currently loaded document; compared
    /// against the live preferences on every cosmetic change. See
    /// `ReaderPreferences.CSSRuleGate`.
    var builtCSSRuleGate: ReaderPreferences.CSSRuleGate? {
        get { sessionState.viewport.builtCSSRuleGate }
        set { sessionState.viewport.builtCSSRuleGate = newValue }
    }

    // Find state
    var findSearchText: String {
        get { sessionState.find.searchText }
        set { sessionState.find.searchText = newValue }
    }
    var findMatchCurrent: Int {
        get { sessionState.find.matchCurrent }
        set { sessionState.find.matchCurrent = newValue }
    }
    var findMatchTotal: Int {
        get { sessionState.find.matchTotal }
        set { sessionState.find.matchTotal = newValue }
    }
    var findCountToken: Int {
        get { sessionState.find.countToken }
        set { sessionState.find.countToken = newValue }
    }

    // MARK: - Private: persistence

    var saveTimer: Timer?
    let autoSaveDebouncer = DebounceTimer(delay: 2.0)
    var dirtyWorkIDs: Set<Int> {
        get { sessionState.persistence.dirtyWorkIDs }
        set { sessionState.persistence.dirtyWorkIDs = newValue }
    }
    var pendingFlushTasks: [UUID: Task<Void, Never>] = [:]
    let webBridge = ReaderWebBridge()
    var renderGeneration: UInt64 { webBridge.generation }
    var spinePlainTextCache: [String: String] {
        get { sessionState.find.spinePlainTextCache }
        set { sessionState.find.spinePlainTextCache = newValue }
    }
    var isTornDown: Bool {
        get { sessionState.document.isTornDown }
        set { sessionState.document.isTornDown = newValue }
    }
    var readingHistorySessionID: Int64? {
        get { sessionState.persistence.readingHistorySessionID }
        set { sessionState.persistence.readingHistorySessionID = newValue }
    }
    var readingHistoryCalibreID: Int? {
        get { sessionState.persistence.readingHistoryCalibreID }
        set { sessionState.persistence.readingHistoryCalibreID = newValue }
    }
    var bookStates: [Int: BookState] {
        get { sessionState.persistence.bookStates }
        set { sessionState.persistence.bookStates = newValue }
    }
    /// The calibreID of whichever work currently owns `currentSpineIndex`.
    /// Falls back to the reading target's primary book before spineMap is
    /// populated (i.e. before loadEPUB() completes).
    var activeCalibreID: Int {
        coordinator.activeCalibreID
    }

    var activeBook: CalibreBook {
        coordinator.activeBook
    }

    var activeAO3Metadata: AO3MetadataRecord? {
        if case .series(let series) = target {
            if let idx = series.works.firstIndex(where: { $0.id == activeCalibreID }),
               workAO3Records.indices.contains(idx) {
                return workAO3Records[idx]
            }
        }
        return ao3Record
    }
    /// The BookState for the currently active work. Resolved fresh from
    /// `bookStates` on every access (not cached in a single stored property)
    /// so that crossing a work boundary in a series transparently retargets
    /// reads/writes to that work's own row — the per-work-keying design in
    /// ambrosia_series_fix_plan.md Task 2c.
    var bookState: BookState? {
        bookStates[activeCalibreID] ?? bookState(for: activeCalibreID)
    }
    /// Fetches (or creates) the BookState row for a specific calibreID,
    /// caching it in `bookStates`. Every work touched during a reading
    /// session — not just the target's primary book — gets its own row here.
    func bookState(for calibreID: Int) -> BookState {
        coordinator.bookState(for: calibreID)
    }
    var annotations: [Annotation] {
        get { annotationCoordinator.annotations }
        set { annotationCoordinator.annotations = newValue }
    }
    var annotationCalibreID: [UUID: Int] {
        get { annotationCoordinator.annotationCalibreID }
        set { annotationCoordinator.annotationCalibreID = newValue }
    }
    var onReadingProgressChanged: (() -> Void)?
    var onAnnotationsChanged: (([Annotation]) -> Void)?
    var onLocalFindStateChanged: ((LocalReaderFindState) -> Void)?
    var onOpenSearchSidebar: (() -> Void)?
    var pendingFTSJump: (snippet: FTSOccurrenceSnippet, query: String?)?
    var pendingPassageJump: SemanticPassageMatch?
    var pendingOffsetJump: Int?

    // MARK: - Init

    init(book: CalibreBook, hostContext: ReaderHostContext = .detached) {
        self.target = .singleBook(book)
        self.book   = book
        self.hostContext = hostContext
        super.init(nibName: nil, bundle: nil)
    }

    init(
        target: ReadingTarget,
        hostContext: ReaderHostContext = .detached,
        initialJumpSnippet: FTSOccurrenceSnippet? = nil,
        initialJumpPassage: SemanticPassageMatch? = nil,
        initialJumpAnnotation: Annotation? = nil,
        initialJumpOffset: Int? = nil,
        initialSearchQuery: String? = nil
    ) {
        self.target = target
        self.book   = target.primaryBook
        self.hostContext = hostContext
        super.init(nibName: nil, bundle: nil)
        if let initialJumpSnippet {
            self.pendingFTSJump = (initialJumpSnippet, initialSearchQuery)
        }
        self.pendingPassageJump = initialJumpPassage
        self.pendingAnnotationJump = initialJumpAnnotation
        self.pendingOffsetJump = initialJumpOffset
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - View lifecycle

    override func loadView() {
        let config = WKWebViewConfiguration()
        #if DEBUG
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        #endif

        let proxy = ReaderWebViewDelegateProxy(
            callbacks: makeWebViewBridgeCallbacks(),
            allowedBaseURLs: { [weak self] in self?.workImageBaseURLs ?? [] },
            allowLinkClicks: { [weak self] in self?.preferences.allowReaderLinkClicks ?? true },
            onDidFail: { error in
                #if DEBUG
                AmbrosiaLog.debug("[ReaderVC] Navigation failed: \(error.localizedDescription)")
                #endif
            }
        )
        webViewDelegateProxy = proxy
        let scriptMessageHandler = WeakScriptMessageHandler(target: proxy)
        config.userContentController.add(scriptMessageHandler, name: "positionUpdate")
        config.userContentController.add(scriptMessageHandler, name: "pageAction")
        config.userContentController.add(scriptMessageHandler, name: "highlightAdded")
        config.userContentController.add(scriptMessageHandler, name: "highlightTapped")
        config.userContentController.add(scriptMessageHandler, name: "consoleLog")   // JS console → Xcode log
        config.userContentController.addUserScript(WKUserScript(
            source: AnnotationEngineJS.script,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        config.userContentController.addUserScript(WKUserScript(
            source: PaginationJS.script,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))

        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(hex: preferences.readerBackgroundColor)?.cgColor

        webView = ReaderMenuWebView(frame: .zero, configuration: config)
        webView.viewController = self
        webView.navigationDelegate = proxy
        #if DEBUG
        if #available(macOS 13.3, *) {
            webView.isInspectable = true
        }
        #endif
        if let bg = NSColor(hex: preferences.readerBackgroundColor) {
            webView.underPageBackgroundColor = bg   // macOS 12+ — fills the scroll area
            webView.setValue(false, forKey: "drawsBackground")  // suppress white default draw
        }
        webBridge.attach(webView)
        let engine = PaginationEngine(webBridge: webBridge)
        engine.spineNavigationHandler = { [weak self] forward in
            forward ? self?.loadNextSpineItem() : self?.loadPreviousSpineItem()
        }
        engine.positionDidChange = { [weak self] col, total in
            guard let self else { return }
            self.currentColumn = col
            self.totalColumns = total
            self.onReadingProgressChanged?()
        }
        engine.spineDidLoad = { [weak self] total in
            guard let self else { return }
            self.didPaginatedSpineLoadForCurrentLoad = true
            self.totalColumns = total
            // Re-inject highlights for the newly loaded spine item.
        let ranged = self.annotations
            .filter { !$0.isPointAnnotation && self.annotationBelongsToCurrentSpineItem($0) }
        let currentRef = self.spineMap.ref(atGlobalIndex: self.currentSpineIndex)
        let currentHref: String = {
            guard let currentRef, self.workParsers.indices.contains(currentRef.workIndex) else { return "" }
            let spine = self.workParsers[currentRef.workIndex].spine
            return spine.indices.contains(currentRef.localIndex) ? spine[currentRef.localIndex].href : ""
        }()
        let localIdx = currentRef?.localIndex ?? self.currentSpineIndex
        self.lastInjectedHighlightSignature = Self.highlightSignature(for: ranged)
        self.hasInjectedHighlightsForCurrentLoad = !ranged.isEmpty
        if !ranged.isEmpty {
            HighlightBridge.restoreHighlights(ranged, into: self.webBridge) { [weak self] report in
                self?.handleBatchRenderReport(report, spineIndex: localIdx, spineHref: currentHref)
            }
        }
            self.performPendingAnnotationJumpIfNeeded()
            if let fragment = self.pendingLinkFragment {
                self.pendingLinkFragment = nil
                self.paginationEngine?.scrollToAnchor(fragment)
            }
            if let offset = self.pendingSearchOffset {
                self.pendingSearchOffset = nil
                self.paginationEngine?.scrollToOffset(offset)
            }
            if let query = self.pendingSearchTerm, !query.isEmpty {
                self.pendingSearchTerm = nil
                let config = WKFindConfiguration()
                config.caseSensitive = false
                config.wraps = true
                config.backwards = false
                self.webView.find(query, configuration: config) { [weak self] _ in
                    self?.snapFoundSelectionToColumn()
                }
            }
            self.savePaginatedProgress()
            self.onReadingProgressChanged?()
        }
        paginationEngine = engine
        let port = WebViewSurfaceCommandPort(webBridge: webBridge, paginationEngine: engine)
        surfaceCommandPort = port
        coordinator.surfacePort = port
        webView.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        let barVC = SearchBarViewController()
        barVC.delegate = self
        addChild(barVC)
        container.addSubview(barVC.view)
        NSLayoutConstraint.activate([
            barVC.view.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            barVC.view.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            barVC.view.widthAnchor.constraint(equalToConstant: 410)
        ])
        barVC.view.isHidden = true
        self.searchBarVC = barVC

        // enclosingScrollView is nil until the WKWebView is part of a view
        // hierarchy — this must run after addSubview, never before (invariant 7).
        webView.enclosingScrollView?.hasHorizontalScroller = false
        webView.enclosingScrollView?.hasVerticalScroller   = false
        webView.enclosingScrollView?.horizontalScrollElasticity = .none
        webView.enclosingScrollView?.verticalScrollElasticity   = .none

        view = container
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        ensureBookState()
        currentMode = preferences.defaultReadingMode
        subscribeToPreferences()

        taskSlots.replace(slot: "load", priority: .userInitiated) { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.loadEPUB()
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        inputMonitor.install(
            in: view,
            isPaginated: { [weak self] in self?.currentMode == .paginated },
            onNextPage: { [weak self] in self?.goToNextPage() },
            onPreviousPage: { [weak self] in self?.goToPreviousPage() }
        )
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !isTornDown else { return }
        if !isLayoutReady {
            isLayoutReady = true
            if let pending = pendingSpineLoad {
                pendingSpineLoad = nil
                if currentMode == .paginated {
                    loadSpineItem(index: pending.index, restorePosition: pending.restorePosition)
                } else {
                    #if DEBUG
                    AmbrosiaLog.debug("[ReaderVC] viewDidLayout: dropped stale pendingSpineLoad, currentMode=\(currentMode)")
                    #endif
                }
            }
        }
        // Sync the annotation panel whenever the reader view's bounds change.
        // Window move/resize notifications cover whole-window geometry changes,
        // but NSSplitView divider drags change the reader pane's screen rect
        // without firing a window resize notification, so we handle them here.
        syncSidebarPanel()
        syncTOCPanel()
        // Resize is more expensive than a plain reapply: because column CSS is
        // baked into the HTML, a resize requires reloading the spine item, not
        // just re-running JS (invariant 8). Read the current fraction before
        // the reload invalidates it, then reload with that fraction as the
        // restore target — loadSpineItem recomputes column CSS from the new
        // webView.bounds at the moment it's called.
        //
        // Paginated-only: loadSpineItem() injects paginatedColumnCSS (which sets
        // `overflow-x: scroll !important` on `html`), so calling it while in
        // scroll mode would silently replace the merged scroll-mode document
        // with a single paginated spine item and force horizontal scrolling.
        // paginationEngine is created unconditionally in loadView() (non-nil in
        // both modes), so `paginationEngine?.` alone does not guard against
        // firing in scroll mode — the explicit currentMode checks below do.
        guard currentMode == .paginated else {
            #if DEBUG
            AmbrosiaLog.debug("[ReaderVC] viewDidLayout: skipping resize reload, currentMode=\(currentMode)")
            #endif
            return
        }
        let currentRoundedSize = CGSize(
            width: webView.bounds.width.rounded(),
            height: webView.bounds.height.rounded()
        )
        if let lastSize = lastPaginatedViewportSize, lastSize == currentRoundedSize {
            return
        }
        resizeDebounce.schedule { [weak self] in
            guard let self, !self.isTornDown, self.currentMode == .paginated else { return }
            self.paginationEngine?.currentFraction { fraction in
                guard !self.isTornDown, self.currentMode == .paginated else { return }
                #if DEBUG
                AmbrosiaLog.debug("[ReaderVC] viewDidLayout: resize reload -> loadSpineItem index=\(self.currentSpineIndex) fraction=\(fraction)")
                #endif
                self.loadSpineItem(
                    index: self.currentSpineIndex,
                    restorePosition: .fraction(fraction)
                )
            }
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        taskSlots.cancelAll()
        autoSaveDebouncer.cancel()
        resizeDebounce.cancel()
        preferencesReloadDebounce.cancel()
        cosmeticCSSDebounce.cancel()
        inputMonitor.removeAll()
        saveTimer?.invalidate()
        saveTimer = nil
        removeReaderWindowObservers()
        removeTOCWindowObservers()
        sidebarPanel?.close()
        tocPanel?.close()
        annotationPopover?.close()
        hideSearchBar()
        saveCurrentPositionSync { [weak self] in
            self?.flushPosition(final: true)
        }
        flushPosition(final: true)
        webView.stopLoading()
    }

    /// Releases WebKit script message handlers and loaded document memory when the reader is torn down.
    func teardownWebView() {
        isTornDown = true
        webBridge.tearDown()
        taskSlots.cancelAll()
        spinePlainTextCache.removeAll()
        autoSaveDebouncer.cancel()
        resizeDebounce.cancel()
        preferencesReloadDebounce.cancel()
        cosmeticCSSDebounce.cancel()
        prefsCancellables.removeAll()
        inputMonitor.removeAll()
        sidebarAppearanceSync?.stop()
        sidebarAppearanceSync = nil
        tocAppearanceSync?.stop()
        tocAppearanceSync = nil
        sidebarPanel?.close()
        sidebarPanel = nil
        tocPanel?.close()
        tocPanel = nil
        annotationPopover?.close()
        annotationPopover = nil
        removeReaderWindowObservers()
        removeTOCWindowObservers()
        archivePool.removeAll()
        cachedGlobalTOC = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webViewDelegateProxy = nil
        coordinator.surfacePort = nil
        surfaceCommandPort = nil
        webView.loadHTMLString("", baseURL: nil)
        sessionState.resetForTeardown()
    }
}
