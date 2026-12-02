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
    var isReaderContentReady = false

    // MARK: - Private: reader state

    var webView: ReaderMenuWebView!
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

    var currentMode: ReadingMode = .scroll
    var currentColumn: Int = 0
    var totalColumns: Int = 1
    var currentHTML: String = ""

    var currentSpineIndex: Int = 0 {
        didSet {
            refreshTOCSidebarIfVisible()
        }
    }
    var pendingAnnotationJump: Annotation?
    /// Set when an in-book link (TOC chapter, footnote) targets a fragment in
    /// a spine item other than the one currently loaded. Consumed once from
    /// PaginationEngine.spineDidLoad after the target spine finishes loading.
    var pendingLinkFragment: String?
    var paginationEngine: PaginationEngine?

    /// Set once the view has completed its first AppKit layout pass. Gates
    /// loadSpineItem so paginated geometry is never computed against a
    /// transient .zero/partial bounds (see Known Issue #3).
    var isLayoutReady = false
    /// A spine load requested before the first layout pass completed.
    /// Replayed once isLayoutReady flips true.
    var pendingSpineLoad: (index: Int, restorePosition: RestorePosition)?

    /// Set by loadSpineItem before loadHTMLString is called, and consumed once
    /// in webView(_:didFinish:) to tell the pagination engine what to restore to.
    var pendingRestorePosition: RestorePosition = .start

    /// Accumulated horizontal scroll-wheel/trackpad delta for the current
    /// gesture. Reset on .began, summed on .changed, consumed on .ended.
    var swipeAccumulatedDeltaX: CGFloat = 0

    // Resize debounce
    let resizeDebounce = DebounceTimer(delay: 0.3)
    lazy var annotationPersistence = AnnotationPersistence(metaDB: AppDelegate.shared?.session.metaDB)

    /// Local NSEvent monitor that intercepts trackpad/mouse scrollWheel events
    /// before AppKit dispatches them into the WKWebView's own responder chain.
    /// Needed because the NSView-level `scrollWheel(with:)` override on
    /// ReaderMenuWebView never actually runs for trackpad input — WKWebView's
    /// internal scrolling consumes the gesture itself before any subclass
    /// override sees it, which is why `html { overflow-x: scroll }` was still
    /// freely scrollable by hand in paginated mode despite that override.
    var scrollWheelMonitor: Any?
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
    var keyDownMonitor: Any?

    // Annotation sidebar
    var sidebarPanel: NSPanel?
    var sidebarHostingView: NSHostingView<AnnotationSidebarView>?
    var sidebarPanelObservers: [NSObjectProtocol] = []

    // Table of contents sidebar
    var tocPanel: NSPanel?
    var tocHostingView: NSHostingView<TOCSidebarView>?
    var tocPanelObservers: [NSObjectProtocol] = []

    // Pending annotation captured at mouseup
    var pendingAnnotation: Annotation?
    var pendingCursorX: CGFloat = 0
    var pendingCursorY: CGFloat = 0
    var pendingMenuAnchorPoint: CGPoint?

    // Active popovers
    var annotationPopover: NSPopover?

    // Search bar
    var searchBarVC: SearchBarViewController?
    var searchDebounceTimer: Timer?
    var pendingSearchTerm: String?

    // Preferences subscription
    var prefsCancellables: Set<AnyCancellable> = []
    var appearanceObservation: NSKeyValueObservation?
    let preferencesReloadDebounce = DebounceTimer(delay: 0.15)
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
    var loadTask: Task<Void, Never>?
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
    var annotations: [Annotation] = []
    /// The calibreID that owns each in-memory annotation. Populated by
    /// restoreAnnotations() and kept in sync on insert/delete. Annotation
    /// itself carries no calibreID (it's a Codable struct shared with the
    /// JS bridge and sidebar), so this is tracked alongside it rather than
    /// added as a field threaded through every call site. See Task 2c step 8.
    var annotationCalibreID: [UUID: Int] = [:]
    var onReadingProgressChanged: (() -> Void)?
    var onAnnotationsChanged: (([Annotation]) -> Void)?
    var onLocalFindStateChanged: ((LocalReaderFindState) -> Void)?
    var onOpenSearchSidebar: (() -> Void)?
    var pendingFTSJump: (snippet: FTSOccurrenceSnippet, query: String?)?
    var pendingPassageJump: SemanticPassageMatch?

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
    func installScrollWheelMonitor() {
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

    func removeScrollWheelMonitor() {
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
    func installKeyDownMonitor() {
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

    func removeKeyDownMonitor() {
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
        hideSearchBar()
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
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    static func jsStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let json = String(data: data, encoding: .utf8)
        else { return "\"\"" }
        // json is a single-element JSON array like ["the string"] — slicing
        // off the brackets gives a properly quoted/escaped JS string literal
        // without hand-rolled escaping.
        return String(json.dropFirst().dropLast())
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

    static func nsColor(hex: String) -> NSColor? {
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
    func showError(_ message: String) {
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

    func showHUD(_ message: String) {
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

// MARK: - String UUID helper

extension String {
    func inserting(dashes: Bool) -> String {
        guard dashes, count == 32 else { return self }
        var uuid = self
        for dashOffset in [20, 16, 12, 8] { uuid.insert("-", at: uuid.index(uuid.startIndex, offsetBy: dashOffset)) }
        return uuid
    }
}

// MARK: - ReaderMenuWebView

class ReaderMenuWebView: WKWebView {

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

    func scrollPageVertically(multiplier: CGFloat) {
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
