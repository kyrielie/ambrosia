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

class ReaderViewController: NSViewController, WKNavigationDelegate, WKScriptMessageHandler {

    // MARK: - Dependencies

    let target: ReadingTarget
    let book: CalibreBook
    let hostContext: ReaderHostContext
    var onReaderContentReady: (() -> Void)?
    var isReaderContentReady = false
    var didPaginatedSpineLoadForCurrentLoad = false

    // MARK: - Private: reader state

    var webView: ReaderMenuWebView!
    var errorHostingView: NSView?
    /// One EPUBParser per work in the reading target, in ReadingTarget order.
    /// A `.singleBook` target has exactly one entry. Populated once by
    /// loadEPUB(); never mutated after (EPUBParser is a struct, so "the
    /// active work" is selected by index via `spineMap`, not by swapping a
    /// class reference). See ambrosia_series_fix_plan.md Task 2a.
    var workParsers: [EPUBParser] = []
    var workImageBaseURLs: [URL] = []
    var workAO3Records: [AO3MetadataRecord?] = []
    /// Flattens workParsers' spines into one global ordering. Rebuilt once,
    /// whenever workParsers changes (i.e. in loadEPUB()).
    var spineMap = SeriesSpineMap(workIDs: [], spineCounts: [])
    let archivePool = EPUBArchivePool()
    var cachedGlobalTOC: [TOCPanelEntry]?
    var lastCosmeticGeometryKey: String?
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
    var ao3Record: AO3MetadataRecord?

    let sessionState = ReaderSessionState()
    let inputMonitor = ReaderInputMonitor()
    lazy var annotationCoordinator = ReaderAnnotationCoordinator(metaDB: hostContext.metaDB, libraryPath: hostContext.libraryPath)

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
    var pendingLinkFragment: String?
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
    var lastPaginatedViewportSize: CGSize?
    var lastInjectedHighlightSignature: [String] = []
    var hasInjectedHighlightsForCurrentLoad: Bool = false
    var annotationPersistence: AnnotationPersistence { annotationCoordinator.persistence }

    // Annotation sidebar
    var sidebarPanel: NSPanel?
    var sidebarHostingView: NSHostingView<AnnotationSidebarView>?
    var sidebarPanelObservers: [NSObjectProtocol] = []
    var sidebarAppearanceSync: AmbrosiaWindowAppearanceSync?

    // Table of contents sidebar
    var tocPanel: NSPanel?
    var tocHostingView: NSHostingView<TOCSidebarView>?
    var tocPanelObservers: [NSObjectProtocol] = []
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
    var searchDebounceTask: Task<Void, Never>?
    var pendingSearchTerm: String?
    var pendingSearchOffset: Int?

    // Preferences subscription
    var prefsCancellables: Set<AnyCancellable> = []
    let preferencesReloadDebounce = DebounceTimer(delay: 0.15)
    let cosmeticCSSDebounce = DebounceTimer(delay: 0.06)
    /// Optional CSS rules present in the currently loaded document; compared
    /// against the live preferences on every cosmetic change. See
    /// `ReaderPreferences.CSSRuleGate`.
    var builtCSSRuleGate: ReaderPreferences.CSSRuleGate?

    // Find state
    var findSearchText: String = ""
    var findMatchCurrent: Int = 0
    var findMatchTotal: Int = 0
    var findCountToken: Int = 0

    // MARK: - Private: persistence

    var saveTimer: Timer?
    let autoSaveDebouncer = DebounceTimer(delay: 2.0)
    var dirtyWorkIDs: Set<Int> = []
    var pendingFlushTasks: [UUID: Task<Void, Never>] = [:]
    var loadTask: Task<Void, Never>?
    var renderTask: Task<Void, Never>?
    let webBridge = ReaderWebBridge()
    var renderGeneration: UInt64 { webBridge.generation }
    var workSearchTask: Task<Void, Never>?
    var spinePlainTextCache: [String: String] = [:]
    var isTornDown: Bool = false
    var readingHistorySessionID: Int64?
    var readingHistoryCalibreID: Int?
    var bookStates: [Int: BookState] = [:]
    /// The calibreID of whichever work currently owns `currentSpineIndex`.
    /// Falls back to the reading target's primary book before spineMap is
    /// populated (i.e. before loadEPUB() completes).
    var activeCalibreID: Int {
        spineMap.workID(atGlobalIndex: currentSpineIndex) ?? book.id
    }

    var activeBook: CalibreBook {
        if case .series(let series) = target {
            if let work = series.works.first(where: { $0.id == activeCalibreID }) {
                return work
            }
        }
        return book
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
        if let cached = bookStates[calibreID] { return cached }
        let state = BookState(calibreID: calibreID)
        bookStates[calibreID] = state
        return state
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

        let scriptMessageHandler = WeakScriptMessageHandler(target: self)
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
        container.layer?.backgroundColor = NSColor(hex: ReaderPreferences.shared.readerBackgroundColor)?.cgColor

        webView = ReaderMenuWebView(frame: .zero, configuration: config)
        webView.viewController = self
        webView.navigationDelegate = self
        #if DEBUG
        if #available(macOS 13.3, *) {
            webView.isInspectable = true
        }
        #endif
        if let bg = NSColor(hex: ReaderPreferences.shared.readerBackgroundColor) {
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
        currentMode = ReaderPreferences.shared.defaultReadingMode
        subscribeToPreferences()

        loadTask?.cancel()
        loadTask = Task(priority: .userInitiated) { [weak self] in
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
                    print("[ReaderVC] viewDidLayout: dropped stale pendingSpineLoad, currentMode=\(currentMode)")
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
            print("[ReaderVC] viewDidLayout: skipping resize reload, currentMode=\(currentMode)")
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
                print("[ReaderVC] viewDidLayout: resize reload -> loadSpineItem index=\(self.currentSpineIndex) fraction=\(fraction)")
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
        loadTask?.cancel()
        loadTask = nil
        renderTask?.cancel()
        renderTask = nil
        workSearchTask?.cancel()
        workSearchTask = nil
        autoSaveDebouncer.cancel()
        resizeDebounce.cancel()
        preferencesReloadDebounce.cancel()
        cosmeticCSSDebounce.cancel()
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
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
        loadTask?.cancel()
        loadTask = nil
        renderTask?.cancel()
        renderTask = nil
        workSearchTask?.cancel()
        workSearchTask = nil
        spinePlainTextCache.removeAll()
        autoSaveDebouncer.cancel()
        resizeDebounce.cancel()
        preferencesReloadDebounce.cancel()
        cosmeticCSSDebounce.cancel()
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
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
        webView.loadHTMLString("", baseURL: nil)
        currentHTML = ""
        workParsers.removeAll()
        bookStates.removeAll()
        lastInjectedHighlightSignature.removeAll()
        hasInjectedHighlightsForCurrentLoad = false
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !isTornDown else { return }
        #if DEBUG
        let consoleBridgeJS = """
        (function() {
          if (window.__ambrosiaConsoleBridgeInstalled) return;
          window.__ambrosiaConsoleBridgeInstalled = true;
          const oldLog = console.log;
          console.log = function() {
            try { window.webkit.messageHandlers.consoleLog.postMessage(Array.from(arguments).join(" ")); } catch(e) {}
            oldLog.apply(console, arguments);
          };
        })();
        """
        webBridge.evaluate(consoleBridgeJS)
        #endif

        hasInjectedHighlightsForCurrentLoad = false
        lastInjectedHighlightSignature.removeAll()
        if currentMode == .paginated {
            didPaginatedSpineLoadForCurrentLoad = false
            // CSS was pre-loaded. Just inject JS and restore position.
            paginationEngine?.applyLayout(restorePosition: pendingRestorePosition)
        } else {
            restoreScrollPosition()
            injectScrollTracker()
        }

        HighlightBridge.injectSelectionListener(into: webBridge)
        restoreAnnotations(injectHighlights: currentMode != .paginated)

        startAutoSave()
        isReaderContentReady = true
        if let pending = pendingFTSJump {
            pendingFTSJump = nil
            jumpToSnippet(pending.snippet, query: pending.query)
        }
        if let pendingPassage = pendingPassageJump {
            pendingPassageJump = nil
            jumpToPassage(pendingPassage)
        }
        if let pendingOffset = pendingOffsetJump {
            pendingOffsetJump = nil
            jumpToOffset(pendingOffset)
        }
        if let pendingAnn = pendingAnnotationJump {
            if currentMode == .scroll {
                pendingAnnotationJump = nil
                jumpToAnnotation(pendingAnn)
            } else if !annotationBelongsToCurrentSpineItem(pendingAnn) {
                jumpToAnnotation(pendingAnn)
            }
        }
        onReaderContentReady?()
    }

    func webView(_ webView: WKWebView,
                 didFail navigation: WKNavigation!, withError error: Error) {
        #if DEBUG
        print("[ReaderVC] Navigation failed: \(error.localizedDescription)")
        #endif
    }

    /// Returns true only for safe non-link initial document loads (`about:blank` or
    /// the active work's extracted image base URL), rejecting redirects/forms/external URLs.
    static func isAllowedNonLinkNavigation(
        type: WKNavigationType,
        url: URL?,
        allowedBaseURLs: [URL]
    ) -> Bool {
        ReaderWebViewBridge.isAllowedNonLinkNavigation(
            type: type,
            url: url,
            allowedBaseURLs: allowedBaseURLs
        )
    }

    private func makeWebViewBridgeCallbacks() -> ReaderWebViewBridgeCallbacks {
        ReaderWebViewBridgeCallbacks(
            isTornDown: { [weak self] in self?.isTornDown ?? true },
            onDidFinish: {},
            onNavigateInternalLink: { [weak self] url in self?.navigateToInternalLink(url) },
            onRouteAO3Link: { [weak self] url in
                guard let self else { return }
                let currentID = self.activeCalibreID
                let openInPlace = self.onRequestOpenLocalBook
                let routeAO3 = self.hostContext.routeAO3Link
                Task { @MainActor in
                    await routeAO3(url, currentID, openInPlace)
                }
            },
            onOpenAmbrosiaBookID: { [weak self] targetID in
                guard let self, let calibre = self.hostContext.library else { return }
                let openInPlace = self.onRequestOpenLocalBook
                let openBookWindow = self.hostContext.openBookWindow
                Task { @MainActor in
                    guard let book = await calibre.books(
                        ids: [targetID],
                        offset: 0,
                        limit: 1,
                        sort: .title,
                        ascending: true,
                        context: "series-inline-nav"
                    ).first else { return }
                    if let openInPlace {
                        openInPlace(book)
                    } else {
                        openBookWindow(book)
                    }
                }
            },
            onPositionUpdate: { [weak self] col, total, spineIndex, fraction, percent in
                guard let self else { return }
                if let col, let total {
                    self.currentColumn = col
                    self.totalColumns = total
                }
                if let spineIndex, let fraction {
                    self.applySpineProgress(globalIndex: spineIndex, fraction: fraction, totalPercent: percent)
                } else if let fraction {
                    let wholeBookPercent = self.estimatedWholeBookPercent(globalIndex: self.currentSpineIndex, fraction: fraction)
                    self.applySpineProgress(globalIndex: self.currentSpineIndex, fraction: fraction, totalPercent: wholeBookPercent)
                } else if let percent {
                    let cid = self.activeCalibreID
                    var st = self.bookState(for: cid)
                    let clamped = min(max(percent, 0), 1)
                    st.lastScrollOffset = clamped
                    st.totalReadPercent = clamped
                    self.bookStates[cid] = st
                }
                self.onReadingProgressChanged?()
            },
            onNextSpineItem: { [weak self] in self?.loadNextSpineItem() },
            onPrevSpineItem: { [weak self] in self?.loadPreviousSpineItem() },
            onHighlightAdded: { [weak self] annotation, cursorX, cursorY in
                guard let self else { return }
                self.pendingAnnotation = annotation
                self.pendingCursorX = cursorX > 0 ? cursorX : self.webView.bounds.midX
                self.pendingCursorY = cursorY > 0 ? cursorY : self.webView.bounds.midY
            },
            onHighlightTapped: { [weak self] uuid, clientX, clientY in
                guard let self, let annotation = self.annotations.first(where: { $0.id == uuid }) else { return }
                Task { @MainActor [weak self] in
                    self?.presentEditAnnotationPopover(for: annotation, clientX: clientX, clientY: clientY)
                }
            }
        )
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        ReaderWebViewBridge.handlePolicy(
            for: navigationAction,
            allowedBaseURLs: workImageBaseURLs,
            allowLinkClicks: ReaderPreferences.shared.allowReaderLinkClicks,
            callbacks: makeWebViewBridgeCallbacks(),
            decisionHandler: decisionHandler
        )
    }

    /// Resolves an in-book file:// link (from a TOC chapter, footnote, etc.)
    /// against the known EPUB spine by filename, then navigates to it through
    /// the normal spine-loading pipeline instead of letting WKWebView load
    /// the (nonexistent) file:// URL directly. No-ops silently if the link
    /// doesn't match any spine item.
    func navigateToInternalLink(_ url: URL) {
        guard let ref = spineMap.ref(atGlobalIndex: currentSpineIndex),
              workParsers.indices.contains(ref.workIndex) else { return }
        let workParser = workParsers[ref.workIndex]
        let requestedFilename = url.lastPathComponent
        let fragment = url.fragment

        // Determine if this is a same-document or bare-fragment link
        let isBaseDir: Bool = {
            guard workImageBaseURLs.indices.contains(ref.workIndex) else { return false }
            let baseURL = workImageBaseURLs[ref.workIndex]
            let basePath = baseURL.standardized.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let urlPath = url.standardized.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return basePath == urlPath || url.path.isEmpty || url.path == "/"
        }()

        let currentLocalIndex = ref.localIndex
        let currentItemFilename = URL(fileURLWithPath: workParser.spine[currentLocalIndex].href).lastPathComponent
        let isCurrentDocument = isBaseDir || requestedFilename == currentItemFilename || requestedFilename.isEmpty

        // A TOC/footnote link inside one EPUB only ever references files
        // within that same work's own manifest, so the search is scoped to
        // the currently active work — no cross-work link resolution needed.
        let resolvedTargetIndex: Int? = {
            if let localIndex = workParser.spine.firstIndex(where: {
                URL(fileURLWithPath: $0.href).lastPathComponent == requestedFilename
            }) {
                return spineMap.globalIndex(workIndex: ref.workIndex, localIndex: localIndex)
            } else if isCurrentDocument || fragment != nil {
                return currentSpineIndex
            }
            return nil
        }()

        guard let targetIndex = resolvedTargetIndex else { return }

        switch currentMode {
        case .paginated:
            if targetIndex == currentSpineIndex {
                if let fragment { paginationEngine?.scrollToAnchor(fragment) }
            } else {
                pendingLinkFragment = fragment
                loadSpineItem(index: targetIndex, restorePosition: .start)
            }
        case .scroll:
            let js: String
            if let fragment {
                // Prefer the element's own id (ids are preserved from the
                // original spine content in mergedHTML); fall back to the
                // wrapping <section data-spine-index> if the id isn't found.
                // targetIndex here is the global index — matches the
                // globally-unique data-spine-index values mergedHTML emits
                // (Task 2c step 9).
                js = """
                (function() {
                    var el = document.getElementById(\(Self.jsStringLiteral(fragment)));
                    if (!el) el = document.querySelector('[data-spine-index="\(targetIndex)"]');
                    if (el) el.scrollIntoView({ block: 'start' });
                })();
                """
            } else {
                js = """
                (function() {
                    var el = document.querySelector('[data-spine-index="\(targetIndex)"]');
                    if (el) el.scrollIntoView({ block: 'start' });
                })();
                """
            }
            webBridge.evaluate(js)
        }
    }

    static func jsStringLiteral(_ value: String) -> String {
        ReaderWebViewBridge.jsStringLiteral(value)
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        ReaderWebViewBridge.handleScriptMessage(message, callbacks: makeWebViewBridgeCallbacks())
    }

    // MARK: - Keyboard events

    override func keyDown(with event: NSEvent) {
        // Note: Cmd+D (Add Annotation), Cmd+B (Show Annotations), Cmd+F
        // (Toggle Find Bar), Cmd+G (Find Next), and Cmd+Shift+G (Find
        // Previous) are NOT handled here. They're routed once, from the
        // "Reader" CommandMenu in AmbrosiaApp.swift (with live-updating
        // shortcuts driven by ReaderPreferences.shared.keyBindings), through
        // the responder chain to the @objc methods below. Keeping a second,
        // independent case here for the same keys previously meant hardcoded
        // copies of the same binding that could silently diverge if only one
        // was ever changed (see design-philosophy audit, Finding 2; Find/
        // Find-Next/Find-Previous were migrated into this same scheme in
        // Pass A rather than left as a separate, undocumented exception).
        if event.keyCode == 53 {
            if let bar = searchBarVC, !bar.view.isHidden { hideSearchBar(); return }
        }
        super.keyDown(with: event)
    }

    // MARK: - Responder-chain actions

    @objc func toggleReadingMode(_ sender: Any?) {
        setReadingMode(currentMode == .scroll ? .paginated : .scroll)
    }

    @objc func addAnnotation(_ sender: Any?) { savePointAnnotationAtCurrentPosition() }
    @objc func showAnnotationSidebar(_ sender: Any?) { toggleAnnotationSidebar() }
    @objc func showTOCSidebar(_ sender: Any?) { toggleTOCPopup(sender: sender) }
    @objc func toggleFindBarAction(_ sender: Any?) { toggleSearchBar() }
    @objc func findNextAction(_ sender: Any?) {
        if let bar = searchBarVC, !bar.view.isHidden {
            searchBarDidRequestNext(bar)
        } else {
            findNext()
        }
    }
    @objc func findPreviousAction(_ sender: Any?) {
        if let bar = searchBarVC, !bar.view.isHidden {
            searchBarDidRequestPrevious(bar)
        } else {
            findPrevious()
        }
    }
    @objc func performFindAction(_ sender: Any?) { toggleSearchBar() }
    @objc func goToNextPageAction(_ sender: Any?) { goToNextPage() }
    @objc func goToPreviousPageAction(_ sender: Any?) { goToPreviousPage() }
    @objc func nextChapterAction(_ sender: Any?) { goToNextChapter() }
    @objc func previousChapterAction(_ sender: Any?) { goToPreviousChapter() }
    @objc func goToBeginningOfWorkAction(_ sender: Any?) {
        if currentMode == .paginated {
            loadSpineItem(index: 0, restorePosition: .start)
        } else {
            webBridge.evaluate("window.scrollTo({top: 0, behavior: 'smooth'});")
        }
    }
    @objc func goToEndOfWorkAction(_ sender: Any?) {
        if currentMode == .paginated {
            if !spineMap.isEmpty {
                loadSpineItem(index: spineMap.count - 1, restorePosition: .start)
            }
        } else {
            webBridge.evaluate("window.scrollTo({top: document.body.scrollHeight, behavior: 'smooth'});")
        }
    }
    /// Toggles Like on whichever work is currently on screen — `activeCalibreID`,
    /// not the reading target's primary book, so paging into a later work of a
    /// multi-work series toggles *that* work, matching what the reader is
    /// actually displaying.
    @objc func toggleLikeCurrentWork(_ sender: Any?) {
        guard let session = hostContext.session else { return }
        CollectionAssignment.toggleLiked(calibreIDs: [activeCalibreID], session: session)
        (view.window?.windowController as? ReaderWindowController)?.updateToolbarState()
        hostContext.updateReaderMenuState()
    }

    /// Toggles Read Later on whichever work is currently on screen.
    @objc func toggleReadLaterCurrentWork(_ sender: Any?) {
        guard let session = hostContext.session else { return }
        CollectionAssignment.toggleReadLater(calibreIDs: [activeCalibreID], session: session)
        (view.window?.windowController as? ReaderWindowController)?.updateToolbarState()
        hostContext.updateReaderMenuState()
    }

    @objc func toggleLikeCurrentSeries(_ sender: Any?) {
        guard case .series(let series) = target,
              let session = hostContext.session else { return }
        CollectionAssignment.toggleLiked(series: series, session: session)
        (view.window?.windowController as? ReaderWindowController)?.updateToolbarState()
        hostContext.updateReaderMenuState()
    }

    @objc func toggleReadLaterCurrentSeries(_ sender: Any?) {
        guard case .series(let series) = target,
              let session = hostContext.session else { return }
        CollectionAssignment.toggleReadLater(series: series, session: session)
        (view.window?.windowController as? ReaderWindowController)?.updateToolbarState()
        hostContext.updateReaderMenuState()
    }

    // MARK: - Helpers

    static func cgFloat(from value: Any?) -> CGFloat {
        if let numericValue = value as? CGFloat { return numericValue }
        if let numericValue = value as? Double { return CGFloat(numericValue) }
        if let numericValue = value as? Int { return CGFloat(numericValue) }
        if let numericValue = value as? NSNumber { return CGFloat(truncating: numericValue) }
        return 0
    }

    static func double(from value: Any?) -> Double? {
        if let numericValue = value as? Double { return numericValue }
        if let numericValue = value as? Int { return Double(numericValue) }
        if let numericValue = value as? NSNumber { return numericValue.doubleValue }
        return nil
    }

}

// MARK: - SearchBarDelegate
