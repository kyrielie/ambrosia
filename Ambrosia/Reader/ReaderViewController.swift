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

// MARK: - WeakScriptMessageHandler
//
// WKUserContentController.add(_:name:) retains its handler strongly. Registering
// `self` (a view controller) directly creates a closed reference cycle:
// ReaderViewController -> WKWebView -> configuration -> userContentController -> self.
// Registering this weak-referencing proxy instead avoids that cycle regardless of
// whether every future registration site remembers to call
// removeScriptMessageHandler(forName:) during teardown.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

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
    var onReaderContentReady: (() -> Void)?
    private(set) var isReaderContentReady = false

    // MARK: - Private: reader state

    private var webView: ReaderMenuWebView!
    /// One EPUBParser per work in the reading target, in ReadingTarget order.
    /// A `.singleBook` target has exactly one entry. Populated once by
    /// loadEPUB(); never mutated after (EPUBParser is a struct, so "the
    /// active work" is selected by index via `spineMap`, not by swapping a
    /// class reference). See ambrosia_series_fix_plan.md Task 2a.
    private var workParsers: [EPUBParser] = []
    private var workImageBaseURLs: [URL] = []
    private var workAO3Records: [AO3MetadataRecord?] = []
    /// Flattens workParsers' spines into one global ordering. Rebuilt once,
    /// whenever workParsers changes (i.e. in loadEPUB()).
    private var spineMap = SeriesSpineMap(workIDs: [], spineCounts: [])
    /// The EPUBParser for whichever work currently owns `currentSpineIndex`
    /// (paginated mode: the one spine item currently loaded; scroll mode:
    /// used only for link-navigation lookups against the active work).
    private var parser: EPUBParser? {
        guard let ref = spineMap.ref(atGlobalIndex: currentSpineIndex),
              workParsers.indices.contains(ref.workIndex) else {
            return workParsers.first
        }
        return workParsers[ref.workIndex]
    }
    /// AO3 metadata for the primary book, fetched asynchronously after the
    /// parser loads. Threaded into mergedHTML for endmatter emission.
    private var ao3Record: AO3MetadataRecord?

    private(set) var currentMode: ReadingMode = .scroll
    private(set) var currentColumn: Int = 0
    private(set) var totalColumns: Int = 1
    private var currentHTML: String = ""

    private var currentSpineIndex: Int = 0 {
        didSet {
            refreshTOCSidebarIfVisible()
        }
    }
    private var pendingAnnotationJump: Annotation?
    /// Set when an in-book link (TOC chapter, footnote) targets a fragment in
    /// a spine item other than the one currently loaded. Consumed once from
    /// PaginationEngine.spineDidLoad after the target spine finishes loading.
    private var pendingLinkFragment: String?
    private var paginationEngine: PaginationEngine?

    /// Set once the view has completed its first AppKit layout pass. Gates
    /// loadSpineItem so paginated geometry is never computed against a
    /// transient .zero/partial bounds (see Known Issue #3).
    private var isLayoutReady = false
    /// A spine load requested before the first layout pass completed.
    /// Replayed once isLayoutReady flips true.
    private var pendingSpineLoad: (index: Int, restorePosition: RestorePosition)?

    /// Set by loadSpineItem before loadHTMLString is called, and consumed once
    /// in webView(_:didFinish:) to tell the pagination engine what to restore to.
    private var pendingRestorePosition: RestorePosition = .start

    /// Accumulated horizontal scroll-wheel/trackpad delta for the current
    /// gesture. Reset on .began, summed on .changed, consumed on .ended.
    private var swipeAccumulatedDeltaX: CGFloat = 0

    // Resize debounce
    private let resizeDebounce = DebounceTimer(delay: 0.3)
    private lazy var annotationPersistence = AnnotationPersistence(metaDB: AppDelegate.shared?.session.metaDB)

    /// Local NSEvent monitor that intercepts trackpad/mouse scrollWheel events
    /// before AppKit dispatches them into the WKWebView's own responder chain.
    /// Needed because the NSView-level `scrollWheel(with:)` override on
    /// ReaderMenuWebView never actually runs for trackpad input — WKWebView's
    /// internal scrolling consumes the gesture itself before any subclass
    /// override sees it, which is why `html { overflow-x: scroll }` was still
    /// freely scrollable by hand in paginated mode despite that override.
    private var scrollWheelMonitor: Any?
    /// Local NSEvent monitor for arrow keys / space in paginated mode. Needed
    /// for the same reason as scrollWheelMonitor above: :root has
    /// `overflow-x: scroll` (required for horizontal column scrolling), and
    /// WebKit applies its own default keyboard-scroll action for Left/Right
    /// arrow keys directly in the web content process — independent of the
    /// AppKit responder chain — which fired *in addition to* our page-turn
    /// call from ReaderMenuWebView.keyDown, producing a small extra native
    /// nudge on top of the intended column snap. Up/Down don't show this
    /// because :root's overflow-y is hidden, so there's no vertical
    /// scroll surface for WebKit's default action to grab onto. A local
    /// monitor sees the event before it's ever dispatched to the web view,
    /// so returning nil here reliably prevents WebKit's native handling from
    /// running at all.
    private var keyDownMonitor: Any?

    // Annotation sidebar
    private var sidebarPanel: NSPanel?
    private var sidebarHostingView: NSHostingView<AnnotationSidebarView>?
    private var sidebarPanelObservers: [NSObjectProtocol] = []

    // Table of contents sidebar
    private var tocPanel: NSPanel?
    private var tocHostingView: NSHostingView<TOCSidebarView>?
    private var tocPanelObservers: [NSObjectProtocol] = []

    // Pending annotation captured at mouseup
    private var pendingAnnotation: Annotation?
    private var pendingCursorX: CGFloat = 0
    private var pendingCursorY: CGFloat = 0
    private var pendingMenuAnchorPoint: CGPoint?

    // Active popovers
    private var annotationPopover: NSPopover?
    private var notePopover: NSPopover?
    private var tocPopover: NSPopover?
    private var tocPopupVC: TOCPopupViewController?

    // Search bar
    private var searchBarVC: SearchBarViewController?
    private var searchDebounceTimer: Timer?
    private var pendingSearchTerm: String?

    // Preferences subscription
    private var prefsCancellables: Set<AnyCancellable> = []
    /// Optional CSS rules present in the currently loaded document; compared
    /// against the live preferences on every cosmetic change. See
    /// `ReaderPreferences.CSSRuleGate`.
    private var builtCSSRuleGate: ReaderPreferences.CSSRuleGate?

    // Find bar
    private var findBarHostingView: NSHostingView<FindBarView>?
    private var findSearchText: String = ""
    private var findMatchCurrent: Int = 0
    private var findMatchTotal: Int = 0
    private var findCountToken: Int = 0

    // MARK: - Private: persistence

    private var saveTimer: Timer?
    private let autoSaveDebouncer = DebounceTimer(delay: 2.0)
    private var dirtyWorkIDs: Set<Int> = []
    private var loadTask: Task<Void, Never>?
    private var readingHistorySessionID: Int64?
    private var readingHistoryCalibreID: Int?
    private var bookStates: [Int: BookState] = [:]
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
    private func bookState(for calibreID: Int) -> BookState {
        if let cached = bookStates[calibreID] { return cached }
        let state = BookState(calibreID: calibreID)
        bookStates[calibreID] = state
        return state
    }
    private var annotations: [Annotation] = []
    /// The calibreID that owns each in-memory annotation. Populated by
    /// restoreAnnotations() and kept in sync on insert/delete. Annotation
    /// itself carries no calibreID (it's a Codable struct shared with the
    /// JS bridge and sidebar), so this is tracked alongside it rather than
    /// added as a field threaded through every call site. See Task 2c step 8.
    private var annotationCalibreID: [UUID: Int] = [:]
    var onReadingProgressChanged: (() -> Void)?
    var onAnnotationsChanged: (([Annotation]) -> Void)?
    var onLocalFindStateChanged: ((LocalReaderFindState) -> Void)?
    var onOpenSearchSidebar: (() -> Void)?
    private var pendingFTSJump: (snippet: FTSOccurrenceSnippet, query: String?)?
    private var pendingPassageJump: SemanticPassageMatch?

    // MARK: - Init

    init(book: CalibreBook) {
        self.target = .singleBook(book)
        self.book   = book
        super.init(nibName: nil, bundle: nil)
    }

    init(
        target: ReadingTarget,
        initialJumpSnippet: FTSOccurrenceSnippet? = nil,
        initialJumpPassage: SemanticPassageMatch? = nil,
        initialSearchQuery: String? = nil
    ) {
        self.target = target
        self.book   = target.primaryBook
        if let initialJumpSnippet {
            self.pendingFTSJump = (initialJumpSnippet, initialSearchQuery)
        }
        self.pendingPassageJump = initialJumpPassage
        super.init(nibName: nil, bundle: nil)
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

        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = Self.nsColor(hex: ReaderPreferences.shared.readerBackgroundColor)?.cgColor

        webView = ReaderMenuWebView(frame: .zero, configuration: config)
        webView.viewController = self
        webView.navigationDelegate = self
        #if DEBUG
        if #available(macOS 13.3, *) {
            webView.isInspectable = true
        }
        #endif
        if let bg = Self.nsColor(hex: ReaderPreferences.shared.readerBackgroundColor) {
            webView.underPageBackgroundColor = bg   // macOS 12+ — fills the scroll area
            webView.setValue(false, forKey: "drawsBackground")  // suppress white default draw
        }
        let engine = PaginationEngine(webView: webView)
        engine.spineNavigationHandler = { [weak self] forward in
            forward ? self?.loadNextSpineItem() : self?.loadPreviousSpineItem()
        }
        engine.positionDidChange = { [weak self] col, total in
            guard let self else { return }
            self.currentColumn = col
            self.totalColumns = total
            self.savePaginatedProgress()
            self.onReadingProgressChanged?()
        }
        engine.spineDidLoad = { [weak self] total in
            guard let self else { return }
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
        HighlightBridge.restoreHighlights(ranged, into: self.webView) { [weak self] report in
            self?.handleBatchRenderReport(report, spineIndex: localIdx, spineHref: currentHref)
        }
            self.performPendingAnnotationJumpIfNeeded()
            if let fragment = self.pendingLinkFragment {
                self.pendingLinkFragment = nil
                self.paginationEngine?.scrollToAnchor(fragment)
            }
            if let query = self.pendingSearchTerm, !query.isEmpty {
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
        loadTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.loadEPUB()
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        startReadingHistoryIfNeeded()
        installScrollWheelMonitor()
        installKeyDownMonitor()
    }

    deinit {
        if let monitor = scrollWheelMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = keyDownMonitor { NSEvent.removeMonitor(monitor) }
    }

    // Intercepting at the window-event-monitor level — rather than overriding
    // scrollWheel(with:) on the WKWebView subclass — is required because
    // WKWebView's internal scrolling machinery handles trackpad/mouse wheel
    // input itself; a subclass override of scrollWheel(with:) is bypassed
    // entirely for that input path. A local monitor sees the event before
    // AppKit's normal dispatch reaches the view hierarchy at all, so
    // returning nil here reliably prevents the WKWebView from ever scrolling
    // off a column boundary by hand. A completed two-finger swipe is still
    // mapped to a discrete page turn so trackpad users keep that affordance.
    private func installScrollWheelMonitor() {
        guard scrollWheelMonitor == nil else { return }
        scrollWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  self.currentMode == .paginated,
                  event.window === self.view.window else { return event }
            // §email-steal fix: the reader pane and (in Email view) the card
            // list sidebar are sibling views in the same window, so matching
            // on `event.window` alone intercepts scroll input meant for the
            // sidebar too. Scroll events are position-based, not focus-based
            // — only claim events whose location actually falls inside this
            // view's own bounds.
            let localPoint = self.view.convert(event.locationInWindow, from: nil)
            guard self.view.bounds.contains(localPoint) else { return event }

            switch event.phase {
            case .began:
                self.swipeAccumulatedDeltaX = 0
                return nil
            case .changed:
                self.swipeAccumulatedDeltaX += event.scrollingDeltaX
                return nil
            case .ended:
                let dx = self.swipeAccumulatedDeltaX
                self.swipeAccumulatedDeltaX = 0
                // Threshold: 30pt total swipe, not per-event sample.
                if abs(dx) > 30 {
                    if dx < 0 {
                        self.goToNextPage()
                    } else {
                        self.goToPreviousPage()
                    }
                }
                return nil
            default:
                // Momentum phase, cancelled phase — swallow without acting.
                return event.momentumPhase.isEmpty ? event : nil
            }
        }
    }

    private func removeScrollWheelMonitor() {
        if let monitor = scrollWheelMonitor {
            NSEvent.removeMonitor(monitor)
            scrollWheelMonitor = nil
        }
    }

    /// Intercepts Left/Right/Up/Down/Space at the AppKit event-monitor level,
    /// before WebKit's internal keyboard-scroll handling ever sees the event.
    /// See keyDownMonitor's doc comment for why this is necessary — the same
    /// bypass issue documented for scrollWheel applies here for the
    /// horizontal axis. ReaderMenuWebView.keyDown still handles these keys in
    /// scroll mode (vertical paging) and passes everything else through
    /// normally; this monitor only acts in paginated mode.
    private func installKeyDownMonitor() {
        guard keyDownMonitor == nil else { return }
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  self.currentMode == .paginated,
                  event.window === self.view.window else { return event }
            // §email-steal fix: same sibling-view problem as the scroll
            // monitor above, but keyboard input is focus-based rather than
            // position-based — only claim the event if this reader pane (or
            // one of its descendants, e.g. the web view) is actually first
            // responder. Otherwise let it fall through to whichever view
            // (e.g. the Email card list) is actually focused.
            guard let responder = self.view.window?.firstResponder as? NSView,
                  responder.isDescendant(of: self.view) else { return event }
            if responder is NSText { return event }
            if let findView = self.findBarHostingView, responder.isDescendant(of: findView) {
                return event
            }

            let disallowedModifiers: NSEvent.ModifierFlags = [.command, .option, .control]
            switch event.keyCode {
            case 123, 126:       // ← ↑
                guard event.modifierFlags.isDisjoint(with: disallowedModifiers.union(.shift)) else { return event }
                guard !event.isARepeat else { return nil }
                self.goToPreviousPage()
                return nil
            case 124, 125:       // → ↓
                guard event.modifierFlags.isDisjoint(with: disallowedModifiers.union(.shift)) else { return event }
                guard !event.isARepeat else { return nil }
                self.goToNextPage()
                return nil
            case 49:              // Space
                guard event.modifierFlags.isDisjoint(with: disallowedModifiers) else { return event }
                guard !event.isARepeat else { return nil }
                if event.modifierFlags.contains(.shift) {
                    self.goToPreviousPage()
                } else {
                    self.goToNextPage()
                }
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyDownMonitor() {
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
            keyDownMonitor = nil
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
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
        repositionFindBar()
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
        resizeDebounce.schedule { [weak self] in
            guard let self, self.currentMode == .paginated else { return }
            self.paginationEngine?.currentFraction { fraction in
                guard self.currentMode == .paginated else { return }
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
        autoSaveDebouncer.cancel()
        removeScrollWheelMonitor()
        removeKeyDownMonitor()
        saveTimer?.invalidate()
        saveTimer = nil
        removeReaderWindowObservers()
        sidebarPanel?.close()
        tocPanel?.close()
        annotationPopover?.close()
        notePopover?.close()
        hideFindBar()
        flushPosition(final: true)
        webView.stopLoading()
    }

    /// Releases WebKit script message handlers and loaded document memory when the reader is torn down.
    func teardownWebView() {
        loadTask?.cancel()
        loadTask = nil
        autoSaveDebouncer.cancel()
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.loadHTMLString("", baseURL: nil)
    }

    // MARK: - EPUB loading

    /// Per-work data produced by parsing the reading target's EPUB(s) from
    /// disk. `workIDs[i]` is the calibreID owning `parsers[i]`.
    private struct LoadedWorks {
        let parsers: [EPUBParser]
        let imageBaseURLs: [URL]
        let ao3Records: [AO3MetadataRecord?]
        let workIDs: [Int]
    }

    private func loadEPUB() async {
        guard let pathStr = LibraryRegistry.shared.activePath else {
            await MainActor.run { self.showError("No library open.") }; return
        }
        let libraryRoot = URL(fileURLWithPath: pathStr)
        do {
            let record = await fetchAO3Record()
            let loaded = try await loadWorks(for: target, libraryRoot: libraryRoot, primaryAO3Record: record)
            var fetchedStates: [Int: BookState] = [:]
            if let metaDB = await MainActor.run(body: { AppDelegate.shared?.session.metaDB }) {
                fetchedStates = await metaDB.bookStates(for: loaded.workIDs)
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                for (cid, st) in fetchedStates {
                    self.bookStates[cid] = st
                }
                self.ao3Record         = record
                self.workParsers       = loaded.parsers
                self.workImageBaseURLs = loaded.imageBaseURLs
                self.workAO3Records    = loaded.ao3Records
                self.spineMap = SeriesSpineMap(
                    workIDs: loaded.workIDs,
                    spineCounts: loaded.parsers.map { $0.spine.count }
                )
                do {
                    self.currentHTML = try self.buildScrollHTML()
                    self.loadCurrentHTML()
                    if loaded.parsers.contains(where: \.isFixedLayout) {
                        self.showHUD("Fixed-layout EPUBs may not paginate as expected")
                    }
                } catch {
                    self.showError(error.localizedDescription)
                }
            }
        } catch {
            await MainActor.run { self.showError(error.localizedDescription) }
        }
    }

    private func fetchAO3Record() async -> AO3MetadataRecord? {
        guard let metaDB = await MainActor.run(body: { AppDelegate.shared?.session.metaDB }) else { return nil }
        let id = book.id
        let map = (try? await metaDB.ao3Metadata(for: [id])) ?? [:]
        return map[id]
    }

    /// Parses every work's EPUB from disk and extracts its images. Pure I/O —
    /// does not touch `self`'s stored properties (those are assigned once,
    /// on the main actor, by loadEPUB()).
    private func loadWorks(for target: ReadingTarget, libraryRoot: URL, primaryAO3Record: AO3MetadataRecord?) async throws -> LoadedWorks {
        switch target {
        case .singleBook(let book):
            guard let epubURL = book.epubURL(libraryRoot: libraryRoot),
                  FileManager.default.fileExists(atPath: epubURL.path) else {
                throw NSError(domain: "Ambrosia.Reader", code: 1, userInfo: [NSLocalizedDescriptionKey: "EPUB file not found: \(book.displayTitle)"])
            }
            var parser = EPUBParser(epubURL: epubURL)
            try parser.parse()
            parser.ao3Record = primaryAO3Record
            let imgBase = try EPUBParser.extractImages(from: epubURL, calibreID: book.id)
            return LoadedWorks(parsers: [parser], imageBaseURLs: [imgBase], ao3Records: [primaryAO3Record], workIDs: [book.id])

        case .series(let series):
            // Batch-fetch ao3 records for all works so each gets its own endmatter.
            let allIDs = series.works.map(\.id)
            let metaDB = await MainActor.run { AppDelegate.shared?.session.metaDB }
            let recordMap = (try? await metaDB?.ao3Metadata(for: allIDs)) ?? [:]

            var parsers: [EPUBParser] = []
            var imageBases: [URL] = []
            var records: [AO3MetadataRecord?] = []
            for work in series.works {
                try Task.checkCancellation()
                guard let epubURL = work.epubURL(libraryRoot: libraryRoot),
                      FileManager.default.fileExists(atPath: epubURL.path) else {
                    throw NSError(domain: "Ambrosia.Reader", code: 2, userInfo: [NSLocalizedDescriptionKey: "EPUB file not found: \(work.displayTitle)"])
                }
                var parser = EPUBParser(epubURL: epubURL)
                try parser.parse()
                let record = recordMap[work.id]
                parser.ao3Record = record
                let imageBase = try EPUBParser.extractImages(from: epubURL, calibreID: work.id)
                parsers.append(parser)
                imageBases.append(imageBase)
                records.append(record)
            }
            return LoadedWorks(parsers: parsers, imageBaseURLs: imageBases, ao3Records: records, workIDs: series.works.map(\.id))
        }
    }

    /// Rebuilds the scroll-mode merged HTML for the current target from the
    /// already-parsed `workParsers` (no disk re-read). Used both by the
    /// initial load and by reloadHTML() (style-only preference changes), so
    /// a series' full multi-work content is rebuilt correctly on every
    /// preference change instead of only the first work's — the previous
    /// reloadHTML() went through `parser.mergedHTML(...)` where `parser` was
    /// only ever the first work, silently dropping the rest of the series on
    /// any font/color/spacing change. See ambrosia_series_fix_plan.md Task 2c.
    ///
    /// Each work's own content is wrapped in a `.ambrosia-work` container
    /// tagged with its calibreID. This lets scroll-mode JS (HighlightBridge,
    /// position-save) scope character-offset counting to a single work
    /// instead of the whole multi-work merge — required so offsets stored
    /// for a work read as part of a series match what the same work would
    /// record read standalone (Task 2c's per-work keying design). A
    /// single-book target's one work isn't wrapped; its content already *is*
    /// the whole document, so document.body is already the correct scope
    /// (see HighlightBridge's ambrosiaWorkRootFor fallback).
    private func buildScrollHTML() throws -> String {
        builtCSSRuleGate = ReaderPreferences.shared.cssRuleGate
        guard case .series(let series) = target else {
            guard let firstParser = workParsers.first else { return "" }
            return try firstParser.mergedHTML(
                userCSS: ReaderPreferences.shared.css,
                ao3Record: workAO3Records.first.flatMap { $0 },
                removeParagraphIndents: ReaderPreferences.shared.removeParagraphIndents,
                collapseSpacerParagraphs: ReaderPreferences.shared.collapseSpacerParagraphs,
                ao3Order: ReaderPreferences.shared.ao3WorkLayoutOrder,
                hideStandardAO3Afterword: !ReaderPreferences.shared.showStandardAO3Afterword
            )
        }

        var parts: [String] = []
        var spineIndexOffset = 0
        for (offset, workParser) in workParsers.enumerated() {
            guard series.works.indices.contains(offset) else { continue }
            let work = series.works[offset]
            let record = workAO3Records.indices.contains(offset) ? workAO3Records[offset] : nil
            let displayIndex = series.displayIndex(for: work) ?? offset + 1
            // Keep the ordinal available to navigation/TOC consumers without
            // repeating the work title in the reading text.
            let breakHTML = """
            <div class="ambrosia-series-break" data-work-index="\(displayIndex)" aria-hidden="true"></div>
            """
            // Running count of spine items already emitted by prior works, so
            // each work's data-spine-index range is disjoint in the merged
            // document (Task 2c step 9). imageBaseOverride rewrites this
            // work's own <img>/<image> references to absolute file:// URLs
            // under its own extracted-images directory, since a single
            // relative baseURL on the whole merged document can only ever
            // resolve one work's images — see EPUBParser.rewriteImageReferences.
            let workImageBase = workImageBaseURLs.indices.contains(offset) ? workImageBaseURLs[offset] : nil
            let workSections = try workParser.mergedBodySections(
                ao3Record: record,
                spineIndexOffset: spineIndexOffset,
                imageBaseOverride: workImageBase,
                removeParagraphIndents: ReaderPreferences.shared.removeParagraphIndents,
                collapseSpacerParagraphs: ReaderPreferences.shared.collapseSpacerParagraphs,
                ao3Order: ReaderPreferences.shared.ao3WorkLayoutOrder,
                hideStandardAO3Afterword: !ReaderPreferences.shared.showStandardAO3Afterword
            )
            let wrappedWorkHTML = """
            <div class="ambrosia-work" data-work-calibre-id="\(work.id)">
            \(workSections)
            </div>
            """
            parts.append(breakHTML + wrappedWorkHTML)
            spineIndexOffset += workParser.spine.count
        }
        let mergedSeriesBody = parts.joined(separator: "\n")
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
        \(ReaderPreferences.shared.css)
        </style>
        </head>
        <body>
        \(mergedSeriesBody)
        </body>
        </html>
        """
    }

    // MARK: - HTML reload

    func reloadHTML() {
        guard !workParsers.isEmpty else { return }
        do {
            currentHTML = try buildScrollHTML()
            loadCurrentHTML()
        } catch {
            #if DEBUG
            print("[ReaderVC] reloadHTML error: \(error)")
            #endif
        }
    }

    /// Loads `currentHTML` into the webView, prepending column CSS if in paginated mode.
    private func loadCurrentHTML() {
        isReaderContentReady = false
        if currentMode == .paginated {
            loadPaginatedHTML()
        } else {
            webView.loadHTMLString(currentHTML, baseURL: workImageBaseURLs.first)
        }
    }

    // MARK: - Paginated HTML loading

    /// Determines the global spine index + fraction to resume into for a
    /// (possibly multi-work) reading target: the first work in series order
    /// whose own BookState isn't fully read, falling back to the last work
    /// if every work is already finished. This intentionally introduces no
    /// new series-level persisted state (per ambrosia_series_fix_plan.md
    /// Task 2c's per-work recommendation) — it composes entirely from each
    /// work's own BookState, so reading a work standalone and reading it as
    /// part of a series share the same progress row.
    private func resumeSpinePosition() -> (globalIndex: Int, fraction: Double) {
        guard !spineMap.workIDs.isEmpty else { return (0, 0) }
        var candidateWorkIndex = spineMap.workIDs.count - 1
        for (workIndex, calibreID) in spineMap.workIDs.enumerated() where bookState(for: calibreID).totalReadPercent < 1.0 {
            candidateWorkIndex = workIndex
            break
        }
        let calibreID = spineMap.workIDs[candidateWorkIndex]
        let state = bookState(for: calibreID)
        let localSpineCount = workParsers.indices.contains(candidateWorkIndex) ? workParsers[candidateWorkIndex].spine.count : 1
        let localIndex = min(max(0, state.lastSpineIndex), max(0, localSpineCount - 1))
        let globalIndex = spineMap.globalIndex(workIndex: candidateWorkIndex, localIndex: localIndex) ?? 0
        return (globalIndex, min(max(state.lastScrollOffset, 0), 1))
    }

    /// Builds the HTML string for paginated mode by prepending a <style> block
    /// containing the column layout CSS, then loads it. The column CSS is sized
    /// to the current webView bounds. If bounds aren't ready yet, defers briefly.
    private func loadPaginatedHTML() {
        let (globalIndex, fraction) = resumeSpinePosition()
        loadSpineItem(index: globalIndex, restorePosition: .fraction(fraction))
    }

    /// Loads a single spine item in paginated mode, addressed by its global
    /// spine index (series-wide; see GlobalSpineRef). Resolves the owning
    /// work via spineMap, loads that work's own HTML/image base, and updates
    /// that work's own BookState.lastSpineIndex (local, not global — Task
    /// 2c). The column layout CSS is computed from the webView's current
    /// bounds and injected into the HTML string BEFORE loadHTMLString is
    /// called, so the browser never renders an un-paginated flash (invariant
    /// 2). Column geometry is always recomputed here — never cached — so a
    /// resize-triggered reload picks up the new viewport size automatically.
    private func loadSpineItem(index: Int, restorePosition: RestorePosition = .fraction(0)) {
        guard let ref = spineMap.ref(atGlobalIndex: index),
              workParsers.indices.contains(ref.workIndex) else { return }
        let workParser = workParsers[ref.workIndex]
        guard ref.localIndex >= 0, ref.localIndex < workParser.spine.count else { return }

        guard isLayoutReady, view.window != nil else {
            pendingSpineLoad = (index, restorePosition)
            return
        }

        currentSpineIndex = index
        currentColumn = 0
        let calibreID = spineMap.workIDs[ref.workIndex]
        var state = bookState(for: calibreID)
        state.lastSpineIndex = ref.localIndex
        bookStates[calibreID] = state

        let item = workParser.spine[ref.localIndex]
        do {
            let bounds = webView.bounds
            let colCSS = ReaderPreferences.shared.paginatedColumnCSS(
                viewportWidth: bounds.width,
                viewportHeight: bounds.height
            )
            #if DEBUG
            let backingScale = view.window?.backingScaleFactor ?? -1
            print("""
            [Pagination] loadSpineItem globalIndex=\(index) work=\(ref.workIndex) \
            local=\(ref.localIndex) bounds=\(bounds) backingScale=\(backingScale) \
            restorePosition=\(restorePosition)
            """)
            #endif
            builtCSSRuleGate = ReaderPreferences.shared.cssRuleGate
            let baseCSS = ReaderPreferences.shared.css(paginated: true)
            let combinedCSS = baseCSS + "\n" + colCSS

            let html = try workParser.html(
                for: item,
                userCSS: combinedCSS,
                globalSpineIndex: index,
                removeParagraphIndents: ReaderPreferences.shared.removeParagraphIndents,
                collapseSpacerParagraphs: ReaderPreferences.shared.collapseSpacerParagraphs,
                ao3Order: ReaderPreferences.shared.ao3WorkLayoutOrder,
                hideStandardAO3Afterword: !ReaderPreferences.shared.showStandardAO3Afterword
            )
            isReaderContentReady = false
            paginationEngine?.setColsPerScreen(ReaderPreferences.shared.colsPerScreen)
            pendingRestorePosition = restorePosition
            let imageBase = workImageBaseURLs.indices.contains(ref.workIndex) ? workImageBaseURLs[ref.workIndex] : nil
            webView.loadHTMLString(html, baseURL: imageBase)
        } catch {
            showError(error.localizedDescription)
        }
    }

    // MARK: - Preferences subscription

    private var appearanceObservation: NSKeyValueObservation?
    private let preferencesReloadDebounce = DebounceTimer(delay: 0.15)

    private func subscribeToPreferences() {
        if let app = NSApp {
            appearanceObservation = app.observe(\.effectiveAppearance, options: []) { _, _ in
                if ReaderPreferences.shared.appearanceMode == .system {
                    ReaderPreferences.shared.updateEffectiveColors()
                }
            }
        }

        // Blanket `objectWillChange` sink removed — `preferenceChangeKind`
        // (sent once per `didSet`, classified `.cosmetic`/`.structural`)
        // replaces it entirely, so every change fires exactly one of the two
        // sinks below rather than both.
        ReaderPreferences.shared.preferenceChangeKind
            .filter { $0 == .cosmetic }
            .sink { [weak self] _ in
                guard let self else { return }
                // Cheap and correct as an immediate apply, per the design
                // doc — stays outside the debounce below.
                if let bg = Self.nsColor(hex: ReaderPreferences.shared.readerBackgroundColor) {
                    self.webView.underPageBackgroundColor = bg
                    self.view.layer?.backgroundColor = bg.cgColor
                }
                self.applyCosmeticCSSUpdate()
                // The variables above are live, but a `p` rule that was not
                // emitted at build time (alignment or indent moving off or
                // onto its default) can only appear via a rebuild.
                if let built = self.builtCSSRuleGate, built != ReaderPreferences.shared.cssRuleGate {
                    self.preferencesReloadDebounce.schedule { [weak self] in
                        self?.reloadHTML()
                    }
                }
            }
            .store(in: &prefsCancellables)

        ReaderPreferences.shared.preferenceChangeKind
            .filter { $0 == .structural }
            .sink { [weak self] _ in
                // A ColorPicker-style drag can emit a rapid stream of updates
                // while a control is open, not one commit at the end. Each
                // one previously queued its own full buildScrollHTML() +
                // webView.loadHTMLString — debounce so a drag produces one
                // reload after the user settles, not one per intermediate
                // sample (design-philosophy audit, Finding 3).
                self?.preferencesReloadDebounce.schedule { [weak self] in
                    self?.reloadHTML()
                }
            }
            .store(in: &prefsCancellables)
    }

    /// Applies a cosmetic-only preference change (see `PreferenceChangeKind`)
    /// to the already-loaded document by replacing a standalone
    /// `<style id="ambrosia-vars">` element's `textContent` with the current
    /// `:root` variable declarations, instead of a full reload. Per
    /// Invariant 8, this call needs no return value, so completionHandler is
    /// nil.
    private func applyCosmeticCSSUpdate() {
        let declarations = ReaderPreferences.shared.cssVariableDeclarations
        guard let data = try? JSONEncoder().encode(declarations),
              let jsStringLiteral = String(data: data, encoding: .utf8) else { return }
        let js = """
        (function() {
            var style = document.getElementById('ambrosia-vars');
            if (!style) {
                style = document.createElement('style');
                style.id = 'ambrosia-vars';
                document.head.appendChild(style);
            }
            style.textContent = ':root {' + \(jsStringLiteral) + '}';
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - Mode switching

    func setReadingMode(_ mode: ReadingMode) {
        guard mode != currentMode else { return }
        switch mode {
        case .scroll: switchToScrollMode()
        case .paginated: switchToPaginatedMode()
        }
    }

    func switchToScrollMode() {
        saveCurrentPositionSync { [weak self] in
            guard let self else { return }
            self.currentMode = .scroll
            self.currentSpineIndex = 0
            self.pendingAnnotationJump = nil
            self.reloadHTML()
        }
    }

    func switchToPaginatedMode() {
        saveCurrentPositionSync { [weak self] in
            guard let self else { return }
            self.currentMode = .paginated
            // saveCurrentPositionSync (scroll-mode branch) just updated
            // self.currentSpineIndex to the fresh global position and wrote
            // it into the owning work's BookState, so it's safe to resume
            // from directly here rather than re-deriving via
            // resumeSpinePosition()'s cross-work heuristic (which is for
            // the cold-start case, before any position is known).
            let maxGlobal = max(0, self.spineMap.count - 1)
            let savedSpine = min(max(0, self.currentSpineIndex), maxGlobal)
            let restorePosition: RestorePosition = .fraction(self.bookState?.lastScrollOffset ?? 0)
            self.loadSpineItem(index: savedSpine, restorePosition: restorePosition)
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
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
        webView.evaluateJavaScript(consoleBridgeJS, completionHandler: nil)
        #endif

        if currentMode == .paginated {
            // CSS was pre-loaded. Just inject JS and restore position.
            paginationEngine?.applyLayout(restorePosition: pendingRestorePosition)
        } else {
            restoreScrollPosition()
            injectScrollTracker()
        }

        HighlightBridge.injectSelectionListener(into: webView)
        restoreAnnotations()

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
        onReaderContentReady?()
    }

    func webView(_ webView: WKWebView,
                 didFail navigation: WKNavigation!, withError error: Error) {
        #if DEBUG
        print("[ReaderVC] Navigation failed: \(error.localizedDescription)")
        #endif
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard navigationAction.navigationType == .linkActivated else {
            decisionHandler(.allow)
            return
        }

        guard ReaderPreferences.shared.allowReaderLinkClicks,
              let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }

        if url.scheme == "about" {
            decisionHandler(.allow)
            return
        }

        if url.scheme == "file" {
            // In-book links (a "Table of Contents" chapter linking to other
            // chapters, footnote/endnote cross-references, etc.) resolve
            // relative to `baseURL`, which is the active work's own entry in
            // `workImageBaseURLs` — the temp directory extracted images live
            // in, NOT the spine XHTML (spine content is read straight out of
            // the EPUB zip archive and never written to disk as standalone
            // files). Letting WKWebView
            // navigate to that resolved file:// URL directly always fails,
            // since the target chapter file doesn't exist there. Resolve the
            // link against the known spine instead and route it through the
            // normal spine-loading pipeline. Anything that isn't a
            // recognisable spine link (a genuine broken/missing file
            // reference) is cancelled rather than allowed to navigate to a
            // guaranteed-dead file:// URL.
            navigateToInternalLink(url)
            decisionHandler(.cancel)
            return
        }

        if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.cancel)
    }

    /// Resolves an in-book file:// link (from a TOC chapter, footnote, etc.)
    /// against the known EPUB spine by filename, then navigates to it through
    /// the normal spine-loading pipeline instead of letting WKWebView load
    /// the (nonexistent) file:// URL directly. No-ops silently if the link
    /// doesn't match any spine item.
    private func navigateToInternalLink(_ url: URL) {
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
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private static func jsStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let json = String(data: data, encoding: .utf8)
        else { return "\"\"" }
        // json is a single-element JSON array like ["the string"] — slicing
        // off the brackets gives a properly quoted/escaped JS string literal
        // without hand-rolled escaping.
        return String(json.dropFirst().dropLast())
    }

    // MARK: - Scroll mode: position save/restore

    /// Given a target Y coordinate (document/page coordinates, not viewport-
    /// relative), finds the `section[data-spine-index]` it falls in and
    /// returns `{spineIndex, fraction}`, where fraction is progress within
    /// that section only, clamped to [0, 1]. This is the same unit paginated
    /// mode already uses for `lastScrollOffset` (progress within the current
    /// spine item); scroll mode's save/restore paths below use it too so both
    /// modes agree on what a saved fraction means when switching between them
    /// (ambrosia_reader_fix_plan.md Task 2 Phase A).
    private static let spineFractionJS = """
    function ambrosiaSpineFraction(targetY) {
        var sections = document.querySelectorAll('section[data-spine-index]');
        var best = null;
        for (var i = 0; i < sections.length; i++) {
            var el = sections[i];
            if (el.offsetTop <= targetY) { best = el; } else { break; }
        }
        if (!best) best = sections[0];
        if (!best) return { spineIndex: 0, fraction: 0 };
        var idx = parseInt(best.getAttribute('data-spine-index'), 10) || 0;
        var top = best.offsetTop;
        var height = best.offsetHeight || 1;
        var fraction = (targetY - top) / height;
        fraction = Math.max(0, Math.min(1, fraction));
        return { spineIndex: idx, fraction: fraction };
    }
    // Scopes character-offset counting to the enclosing .ambrosia-work
    // container (present only in a merged series read), so offsets stay
    // local to the owning work instead of cumulative across the whole
    // series merge. Falls back to document.body for a single-book read.
    // Mirrors HighlightBridge.selectionListenerJS's copy of this same
    // function — the two must stay in sync (see Task 2c).
    function ambrosiaWorkRootFor(el) {
        var node = el;
        while (node) {
            if (node.classList && node.classList.contains('ambrosia-work')) return node;
            node = node.parentElement;
        }
        return document.body;
    }
    """

    private func restoreScrollPosition() {
        let (globalIndex, fraction) = resumeSpinePosition()
        guard globalIndex >= 0 else { return }
        let clampedFraction = max(0.0, min(1.0, fraction))
        let js = """
        (function() {
            var el = document.querySelector('section[data-spine-index="\(globalIndex)"]');
            if (!el) return;
            var targetY = el.offsetTop + \(clampedFraction) * (el.offsetHeight || 1);
            window.scrollTo(0, targetY);
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private func injectScrollTracker() {
        let js = """
        (function() {
            \(Self.spineFractionJS)
            function sendPosition() {
                var doc = document.documentElement;
                var maxScroll = Math.max(1, doc.scrollHeight - window.innerHeight);
                var globalPercent = Math.max(0, Math.min(1, window.scrollY / maxScroll));
                var spine = ambrosiaSpineFraction(window.scrollY);
                window.webkit.messageHandlers.positionUpdate.postMessage(
                    JSON.stringify({
                        scrollY: window.scrollY,
                        percent: globalPercent,
                        spineIndex: spine.spineIndex,
                        fraction: spine.fraction
                    })
                );
            }
            var ticking = false;
            window.addEventListener('scroll', function() {
                if (!ticking) {
                    window.requestAnimationFrame(function() {
                        sendPosition();
                        ticking = false;
                    });
                    ticking = true;
                }
            }, { passive: true });
            sendPosition();
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - Paginated mode: position restore
    //
    // Position restore is now handled by PaginationEngine.applyLayout(restorePosition:),
    // called from webView(_:didFinish:) with pendingRestorePosition — there is no
    // separate restore step here.

    private func performPendingAnnotationJumpIfNeeded() {
        guard let annotation = pendingAnnotationJump,
              currentMode == .paginated,
              annotationBelongsToCurrentSpineItem(annotation) else { return }

        pendingAnnotationJump = nil
        let offset = annotation.startChar
        let js = """
        if (window.ambrosiaNavigateToOffset) { window.ambrosiaNavigateToOffset(\(offset)); }
        if (window.ambrosiaHighlight) { window.ambrosiaHighlight(\(offset)); }
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
        savePaginatedProgress()
    }

    /// True if `annotation` belongs to whichever work/local-spine-item
    /// `currentSpineIndex` currently resolves to — i.e. it's visible on the
    /// single spine item paginated mode has loaded right now. Resolves via
    /// annotationCalibreID + spineMap rather than comparing
    /// annotation.spineIndex (work-local) directly against currentSpineIndex
    /// (global). See ambrosia_series_fix_plan.md Task 2c.
    private func annotationBelongsToCurrentSpineItem(_ annotation: Annotation) -> Bool {
        guard let ref = spineMap.ref(atGlobalIndex: currentSpineIndex),
              workParsers.indices.contains(ref.workIndex) else { return false }
        let calibreID = spineMap.workIDs[ref.workIndex]
        guard annotationCalibreID[annotation.id] == calibreID else { return false }

        let spine = workParsers[ref.workIndex].spine
        if !annotation.spineHref.isEmpty, spine.indices.contains(ref.localIndex) {
            let currentHref = spine[ref.localIndex].href
            if currentHref == annotation.spineHref {
                return true
            }
            let currentBase = (currentHref as NSString).lastPathComponent
            let annBase = (annotation.spineHref as NSString).lastPathComponent
            if !currentBase.isEmpty && currentBase == annBase {
                return true
            }
        }
        return annotation.spineIndex == ref.localIndex
    }

    private func handleBatchRenderReport(
        _ report: HighlightBridge.BatchRenderReport?,
        spineIndex: Int,
        spineHref: String
    ) {
        guard let report, !report.reanchored.isEmpty || !report.orphanedIDs.isEmpty else { return }
        let now = Date()
        for item in report.reanchored {
            if let idx = annotations.firstIndex(where: { $0.id == item.id }) {
                annotations[idx].spineIndex = spineIndex
                if !spineHref.isEmpty { annotations[idx].spineHref = spineHref }
                annotations[idx].startChar = item.startChar
                annotations[idx].endChar = item.endChar
                annotations[idx].quotePrefix = item.quotePrefix
                annotations[idx].quoteSuffix = item.quoteSuffix
                annotations[idx].needsReanchor = false
                annotations[idx].lastReanchoredAt = now
                annotations[idx].orphanedAt = nil
            }
        }
        for orphanID in report.orphanedIDs {
            if let idx = annotations.firstIndex(where: { $0.id == orphanID }) {
                annotations[idx].needsReanchor = false
                if annotations[idx].orphanedAt == nil {
                    annotations[idx].orphanedAt = now
                }
            }
        }
        onAnnotationsChanged?(annotations)
        refreshSidebarIfVisible()
        Task {
            guard let metaDB = AppDelegate.shared?.session.metaDB else { return }
            for item in report.reanchored {
                do {
                    try await metaDB.reanchorAnnotation(
                        id: item.id,
                        update: .init(
                            spineIndex: spineIndex,
                            spineHref: spineHref,
                            startChar: item.startChar,
                            endChar: item.endChar,
                            quotePrefix: item.quotePrefix,
                            quoteSuffix: item.quoteSuffix,
                            chapterTitle: nil
                        )
                    )
                } catch {
                    try? await metaDB.logError(
                        subsystem: "Reader",
                        operation: "reanchorAnnotation",
                        message: error.localizedDescription
                    )
                }
            }
            for orphanID in report.orphanedIDs {
                do {
                    try await metaDB.markAnnotationOrphaned(id: orphanID)
                } catch {
                    try? await metaDB.logError(
                        subsystem: "Reader",
                        operation: "markAnnotationOrphaned",
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    func scrollPageVertically(multiplier: CGFloat) {
        let distance = max(80, view.bounds.height * abs(multiplier))
        let direction = multiplier < 0 ? -distance : distance
        let js = "window.scrollBy({ top: \(Int(direction)), left: 0, behavior: 'smooth' });"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func goToNextPage() {
        if currentMode == .paginated {
            paginationEngine?.handleKeyDown(.forward)
        } else {
            scrollPageVertically(multiplier: 0.85)
        }
    }

    func goToPreviousPage() {
        if currentMode == .paginated {
            paginationEngine?.handleKeyDown(.backward)
        } else {
            scrollPageVertically(multiplier: -0.85)
        }
    }

    func goToNextChapter() {
        if currentMode == .paginated {
            loadNextSpineItem()
        } else {
            let nextIndex = currentSpineIndex + 1
            if nextIndex < spineMap.count {
                let js = """
                (function() {
                    var el = document.querySelector('section[data-spine-index="\(nextIndex)"]');
                    if (el) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
                })();
                """
                webView.evaluateJavaScript(js, completionHandler: nil)
            }
        }
    }

    func goToPreviousChapter() {
        if currentMode == .paginated {
            loadPreviousSpineItem()
        } else {
            let prevIndex = max(0, currentSpineIndex - 1)
            let js = """
            (function() {
                var el = document.querySelector('section[data-spine-index="\(prevIndex)"]');
                if (el) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
            })();
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    var canGoPrevious: Bool {
        switch currentMode {
        case .paginated:
            return currentColumn > 0 || currentSpineIndex > 0
        case .scroll:
            return true
        }
    }

    var canGoNext: Bool {
        switch currentMode {
        case .paginated:
            return currentColumn + 1 < totalColumns || currentSpineIndex + 1 < spineMap.count
        case .scroll:
            return true
        }
    }

    var canGoPreviousChapter: Bool {
        currentSpineIndex > 0
    }

    var canGoNextChapter: Bool {
        currentSpineIndex + 1 < spineMap.count
    }

    var pageProgress: ReaderPageProgress {
        let percent = bookState?.totalReadPercent ?? 0.0
        return ReaderPageProgress(
            mode: currentMode,
            currentColumn: currentColumn,
            totalColumns: totalColumns,
            currentSpineIndex: currentSpineIndex,
            totalSpineCount: spineMap.count,
            totalPercent: percent
        )
    }

    private func loadNextSpineItem() {
        guard currentSpineIndex + 1 < spineMap.count else { return }
        savePaginatedProgress()
        loadSpineItem(index: currentSpineIndex + 1, restorePosition: .start)
    }

    private func loadPreviousSpineItem() {
        guard currentSpineIndex > 0 else { return }
        savePaginatedProgress()
        loadSpineItem(index: currentSpineIndex - 1, restorePosition: .end)
    }

    private func savePaginatedProgress() {
        guard currentMode == .paginated else { return }
        paginationEngine?.queryProgress { [weak self] fraction, col, total in
            guard let self else { return }
            // total==1 with col==0 means ambrosiaSetup hasn't run yet — don't
            // write 100% progress from a spurious 1.0 fraction.
            guard total > 1 || col > 0 else { return }
            guard let ref = self.spineMap.ref(atGlobalIndex: self.currentSpineIndex) else { return }
            let calibreID = self.spineMap.workIDs[ref.workIndex]
            var state = self.bookState(for: calibreID)
            state.lastSpineIndex = ref.localIndex
            state.lastScrollOffset = fraction

            // Paginated mode loads one spine item at a time, so unlike scroll
            // mode (which measures scrollY against the whole merged
            // document's scrollHeight — see injectScrollTracker's
            // globalPercent) there is no single scrollable container spanning
            // the whole book to read a true percentage from. `fraction` here
            // is only ever progress within the current spine item, so it
            // cannot be written into totalReadPercent directly (that was the
            // bug — every spine reported 0-100% independently). Approximate
            // whole-book position by treating every spine item as equal
            // weight: (spines fully before this one, plus how far through
            // this one) / (total spines in this work). This ignores relative
            // spine length (a one-paragraph spine counts the same as a
            // twenty-page one), so it's an estimate, not exact — acceptable
            // per product decision, since exact weighting would require
            // caching a length metric (e.g. character count) per spine item,
            // which nothing currently computes or stores.
            if let spineCount = self.spineMap.spineCount(forWorkIndex: ref.workIndex), spineCount > 0 {
                let overallPercent = (Double(ref.localIndex) + fraction) / Double(spineCount)
                state.totalReadPercent = min(max(overallPercent, 0), 1)
            } else {
                state.totalReadPercent = fraction
            }
            self.bookStates[calibreID] = state
            self.markWorkDirty(calibreID)
            self.onReadingProgressChanged?()
        }
    }

    /// In scroll mode it fires an evaluateJavaScript call.
    private func saveCurrentPositionSync(completion: @escaping () -> Void) {
        if currentMode == .paginated {
            saveCurrentPage()
            completion()
        } else {
            let js = """
            (function() {
                \(Self.spineFractionJS)
                var targetY = window.scrollY + 20;
                var spine = ambrosiaSpineFraction(targetY);
                var bestSection = document.querySelector('section[data-spine-index="' + spine.spineIndex + '"]');
                var workRoot = ambrosiaWorkRootFor(bestSection || document.body);
                var walker = document.createTreeWalker(workRoot, NodeFilter.SHOW_TEXT, null);
                var nodes = [];
                var cumStarts = [];
                var cumulative = 0, node;
                while ((node = walker.nextNode()) !== null) {
                    if (node.length === 0) continue;
                    nodes.push(node);
                    cumStarts.push(cumulative);
                    cumulative += node.length;
                }
                if (nodes.length === 0) {
                    return { spineIndex: spine.spineIndex, fraction: spine.fraction, charOffset: 0 };
                }
                function nodeBottom(n) {
                    var r = document.createRange();
                    r.selectNodeContents(n);
                    var rect = r.getBoundingClientRect();
                    return rect.bottom + window.scrollY;
                }
                function offsetBottom(n, lo) {
                    var r = document.createRange();
                    var clamped = Math.max(0, Math.min(lo, n.length));
                    r.setStart(n, clamped);
                    r.setEnd(n, clamped);
                    var rect = r.getBoundingClientRect();
                    return rect.bottom + window.scrollY;
                }
                var nLo = 0, nHi = nodes.length - 1;
                while (nLo < nHi) {
                    var nMid = Math.floor((nLo + nHi) / 2);
                    if (nodeBottom(nodes[nMid]) < targetY) nLo = nMid + 1; else nHi = nMid;
                }
                var targetNode = nodes[nLo];
                var baseCum = cumStarts[nLo];
                if (nodeBottom(targetNode) < targetY) {
                    return { spineIndex: spine.spineIndex, fraction: spine.fraction, charOffset: cumulative };
                }
                var lo = 0, hi = targetNode.length;
                while (lo < hi) {
                    var mid = Math.floor((lo + hi) / 2);
                    if (offsetBottom(targetNode, mid) < targetY) lo = mid + 1; else hi = mid;
                }
                return { spineIndex: spine.spineIndex, fraction: spine.fraction, charOffset: baseCum + lo };
            })();
            """
            webView.evaluateJavaScript(js) { [weak self] result, _ in
                guard let self, let dict = result as? [String: Any] else {
                    completion(); return
                }
                let globalSpineIndex = dict["spineIndex"] as? Int ?? self.currentSpineIndex
                let fraction = Self.double(from: dict["fraction"]) ?? 0
                let charOffset = dict["charOffset"] as? Int ?? 0
                if let ref = self.spineMap.ref(atGlobalIndex: globalSpineIndex) {
                    self.currentSpineIndex = globalSpineIndex
                    let calibreID = self.spineMap.workIDs[ref.workIndex]
                    var state = self.bookState(for: calibreID)
                    state.lastSpineIndex      = ref.localIndex
                    state.lastScrollOffset    = min(max(fraction, 0), 1)
                    state.lastCharacterOffset = charOffset
                    self.bookStates[calibreID] = state
                    self.markWorkDirty(calibreID)
                }
                completion()
            }
        }
    }

    private func saveCurrentPage() {
        savePaginatedProgress()
    }

    private func ensureBookState() {
        let workIDs = target.workIDs
        Task {
            if let metaDB = await MainActor.run(body: { AppDelegate.shared?.session.metaDB }) {
                let fetched = await metaDB.bookStates(for: workIDs)
                await MainActor.run {
                    for (cid, st) in fetched where self.bookStates[cid] == nil {
                        self.bookStates[cid] = st
                    }
                }
            }
        }
    }

    /// Writes spine/scroll progress into the correct work's own BookState,
    /// resolving `globalIndex` (series-wide) to that work's calibreID +
    /// local spine index via spineMap, and updates `currentSpineIndex` so
    /// `bookState` (and anything else keyed off "the active work") stays in
    /// sync with the position just reported. See Task 2c.
    private func applySpineProgress(globalIndex: Int, fraction: Double, totalPercent: Double?) {
        guard let ref = spineMap.ref(atGlobalIndex: globalIndex) else { return }
        let previousCalibreID = readingHistoryCalibreID
        currentSpineIndex = globalIndex
        let calibreID = spineMap.workIDs[ref.workIndex]
        var state = bookState(for: calibreID)
        state.lastSpineIndex = ref.localIndex
        state.lastScrollOffset = min(max(fraction, 0), 1)
        if let totalPercent {
            state.totalReadPercent = min(max(totalPercent, 0), 1)
        }
        bookStates[calibreID] = state
        markWorkDirty(calibreID)
        if let previousCalibreID, previousCalibreID != calibreID {
            rolloverReadingHistory(to: calibreID, percentStart: state.totalReadPercent)
        }
    }

    private func markWorkDirty(_ calibreID: Int) {
        dirtyWorkIDs.insert(calibreID)
        autoSaveDebouncer.schedule { [weak self] in
            self?.flushPosition()
        }
    }

    private func startAutoSave() {
        saveTimer?.invalidate()
        saveTimer = nil
    }

    private func flushPosition(final: Bool = false) {
        let idsToSave = dirtyWorkIDs
        guard !idsToSave.isEmpty else {
            if final {
                updateReadingHistory(final: true)
            }
            return
        }
        dirtyWorkIDs.removeAll()
        let statesToSave = idsToSave.compactMap { bookStates[$0] }
        guard !statesToSave.isEmpty else { return }
        Task {
            if let metaDB = await MainActor.run(body: { AppDelegate.shared?.session.metaDB }) {
                for state in statesToSave {
                    do {
                        try await metaDB.updateReadingPosition(
                            calibreID: state.calibreID,
                            spineIndex: state.lastSpineIndex,
                            characterOffset: state.lastCharacterOffset,
                            scrollOffset: state.lastScrollOffset,
                            readPercent: state.totalReadPercent
                        )
                    } catch {
                        try? await metaDB.logError(
                            subsystem: "Reader",
                            operation: "updateReadingPosition",
                            message: error.localizedDescription,
                            calibreID: state.calibreID
                        )
                    }
                }
            }
        }
        updateReadingHistory(final: final)
        for state in statesToSave {
            NotificationCenter.default.post(
                name: .bookStateDidChange,
                object: nil,
                userInfo: ["calibreID": state.calibreID, "totalReadPercent": state.totalReadPercent]
            )
        }
        onReadingProgressChanged?()
    }

    private func startReadingHistoryIfNeeded() {
        guard readingHistorySessionID == nil else { return }
        let calibreID = activeCalibreID
        readingHistoryCalibreID = calibreID
        let percentStart = bookState.map { min(max($0.totalReadPercent, 0), 1) }
        Task {
            do {
                guard let metaDB = await MainActor.run(body: { AppDelegate.shared?.session.metaDB }) else { return }
                try await metaDB.closeZombieReadingSessions(calibreID: calibreID)
                let id = try await metaDB.startReadingSession(calibreID: calibreID, percentStart: percentStart)
                await MainActor.run {
                    self.readingHistorySessionID = id
                }
            } catch {
                #if DEBUG
                print("[ReadingHistory] Start failed: \(error)")
                #endif
            }
        }
    }

    private func rolloverReadingHistory(to newCalibreID: Int, percentStart: Double) {
        let oldSessionID = readingHistorySessionID
        let oldCalibreID = readingHistoryCalibreID
        let oldPercent = oldCalibreID.flatMap { bookStates[$0]?.totalReadPercent } ?? 0
        readingHistorySessionID = nil
        readingHistoryCalibreID = newCalibreID
        Task {
            guard let metaDB = await MainActor.run(body: { AppDelegate.shared?.session.metaDB }) else { return }
            if let oldSessionID, let oldCalibreID {
                try? await metaDB.updateReadingSession(
                    id: oldSessionID,
                    calibreID: oldCalibreID,
                    percentEnd: min(max(oldPercent, 0), 1)
                )
            }
            try? await metaDB.closeZombieReadingSessions(calibreID: newCalibreID)
            if let newID = try? await metaDB.startReadingSession(
                calibreID: newCalibreID,
                percentStart: min(max(percentStart, 0), 1)
            ) {
                await MainActor.run {
                    if self.readingHistoryCalibreID == newCalibreID {
                        self.readingHistorySessionID = newID
                    }
                }
            }
        }
    }

    private func updateReadingHistory(final: Bool = false) {
        guard let sessionID = readingHistorySessionID,
              let calibreID = readingHistoryCalibreID ?? bookState?.calibreID,
              let state = bookStates[calibreID] ?? bookState else { return }
        let percent = min(max(state.totalReadPercent, 0), 1)
        Task {
            do {
                let dependencies = await MainActor.run {
                    (
                        metaDB: AppDelegate.shared?.session.metaDB,
                        collectionStore: AppDelegate.shared?.session.collectionStore
                    )
                }
                guard let metaDB = dependencies.metaDB else { return }
                try await metaDB.updateReadingSession(id: sessionID, calibreID: calibreID, percentEnd: percent)
                var collectionChanged = false
                if percent >= 1.0 {
                    if try await dependencies.collectionStore?.syncAutomatedCollection(
                        collectionID: SystemCollectionID.finished,
                        calibreID: calibreID,
                        shouldBeMember: true
                    ) == true { collectionChanged = true }
                    if try await dependencies.collectionStore?.syncAutomatedCollection(
                        collectionID: SystemCollectionID.inProgress,
                        calibreID: calibreID,
                        shouldBeMember: false
                    ) == true { collectionChanged = true }
                } else if percent > 0 {
                    if try await dependencies.collectionStore?.syncAutomatedCollection(
                        collectionID: SystemCollectionID.inProgress,
                        calibreID: calibreID,
                        shouldBeMember: true
                    ) == true { collectionChanged = true }
                }
                if collectionChanged {
                    await MainActor.run {
                        AppDelegate.shared?.session.bumpCollectionVersion()
                    }
                }
            } catch {
                #if DEBUG
                print("[ReadingHistory] \(final ? "Final update" : "Update") failed: \(error)")
                #endif
            }
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        switch message.name {

        case "consoleLog":
            #if DEBUG
            if let body = message.body as? String {
                print("[JS] \(body)")
            }
            #endif

        case "positionUpdate":
            guard let body = message.body as? String,
                  let data = body.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return }

            if let col = json["column"] as? Int, let total = json["totalColumns"] as? Int {
                self.currentColumn = col
                self.totalColumns = max(1, total)
                self.onReadingProgressChanged?()
            }

            // Paginated mode's own progress tracking posts "fraction" as a
            // whole-book value historically; keep that path untouched. Scroll
            // mode's injectScrollTracker now posts spineIndex/fraction
            // (spine-relative, matching paginated mode's unit, and globally
            // unique across a series merge — Task 2c step 9) plus a
            // separate whole-book "percent" for totalReadPercent/progress UI.
            if json["spineIndex"] != nil, let fraction = Self.double(from: json["fraction"]) {
                if let globalSpineIndex = json["spineIndex"] as? Int {
                    applySpineProgress(globalIndex: globalSpineIndex, fraction: fraction, totalPercent: Self.double(from: json["percent"]))
                }
            } else if let fraction = Self.double(from: json["fraction"]) {
                applySpineProgress(globalIndex: currentSpineIndex, fraction: fraction, totalPercent: fraction)
            } else if let percent = Self.double(from: json["percent"]) {
                let cid = activeCalibreID
                var st = bookState(for: cid)
                let clamped = min(max(percent, 0), 1)
                st.lastScrollOffset = clamped
                st.totalReadPercent = clamped
                bookStates[cid] = st
            }

            self.onReadingProgressChanged?()

        case "pageAction":
            guard let body = message.body as? String else { return }
            // JS ambrosiaNextPage/PrevPage posts JSON only when crossing spine boundaries.
            if let data = body.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let action = dict["action"] as? String {
                switch action {
                case "nextSpineItem": loadNextSpineItem()
                case "prevSpineItem": loadPreviousSpineItem()
                default: break
                }
            }

        case "highlightAdded":
            if let annotation = HighlightBridge.decodeAnnotation(from: message) {
                pendingAnnotation = annotation
                if let body = message.body as? String,
                   let data = body.data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let cursorX    = Self.cgFloat(from: json["cursorX"])
                    let cursorY = Self.cgFloat(from: json["cursorY"])
                    pendingCursorX    = cursorX > 0 ? cursorX : webView.bounds.midX
                    pendingCursorY = cursorY > 0 ? cursorY : webView.bounds.midY
                }
            }

        case "highlightTapped":
            guard let tap = HighlightBridge.decodeTap(from: message) else { return }
            let idWithDashes = tap.id.inserting(dashes: true)
            guard let uuid = UUID(uuidString: idWithDashes),
                  let annotation = annotations.first(where: { $0.id == uuid })
            else { return }
            DispatchQueue.main.async { [weak self] in
                self?.presentEditAnnotationPopover(for: annotation, clientX: tap.locationX, clientY: tap.locationY)
            }

        default:
            break
        }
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
            if let pop = tocPopover, pop.isShown { closeTOCPopup(); return }
            if findBarHostingView != nil { hideFindBar(); return }
        }
        super.keyDown(with: event)
    }

    // MARK: - Responder-chain actions

    @objc func toggleReadingMode(_ sender: Any?) {
        switch currentMode {
        case .scroll:
            switchToPaginatedMode()
        case .paginated:
            switchToScrollMode()
        }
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
            webView.evaluateJavaScript("window.scrollTo({top: 0, behavior: 'smooth'});", completionHandler: nil)
        }
    }
    @objc func goToEndOfWorkAction(_ sender: Any?) {
        if currentMode == .paginated {
            if !spineMap.isEmpty {
                loadSpineItem(index: spineMap.count - 1, restorePosition: .start)
            }
        } else {
            webView.evaluateJavaScript("window.scrollTo({top: document.body.scrollHeight, behavior: 'smooth'});", completionHandler: nil)
        }
    }
    /// Toggles Like on whichever work is currently on screen — `activeCalibreID`,
    /// not the reading target's primary book, so paging into a later work of a
    /// multi-work series toggles *that* work, matching what the reader is
    /// actually displaying.
    @objc func toggleLikeCurrentWork(_ sender: Any?) {
        guard let session = AppDelegate.shared?.session else { return }
        CollectionAssignment.toggleLiked(calibreIDs: [activeCalibreID], session: session)
    }

    /// Toggles Read Later on whichever work is currently on screen.
    @objc func toggleReadLaterCurrentWork(_ sender: Any?) {
        guard let session = AppDelegate.shared?.session else { return }
        CollectionAssignment.toggleReadLater(calibreIDs: [activeCalibreID], session: session)
    }

    @objc func toggleLikeCurrentSeries(_ sender: Any?) {
        guard case .series(let series) = target,
              let session = AppDelegate.shared?.session else { return }
        CollectionAssignment.toggleLiked(series: series, session: session)
        AppDelegate.shared?.updateReaderMenuState()
    }

    @objc func toggleReadLaterCurrentSeries(_ sender: Any?) {
        guard case .series(let series) = target,
              let session = AppDelegate.shared?.session else { return }
        CollectionAssignment.toggleReadLater(series: series, session: session)
        AppDelegate.shared?.updateReaderMenuState()
    }

    // MARK: - Point annotations (⌘D)

    private func savePointAnnotationAtCurrentPosition() {
        guard let state = bookState else { return }

        let offset = state.lastCharacterOffset
        let spineIndex = state.lastSpineIndex   // work-local (Task 2c)
        let calibreID = activeCalibreID

        let sentenceJS = """
        (function() {
            var target = Math.max(0, \(offset));
            // Scope to the active work's own container, since `offset` is
            // local to that work, not to the whole (possibly multi-work)
            // merged document. Falls back to document.body when no such
            // container exists (single-book read, or paginated mode, where
            // document.body already contains only the active work's own
            // spine item). See ambrosia_series_fix_plan.md Task 2c.
            var workRoot = document.querySelector('[data-work-calibre-id="\(calibreID)"]') || document.body;
            var walker = document.createTreeWalker(workRoot, NodeFilter.SHOW_TEXT, null);
            var remaining = target;
            var node;
            while ((node = walker.nextNode()) !== null) {
                if (remaining <= node.length) {
                    var nodes = [];
                    var bw = document.createTreeWalker(workRoot, NodeFilter.SHOW_TEXT, null);
                    var n;
                    while ((n = bw.nextNode()) !== null) nodes.push(n);
                    var nodeIdx = nodes.indexOf(node);
                    var charIdx = remaining;
                    var collected = '', charPos = charIdx - 1, ni = nodeIdx;
                    while (ni >= 0 && collected.length < 150) {
                        var txt = nodes[ni].data;
                        var from = (ni === nodeIdx) ? charPos : txt.length - 1;
                        for (var i = from; i >= 0 && collected.length < 150; i--) {
                            var ch = txt[i];
                            if (ch === '.' || ch === '!' || ch === '?' || ch === '\\n') break;
                            collected = ch + collected;
                        }
                        if (collected.length < 150) ni--;
                    }
                    var before = collected.trimStart();
                    collected = ''; charPos = charIdx; ni = nodeIdx;
                    while (ni < nodes.length && collected.length < 150) {
                        var txt2 = nodes[ni].data;
                        var from2 = (ni === nodeIdx) ? charPos : 0;
                        for (var j = from2; j < txt2.length && collected.length < 150; j++) {
                            var ch2 = txt2[j];
                            collected += ch2;
                            if (ch2 === '.' || ch2 === '!' || ch2 === '?') break;
                        }
                        if (collected.length < 150 && !collected.match(/[.!?]$/)) ni++;
                        else break;
                    }
                    var after = collected.trimEnd();
                    return (before + after).trim().replace(/\\s+/g, ' ');
                }
                remaining -= node.length;
            }
            return '';
        })();
        """

        webView.evaluateJavaScript(sentenceJS) { [weak self] result, _ in
            guard let self else { return }
            let previewText = (result as? String) ?? ""
            let currentRef = self.spineMap.ref(atGlobalIndex: self.currentSpineIndex)
            let spineHref: String = {
                guard let currentRef, self.workParsers.indices.contains(currentRef.workIndex) else { return "" }
                let spine = self.workParsers[currentRef.workIndex].spine
                return spine.indices.contains(spineIndex) ? spine[spineIndex].href : ""
            }()

            HighlightBridge.capturePointContext(offset: offset, in: self.webView) { [weak self] quotePrefix, quoteSuffix, chapterTitle in
                guard let self else { return }
                let annotation = Annotation(
                    spineIndex: spineIndex,
                    spineHref: spineHref,
                    startChar: offset,
                    endChar: offset,
                    selectedText: previewText,
                    quotePrefix: quotePrefix,
                    quoteSuffix: quoteSuffix,
                    chapterTitle: chapterTitle,
                    colorHex: "#FFD60A"
                )

                var existing = self.annotations
                if !existing.contains(where: {
                    $0.startChar == offset && $0.spineIndex == spineIndex && $0.isPointAnnotation
                        && self.annotationCalibreID[$0.id] == calibreID
                }) {
                    let previousAnnotations = self.annotations
                    let previousCalibreIDs = self.annotationCalibreID
                    existing.append(annotation)
                    self.annotations = existing
                    self.annotationCalibreID[annotation.id] = calibreID
                    self.onAnnotationsChanged?(existing)
                    self.annotationPersistence.saveAnnotation(annotation, calibreID: calibreID) { [weak self] in
                        guard let self else { return }
                        self.annotations = previousAnnotations
                        self.annotationCalibreID = previousCalibreIDs
                        self.onAnnotationsChanged?(previousAnnotations)
                        HighlightBridge.removeHighlight(id: annotation.id, from: self.webView)
                        self.refreshSidebarIfVisible()
                    }
                }

                self.webView.evaluateJavaScript(
                    "window.ambrosiaHighlight(\(offset));",
                    completionHandler: nil
                )
                self.flushPosition()
                self.refreshSidebarIfVisible()
                self.showHUD("Bookmark saved")
            }
        }
    }

    // MARK: - Ranged annotations (context menu → popover)

    @objc func addAnnotationFromSelection() {
        guard let pending = pendingAnnotation, !pending.selectedText.isEmpty else {
            showHUD("Select text first, then right-click")
            return
        }
        presentAnnotationPopover(for: pending)
        pendingAnnotation = nil
    }

    private func presentAnnotationPopover(for pending: Annotation) {
        annotationPopover?.close()

        // pending.spineIndex arrives from JS (selectionListenerJS's
        // ambrosiaResolveSpineIndex / window.currentSpineIndex) as a GLOBAL
        // series-wide index; resolve it to the owning work's calibreID and
        // that work's own LOCAL spine index before storing, per Task 2c's
        // per-work keying (startChar/endChar are already work-local, since
        // HighlightBridge's getCharOffset scopes to the enclosing
        // .ambrosia-work container).
        let resolvedRef = spineMap.ref(atGlobalIndex: pending.spineIndex)
        let calibreID = resolvedRef.flatMap { spineMap.workIDs.indices.contains($0.workIndex) ? spineMap.workIDs[$0.workIndex] : nil } ?? book.id
        let localSpineIndex = resolvedRef?.localIndex ?? pending.spineIndex

        let popoverView = AnnotationPopover(
            selectedText: pending.selectedText,
            onSave: { [weak self] payload in
                guard let self else { return }
                self.annotationPopover?.close()
                self.annotationPopover = nil

                var final = pending
                final.spineIndex = localSpineIndex
                if let ref = resolvedRef, self.workParsers.indices.contains(ref.workIndex) {
                    let spine = self.workParsers[ref.workIndex].spine
                    if spine.indices.contains(localSpineIndex) {
                        final.spineHref = spine[localSpineIndex].href
                    }
                }
                final.note     = payload.note
                final.colorKey = payload.colorKey
                final.colorHex = payload.colorHex
                final.hasHighlight = payload.hasHighlight
                if let repl = payload.replacementText {
                    final.originalText = final.selectedText
                    final.replacementText = repl
                }

                let previousAnnotations = self.annotations
                let previousCalibreIDs = self.annotationCalibreID
                var existing = self.annotations
                existing.append(final)
                self.annotations = existing
                self.annotationCalibreID[final.id] = calibreID
                self.onAnnotationsChanged?(existing)
                self.annotationPersistence.saveAnnotation(final, calibreID: calibreID) { [weak self] in
                    guard let self else { return }
                    self.annotations = previousAnnotations
                    self.annotationCalibreID = previousCalibreIDs
                    self.onAnnotationsChanged?(previousAnnotations)
                    HighlightBridge.removeHighlight(id: final.id, from: self.webView)
                    self.refreshSidebarIfVisible()
                }
                self.flushPosition()
                self.refreshSidebarIfVisible()

                if !final.isPointAnnotation {
                    HighlightBridge.clearHighlights(from: self.webView) { [weak self] in
                        guard let self else { return }
                        self.restoreVisibleHighlights(from: existing)
                    }
                }
                self.showHUD("Annotation saved")
            },
            onCancel: { [weak self] in
                self?.annotationPopover?.close()
                self?.annotationPopover = nil
            }
        )

        let popover = NSPopover()
        popover.contentViewController = NSHostingController(rootView: popoverView)
        popover.behavior = .semitransient
        popover.contentSize = NSSize(width: 320, height: 300)
        annotationPopover = popover

        let anchor = pendingMenuAnchorPoint.map(webViewAnchorRect(point:))
            ?? webViewAnchorRect(clientX: pendingCursorX, clientY: pendingCursorY)
        pendingMenuAnchorPoint = nil
        popover.show(relativeTo: anchor, of: webView, preferredEdge: .minY)
    }

    private func presentEditAnnotationPopover(
        for annotation: Annotation,
        clientX: CGFloat,
        clientY: CGFloat
    ) {
        annotationPopover?.close()
        let popoverView = AnnotationPopover(
            selectedText: annotation.selectedText,
            initialNote: annotation.note,
            initialColorKey: annotation.colorKey,
            initialHasHighlight: annotation.hasHighlight,
            initialReplacementText: annotation.replacementText,
            allowTextEdit: !annotation.isPointAnnotation,
            onSave: { [weak self] payload in
                guard let self else { return }
                self.annotationPopover?.close()
                self.annotationPopover = nil

                guard let idx = self.annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
                let oldText = annotation.replacementText ?? annotation.selectedText
                let newText = payload.replacementText ?? annotation.selectedText
                let delta = newText.utf16.count - oldText.utf16.count

                if delta != 0, TextReplacementOffsetShift.hasOverlap(
                    startChar: annotation.startChar,
                    endChar: annotation.endChar,
                    spineIndex: annotation.spineIndex,
                    annotations: self.annotations,
                    excludingID: annotation.id
                ) {
                    self.showHUD("Remove overlapping annotation before resizing text")
                    return
                }

                let shifts = TextReplacementOffsetShift.downstreamShifts(
                    editEnd: annotation.endChar,
                    delta: delta,
                    spineIndex: annotation.spineIndex,
                    annotations: self.annotations,
                    excludingID: annotation.id
                )

                self.annotations[idx].note = payload.note
                self.annotations[idx].colorKey = payload.colorKey
                self.annotations[idx].colorHex = payload.colorHex
                self.annotations[idx].hasHighlight = payload.hasHighlight
                self.annotations[idx].originalText = payload.replacementText != nil ? annotation.selectedText : nil
                self.annotations[idx].replacementText = payload.replacementText
                self.annotations[idx].updatedAt = Date()

                for shift in shifts {
                    if let sIdx = self.annotations.firstIndex(where: { $0.id == shift.id }) {
                        self.annotations[sIdx].startChar = shift.startChar
                        self.annotations[sIdx].endChar = shift.endChar
                    }
                }

                self.onAnnotationsChanged?(self.annotations)
                self.refreshSidebarIfVisible()
                HighlightBridge.clearHighlights(from: self.webView) { [weak self] in
                    guard let self else { return }
                    self.restoreVisibleHighlights(from: self.annotations)
                }

                Task {
                    guard let metaDB = AppDelegate.shared?.session.metaDB else { return }
                    do {
                        try await metaDB.updateAnnotationDetails(
                            id: annotation.id,
                            update: .init(
                                note: payload.note,
                                colorKey: payload.colorKey,
                                colorHex: payload.colorHex,
                                hasHighlight: payload.hasHighlight,
                                originalText: payload.replacementText != nil ? annotation.selectedText : nil,
                                replacementText: payload.replacementText
                            )
                        )
                        if !shifts.isEmpty {
                            try await metaDB.shiftAnnotationOffsets(
                                shifts.map { ($0.id, $0.startChar, $0.endChar, nil, nil) }
                            )
                        }
                    } catch {
                        try? await metaDB.logError(
                            subsystem: "Reader",
                            operation: "updateAnnotationDetails",
                            message: error.localizedDescription
                        )
                    }
                }
                self.showHUD("Annotation updated")
            },
            onCancel: { [weak self] in
                self?.annotationPopover?.close()
                self?.annotationPopover = nil
            }
        )
        let popover = NSPopover()
        popover.contentViewController = NSHostingController(rootView: popoverView)
        popover.behavior = .semitransient
        popover.contentSize = NSSize(width: 320, height: 300)
        annotationPopover = popover
        let anchor = webViewAnchorRect(clientX: clientX, clientY: clientY)
        popover.show(relativeTo: anchor, of: webView, preferredEdge: .minY)
    }

    // MARK: - Note popup

    private func presentNotePopover(note: String, clientX: CGFloat, clientY: CGFloat) {
        notePopover?.close()
        let noteView = NotePopoverView(
            note: note
        )
        let popover = NSPopover()
        popover.contentViewController = NSHostingController(rootView: noteView)
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 260, height: 150)
        notePopover = popover

        let anchor = webViewAnchorRect(point: webViewPoint(clientX: clientX, clientY: clientY))
        popover.show(relativeTo: anchor, of: webView, preferredEdge: .minY)
    }

    private func webViewAnchorRect(clientX: CGFloat, clientY: CGFloat) -> CGRect {
        webViewAnchorRect(point: webViewPoint(clientX: clientX, clientY: clientY))
    }

    fileprivate func setPendingMenuAnchorPoint(_ point: CGPoint) {
        pendingMenuAnchorPoint = point
    }

    private func webViewAnchorRect(point: CGPoint) -> CGRect {
        let maxX = max(0, webView.bounds.width - 1)
        let maxY = max(0, webView.bounds.height - 1)
        let x = min(max(point.x, 0), maxX)
        let y = min(max(point.y, 0), maxY)
        return CGRect(x: x, y: y, width: 1, height: 1)
    }

    private func webViewPoint(clientX: CGFloat, clientY: CGFloat) -> CGPoint {
        CGPoint(x: clientX, y: clientY)
    }

    // MARK: - Restore annotations

    /// Loads and merges annotations from every work in the (possibly
    /// multi-work) reading target, keeping ownership in `annotationCalibreID`.
    /// The merged flat list feeds the sidebar exactly as a single-book read
    /// would — AnnotationSidebarView needs no changes, since it's agnostic
    /// to which work each entry came from. See ambrosia_series_fix_plan.md
    /// Task 2c step 8.
    private func restoreAnnotations() {
        Task {
            let workIDs = spineMap.workIDs.isEmpty ? [book.id] : spineMap.workIDs
            var merged: [Annotation] = []
            var owners: [UUID: Int] = [:]
            for calibreID in workIDs {
                let loaded = (try? await AppDelegate.shared?.session.metaDB?.annotations(for: calibreID)) ?? []
                for annotation in loaded {
                    merged.append(annotation)
                    owners[annotation.id] = calibreID
                }
            }
            await MainActor.run {
                annotations = merged
                annotationCalibreID = owners
                onAnnotationsChanged?(merged)
                restoreVisibleHighlights(from: merged)
                refreshSidebarIfVisible()
                refreshTOCSidebarIfVisible()
            }
        }
    }

    private func restoreVisibleHighlights(from source: [Annotation]) {
        let ranged = source.filter {
            !$0.isPointAnnotation && (currentMode != .paginated || annotationBelongsToCurrentSpineItem($0))
        }
        let targetSpine = currentSpineIndex
        let targetHref = spineMap.ref(atGlobalIndex: targetSpine).flatMap { ref -> String? in
            guard workParsers.indices.contains(ref.workIndex),
                  workParsers[ref.workIndex].spine.indices.contains(ref.localIndex) else { return nil }
            return workParsers[ref.workIndex].spine[ref.localIndex].href
        } ?? ""
        HighlightBridge.restoreHighlights(ranged, into: webView) { [weak self] report in
            self?.handleBatchRenderReport(report, spineIndex: targetSpine, spineHref: targetHref)
        }
    }

    // MARK: - Jump to Semantic Passage

    func jumpToPassage(_ passage: SemanticPassageMatch) {
        guard isReaderContentReady else {
            pendingPassageJump = passage
            return
        }

        let targetSpine = passage.spineIndex
        let offset = passage.startOffset
        let length = passage.charLength
        let anchorLiteral = Self.jsStringLiteral(passage.anchorPhrase)

        if currentMode == .paginated {
            if targetSpine != currentSpineIndex {
                pendingPassageJump = passage
                loadSpineItem(index: targetSpine, restorePosition: .start)
                return
            }

            let js = """
            if (window.ambrosiaNavigateToOffset) { window.ambrosiaNavigateToOffset(\(offset)); }
            if (window.ambrosiaGlowPassage) { window.ambrosiaGlowPassage(\(offset), \(length), \(anchorLiteral)); }
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
            savePaginatedProgress()
        } else {
            scrollToCharOffset(offset)
            let js = """
            if (window.ambrosiaGlowPassage) { window.ambrosiaGlowPassage(\(offset), \(length), \(anchorLiteral)); }
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - Jump to FTS snippet

    func jumpToSnippet(_ snippet: FTSOccurrenceSnippet, query: String? = nil) {
        guard isReaderContentReady else {
            pendingFTSJump = (snippet, query)
            return
        }

        let cleanSnippet = snippet.text.replacingOccurrences(of: "\u{1D}", with: "")
        let components = snippet.text.components(separatedBy: "\u{1D}")
        let matchedTerm = components.count >= 3 ? components[1] : ""
        let term = !matchedTerm.isEmpty ? matchedTerm : (query ?? cleanSnippet)

        if ReaderPreferences.shared.autoOpenFindBarForFullTextSearch && !term.isEmpty {
            showLocalFind()
            setLocalFindText(term)
        }

        let fraction = min(max(snippet.approximatePercent / 100.0, 0.0), 1.0)
        if currentMode == .paginated {
            let totalSpines = max(1, spineMap.count)
            let targetSpine = min(totalSpines - 1, max(0, Int((Double(totalSpines) * fraction).rounded(.down))))
            if targetSpine != currentSpineIndex {
                if !term.isEmpty {
                    pendingSearchTerm = term
                }
                loadSpineItem(index: targetSpine, restorePosition: .start)
            } else if !term.isEmpty {
                performFindAndJump(term)
                snapFoundSelectionToColumn()
            }
        } else {
            if !term.isEmpty {
                performFindAndJump(term)
            }
            let js = "window.scrollTo(0, document.body.scrollHeight * \(fraction));"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - Jump to annotation

    func jumpToAnnotation(_ annotation: Annotation) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let offset = annotation.startChar
            // annotation.spineIndex is work-local; resolve which work owns
            // it (via annotationCalibreID) to find the corresponding global
            // spine index for paginated navigation. Falls back to treating
            // it as already-global if ownership isn't known (shouldn't
            // normally happen once restoreAnnotations has run).
            let calibreID = self.annotationCalibreID[annotation.id]
            let workIndex = calibreID.flatMap { self.spineMap.workIDs.firstIndex(of: $0) }
            let globalIndex = workIndex.flatMap { self.spineMap.globalIndex(workIndex: $0, localIndex: annotation.spineIndex) }
                ?? annotation.spineIndex

            if self.currentMode == .paginated {
                if globalIndex != self.currentSpineIndex {
                    self.pendingAnnotationJump = annotation
                    self.loadSpineItem(index: globalIndex, restorePosition: .start)
                    return
                }

                let js = """
                if (window.ambrosiaNavigateToOffset) { window.ambrosiaNavigateToOffset(\(offset)); }
                if (window.ambrosiaHighlight) { window.ambrosiaHighlight(\(offset)); }
                """
                self.webView.evaluateJavaScript(js, completionHandler: nil)
                self.savePaginatedProgress()
                return
            }

            if offset > 0 || annotation.selectedText.isEmpty {
                self.scrollToCharOffset(offset, workCalibreID: calibreID)
            } else {
                self.performFindAndJump(annotation.selectedText)
            }
        }
    }

    /// - Parameter workCalibreID: scopes the treewalker to that work's
    ///   `.ambrosia-work` container (present only in a series merge), since
    ///   `offset` is local to the owning work, not the whole merged
    ///   document. Falls back to document.body when nil or not found
    ///   (single-book read), reproducing the offset exactly as before this
    ///   fix. See ambrosia_series_fix_plan.md Task 2c.
    private func scrollToCharOffset(_ offset: Int, workCalibreID: Int? = nil) {
        let workRootJS = workCalibreID.map {
            "document.querySelector('[data-work-calibre-id=\"\($0)\"]') || document.body"
        } ?? "document.body"
        let js = """
        (function() {
            var target = \(offset);
            var workRoot = \(workRootJS);
            var walker = document.createTreeWalker(workRoot, NodeFilter.SHOW_TEXT, null);
            var remaining = target, node;
            while ((node = walker.nextNode()) !== null) {
                if (remaining <= node.length) {
                    var range = document.createRange();
                    range.setStart(node, remaining);
                    range.collapse(true);
                    var marker = document.createElement('span');
                    marker.style.cssText = 'display:inline;font-size:0;line-height:0;';
                    range.insertNode(marker);
                    var rect = marker.getBoundingClientRect();
                    var y = rect.top + window.scrollY - 80;
                    marker.parentNode.removeChild(marker);
                    window.scrollTo({ top: Math.max(0, y), behavior: 'smooth' });
                    return;
                }
                remaining -= node.length;
            }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
        webView.evaluateJavaScript(
            "if (window.ambrosiaHighlight) window.ambrosiaHighlight(\(offset));",
            completionHandler: nil
        )
    }

    // MARK: - Search in Work (Honeycrisp Search Bar)

    func toggleSearchBar() {
        if let bar = searchBarVC, !bar.view.isHidden {
            hideSearchBar()
        } else {
            showSearchBar()
        }
    }

    func showSearchBar(with text: String? = nil) {
        guard let bar = searchBarVC else { return }
        bar.view.isHidden = false
        bar.beginSearch(with: text ?? (findSearchText.isEmpty ? nil : findSearchText))
        publishLocalFindState()
    }

    func hideSearchBar() {
        guard let bar = searchBarVC else { return }
        bar.view.isHidden = true
        bar.clear()
        pendingSearchTerm = nil
        if #available(macOS 13.0, *) {
            webView.find("", configuration: WKFindConfiguration()) { _ in }
        }
        publishLocalFindState()
    }

    // MARK: - Find bar (Compatibility)

    private func toggleFindBar() {
        toggleSearchBar()
    }

    func showLocalFind() {
        showSearchBar()
    }

    func setLocalFindText(_ text: String) {
        guard findSearchText != text else { return }
        findSearchText = text
        if let bar = searchBarVC, !bar.view.isHidden {
            bar.beginSearch(with: text)
        } else {
            performFind(findSearchText)
        }
        publishLocalFindState()
    }

    func currentLocalFindState() -> LocalReaderFindState {
        let isVis = (searchBarVC?.view.isHidden == false) || (findBarHostingView != nil)
        return LocalReaderFindState(
            query: searchBarVC?.searchFieldValue ?? findSearchText,
            matchCurrent: findMatchCurrent,
            matchTotal: findMatchTotal,
            isVisible: isVis
        )
    }

    private func hideFindBar() {
        hideSearchBar()
    }

    private func repositionFindBar() { /* Auto Layout handles it */ }

    /// WKWebView.find(_:configuration:) highlights the match but does not
    /// scroll to it in paged mode — the highlight can land in a column that's
    /// currently off-screen. After a successful find, query the selection's X
    /// position and snap to its column.
    private func snapFoundSelectionToColumn() {
        guard currentMode == .paginated else { return }
        webView.evaluateJavaScript("""
        (function() {
            var sel = window.getSelection();
            if (!sel || sel.rangeCount === 0) return -1;
            var rect = sel.getRangeAt(0).getBoundingClientRect();
            var docX = rect.left + window.scrollX;
            return window._colAndGap > 0 ? Math.max(0, Math.floor(docX / window._colAndGap)) : -1;
        })()
        """) { [weak self] result, _ in
            if let col = result as? Int, col >= 0 {
                self?.paginationEngine?.scrollToColumn(col)
            }
        }
    }

    private func performFind(_ query: String) {
        guard #available(macOS 13.0, *) else { return }
        guard !query.isEmpty else {
            findMatchCurrent = 0; findMatchTotal = 0
            webView.find("", configuration: WKFindConfiguration()) { _ in }
            updateFindBar(); publishLocalFindState(); return
        }
        let config = WKFindConfiguration()
        config.caseSensitive = false; config.wraps = true; config.backwards = false
        updateLiteralMatchCount(for: query) { [weak self] total in
            guard let self else { return }
            self.findMatchTotal = total
            self.findMatchCurrent = total > 0 ? 1 : 0
            self.updateFindBar()
            self.publishLocalFindState()
        }
        webView.find(query, configuration: config) { [weak self] result in
            guard let self else { return }
            if !result.matchFound {
                self.findMatchCurrent = 0
            } else {
                if self.findMatchTotal == 0 {
                    self.findMatchTotal = 1
                    self.findMatchCurrent = 1
                }
                self.snapFoundSelectionToColumn()
            }
            self.updateFindBar()
            self.publishLocalFindState()
        }
    }

    private func findNext() {
        guard #available(macOS 13.0, *), !findSearchText.isEmpty else { return }
        let config = WKFindConfiguration()
        config.caseSensitive = false; config.wraps = true; config.backwards = false
        webView.find(findSearchText, configuration: config) { [weak self] result in
            guard let self else { return }
            if result.matchFound {
                self.findMatchCurrent = (self.findMatchCurrent % max(1, self.findMatchTotal)) + 1
                self.snapFoundSelectionToColumn()
            }
            self.updateFindBar()
            self.publishLocalFindState()
        }
    }

    private func findPrevious() {
        guard #available(macOS 13.0, *), !findSearchText.isEmpty else { return }
        let config = WKFindConfiguration()
        config.caseSensitive = false; config.wraps = true; config.backwards = true
        webView.find(findSearchText, configuration: config) { [weak self] result in
            guard let self else { return }
            if result.matchFound {
                self.findMatchCurrent = self.findMatchCurrent > 1
                    ? self.findMatchCurrent - 1 : self.findMatchTotal
                self.snapFoundSelectionToColumn()
            }
            self.updateFindBar()
            self.publishLocalFindState()
        }
    }

    private func updateLiteralMatchCount(for query: String, completion: @escaping (Int) -> Void) {
        findCountToken += 1
        let token = findCountToken
        guard let data = try? JSONSerialization.data(withJSONObject: [query]),
              let json = String(data: data, encoding: .utf8) else {
            completion(0)
            return
        }
        let js = """
        (() => {
            const query = \(json)[0].toLocaleLowerCase();
            if (!query) return 0;
            const text = (document.body ? document.body.innerText : document.documentElement.innerText || '').toLocaleLowerCase();
            let count = 0;
            let index = 0;
            while ((index = text.indexOf(query, index)) !== -1) {
                count += 1;
                index += Math.max(query.length, 1);
            }
            return count;
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] value, _ in
            guard let self, self.findCountToken == token else { return }
            if let number = value as? NSNumber {
                completion(number.intValue)
            } else if let int = value as? Int {
                completion(int)
            } else {
                completion(0)
            }
        }
    }

    private func performFindAndJump(_ text: String) {
        guard #available(macOS 13.0, *), !text.isEmpty else { return }
        let config = WKFindConfiguration()
        config.caseSensitive = false; config.wraps = true; config.backwards = false
        webView.find(text, configuration: config) { _ in }
    }

    private func updateFindBar() {
        guard let hosting = findBarHostingView else { return }
        hosting.rootView = FindBarView(
            searchText: Binding(get: { self.findSearchText }, set: { self.setLocalFindText($0) }),
            matchCurrent: findMatchCurrent,
            matchTotal: findMatchTotal,
            onNext: { [weak self] in self?.findNext() },
            onPrevious: { [weak self] in self?.findPrevious() },
            onClose: { [weak self] in self?.hideFindBar() }
        )
    }

    private func publishLocalFindState() {
        onLocalFindStateChanged?(currentLocalFindState())
        refreshSidebarIfVisible()
    }

    // MARK: - Annotation sidebar

    func toggleAnnotationSidebar() {
        if let panel = sidebarPanel, panel.isVisible {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            removeReaderWindowObservers()
            sidebarPanel = nil
            sidebarHostingView = nil
            return
        }
        openAnnotationSidebar()
    }

    private func clampedPanelFrame(
        preferredX: CGFloat,
        preferredY: CGFloat,
        width: CGFloat,
        contentHeight: CGFloat,
        styleMask: NSWindow.StyleMask
    ) -> NSRect {
        let initialContent = CGRect(x: preferredX, y: preferredY, width: width, height: contentHeight)
        var frame = NSPanel.frameRect(forContentRect: initialContent, styleMask: styleMask)
        guard let visibleFrame = (view.window?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return frame
        }
        frame.size.height = min(frame.height, visibleFrame.height)
        frame.origin.x = min(max(frame.origin.x, visibleFrame.minX), max(visibleFrame.minX, visibleFrame.maxX - frame.width))
        frame.origin.y = min(max(frame.origin.y, visibleFrame.minY), max(visibleFrame.minY, visibleFrame.maxY - frame.height))
        return frame
    }

    private func openAnnotationSidebar() {
        guard let screenRect = readerScreenRect(),
              let readerWindow = view.window else { return }

        let sidebar = makeAnnotationSidebarView()
        let hosting = NSHostingView(rootView: sidebar)
        // Invariant 9: sizingOptions = [] lets Auto Layout (the panel's content
        // layout pass) own the hosting view's size. Without this NSHostingView
        // reports its SwiftUI intrinsic size, fights the window layout, and
        // collapses the panel — repositioning it to the left.
        hosting.sizingOptions = []
        sidebarHostingView = hosting

        let panelWidth: CGFloat = 280
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .resizable]
        let frame = clampedPanelFrame(
            preferredX: screenRect.maxX,
            preferredY: screenRect.minY,
            width: panelWidth,
            contentHeight: screenRect.height,
            styleMask: styleMask
        )
        let contentRect = NSPanel.contentRect(forFrameRect: frame, styleMask: styleMask)

        let panel = NSPanel(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        panel.title = "Annotations"
        panel.isFloatingPanel = true
        panel.contentView = hosting  // frame is managed by window layout; sizingOptions=[] keeps hosting stable
        readerWindow.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        sidebarPanel = panel

        // Observe window-level move/resize (handles whole-window drags and resizes).
        // Split-view-internal resizes are handled in viewDidLayout via syncSidebarPanel.
        removeReaderWindowObservers()
        let nc = NotificationCenter.default
        let move = nc.addObserver(forName: NSWindow.didMoveNotification, object: readerWindow, queue: .main) { [weak self, weak panel] _ in
            self?.syncSidebarPanel(panel)
        }
        let resize = nc.addObserver(forName: NSWindow.didResizeNotification, object: readerWindow, queue: .main) { [weak self, weak panel] _ in
            self?.syncSidebarPanel(panel)
        }
        let close = nc.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
            self?.removeReaderWindowObservers()
            self?.sidebarPanel = nil
            self?.sidebarHostingView = nil
        }
        sidebarPanelObservers = [move, resize, close]
    }

    /// Returns the reader view's frame in screen coordinates.
    ///
    /// This is the correct anchor for the annotation panel in all hosting
    /// configurations. In a standalone reader window `view.window.frame` and
    /// this value are identical, but in email mode `ReaderViewController` is
    /// embedded as a child inside a split view: `view.window.frame` would return
    /// the whole library window's frame, placing the panel at the wrong x
    /// position whenever the split-view divider moves.
    private func readerScreenRect() -> NSRect? {
        guard let window = view.window else { return nil }
        let viewRectInWindow = view.convert(view.bounds, to: nil)
        return window.convertToScreen(viewRectInWindow)
    }

    /// Repositions and resizes the annotation panel to stay flush with the right
    /// edge of the reader view in screen space. Called from both the window
    /// move/resize observers and from `viewDidLayout` (which fires on split-view
    /// divider drags that don't produce a window resize notification).
    func syncSidebarPanel(_ panel: NSPanel? = nil) {
        let target = panel ?? sidebarPanel
        guard let target, target.isVisible,
              let screenRect = readerScreenRect() else { return }
        let newFrame = clampedPanelFrame(
            preferredX: screenRect.maxX,
            preferredY: screenRect.minY,
            width: target.frame.width,
            contentHeight: screenRect.height,
            styleMask: target.styleMask
        )
        target.setFrame(newFrame, display: true)
    }

    private func removeReaderWindowObservers() {
        sidebarPanelObservers.forEach { NotificationCenter.default.removeObserver($0) }
        sidebarPanelObservers = []
    }

    private func makeAnnotationSidebarView() -> AnnotationSidebarView {
        AnnotationSidebarView(
            annotations: annotations,
            onJump: { [weak self] annotation in self?.jumpToAnnotation(annotation) },
            onDelete: { [weak self] id in
                self?.deleteAnnotation(id: id)
            }
        )
    }

    private func deleteAnnotation(id: UUID) {
        guard let deleted = annotations.first(where: { $0.id == id }) else { return }
        let calibreID = annotationCalibreID[id] ?? book.id
        let previousAnnotations = annotations
        let previousCalibreIDs = annotationCalibreID

        annotations = annotations.filter { $0.id != id }
        annotationCalibreID.removeValue(forKey: id)
        onAnnotationsChanged?(annotations)
        flushPosition()
        refreshSidebarIfVisible()
        HighlightBridge.removeHighlight(id: id, from: webView)

        annotationPersistence.removeAnnotation(id: id, calibreID: calibreID) { [weak self] in
            guard let self else { return }
            self.annotations = previousAnnotations
            self.annotationCalibreID = previousCalibreIDs
            self.onAnnotationsChanged?(previousAnnotations)
            self.refreshSidebarIfVisible()
            if !deleted.isPointAnnotation {
                HighlightBridge.restoreHighlights([deleted], into: self.webView)
            } else {
                self.webView.evaluateJavaScript("window.ambrosiaHighlight(\(deleted.startChar));", completionHandler: nil)
            }
        }
    }

    func deleteAnnotationFromSidebar(id: UUID) {
        deleteAnnotation(id: id)
    }

    private func refreshSidebarIfVisible() {
        guard let panel = sidebarPanel, panel.isVisible,
              let hosting = sidebarHostingView else { return }
        hosting.rootView = makeAnnotationSidebarView()
    }

    // MARK: - Table of Contents Popup & Floating Panel

    func toggleTOCPopup(sender: Any? = nil) {
        toggleTOCSidebar()
    }

    func closeTOCPopup() {
        if let panel = tocPanel, panel.isVisible {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            removeTOCWindowObservers()
            tocPanel = nil
            tocHostingView = nil
        }
    }

    // MARK: - Table of contents floating panel

    func toggleTOCSidebar() {
        if let panel = tocPanel, panel.isVisible {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            removeTOCWindowObservers()
            tocPanel = nil
            tocHostingView = nil
        } else {
            openTOCSidebar()
        }
    }

    private func openTOCSidebar() {
        guard let screenRect = readerScreenRect(), let readerWindow = view.window else { return }

        let sidebar = makeTOCSidebarView()
        let hosting = NSHostingView(rootView: sidebar)
        hosting.sizingOptions = []   // Invariant 9 — matches AnnotationSidebarView's own hosting.
        tocHostingView = hosting

        let panelWidth: CGFloat = 280
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .resizable]
        let frame = clampedPanelFrame(
            preferredX: screenRect.minX - panelWidth,
            preferredY: screenRect.minY,
            width: panelWidth,
            contentHeight: screenRect.height,
            styleMask: styleMask
        )
        let contentRect = NSPanel.contentRect(forFrameRect: frame, styleMask: styleMask)

        let panel = NSPanel(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        panel.title = "Contents"
        panel.isFloatingPanel = true
        panel.contentView = hosting
        readerWindow.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        tocPanel = panel

        removeTOCWindowObservers()
        let nc = NotificationCenter.default
        let move = nc.addObserver(forName: NSWindow.didMoveNotification, object: readerWindow, queue: .main) { [weak self, weak panel] _ in
            self?.syncTOCPanel(panel)
        }
        let resize = nc.addObserver(forName: NSWindow.didResizeNotification, object: readerWindow, queue: .main) { [weak self, weak panel] _ in
            self?.syncTOCPanel(panel)
        }
        let close = nc.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
            self?.removeTOCWindowObservers()
            self?.tocPanel = nil
            self?.tocHostingView = nil
        }
        tocPanelObservers = [move, resize, close]
    }

    func syncTOCPanel(_ panel: NSPanel? = nil) {
        let target = panel ?? tocPanel
        guard let target, target.isVisible, let screenRect = readerScreenRect() else { return }
        let newFrame = clampedPanelFrame(
            preferredX: screenRect.minX - target.frame.width,
            preferredY: screenRect.minY,
            width: target.frame.width,
            contentHeight: screenRect.height,
            styleMask: target.styleMask
        )
        target.setFrame(newFrame, display: true)
    }

    private func removeTOCWindowObservers() {
        tocPanelObservers.forEach { NotificationCenter.default.removeObserver($0) }
        tocPanelObservers = []
    }

    private func makeTOCSidebarView() -> TOCSidebarView {
        TOCSidebarView(
            entries: globalTOC,
            currentSpineIndex: currentSpineIndex,
            onJump: { [weak self] entry in self?.jumpToTOCEntry(entry) }
        )
    }

    private func refreshTOCSidebarIfVisible() {
        guard let panel = tocPanel, panel.isVisible, let hosting = tocHostingView else { return }
        hosting.rootView = makeTOCSidebarView()
    }

    /// Flattens every work's own `EPUBParser.toc` (spine-local) into one
    /// series-wide list of `TOCPanelEntry` (spine-global), via `spineMap` —
    /// the same GlobalSpineRef mapping used for navigation and BookState/
    /// annotation resolution (Task 2a/2c). `workTitle` is set to that work's
    /// display title only on entries belonging to a `.series` target, so
    /// TOCSidebarView's section-header grouping activates automatically;
    /// for `.singleBook` every entry's `workTitle` is nil and the sidebar
    /// renders a flat list, identical to a standalone read.
    var globalTOC: [TOCPanelEntry] {
        guard !workParsers.isEmpty else { return [] }
        var seriesWorks: [CalibreBook]?
        if case .series(let series) = target { seriesWorks = series.works }

        var result: [TOCPanelEntry] = []
        for (workIndex, parser) in workParsers.enumerated() {
            let workTitle = seriesWorks.flatMap { works in
                works.indices.contains(workIndex) ? works[workIndex].displayTitle : nil
            }
            for entry in parser.toc {
                guard let globalIndex = spineMap.globalIndex(workIndex: workIndex, localIndex: entry.spineIndex) else { continue }
                result.append(TOCPanelEntry(
                    id: "\(workIndex)-\(entry.id)",
                    title: entry.title,
                    spineIndex: globalIndex,
                    depth: entry.depth,
                    workTitle: workTitle,
                    fragment: entry.fragment
                ))
            }
        }
        return result
    }

    /// Exposed for the email-mode split-view sidebar (EmailLibraryViewController),
    /// which builds its own TOCSidebarView outside of the floating-panel path above.
    var globalTOCEntries: [TOCPanelEntry] { globalTOC }
    var currentSpineIndexValue: Int { currentSpineIndex }

    /// `entry.spineIndex` is already global (see `globalTOC`), so this needs
    /// no further resolution — unlike `jumpToAnnotation`, which has to map a
    /// work-local `Annotation.spineIndex` back to a global index via
    /// `annotationCalibreID` first.
    func jumpToTOCEntry(_ entry: TOCPanelEntry) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.currentMode == .paginated {
                if entry.spineIndex != self.currentSpineIndex {
                    self.pendingLinkFragment = entry.fragment
                    self.loadSpineItem(index: entry.spineIndex, restorePosition: .start)
                } else if let fragment = entry.fragment {
                    self.paginationEngine?.scrollToAnchor(fragment)
                } else {
                    self.paginationEngine?.scrollToColumn(0)
                }
                return
            }

            // Scroll mode
            self.currentSpineIndex = entry.spineIndex
            if let fragment = entry.fragment {
                let fragmentLiteral = Self.jsStringLiteral(fragment)
                let js = """
                (function() {
                    var frag = \(fragmentLiteral);
                    var el = document.getElementById(frag) ||
                             document.getElementsByName(frag)[0] ||
                             document.querySelector('[data-spine-index=\"\(entry.spineIndex)\"]');
                    if (el) {
                        el.scrollIntoView({ behavior: 'smooth', block: 'start' });
                    }
                })();
                """
                self.webView.evaluateJavaScript(js, completionHandler: nil)
            } else {
                let js = """
                (function() {
                    var el = document.querySelector('[data-spine-index=\"\(entry.spineIndex)\"]');
                    if (el) {
                        el.scrollIntoView({ behavior: 'smooth', block: 'start' });
                    }
                })();
                """
                self.webView.evaluateJavaScript(js, completionHandler: nil)
            }
        }
    }

    // MARK: - Helpers

    private static func cgFloat(from value: Any?) -> CGFloat {
        if let numericValue = value as? CGFloat { return numericValue }
        if let numericValue = value as? Double { return CGFloat(numericValue) }
        if let numericValue = value as? Int { return CGFloat(numericValue) }
        if let numericValue = value as? NSNumber { return CGFloat(truncating: numericValue) }
        return 0
    }

    private static func double(from value: Any?) -> Double? {
        if let numericValue = value as? Double { return numericValue }
        if let numericValue = value as? Int { return Double(numericValue) }
        if let numericValue = value as? NSNumber { return numericValue.doubleValue }
        return nil
    }

    private static func nsColor(hex: String) -> NSColor? {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let intValue = Int(value, radix: 16) else { return nil }
        return NSColor(
            red: CGFloat((intValue >> 16) & 0xFF) / 255,
            green: CGFloat((intValue >>  8) & 0xFF) / 255,
            blue: CGFloat( intValue        & 0xFF) / 255,
            alpha: 1
        )
    }

    // MARK: - Error display

    @MainActor
    private func showError(_ message: String) {
        let escaped = xmlEscape(message)
        let html = """
        <html><body style="font-family:system-ui;color:#999;padding:40px;text-align:center">
        <p style="font-size:48px">📖</p><p>\(escaped)</p>
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    // MARK: - Context menu actions

    @objc func searchInBrowser() {
        webView.evaluateJavaScript("window.getSelection().toString()") { result, _ in
            guard let text = result as? String, !text.isEmpty else { return }
            guard var comps = URLComponents(string: "https://www.google.com/search") else { return }
            comps.queryItems = [URLQueryItem(name: "q", value: text)]
            if let url = comps.url { NSWorkspace.shared.open(url) }
        }
    }

    @objc func shareSelection() {
        webView.evaluateJavaScript("window.getSelection().toString()") { [weak self] result, _ in
            guard let self, let text = result as? String, !text.isEmpty else { return }
            let formatted = "\u{201C}\(text)\u{201D}\n\n\u{2014} \(self.book.displayTitle), by \(self.book.displayAuthors)"
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(formatted, forType: .string)
                self.showHUD("Copied to clipboard")
            }
        }
    }

    // MARK: - HUD

    private func showHUD(_ message: String) {
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.isBezeled = false; label.isEditable = false
        label.backgroundColor = .clear; label.alignment = .center
        label.sizeToFit()

        let padding: CGFloat = 14, vPad: CGFloat = 8
        let pillW = label.frame.width + padding * 2
        let pillH = label.frame.height + vPad * 2

        let container = NSView(frame: CGRect(
            x: (view.bounds.width - pillW) / 2,
            y: view.bounds.height * 0.12,
            width: pillW, height: pillH
        ))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        container.layer?.cornerRadius = pillH / 2

        label.frame = CGRect(x: padding, y: vPad, width: label.frame.width, height: label.frame.height)
        container.addSubview(label)
        container.alphaValue = 0
        view.addSubview(container)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            container.animator().alphaValue = 1
        } completionHandler: {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.3
                    container.animator().alphaValue = 0
                } completionHandler: { container.removeFromSuperview() }
            }
        }
    }

}

// MARK: - NotePopoverView

private struct NotePopoverView: View {
    let note: String

    var body: some View {
        ScrollView {
            Text(note)
                .font(.body)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .frame(width: 260)
        .frame(maxHeight: 160)
    }
}

// MARK: - String UUID helper

private extension String {
    func inserting(dashes: Bool) -> String {
        guard dashes, count == 32 else { return self }
        var uuid = self
        for dashOffset in [20, 16, 12, 8] { uuid.insert("-", at: uuid.index(uuid.startIndex, offsetBy: dashOffset)) }
        return uuid
    }
}

// MARK: - ReaderMenuWebView

private class ReaderMenuWebView: WKWebView {

    weak var viewController: ReaderViewController?

    // Arrow keys and spacebar are consumed by WKWebView for its own scrolling
    // before keyDown ever reaches the view controller. In scroll mode we want
    // Up/Down for vertical paging, so we intercept them here. In paginated
    // mode, page turns are handled by ReaderViewController's local
    // NSEvent keyDown monitor (installKeyDownMonitor) instead of here — that
    // monitor runs before WebKit's own default keyboard-scroll action fires,
    // which this override alone cannot prevent (see keyDownMonitor's doc
    // comment). Do not duplicate that handling here.
    override func keyDown(with event: NSEvent) {
        guard let vc = viewController else {
            super.keyDown(with: event)
            return
        }
        if vc.currentMode == .scroll {
            switch event.keyCode {
            case 126:
                scrollPageVertically(multiplier: -0.9)
                return
            case 125:
                scrollPageVertically(multiplier: 0.9)
                return
            case 123: // ← Left Arrow: previous page (matches toolbar arrow)
                vc.goToPreviousPage()
                return
            case 124: // → Right Arrow: next page (matches toolbar arrow)
                vc.goToNextPage()
                return
            default:
                super.keyDown(with: event)
                return
            }
        }
        super.keyDown(with: event)
    }

    private func scrollPageVertically(multiplier: CGFloat) {
        let distance = max(80, bounds.height * abs(multiplier))
        let direction = multiplier < 0 ? -distance : distance
        evaluateJavaScript("window.scrollBy({ top: \(Int(direction)), left: 0, behavior: 'auto' });", completionHandler: nil)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        let titlesToStrip: Set<String> = ["Copy Link with Highlight", "Share\u{2026}", "Share..."]
        for item in menu.items where titlesToStrip.contains(item.title) {
            menu.removeItem(item)
        }

        guard let vc = viewController else { super.willOpenMenu(menu, with: event); return }
        let menuPoint = convert(event.locationInWindow, from: nil)
        vc.setPendingMenuAnchorPoint(menuPoint)

        let prefs = ReaderPreferences.shared.contextMenu
        var idx = 0

        if prefs.showSearchInBrowser {
            let item = NSMenuItem(title: "Search in Browser",
                                  action: #selector(ReaderViewController.searchInBrowser),
                                  keyEquivalent: "")
            item.target = vc
            menu.insertItem(item, at: idx); idx += 1
        }

        if prefs.showAddAnnotation {
            let item = NSMenuItem(title: "Add Annotation\u{2026}",
                                  action: #selector(ReaderViewController.addAnnotationFromSelection),
                                  keyEquivalent: "")
            item.target = vc
            menu.insertItem(item, at: idx); idx += 1
        }

        let shareItem = NSMenuItem(title: "Share",
                                   action: #selector(ReaderViewController.shareSelection),
                                   keyEquivalent: "")
        shareItem.target = vc
        menu.insertItem(shareItem, at: idx); idx += 1

        if idx > 0 { menu.insertItem(.separator(), at: idx) }

        super.willOpenMenu(menu, with: event)
    }
}

// MARK: - SearchBarDelegate

extension ReaderViewController: SearchBarDelegate {

    func searchBar(_ bar: SearchBarViewController, didSearch term: String) {
        searchDebounceTimer?.invalidate()
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingSearchTerm = query
        guard !query.isEmpty else {
            bar.showResults([], chapterTitles: [:])
            if #available(macOS 13.0, *) {
                webView.find("", configuration: WKFindConfiguration()) { _ in }
            }
            findSearchText = ""
            findMatchTotal = 0
            findMatchCurrent = 0
            publishLocalFindState()
            return
        }

        searchDebounceTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self, weak bar] _ in
            guard let self, let bar else { return }
            self.performAsyncWorkSearch(for: query, bar: bar)
        }
    }

    private func performAsyncWorkSearch(for query: String, bar: SearchBarViewController) {
        let titleMap = Dictionary(uniqueKeysWithValues: globalTOC.map { ($0.spineIndex, $0.title) })
        let parsersSnapshot = workParsers
        let spineMapSnapshot = spineMap

        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak bar] in
            let results = Self.collectWorkSearchResults(
                for: query,
                limit: 250,
                parsers: parsersSnapshot,
                spineMap: spineMapSnapshot
            )

            DispatchQueue.main.async { [weak self, weak bar] in
                guard let self, let bar, self.pendingSearchTerm == query else { return }
                bar.showResults(results, chapterTitles: titleMap)
                self.findSearchText = query
                self.findMatchTotal = results.count
                self.findMatchCurrent = results.isEmpty ? 0 : 1
                self.publishLocalFindState()
                if !results.isEmpty {
                    self.performFindAndJump(query)
                }
            }
        }
    }

    private static func collectWorkSearchResults(
        for query: String,
        limit: Int,
        parsers: [EPUBParser],
        spineMap: SeriesSpineMap
    ) -> [BookSearchResult] {
        var results: [BookSearchResult] = []
        for (workIndex, parser) in parsers.enumerated() {
            for item in parser.spine {
                guard let globalIdx = spineMap.globalIndex(workIndex: workIndex, localIndex: item.index),
                      let text = try? parser.plainText(for: item) else { continue }
                let nsText = text as NSString
                var searchRange = NSRange(location: 0, length: nsText.length)
                while searchRange.length > 0 && results.count < limit {
                    let match = nsText.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange)
                    guard match.location != NSNotFound, match.length > 0 else { break }
                    let nextLocation = NSMaxRange(match)
                    searchRange = NSRange(location: nextLocation, length: nsText.length - nextLocation)

                    let before = max(0, match.location - 45)
                    let after = min(nsText.length, NSMaxRange(match) + 65)
                    var excerpt = nsText.substring(with: NSRange(location: before, length: after - before))
                        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if before > 0 { excerpt = "…" + excerpt }
                    if after < nsText.length { excerpt += "…" }
                    results.append(BookSearchResult(spineIndex: globalIdx, characterOffset: match.location, excerpt: excerpt))
                }
                if results.count >= limit { break }
            }
            if results.count >= limit { break }
        }
        return results
    }

    func searchBar(_ bar: SearchBarViewController, didSelect result: BookSearchResult) {
        let query = bar.searchFieldValue
        if result.spineIndex != currentSpineIndex {
            if currentMode == .paginated {
                pendingSearchTerm = query
                loadSpineItem(index: result.spineIndex, restorePosition: .start)
            } else {
                let js = "document.querySelector('[data-spine-index=\"\(result.spineIndex)\"]')?.scrollIntoView({block:'start'});"
                webView.evaluateJavaScript(js) { [weak self] _, _ in
                    self?.performFindAndJump(query)
                }
            }
        } else {
            performFindAndJump(query)
            snapFoundSelectionToColumn()
        }
    }

    func searchBarDidRequestNext(_ bar: SearchBarViewController) {
        if bar.resultCount > 0 {
            bar.stepResult(by: 1)
        } else {
            findNext()
        }
    }

    func searchBarDidRequestPrevious(_ bar: SearchBarViewController) {
        if bar.resultCount > 0 {
            bar.stepResult(by: -1)
        } else {
            findPrevious()
        }
    }

    func searchBarDidDismiss(_ bar: SearchBarViewController) {
        hideSearchBar()
    }
}
