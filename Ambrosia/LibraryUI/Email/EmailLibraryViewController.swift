import AppKit
import Combine
import SwiftUI

// MARK: - EmailLibraryViewController
//
// Refactored in Phase 2 (Presentation Model & View Controller Unification).
// Three-pane email-style reading interface backed by `LibraryDisplayController`.
// All query planning, pagination offset tracking, series grouping, and
// metadata hydration are managed centrally by `displayController`.

final class EmailLibraryViewController: NSViewController {

    // MARK: - Dependencies

    let session: LibrarySession
    let toolbarState: LibraryToolbarState
    let displayController: LibraryDisplayController

    // MARK: - Child VCs

    private var splitVC: AmbrosiaEmailSplitViewController!
    private var sidebarVC: EmailSidebarViewController!
    private var readerSidebarHostingVC: NSHostingController<EmailReaderSidebarView>!
    private var librarySidebarItem: NSSplitViewItem!
    private var readerPaneItem: NSSplitViewItem!
    private var annotationsSidebarItem: NSSplitViewItem!

    // MARK: - Popovers & Sheets

    private var toolbarActionHost: NSHostingView<EmailToolbarActionCarrier>?
    private var collectionPickerPopover: NSPopover?
    private var preferenceCancellables: Set<AnyCancellable> = []

    // MARK: - Sidebar & Split State

    private var isSidebarHidden = false
    private var lastSidebarThickness: CGFloat = 280

    // MARK: - Toolbar Toggle Baselines

    private var lastSidebarToggle: Bool = false
    private var lastReaderSidebarToggle: Bool = false
    private var lastShowReaderSidebarToggle: Bool = false

    // MARK: - Reader State

    private(set) var selectedTarget: ReadingTarget?
    private var readerPaneDebounceTask: Task<Void, Never>?
    private var markBookOpenedTask: Task<Void, Never>?
    var selectedBook: CalibreBook? { selectedTarget?.primaryBook }
    private(set) weak var currentReaderVC: ReaderViewController? {
        didSet {
            AppDelegate.shared?.updateReaderMenuState()
        }
    }
    private var readerLocalFindState = LocalReaderFindState()
    private var lastAppliedFullTextPhrase = ""
    private weak var lastAppliedFullTextReader: ReaderViewController?
    private var pendingFullTextPhrase = ""
    private var readerAnnotations: [Annotation] = []
    private var readerSidebarMode: EmailReaderSidebarMode = .annotations

    // MARK: - Computed Properties

    var currentBooks: [CalibreBook] {
        displayController.books
    }

    var activeCollectionID: String? {
        let collectionRules = toolbarState.filterExpression.groups.flatMap(\.rules)
            .filter { $0.field == .collection && $0.op == .equals }
        guard collectionRules.count == 1 else { return nil }
        return collectionRules[0].value
    }

    // MARK: - Initializers

    init(
        session: LibrarySession,
        toolbarState: LibraryToolbarState,
        displayController: LibraryDisplayController
    ) {
        self.session = session
        self.toolbarState = toolbarState
        self.displayController = displayController
        super.init(nibName: nil, bundle: nil)
    }

    convenience init(session: LibrarySession, toolbarState: LibraryToolbarState) {
        self.init(
            session: session,
            toolbarState: toolbarState,
            displayController: LibraryDisplayController(session: session, toolbarState: toolbarState)
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        toolbarState.isEmailReaderSidebarVisible = false
    }

    // MARK: - Lifecycle

    override func loadView() {
        view = NSView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        toolbarState.isEmailReaderSidebarVisible = false
        buildSplitView()
        startObservingPreferences()
        startObservingToolbarToggles()
        startObservingDisplayController()
        syncSidebarFromDisplayController()
        addToolbarActionHost()

        NotificationCenter.default.publisher(for: .librarySnapshotsDidBecomeReady)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.setSelectedTarget(nil)
            }
            .store(in: &preferenceCancellables)
    }

    // MARK: - Split-View Setup

    private func buildSplitView() {
        sidebarVC = EmailSidebarViewController()
        sidebarVC.toolbarState = toolbarState
        sidebarVC.onSelect = { [weak self] target in self?.setSelectedTarget(target) }
        sidebarVC.onOpen = { target in
            AppDelegate.shared?.openReaderWindow(target: target)
        }
        sidebarVC.onLoadMore = { [weak self] in
            self?.displayController.loadNextBatchIfAvailable()
        }
        sidebarVC.onRetryTapped = { [weak self] in
            self?.displayController.reloadCurrentPage()
        }
        sidebarVC.onEditFilter = { [weak self] in
            self?.toolbarState.showFilterDrawer = true
        }
        sidebarVC.onClearFilter = { [weak self] in
            guard let self else { return }
            self.toolbarState.filterExpression = FilterExpression()
            self.toolbarState.activeFilterResult = nil
            self.toolbarState.cancelLibraryFilterApplication()
            self.displayController.scheduleLoadPage()
        }
        sidebarVC.onContextMenuOpen = { books in
            for book in books {
                AppDelegate.shared?.openReaderWindow(book: book)
            }
        }
        sidebarVC.onContextMenuSetLiked = { [weak self] books, liked in
            guard let self, !books.isEmpty else { return }
            CollectionAssignment.toggleLiked(
                calibreIDs: books.map(\.id),
                session: self.session,
                desiredState: liked
            ) {
                await self.displayController.refreshVisibilitySnapshots(resetPage: false)
            }
        }
        sidebarVC.onToggleLiked = { [weak self] books in
            guard let self, !books.isEmpty else { return }
            CollectionAssignment.toggleLiked(calibreIDs: books.map(\.id), session: self.session) {
                await self.displayController.refreshVisibilitySnapshots(resetPage: false)
            }
        }
        sidebarVC.onToggleReadLater = { [weak self] books in
            self?.toggleReadLater(for: books)
        }
        sidebarVC.onToggleSeriesLiked = { [weak self] series in
            guard let self else { return }
            CollectionAssignment.toggleLiked(series: series, session: self.session) {
                await self.displayController.refreshVisibilitySnapshots(resetPage: false)
            }
        }
        sidebarVC.onToggleSeriesReadLater = { [weak self] series in
            guard let self else { return }
            CollectionAssignment.toggleReadLater(series: series, session: self.session) {
                await self.displayController.refreshVisibilitySnapshots(resetPage: false)
            }
        }
        sidebarVC.onContextMenuReadLater = { [weak self] books in
            guard let self, !books.isEmpty else { return }
            CollectionAssignment.toggleReadLater(
                calibreIDs: books.map(\.id),
                session: self.session,
                desiredState: true
            ) {
                await self.displayController.refreshVisibilitySnapshots(resetPage: false)
            }
        }
        sidebarVC.onContextMenuSkip = { [weak self] books in
            guard let self else { return }
            Task {
                try? await self.session.collectionStore?.skip(calibreIDs: books.map(\.id))
                await self.displayController.refreshVisibilitySnapshots(resetPage: false)
            }
        }
        sidebarVC.onContextMenuMarkRead = { [weak self] books in
            self?.markRead(books)
        }
        sidebarVC.onContextMenuResetProgress = { [weak self] books in
            self?.resetProgress(books)
        }
        sidebarVC.onContextMenuCollectionPicker = { [weak self] books, anchorView, anchorRect in
            guard let self else { return }
            self.showCollectionPicker(for: books.map(\.id), relativeTo: anchorRect, of: anchorView)
        }
        sidebarVC.onContextMenuRemoveFromCollection = { [weak self] books, collectionID in
            self?.removeFromCollection(named: collectionID, calibreIDs: books.map(\.id))
        }

        splitVC = AmbrosiaEmailSplitViewController()
        splitVC.splitView.isVertical = true
        splitVC.splitView.autosaveName = "AmbrosiaEmailSplitView"
        splitVC.onDividerResize = { [weak self] in
            self?.rememberSidebarThicknessIfVisible()
        }
        applyLibraryAppearance()

        librarySidebarItem = NSSplitViewItem(viewController: sidebarVC)
        librarySidebarItem.minimumThickness = 200
        librarySidebarItem.maximumThickness = 380
        librarySidebarItem.preferredThicknessFraction = 0.26
        librarySidebarItem.canCollapse = true

        readerPaneItem = NSSplitViewItem(viewController: makePlaceholderVC())
        readerPaneItem.minimumThickness = 420
        readerPaneItem.canCollapse = false

        annotationsSidebarItem = NSSplitViewItem(viewController: makeReaderSidebarVC())
        annotationsSidebarItem.minimumThickness = 240
        annotationsSidebarItem.maximumThickness = 360
        annotationsSidebarItem.preferredThicknessFraction = 0.24
        annotationsSidebarItem.canCollapse = true
        annotationsSidebarItem.isCollapsed = true

        splitVC.addSplitViewItem(librarySidebarItem)
        splitVC.addSplitViewItem(annotationsSidebarItem)
        splitVC.addSplitViewItem(readerPaneItem)

        addChild(splitVC)
        splitVC.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(splitVC.view)
        NSLayoutConstraint.activate([
            splitVC.view.topAnchor.constraint(equalTo: view.topAnchor),
            splitVC.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            splitVC.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            splitVC.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        DispatchQueue.main.async { [weak self] in
            self?.rememberSidebarThickness()
        }
    }

    // MARK: - Display Controller Observation

    private func startObservingDisplayController() {
        observeDisplayController()
    }

    private var needsSidebarSyncWhenVisible = false

    override func viewWillAppear() {
        super.viewWillAppear()
        if needsSidebarSyncWhenVisible {
            needsSidebarSyncWhenVisible = false
            syncSidebarFromDisplayController()
        }
    }

    private func observeDisplayController() {
        withObservationTracking {
            _ = self.displayController.items
            _ = self.displayController.bookStates
            _ = self.displayController.ao3Metadata
            _ = self.displayController.rebuildDegraded
            _ = self.session.effectiveLikedIDs
            _ = self.session.effectiveReadLaterIDs
            _ = self.session.likedSeriesFlags
            _ = self.session.readLaterSeriesFlags
            _ = self.session.collectionMembershipByName
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.view.isHidden || self.view.window == nil {
                    self.needsSidebarSyncWhenVisible = true
                } else {
                    self.syncSidebarFromDisplayController()
                }
                self.observeDisplayController()
            }
        }
    }

    private func syncSidebarFromDisplayController() {
        guard let sidebar = sidebarVC else { return }
        needsSidebarSyncWhenVisible = false
        sidebar.applySnapshot(EmailSidebarViewController.Snapshot(
            items: displayController.items,
            bookStates: displayController.bookStates,
            ao3Metadata: displayController.ao3Metadata,
            searchMatchBadges: displayController.searchMatchBadges,
            likedIDs: session.effectiveLikedIDs,
            readLaterIDs: session.effectiveReadLaterIDs,
            likedSeriesFlags: session.likedSeriesFlags,
            readLaterSeriesFlags: session.readLaterSeriesFlags,
            collectionMembership: session.collectionMembershipByName,
            rebuildDegraded: displayController.rebuildDegraded,
            activeCollectionID: activeCollectionID
        ))
    }

    // MARK: - Toolbar Toggles Observation

    private func startObservingToolbarToggles() {
        scheduleToolbarToggleObservation()
    }

    private func scheduleToolbarToggleObservation() {
        withObservationTracking {
            _ = self.toolbarState.toggleEmailSidebar
            _ = self.toolbarState.toggleEmailReaderSidebar
            _ = self.toolbarState.showEmailReaderSidebar
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handleToolbarToggles()
                self.scheduleToolbarToggleObservation()
            }
        }
    }

    private func handleToolbarToggles() {
        if toolbarState.toggleEmailSidebar != lastSidebarToggle {
            lastSidebarToggle = toolbarState.toggleEmailSidebar
            performSidebarToggle()
        }
        if toolbarState.toggleEmailReaderSidebar != lastReaderSidebarToggle {
            lastReaderSidebarToggle = toolbarState.toggleEmailReaderSidebar
            performReaderSidebarToggle()
        }
        if toolbarState.showEmailReaderSidebar != lastShowReaderSidebarToggle {
            lastShowReaderSidebarToggle = toolbarState.showEmailReaderSidebar
            switch toolbarState.emailReaderSidebarMode {
            case .annotations:
                showEmailAnnotationSidebar(nil)
            case .tableOfContents:
                showTOCInEmailSidebar(nil)
            case .info:
                showEmailInfoSidebar(nil)
            }
        }
    }

    // MARK: - Preferences Observation

    private func startObservingPreferences() {
        observeAppearancePreference()
        startObservingEmailPillsPreference()
        preferenceCancellables.removeAll()
        let themeNotifications: [Notification.Name] = [
            .surfacePaletteDidChange,
            .badgePaletteDidChange,
            .appAccentDidChange
        ]
        for name in themeNotifications {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.sidebarVC?.reloadAppearance()
                }
                .store(in: &preferenceCancellables)
        }
    }

    private func observeAppearancePreference() {
        withObservationTracking {
            _ = ReaderPreferences.shared.libraryAppearanceMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.applyLibraryAppearance()
                self?.observeAppearancePreference()
            }
        }
    }

    private func startObservingEmailPillsPreference() {
        withObservationTracking {
            _ = ReaderPreferences.shared.emailPillsShowCollections
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.sidebarVC?.reloadAppearance()
                self?.startObservingEmailPillsPreference()
            }
        }
    }

    private func applyLibraryAppearance() {
        let appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
        view.appearance = appearance
        splitVC?.view.appearance = appearance
        sidebarVC?.view.appearance = appearance
        readerSidebarHostingVC?.view.appearance = appearance
        currentReaderVC?.view.appearance = appearance
        toolbarActionHost?.appearance = appearance
        sidebarVC?.reloadAppearance()
    }

    // MARK: - Toolbar Actions & Collection Picker

    private func addToolbarActionHost() {
        let carrier = EmailToolbarActionCarrier(
            toolbarState: toolbarState,
            session: session,
            displayController: displayController
        )
        let host = NSHostingView(rootView: carrier)
        host.sizingOptions = []
        host.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
        host.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host)
        NSLayoutConstraint.activate([
            host.widthAnchor.constraint(equalToConstant: 0),
            host.heightAnchor.constraint(equalToConstant: 0),
            host.topAnchor.constraint(equalTo: view.topAnchor),
            host.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        ])
        toolbarActionHost = host
    }

    private func showCollectionPicker(for calibreIDs: [Int], relativeTo rect: NSRect, of anchorView: NSView) {
        collectionPickerPopover?.close()
        let popover = NSPopover()
        popover.behavior = .semitransient
        popover.appearance = view.window?.appearance ?? ReaderPreferences.shared.resolvedLibraryNSAppearance
        let root = CollectionSearchPickerView(
            calibreIDs: calibreIDs,
            onChange: { [weak self] in
                await self?.displayController.refreshVisibilitySnapshots(resetPage: false)
            },
            onComplete: { [weak popover] in
                popover?.close()
            }
        )
        .environment(session)
        .preferredColorScheme(ReaderPreferences.shared.resolvedLibraryColorScheme)
        .appAccentTint()
        .preventInitialButtonFocus()
        popover.contentViewController = NSHostingController(rootView: root)
        collectionPickerPopover = popover
        popover.show(relativeTo: rect, of: anchorView, preferredEdge: .maxX)
    }

    private func removeFromCollection(named collectionName: String, calibreIDs: [Int]) {
        CollectionAssignment.removeFromCollection(
            named: collectionName, calibreIDs: calibreIDs, session: session
        ) { [weak self] in
            await self?.displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    // MARK: - Row Actions

    private func toggleReadLater(for books: [CalibreBook]) {
        CollectionAssignment.toggleReadLater(calibreIDs: books.map(\.id), session: session) {
            await self.displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    private func markRead(_ books: [CalibreBook]) {
        CollectionAssignment.markRead(calibreIDs: books.map(\.id), session: session) { [weak self] in
            self?.displayController.refreshBookStates()
        }
    }

    private func resetProgress(_ books: [CalibreBook]) {
        CollectionAssignment.resetProgress(calibreIDs: books.map(\.id), session: session) { [weak self] in
            self?.displayController.refreshBookStates()
        }
    }

    // MARK: - Inline Reader Pane

    func clearSelectionForLibrarySwitch() {
        selectedTarget = nil
        updateReaderPane()
    }

    private func setSelectedTarget(_ target: ReadingTarget?) {
        if selectedTarget == nil, target == nil { return }
        if let selectedTarget, let target,
           selectedTarget.primaryBook.id == target.primaryBook.id,
           selectedTarget.workIDs == target.workIDs,
           let currentReaderVC,
           currentReaderVC.target.primaryBook.id == target.primaryBook.id,
           currentReaderVC.target.workIDs == target.workIDs {
            return
        }
        let hadSelection = selectedTarget != nil && currentReaderVC != nil
        selectedTarget = target
        readerPaneDebounceTask?.cancel()
        markBookOpenedTask?.cancel()
        if hadSelection, target != nil {
            readerPaneDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                self?.updateReaderPane()
            }
        } else {
            updateReaderPane()
        }
    }

    /// Opens a linked local book (from an inline series link or AO3 work link)
    /// directly inside the Email Split View reader pane and syncs sidebar selection.
    private func openLocalBookInPlace(_ book: CalibreBook) {
        readerPaneDebounceTask?.cancel()
        selectedTarget = .singleBook(book)
        sidebarVC?.selectRow(containingBookID: book.id)
        updateReaderPane()
    }

    private func updateReaderPane() {
        markBookOpenedTask?.cancel()
        readerLocalFindState = LocalReaderFindState()
        lastAppliedFullTextPhrase = ""
        lastAppliedFullTextReader = nil
        pendingFullTextPhrase = activeFullTextPhrase()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        readerAnnotations = []
        currentReaderVC = nil
        teardownCurrentRightPane()
        attachRightPane(makeRightVC())
        refreshReaderSidebar()
    }

    private func makeRightVC() -> NSViewController {
        guard let target = selectedTarget else { return makePlaceholderVC() }
        let rvc = ReaderViewController(target: target)
        currentReaderVC = rvc
        rvc.onReadingProgressChanged = { [weak self, weak rvc] in
            DispatchQueue.main.async {
                guard let self, let rvc, self.currentReaderVC === rvc else { return }
                AppDelegate.shared?.updateReaderMenuState()
            }
        }
        rvc.onAnnotationsChanged = { [weak self, weak rvc] annotations in
            DispatchQueue.main.async {
                guard let self, let rvc, self.currentReaderVC === rvc else { return }
                self.readerAnnotations = annotations
                self.refreshReaderSidebar()
            }
        }
        rvc.onLocalFindStateChanged = { [weak self, weak rvc] state in
            DispatchQueue.main.async {
                guard let self, let rvc, self.currentReaderVC === rvc else { return }
                self.readerLocalFindState = state
                self.refreshReaderSidebar()
            }
        }
        rvc.onOpenSearchSidebar = { [weak self, weak rvc] in
            DispatchQueue.main.async {
                guard let self, let rvc, self.currentReaderVC === rvc else { return }
                self.refreshReaderSidebar()
            }
        }
        rvc.onReaderContentReady = { [weak self, weak rvc] in
            DispatchQueue.main.async {
                guard let self, let rvc, self.currentReaderVC === rvc else { return }
                self.applyFullTextPhraseToLocalFind(reader: rvc, allowDeferred: false)
            }
        }
        rvc.onRequestOpenLocalBook = { [weak self, weak rvc] book in
            DispatchQueue.main.async {
                guard let self, let rvc, self.currentReaderVC === rvc else { return }
                self.openLocalBookInPlace(book)
            }
        }
        readerLocalFindState = rvc.currentLocalFindState()
        let cid = target.primaryBook.id
        markBookOpenedTask?.cancel()
        markBookOpenedTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            if let metaDB = self.session.metaDB {
                try? await metaDB.markBookOpened(calibreID: cid)
            }
        }
        return rvc
    }

    private func teardownCurrentRightPane() {
        guard let oldItem = readerPaneItem else { return }
        let oldVC = oldItem.viewController
        if let oldReader = oldVC as? ReaderViewController {
            oldReader.teardownWebView()
            oldReader.sessionState.currentHTML = ""
        }
        if splitVC.splitViewItems.contains(oldItem) {
            splitVC.removeSplitViewItem(oldItem)
        }
        oldVC.removeFromParent()
        readerPaneItem = nil
    }

    private func attachRightPane(_ vc: NSViewController) {
        let sidebarThickness = currentSidebarThickness()
        let item = NSSplitViewItem(viewController: vc)
        item.minimumThickness = 420
        item.canCollapse = false
        readerPaneItem = item
        splitVC.addSplitViewItem(item)
        vc.view.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
        restoreSidebarThickness(sidebarThickness)
    }

    private func makePlaceholderVC() -> NSViewController {
        NSHostingController(rootView:
            VStack(spacing: 14) {
                Image(systemName: "book.closed")
                    .font(.system(size: 48))
                    .foregroundStyle(.quaternary)
                Text("Select a book to read")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
                Text("Filter by tag in the list view, then switch here to read through results.")
                    .font(.callout)
                    .foregroundStyle(.quaternary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .preferredColorScheme(ReaderPreferences.shared.resolvedLibraryColorScheme)
        )
    }

    private func makeReaderSidebarVC() -> NSViewController {
        let vc = NSHostingController(rootView: makeReaderSidebarView())
        readerSidebarHostingVC = vc
        return vc
    }

    private func makeReaderSidebarView() -> EmailReaderSidebarView {
        EmailReaderSidebarView(
            mode: readerSidebarMode,
            annotations: readerAnnotations,
            onJumpToAnnotation: { [weak self] annotation in
                self?.currentReaderVC?.jumpToAnnotation(annotation)
            },
            onDeleteAnnotation: { [weak self] id in
                self?.currentReaderVC?.deleteAnnotationFromSidebar(id: id)
            },
            tocEntries: currentReaderVC?.globalTOCEntries ?? [],
            currentSpineIndex: currentReaderVC?.currentSpineIndexValue ?? 0,
            onJumpToTOCEntry: { [weak self] entry in
                self?.currentReaderVC?.jumpToTOCEntry(entry)
            },
            selectedBook: selectedBook,
            bookState: selectedBook.flatMap { displayController.bookStates[$0.id] },
            libraryRoot: session.activePath.map(URL.init(fileURLWithPath:))
        )
    }

    private func refreshReaderSidebar() {
        readerSidebarHostingVC?.rootView = makeReaderSidebarView()
    }

    private func activeFullTextPhrase() -> String? {
        if let phrase = SearchQueryParser.parse(toolbarState.searchText).fulltextPhrase,
           !phrase.isEmpty {
            return phrase
        }
        return toolbarState.filterExpression.groups
            .flatMap(\.rules)
            .first { $0.field == .fulltext && $0.op == .contains && $0.isComplete }?
            .value
    }

    private func applyFullTextPhraseToLocalFind(reader: ReaderViewController? = nil, allowDeferred: Bool = true) {
        let phrase = ReaderPreferences.shared.autoOpenFindBarForFullTextSearch
            ? (activeFullTextPhrase() ?? "")
            : ""
        let targetReader = reader ?? currentReaderVC
        guard let targetReader else { return }
        pendingFullTextPhrase = phrase
        guard targetReader.isReaderContentReady else {
            if !phrase.isEmpty && allowDeferred { return }
            if phrase.isEmpty,
               lastAppliedFullTextReader === targetReader,
               !lastAppliedFullTextPhrase.isEmpty {
                targetReader.setLocalFindText("")
                lastAppliedFullTextPhrase = ""
                lastAppliedFullTextReader = nil
            }
            return
        }
        if phrase.isEmpty {
            if lastAppliedFullTextReader === targetReader, !lastAppliedFullTextPhrase.isEmpty {
                targetReader.setLocalFindText("")
            }
        } else {
            targetReader.showLocalFind()
            targetReader.setLocalFindText(phrase)
        }
        lastAppliedFullTextPhrase = phrase
        lastAppliedFullTextReader = phrase.isEmpty ? nil : targetReader
        pendingFullTextPhrase = ""
        readerLocalFindState = targetReader.currentLocalFindState()
    }

    // MARK: - Sidebar Toggles & Thickness

    @objc func performSidebarToggle() {
        guard let item = librarySidebarItem else { return }
        let willCollapse = !item.isCollapsed
        if willCollapse {
            rememberSidebarThickness()
        }
        isSidebarHidden = willCollapse
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            item.isCollapsed = willCollapse
            splitVC.splitView.layoutSubtreeIfNeeded()
        }
        if !willCollapse {
            restoreSidebarThickness(lastSidebarThickness)
        }
    }

    private func rememberSidebarThicknessIfVisible() {
        guard librarySidebarItem?.isCollapsed == false else { return }
        rememberSidebarThickness()
    }

    private func currentSidebarThickness() -> CGFloat {
        guard let sidebarView = librarySidebarItem?.viewController.view,
              !sidebarView.isHidden,
              sidebarView.frame.width > 0 else {
            return lastSidebarThickness
        }
        lastSidebarThickness = sidebarView.frame.width
        return sidebarView.frame.width
    }

    private func rememberSidebarThickness() {
        _ = currentSidebarThickness()
    }

    private func restoreSidebarThickness(_ thickness: CGFloat) {
        guard let librarySidebarItem,
              !librarySidebarItem.isCollapsed else { return }
        let clamped = min(max(thickness, librarySidebarItem.minimumThickness), librarySidebarItem.maximumThickness)
        lastSidebarThickness = clamped
        splitVC.splitView.setPosition(clamped, ofDividerAt: 0)
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  !self.librarySidebarItem.isCollapsed else { return }
            self.splitVC.splitView.setPosition(clamped, ofDividerAt: 0)
            self.repairReaderSplitItems()
        }
    }

    @objc func performReaderSidebarToggle() {
        setReaderSidebarVisible(!(annotationsSidebarItem?.isCollapsed ?? true))
    }

    private func setReaderSidebarVisible(_ visible: Bool) {
        guard let item = annotationsSidebarItem else { return }
        let minThreePaneWidth = librarySidebarItem.minimumThickness
            + readerPaneItem.minimumThickness
            + item.minimumThickness
            + (splitVC.splitView.dividerThickness * 2)
        let shouldAutoCollapseLibrarySidebar = visible
            && !librarySidebarItem.isCollapsed
            && splitVC.splitView.bounds.width > 0
            && splitVC.splitView.bounds.width < minThreePaneWidth

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            if shouldAutoCollapseLibrarySidebar {
                rememberSidebarThicknessIfVisible()
                librarySidebarItem.isCollapsed = true
            }
            item.isCollapsed = !visible
            splitVC.splitView.layoutSubtreeIfNeeded()
        }
        repairReaderSplitItems()
        toolbarState.isEmailReaderSidebarVisible = visible
    }

    @objc func showEmailAnnotationSidebar(_ sender: Any?) {
        let isVisible = !(annotationsSidebarItem?.isCollapsed ?? true)
        if isVisible && readerSidebarMode == .annotations {
            setReaderSidebarVisible(false)
        } else {
            readerSidebarMode = .annotations
            refreshReaderSidebar()
            setReaderSidebarVisible(true)
        }
    }

    @objc func showTOCInEmailSidebar(_ sender: Any?) {
        let isVisible = !(annotationsSidebarItem?.isCollapsed ?? true)
        if isVisible && readerSidebarMode == .tableOfContents {
            setReaderSidebarVisible(false)
        } else {
            readerSidebarMode = .tableOfContents
            refreshReaderSidebar()
            setReaderSidebarVisible(true)
        }
    }

    @objc func showEmailInfoSidebar(_ sender: Any?) {
        // Present Book Info as the lean modal sheet (Cmd+I) so it never
        // shrinks or resizes the reader pane.
        guard let window = view.window, let book = selectedBook else { return }
        let libraryWC = window.windowController as? LibraryWindowController
        BookInfoPresenter.present(
            book: book,
            ao3Record: currentReaderVC?.activeAO3Metadata,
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

    private func repairReaderSplitItems() {
        guard let readerPaneItem, let annotationsSidebarItem else { return }
        readerPaneItem.isCollapsed = false
        readerPaneItem.canCollapse = false
        readerPaneItem.minimumThickness = 420

        annotationsSidebarItem.minimumThickness = 240
        annotationsSidebarItem.maximumThickness = 360
        annotationsSidebarItem.preferredThicknessFraction = 0.24

        guard splitVC.view.window != nil,
              !annotationsSidebarItem.isCollapsed,
              splitVC.splitView.bounds.width > 0 else { return }

        let splitWidth = splitVC.splitView.bounds.width
        let currentWidth = annotationsSidebarItem.viewController.view.bounds.width
        let dividerIndex = splitVC.splitViewItems.count - 2
        guard dividerIndex >= 0 else { return }

        if currentWidth < annotationsSidebarItem.minimumThickness || currentWidth > annotationsSidebarItem.maximumThickness {
            let desiredAnnotationsWidth: CGFloat = 300
            let annotationsWidth = min(
                max(desiredAnnotationsWidth, annotationsSidebarItem.minimumThickness),
                annotationsSidebarItem.maximumThickness
            )
            splitVC.splitView.setPosition(splitWidth - annotationsWidth, ofDividerAt: dividerIndex)
        }
    }
}

// MARK: - EmailToolbarActionCarrier

struct EmailToolbarActionCarrier: View {
    let toolbarState: LibraryToolbarState
    let session: LibrarySession
    let displayController: LibraryDisplayController

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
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
                guard let libraryRoot = LibraryEPUBExportCoordinator.consumeExportTrigger(
                    toolbarState: toolbarState,
                    session: session
                ) else { return }
                Task {
                    let rows = await ExportManager.buildExportRows(
                        currentPageBooks: displayController.books,
                        session: session,
                        filterResult: toolbarState.activeFilterResult,
                        toolbarState: toolbarState
                    )
                    let ao3Map = LibraryQueryHelpers.indexed(rows.compactMap { row in
                        row.ao3.map { (row.book.id, $0) }
                    })
                    let seriesEntriesByBook = await LibraryEPUBExportCoordinator.visibleSeriesEntries(
                        for: rows.map(\.book.id),
                        groupBySeries: toolbarState.groupBySeries,
                        session: session
                    )
                    ExportManager.presentEPUBExportPanel(
                        books: rows.map(\.book),
                        libraryRoot: libraryRoot,
                        ao3Map: ao3Map,
                        groupBySeries: toolbarState.groupBySeries,
                        seriesEntries: seriesEntriesByBook
                    )
                }
            }
    }
}

// MARK: - AmbrosiaEmailSplitViewController

final class AmbrosiaEmailSplitViewController: NSSplitViewController {

    var onDividerResize: (() -> Void)?

    override func splitView(
        _ splitView: NSSplitView,
        constrainSplitPosition proposedPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        guard dividerIndex >= 0, dividerIndex < splitViewItems.count - 1 else { return proposedPosition }
        let leadingItem = splitViewItems[dividerIndex]
        guard !leadingItem.isCollapsed else { return proposedPosition }
        let leadingOrigin = splitView.subviews[dividerIndex].frame.minX
        let minPosition = leadingOrigin + leadingItem.minimumThickness
        let maxPosition = leadingOrigin + leadingItem.maximumThickness
        return min(max(proposedPosition, minPosition), maxPosition)
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        onDividerResize?()
    }
}
