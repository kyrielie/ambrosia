import AppKit
import Combine
import Observation
import SwiftUI

final class ReaderWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {

    private let target: ReadingTarget
    private let book: CalibreBook
    private let hostContext: ReaderHostContext
    private var preferences: ReaderPreferences { hostContext.preferences }
    private var themePaletteStore: ThemePaletteStore { hostContext.themePaletteStore }
    /// Recorded when the window loads; diffed on close to accumulate reading time.
    private var sessionStartDate: Date = Date()
    private var didApplyInitialWindowSize = false
    private var cancellables = Set<AnyCancellable>()
    /// True only while this controller itself is setting the window's frame
    /// (applyDefaultWindowSize), so windowDidResize can tell an AppKit-driven
    /// user resize apart from our own programmatic one and avoid feeding our
    /// own resize back into sessionWindowSize.
    private var isApplyingProgrammaticResize = false

    private static var openWindows: [String: ReaderWindowController] = [:]

    static var hasOpenWindows: Bool {
        !openWindows.isEmpty
    }

    @MainActor
    static func openBookIDs() -> Set<Int> {
        Set(openWindows.values.flatMap { $0.target.workIDs })
    }

    @MainActor
    static func closeAllWindows() {
        for wc in Array(openWindows.values) {
            wc.close()
        }
    }

    @MainActor
    static func flushAllOpenReaders() async {
        let windows = Array(openWindows.values)
        for wc in windows {
            await wc.readerViewController?.flushPositionAndWait()
            let elapsed = Date().timeIntervalSince(wc.sessionStartDate)
            wc.sessionStartDate = Date()
            if elapsed > 1, let metaDB = wc.hostContext.metaDB {
                let calibreID = wc.readerViewController?.activeCalibreID ?? wc.book.id
                try? await metaDB.readingHistoryStore.addReadingTime(calibreID: calibreID, seconds: elapsed)
            }
        }
    }
    /// The size the user last resized a reader window to, shared across all
    /// books for the lifetime of the app process. Deliberately in-memory only
    /// (not UserDefaults-backed): a fresh launch always starts from the
    /// half-screen-portrait default, per product requirement. Reset to nil
    /// by resetAllToDefaultSize(), wired to the View menu's "Reset Reader
    /// Window Size to Default" command.
    private static var sessionWindowSize: NSSize?

    private static let toolbarSymbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)

    private(set) weak var readerViewController: ReaderViewController?
    private var appearancePopover: NSPopover?

    private lazy var toolbarController: ReaderToolbarController = makeToolbarController()

    private var pageLabel: NSTextField? { toolbarController.pageLabel }
    private var prevButton: NSButton? { toolbarController.prevButton }
    private var nextButton: NSButton? { toolbarController.nextButton }
    private struct ToolbarButtonVisualKey: Equatable {
        let symbol: String
        let tint: NSColor?
        let toolTip: String
    }

    private var likeButton: NSButton? { toolbarController.likeButton }
    private var readLaterButton: NSButton? { toolbarController.readLaterButton }
    private var appearanceButton: NSButton? { toolbarController.appearanceButton }
    private var lastLikeVisualKey: ToolbarButtonVisualKey?
    private var lastReadLaterVisualKey: ToolbarButtonVisualKey?

    @MainActor
    static func open(
        book: CalibreBook,
        hostContext: ReaderHostContext = .detached,
        jumpToSnippet: FTSOccurrenceSnippet? = nil,
        jumpToPassage: SemanticPassageMatch? = nil,
        jumpToAnnotation: Annotation? = nil,
        jumpToOffset: Int? = nil,
        searchQuery: String? = nil
    ) {
        open(
            target: .singleBook(book),
            hostContext: hostContext,
            jumpToSnippet: jumpToSnippet,
            jumpToPassage: jumpToPassage,
            jumpToAnnotation: jumpToAnnotation,
            jumpToOffset: jumpToOffset,
            searchQuery: searchQuery
        )
    }

    @MainActor
    static func open(
        target: ReadingTarget,
        hostContext: ReaderHostContext = .detached,
        jumpToSnippet: FTSOccurrenceSnippet? = nil,
        jumpToPassage: SemanticPassageMatch? = nil,
        jumpToAnnotation: Annotation? = nil,
        jumpToOffset: Int? = nil,
        searchQuery: String? = nil
    ) {
        if let existing = openWindows[target.windowKey] {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            if let annotation = jumpToAnnotation {
                existing.readerViewController?.jumpToAnnotation(annotation)
            } else if let offset = jumpToOffset {
                existing.readerViewController?.jumpToOffset(offset)
            } else if let passage = jumpToPassage {
                existing.readerViewController?.jumpToPassage(passage)
            } else if let snippet = jumpToSnippet {
                existing.readerViewController?.jumpToSnippet(snippet, query: searchQuery)
            } else if let query = searchQuery, !query.isEmpty {
                existing.readerViewController?.showLocalFind()
                existing.readerViewController?.setLocalFindText(query)
            }
            return
        }
        let wc = ReaderWindowController(
            target: target,
            hostContext: hostContext,
            initialJumpSnippet: jumpToSnippet,
            initialJumpPassage: jumpToPassage,
            initialJumpAnnotation: jumpToAnnotation,
            initialJumpOffset: jumpToOffset,
            initialSearchQuery: searchQuery
        )
        openWindows[target.windowKey] = wc
        wc.showWindow(nil)
    }

    private init(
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

        // Create window with a placeholder size; actual size is set once the
        // window is actually shown (see the showWindow(_:) override below),
        // since window.screen is nil until then.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title   = target.displayTitle
        window.minSize = NSSize(width: 600, height: 500)
        window.isRestorable = false
        window.toolbarStyle = .unified
        super.init(window: window)
        window.delegate = self

        let vc = ReaderViewController(
            target: target,
            hostContext: hostContext,
            initialJumpSnippet: initialJumpSnippet,
            initialJumpPassage: initialJumpPassage,
            initialJumpAnnotation: initialJumpAnnotation,
            initialJumpOffset: initialJumpOffset,
            initialSearchQuery: initialSearchQuery
        )
        self.readerViewController = vc
        window.contentViewController = vc

        configureToolbar(window: window)

        vc.onReadingProgressChanged = { [weak self] in
            self?.updateNavigationToolbarState()
            self?.hostContext.updateReaderMenuState()
        }

        scheduleSessionObservation()
        updateToolbarState()
        applyToolbarStyle()

        preferences.preferenceChangeKind
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.applyToolbarStyle()
            }
            .store(in: &cancellables)

        for name in [Notification.Name.readerToolbarStyleDidChange, .surfacePaletteDidChange] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] note in
                    guard let self else { return }
                    if note.name == .surfacePaletteDidChange,
                       self.preferences.selectedTheme == .matchLibrary {
                        self.preferences.updateEffectiveColors()
                    }
                    self.applyToolbarStyle()
                }
                .store(in: &cancellables)
        }

        for name in [Notification.Name.appAccentDidChange, NSColor.systemColorsDidChangeNotification] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.updateToolbarState()
                }
                .store(in: &cancellables)
        }

        // Update lastOpenedDate in BookState
        let calibreID = book.id
        let capturedMetaDB = hostContext.metaDB
        Task {
            if let metaDB = capturedMetaDB {
                try? await metaDB.readingHistoryStore.markBookOpened(calibreID: calibreID)
                let states = await metaDB.readingHistoryStore.bookStates(for: [calibreID])
                let pct = states[calibreID]?.totalReadPercent ?? 0.0
                await MainActor.run {
                    NotificationCenter.default.post(
                        name: .bookStateDidChange,
                        object: nil,
                        userInfo: ["calibreID": calibreID, "totalReadPercent": pct]
                    )
                }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @MainActor
    private func applyToolbarStyle() {
        guard let window else { return }
        switch themePaletteStore.readerToolbarStyle {
        case .default:
            window.titlebarAppearsTransparent = false
            window.backgroundColor = .windowBackgroundColor
            window.appearance = preferences.resolvedLibraryNSAppearance
        case .blend:
            window.titlebarAppearsTransparent = true
            let bgColor = NSColor(cssHex: preferences.readerBackgroundColor) ?? .windowBackgroundColor
            window.backgroundColor = bgColor
            if let rgb = bgColor.usingColorSpace(.sRGB) {
                let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
                window.appearance = NSAppearance(named: luminance < 0.5 ? .darkAqua : .aqua)
            }
        case .tinted:
            window.appearance = preferences.resolvedLibraryNSAppearance
            let isDark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if let hex = themePaletteStore.resolvedSurfaceHexSet(isDark: isDark)?.toolbarBackground,
               let color = NSColor(cssHex: hex) {
                window.titlebarAppearsTransparent = true
                window.backgroundColor = color
            } else {
                window.titlebarAppearsTransparent = false
                window.backgroundColor = .windowBackgroundColor
            }
        }
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        sessionStartDate = Date()
    }

    // Sizing must happen here rather than in windowDidLoad(): this window is
    // constructed via super.init(window:) rather than loaded from a nib, so
    // AppKit considers it already "loaded" and never actually calls
    // windowDidLoad(). showWindow(_:) is the call site open() already uses to
    // display the window, and — critically — by the time super.showWindow(_:)
    // returns, the window has been ordered onto a real NSScreen, so
    // window.screen below is no longer nil. Previously the only call to
    // applyDefaultWindowSizeIfNeeded() ran in open(), before showWindow(nil),
    // when window.screen was always nil and sizing silently fell back to
    // NSScreen.main / NSScreen.screens[0] -- not reliably the screen the user
    // is actually working on (multi-monitor setups, docking/undocking, etc.).
    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        applyDefaultWindowSizeIfNeeded()
        updateToolbarState()
    }

    private func applyDefaultWindowSizeIfNeeded() {
        guard !didApplyInitialWindowSize else { return }
        didApplyInitialWindowSize = true
        applyDefaultWindowSize()
    }

    /// Sizes a new reader window. If the user has already resized a reader
    /// window earlier in this session, every subsequently-opened book reuses
    /// that same size (Self.sessionWindowSize); otherwise this falls back to
    /// the half-screen-portrait default. Either way the result is centered
    /// on the target screen.
    private func applyDefaultWindowSize() {
        guard let window else { return }
        guard let screen = window.screen ?? Self.screenUnderMouse() ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame

        let size: NSSize
        if let remembered = Self.sessionWindowSize {
            size = remembered
        } else {
            let width  = (visible.width * 0.50).rounded()
            let height = (visible.height * 0.90).rounded()
            size = NSSize(width: width, height: height)
        }

        let x = visible.minX + (visible.width - size.width) / 2
        let y = visible.minY + (visible.height - size.height) / 2

        isApplyingProgrammaticResize = true
        window.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: false)
        isApplyingProgrammaticResize = false
    }

    /// Wired to the View menu's "Reset Reader Window Size to Default"
    /// command via resetAllToDefaultSize(). Re-applies the half-screen-
    /// portrait formula to this specific window right now.
    @MainActor
    fileprivate func resetToDefaultSize() {
        applyDefaultWindowSize()
    }

    /// Clears the session-remembered size and immediately re-sizes every
    /// currently-open reader window back to the half-screen-portrait
    /// default. Called from the View menu.
    @MainActor
    static func resetAllToDefaultSize() {
        sessionWindowSize = nil
        for wc in openWindows.values {
            wc.resetToDefaultSize()
        }
    }

    /// Best-effort fallback for the rare case window.screen is still nil after
    /// showWindow(_:) returns (e.g. a screen was disconnected mid-launch).
    private static func screenUnderMouse() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
    }

    @MainActor
    func windowDidResize(_ notification: Notification) {
        guard didApplyInitialWindowSize, !isApplyingProgrammaticResize, let window else { return }
        Self.sessionWindowSize = window.frame.size
    }

    @MainActor
    func windowWillClose(_ notification: Notification) {
        Self.openWindows.removeValue(forKey: target.windowKey)
        appearancePopover?.performClose(nil)
        appearancePopover = nil
        let updateMenu = hostContext.updateReaderMenuState
        Task { @MainActor in
            updateMenu()
        }

        let currentPct = readerViewController?.bookState?.totalReadPercent ?? 0.0
        let activeID = readerViewController?.activeCalibreID ?? book.id
        readerViewController?.teardownWebView()
        readerViewController?.sessionState.currentHTML = ""
        NotificationCenter.default.post(
            name: .bookStateDidChange,
            object: nil,
            userInfo: ["calibreID": activeID, "totalReadPercent": currentPct]
        )

        // Accumulate reading session time into BookState.totalReadingTimeSeconds
        let elapsed   = Date().timeIntervalSince(sessionStartDate)
        let capturedMetaDB = hostContext.metaDB
        Task {
            if let metaDB = capturedMetaDB {
                try? await metaDB.readingHistoryStore.addReadingTime(calibreID: activeID, seconds: elapsed)
            }
        }
    }

    // MARK: - Toolbar Setup

    private func makeToolbarController() -> ReaderToolbarController {
        let actions = ReaderToolbarController.Actions(
            tocClicked: { [weak self] sender in self?.tocClicked(sender) },
            searchClicked: { [weak self] sender in self?.searchClicked(sender) },
            annotationsClicked: { [weak self] sender in self?.annotationsClicked(sender) },
            prevPageClicked: { [weak self] in self?.prevPageClicked() },
            nextPageClicked: { [weak self] in self?.nextPageClicked() },
            likeClicked: { [weak self] in self?.likeClicked() },
            readLaterClicked: { [weak self] in self?.readLaterClicked() },
            appearanceClicked: { [weak self] sender in self?.appearanceClicked(sender) },
            infoClicked: { [weak self] in self?.infoClicked() }
        )
        return ReaderToolbarController(preferences: preferences, actions: actions)
    }

    private func configureToolbar(window: NSWindow) {
        let toolbar = NSToolbar(identifier: ReaderToolbarController.toolbarIdentifier)
        toolbar.delegate = toolbarController
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
    }

    static func tooltip(_ title: String, action: RebindableAction) -> String {
        ReaderToolbarController.tooltip(title, action: action)
    }

    // MARK: - Actions

    @objc private func tocClicked(_ sender: Any?) {
        readerViewController?.toggleTOCSidebar()
    }

    @objc private func searchClicked(_ sender: Any?) {
        readerViewController?.toggleSearchBar()
    }

    @objc private func annotationsClicked(_ sender: Any?) {
        readerViewController?.toggleAnnotationSidebar()
    }

    @objc private func prevPageClicked() {
        readerViewController?.goToPreviousPage()
    }

    @objc private func nextPageClicked() {
        readerViewController?.goToNextPage()
    }

    @objc private func likeClicked() {
        if case .series(let series) = target,
           let session = hostContext.session {
            CollectionAssignment.toggleLiked(series: series, session: session) {
                await session.refreshCollectionSnapshots()
            }
            hostContext.updateReaderMenuState()
        } else {
            readerViewController?.toggleLikeCurrentWork(nil)
        }
        updateToolbarState()
    }

    @objc private func readLaterClicked() {
        if case .series(let series) = target,
           let session = hostContext.session {
            CollectionAssignment.toggleReadLater(series: series, session: session) {
                await session.refreshCollectionSnapshots()
            }
            hostContext.updateReaderMenuState()
        } else {
            readerViewController?.toggleReadLaterCurrentWork(nil)
        }
        updateToolbarState()
    }

    @objc func infoClicked() {
        showBookInfoSheet()
    }

    @objc func showBookInfoAction(_ sender: Any?) {
        showBookInfoSheet()
    }

    func showBookInfoSheet() {
        guard let window = self.window else { return }
        let currentBook = readerViewController?.activeBook ?? book
        BookInfoPresenter.present(
            book: currentBook,
            ao3Record: readerViewController?.activeAO3Metadata,
            session: hostContext.session,
            in: window
        )
    }

    @objc private func appearanceClicked(_ sender: Any?) {
        guard let button = sender as? NSView else { return }
        if let popover = appearancePopover, popover.isShown {
            popover.performClose(nil)
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.appearance = preferences.resolvedReaderNSAppearance ?? window?.appearance
        let popoverView = ReaderAppearancePopoverView(
            readerVC: readerViewController,
            onClose: { [weak popover] in popover?.performClose(nil) }
        )
        .preferredColorScheme(preferences.resolvedReaderColorScheme)
        .appAccentTint()
        popover.contentViewController = NSHostingController(rootView: popoverView)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        self.appearancePopover = popover
    }

    // MARK: - NSMenuItemValidation

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let readerVC = readerViewController else { return false }
        if menuItem.action == #selector(ReaderViewController.goToPreviousPageAction(_:)) {
            return readerVC.canGoPrevious
        }
        if menuItem.action == #selector(ReaderViewController.goToNextPageAction(_:)) {
            return readerVC.canGoNext
        }
        if menuItem.action == #selector(ReaderViewController.previousChapterAction(_:)) {
            return readerVC.canGoPreviousChapter
        }
        if menuItem.action == #selector(ReaderViewController.nextChapterAction(_:)) {
            return readerVC.canGoNextChapter
        }
        return true
    }

    @MainActor
    func updateNavigationToolbarState() {
        guard let readerVC = readerViewController else { return }

        let progress = readerVC.pageProgress
        if pageLabel?.stringValue != progress.displayText {
            pageLabel?.stringValue = progress.displayText
        }
        prevButton?.isEnabled = readerVC.canGoPrevious
        nextButton?.isEnabled = readerVC.canGoNext

        if case .series(let series) = target {
            let calibreID = readerVC.activeCalibreID
            let nextSubtitle = series.works.first(where: { $0.id == calibreID })?.displayTitle ?? series.seriesName
            if window?.subtitle != nextSubtitle {
                window?.subtitle = nextSubtitle
            }
        }
    }

    @MainActor
    func updateToolbarState() {
        updateNavigationToolbarState()
        guard let readerVC = readerViewController else { return }

        guard let session = hostContext.session else { return }
        let calibreID = readerVC.activeCalibreID
        let likedColor = themePaletteStore.nsLikedColor
        let readLaterColor = themePaletteStore.nsReadLaterColor

        if case .series(let series) = target {
            window?.subtitle = series.works.first(where: { $0.id == calibreID })?.displayTitle ?? series.seriesName

            let likeState = session.seriesLikeState(for: series, collectionID: SystemCollectionID.liked)
            if let likeButton {
                let symbol = likeState == .none ? "heart" : "heart.fill"
                let tint: NSColor? = likeState == .full
                    ? likedColor
                    : (likeState == .partial ? likedColor.withAlphaComponent(0.55) : nil)
                let tip = likeState == .full ? "Unlike Series" : "Like Series"
                applyToolbarButtonVisuals(
                    likeButton,
                    key: ToolbarButtonVisualKey(symbol: symbol, tint: tint, toolTip: tip),
                    accessibilityDescription: "Like Series",
                    cache: &lastLikeVisualKey
                )
            }

            let readLaterState = session.seriesLikeState(for: series, collectionID: SystemCollectionID.readLater)
            if let readLaterButton {
                let symbol = readLaterState == .none ? "bookmark" : "bookmark.fill"
                let tint: NSColor? = readLaterState == .full
                    ? readLaterColor
                    : (readLaterState == .partial ? readLaterColor.withAlphaComponent(0.55) : nil)
                let tip = readLaterState == .full ? "Remove Series from Read Later" : "Add Series to Read Later"
                applyToolbarButtonVisuals(
                    readLaterButton,
                    key: ToolbarButtonVisualKey(symbol: symbol, tint: tint, toolTip: tip),
                    accessibilityDescription: "Read Later Series",
                    cache: &lastReadLaterVisualKey
                )
            }
        } else {
            window?.subtitle = ""

            let isLiked = session.effectiveLikedIDs.contains(calibreID)
            if let likeButton {
                applyToolbarButtonVisuals(
                    likeButton,
                    key: ToolbarButtonVisualKey(
                        symbol: isLiked ? "heart.fill" : "heart",
                        tint: isLiked ? likedColor : nil,
                        toolTip: isLiked ? "Liked (Click to unlike)" : "Like this work"
                    ),
                    accessibilityDescription: "Like",
                    cache: &lastLikeVisualKey
                )
            }

            let isReadLater = session.effectiveReadLaterIDs.contains(calibreID)
            if let readLaterButton {
                applyToolbarButtonVisuals(
                    readLaterButton,
                    key: ToolbarButtonVisualKey(
                        symbol: isReadLater ? "bookmark.fill" : "bookmark",
                        tint: isReadLater ? readLaterColor : nil,
                        toolTip: isReadLater ? "In Read Later (Click to remove)" : "Add to Read Later"
                    ),
                    accessibilityDescription: "Read Later",
                    cache: &lastReadLaterVisualKey
                )
            }
        }
    }

    private func applyToolbarButtonVisuals(
        _ button: NSButton,
        key: ToolbarButtonVisualKey,
        accessibilityDescription: String,
        cache: inout ToolbarButtonVisualKey?
    ) {
        guard cache != key else { return }
        cache = key
        button.image = NSImage(systemSymbolName: key.symbol, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(Self.toolbarSymbolConfig)
        button.contentTintColor = key.tint
        button.toolTip = key.toolTip
    }

    private func scheduleSessionObservation() {
        guard let session = hostContext.session else { return }
        withObservationTracking {
            _ = session.effectiveLikedIDs
            _ = session.effectiveReadLaterIDs
            _ = session.likedSeriesFlags
            _ = session.readLaterSeriesFlags
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateToolbarState()
                self?.scheduleSessionObservation()
            }
        }
    }
}
