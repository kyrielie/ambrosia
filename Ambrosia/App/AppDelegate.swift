import AppKit
import Combine
import SwiftUI

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?

    var libraryWindowController: LibraryWindowController?
    var session: LibrarySession!
    var importProgressController: ImportProgressWindowController?
    let launchDate = Date()

    private var keyBindingsSubscription: AnyCancellable?
    private var appearanceObservation: NSKeyValueObservation?
    private var menuTrackingObserver: NSObjectProtocol?
    private var idleMemoryObservers: [NSObjectProtocol] = []
    private var reopenTask: Task<Void, Never>?

    /// True when the process is an XCTest host, i.e. `xcodebuild test` (or
    /// Xcode's Test navigator) launched Ambrosia.app to inject AmbrosiaTests
    /// into it -- AmbrosiaTests is app-hosted (TEST_HOST points at the real
    /// Ambrosia.app binary), so `applicationDidFinishLaunching` still runs
    /// on every test invocation. Without this guard, every test run would
    /// silently reopen and display whatever real Calibre library the
    /// machine last had open (via `LibraryRegistry.shared.activePath` in
    /// `UserDefaults`), which is both slow and not what any unit test here
    /// exercises -- every test that needs a library builds its own isolated
    /// temp fixture (see `CalibreTestFixture`) instead.
    private static var isRunningTests: Bool {
        AppEnvironment.isRunningTests
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        LibraryRouter.shared = LibraryRouter.live(from: self)

        // Tabbing the Library window together with independent Reader windows
        // doesn't make sense for this app; NSWindow.allowsAutomaticWindowTabbing
        // defaults to true, so it must be explicitly turned off.
        NSWindow.allowsAutomaticWindowTabbing = false

        guard !AppEnvironment.isRunningTests else { return }

        if let session {
            WidgetSnapshotWriter.shared.startObserving(session: session)
        }

        // Clean up any test libraries from previous test runs
        LibraryIndexManager.shared.pruneStaleTestLibraries()
        LibraryRegistry.shared.pruneStaleTestLibraries()
        AmbrosiaMetaDB.pruneStaleTestDatabases()

        let cutoff = launchDate
        Task.detached(priority: .utility) {
            AppDelegate.cleanupOrphanedExtractionDirectories(olderThan: cutoff)
        }

        // Wire UI teardown hook before library switches
        session.onBeforeLibrarySwitch = { [weak self] in
            ReaderWindowController.closeAllWindows()
            self?.libraryWindowController?.libraryViewController?.activeEmailVC?.clearSelectionForLibrarySwitch()
        }

        // Reopen last used library silently on launch
        VolumeMonitor.shared.startMonitoring(session: session)
        session.prepareReopenIfNeeded()
        reopenTask = Task { await session.reopenIfNeeded() }

        libraryWindowController = LibraryWindowController(
            session: session
        )
        libraryWindowController?.showWindow(nil)

        ReaderMenuController.shared.startMonitoring()
        syncReaderMenuShortcuts()
        Task { @MainActor [weak self] in
            self?.syncReaderMenuShortcuts()
        }
        menuTrackingObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncReaderMenuShortcuts()
            }
        }
        startObservingKeyBindings()
        if let app = NSApp {
            appearanceObservation = app.observe(\.effectiveAppearance, options: []) { _, _ in
                Task { @MainActor in
                    if ReaderPreferences.shared.appearanceMode == .system {
                        ReaderPreferences.shared.updateEffectiveColors()
                    }
                }
            }
        }
        startIdleMemoryMonitoring()
    }

    private func startIdleMemoryMonitoring() {
        guard idleMemoryObservers.isEmpty else { return }
        let nc = NotificationCenter.default
        for name in [NSApplication.didResignActiveNotification, NSApplication.didHideNotification] {
            idleMemoryObservers.append(
                nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        CacheRegistry.shared.scheduleBackgroundIdleTrim()
                    }
                }
            )
        }
        idleMemoryObservers.append(
            nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    CacheRegistry.shared.cancelBackgroundIdleTrim()
                    guard let session = self?.session else { return }
                    Task {
                        await session.rehydrateEvictedCachesIfNeeded()
                    }
                }
            }
        )
    }

    /// Removes orphaned `<tmp>/ambrosia/<calibreID>` image extraction directories
    /// left behind by prior crashes or force-quits (older than `cutoffDate`).
    nonisolated static func cleanupOrphanedExtractionDirectories(
        olderThan cutoffDate: Date,
        in baseDirectory: URL? = nil
    ) {
        let fm = FileManager.default
        let root = baseDirectory
            ?? fm.temporaryDirectory.appendingPathComponent("ambrosia", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for url in entries {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .isDirectoryKey])
            guard values?.isDirectory == true else { continue }
            let timestamp = values?.contentModificationDate ?? values?.creationDate ?? .distantFuture
            if timestamp < cutoffDate {
                try? fm.removeItem(at: url)
            }
        }
    }

    private func startObservingKeyBindings() {
        withObservationTracking {
            _ = ReaderPreferences.shared.keyBindings
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.syncReaderMenuShortcuts()
                self?.startObservingKeyBindings()
            }
        }
    }

    // MARK: - Reader menu shortcut sync

    /// Sets `.keyEquivalent`/`.keyEquivalentModifierMask` on menu items across
    /// `NSApp.mainMenu` from `ReaderPreferences.shared.keyBindings`.
    /// Called once at launch and again whenever `keyBindings` changes, so
    /// the menu bar's displayed shortcut updates live without a relaunch.
    private struct MenuShortcutKey: Hashable {
        let menuTitle: String
        let itemTitle: String
    }

    func syncReaderMenuShortcuts() {
        guard let mainMenu = NSApp.mainMenu else {
            #if DEBUG
            print("[AppDelegate] Could not locate NSApp.mainMenu for shortcut sync.")
            #endif
            return
        }
        let bindings = ReaderPreferences.shared.keyBindings
        var actionForMenuItem: [MenuShortcutKey: RebindableAction] = [:]
        for action in RebindableAction.allCases {
            for title in action.menuItemTitles {
                actionForMenuItem[MenuShortcutKey(menuTitle: action.menuTitle, itemTitle: title)] = action
            }
        }

        for topItem in mainMenu.items {
            guard let submenu = topItem.submenu else { continue }
            applyBindings(
                actionForMenuItem: actionForMenuItem,
                bindings: bindings,
                to: submenu,
                topMenuTitle: topItem.title
            )
        }
    }

    private func applyBindings(
        actionForMenuItem: [MenuShortcutKey: RebindableAction],
        bindings: [RebindableAction: KeyBinding],
        to menu: NSMenu,
        topMenuTitle: String
    ) {
        for item in menu.items {
            let key = MenuShortcutKey(menuTitle: topMenuTitle, itemTitle: item.title)
            if let action = actionForMenuItem[key] {
                if let binding = bindings[action] {
                    item.keyEquivalent = binding.character
                    item.keyEquivalentModifierMask = binding.keyEquivalentModifierMask
                } else {
                    item.keyEquivalent = ""
                    item.keyEquivalentModifierMask = []
                }
            }
            if let submenu = item.submenu {
                applyBindings(
                    actionForMenuItem: actionForMenuItem,
                    bindings: bindings,
                    to: submenu,
                    topMenuTitle: topMenuTitle
                )
            }
        }
    }

    // MARK: - Library & Window management

    var isReaderOrEmailViewFocused: Bool {
        guard NSApp.isActive else { return false }
        guard let keyWindow = NSApp.keyWindow, keyWindow.attachedSheet == nil else { return false }
        if let rwc = keyWindow.windowController as? ReaderWindowController {
            return rwc.readerViewController != nil
        }
        if let lwc = keyWindow.windowController as? LibraryWindowController,
           let lvc = lwc.contentViewController as? LibraryViewController {
            return lvc.toolbarState.viewMode == .email && lvc.hasEmbeddedReader
        }
        return false
    }

    var activeReaderViewController: ReaderViewController? {
        guard isReaderOrEmailViewFocused, let keyWindow = NSApp.keyWindow else { return nil }
        if let rwc = keyWindow.windowController as? ReaderWindowController {
            return rwc.readerViewController
        }
        if let lwc = keyWindow.windowController as? LibraryWindowController,
           let lvc = lwc.contentViewController as? LibraryViewController,
           lvc.toolbarState.viewMode == .email {
            return lvc.currentReaderVC
        }
        return nil
    }

    func updateReaderMenuState() {
        let focused = isReaderOrEmailViewFocused
        let rvc = activeReaderViewController
        ReaderMenuState.shared.isReaderFocused = focused
        ReaderMenuState.shared.canGoPreviousPage = focused && (rvc?.canGoPrevious ?? false)
        ReaderMenuState.shared.canGoNextPage = focused && (rvc?.canGoNext ?? false)
        ReaderMenuState.shared.canGoPreviousChapter = focused && (rvc?.canGoPreviousChapter ?? false)
        ReaderMenuState.shared.canGoNextChapter = focused && (rvc?.canGoNextChapter ?? false)
        if let rvc {
            ReaderMenuState.shared.isCurrentWorkLiked = session?.effectiveLikedIDs.contains(rvc.activeCalibreID) ?? false
            ReaderMenuState.shared.isCurrentWorkInReadLater = session?.effectiveReadLaterIDs.contains(rvc.activeCalibreID) ?? false
        } else {
            ReaderMenuState.shared.isCurrentWorkLiked = false
            ReaderMenuState.shared.isCurrentWorkInReadLater = false
        }
        if let lvc = libraryWindowController?.contentViewController as? LibraryViewController {
            ReaderMenuState.shared.libraryViewMode = lvc.toolbarState.viewMode
            let isLibraryKey = libraryWindowController?.window?.isKeyWindow == true
            let selected = lvc.displayController.selectedItems
            ReaderMenuState.shared.hasSelectedLibraryBook = isLibraryKey && (libraryWindowController?.currentSelectedBook != nil)
            ReaderMenuState.shared.hasLibrarySelection = isLibraryKey && !selected.isEmpty
            if isLibraryKey, selected.count == 1, case .series = selected.first {
                ReaderMenuState.shared.hasSelectedSeries = true
            } else {
                ReaderMenuState.shared.hasSelectedSeries = false
            }
        } else {
            ReaderMenuState.shared.hasSelectedLibraryBook = false
            ReaderMenuState.shared.hasLibrarySelection = false
            ReaderMenuState.shared.hasSelectedSeries = false
        }
        if let rvc, case .series(let series) = rvc.target, let session {
            ReaderMenuState.shared.isSeriesReader = focused
            ReaderMenuState.shared.seriesLikeState = session.seriesLikeState(for: series, collectionID: SystemCollectionID.liked)
            ReaderMenuState.shared.seriesReadLaterState = session.seriesLikeState(for: series, collectionID: SystemCollectionID.readLater)
        } else {
            ReaderMenuState.shared.isSeriesReader = false
            ReaderMenuState.shared.seriesLikeState = .none
            ReaderMenuState.shared.seriesReadLaterState = .none
        }
    }

    var hasActiveReader: Bool {
        if let keyWindow = NSApp.keyWindow,
           let rwc = keyWindow.windowController as? ReaderWindowController,
           rwc.readerViewController != nil {
            return true
        }
        if ReaderWindowController.hasOpenWindows { return true }
        if let lwc = libraryWindowController,
           let lvc = lwc.contentViewController as? LibraryViewController,
           lvc.toolbarState.viewMode == .email {
            return lvc.hasEmbeddedReader
        }
        return false
    }

    func reloadCurrentLibrary() {
        if let lvc = libraryWindowController?.contentViewController as? LibraryViewController {
            Task { @MainActor in
                await lvc.displayController.refreshVisibilitySnapshots(resetPage: false)
            }
        }
    }

    func closeCurrentLibrary() {
        session?.close()
        LibraryRegistry.shared.activePath = nil
        showLibraryWindow()
    }

    func showLibraryWindow() {
        if libraryWindowController == nil, let session {
            libraryWindowController = LibraryWindowController(session: session)
        }
        libraryWindowController?.showWindow(nil)
        libraryWindowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openCurrentOrSelectedInExternalReader() {
        if let readerWindow = NSApp.keyWindow?.windowController as? ReaderWindowController,
           let readerVC = readerWindow.readerViewController {
            let calibreID = readerVC.activeCalibreID
            openExternalReader(forCalibreID: calibreID)
            return
        }
        if let libraryWindow = NSApp.keyWindow?.windowController as? LibraryWindowController,
           let book = libraryWindow.currentSelectedBook {
            openExternalReader(forCalibreID: book.id)
            return
        }
    }

    private func openExternalReader(forCalibreID calibreID: Int) {
        Task { [weak self] in
            guard let self, let library = self.session?.library else { return }
            guard let epubURL = await library.epubURL(calibreID: calibreID),
                  FileManager.default.fileExists(atPath: epubURL.path) else { return }

            let appPath = ReaderPreferences.shared.customReaderAppPath
            if !appPath.isEmpty && FileManager.default.fileExists(atPath: appPath) {
                let appURL = URL(fileURLWithPath: appPath)
                NSWorkspace.shared.open(
                    [epubURL],
                    withApplicationAt: appURL,
                    configuration: NSWorkspace.OpenConfiguration(),
                    completionHandler: nil
                )
            } else {
                NSWorkspace.shared.open(epubURL)
            }
        }
    }

    func revealInFinder(book: CalibreBook) {
        revealInFinder(books: [book])
    }

    func revealInFinder(books: [CalibreBook]) {
        guard let pathStr = LibraryRegistry.shared.activePath else { return }
        let libraryRoot = URL(fileURLWithPath: pathStr)
        let urls = books.compactMap { $0.epubURL(libraryRoot: libraryRoot) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            NSWorkspace.shared.activateFileViewerSelecting([libraryRoot])
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func revealCurrentOrLibraryInFinder() {
        if let readerWindow = NSApp.keyWindow?.windowController as? ReaderWindowController,
           let readerVC = readerWindow.readerViewController {
            let calibreID = readerVC.activeCalibreID
            Task { [weak self] in
                guard let self, let library = self.session?.library else { return }
                if let epubURL = await library.epubURL(calibreID: calibreID),
                   FileManager.default.fileExists(atPath: epubURL.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([epubURL])
                    return
                }
                if let pathStr = LibraryRegistry.shared.activePath {
                    let url = URL(fileURLWithPath: pathStr)
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            return
        }
        if let libraryWindow = NSApp.keyWindow?.windowController as? LibraryWindowController,
           let book = libraryWindow.currentSelectedBook {
            revealInFinder(book: book)
            return
        }
        if let pathStr = LibraryRegistry.shared.activePath {
            let url = URL(fileURLWithPath: pathStr)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func application(
        _ app: NSApplication,
        restoreWindowWithIdentifier identifier: NSUserInterfaceItemIdentifier,
        state: NSCoder,
        completionHandler: @escaping (NSWindow?, (any Error)?) -> Void
    ) {
        // Ambrosia manages window lifecycles manually via custom window controllers
        // (LibraryWindowController, ReaderWindowController, PreferencesWindowController)
        // and persists geometry via setFrameAutosaveName, rather than Cocoa's legacy
        // NSWindowRestoration architecture. Calling completionHandler(nil, nil) explicitly
        // declines restoration without triggering AppKit's "Unable to find className=(null)" log.
        completionHandler(nil, nil)
    }

    /// Clicking the Dock icon when all windows are closed re-shows the library window.
    /// Returns false — we handle reopen entirely ourselves. Returning true would tell
    /// SwiftUI's WindowGroup scene manager to restore its scene windows, which recreates
    /// the ghost window we hid at launch.
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            libraryWindowController?.showWindow(nil)
            libraryWindowController?.window?.makeKeyAndOrderFront(nil)
        }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !Self.isRunningTests else { return .terminateNow }

        if DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress {
            let alert = NSAlert()
            alert.messageText = "Database Maintenance in Progress"
            let summary = DatabaseMaintenanceCoordinator.shared.currentSummary ?? "Database maintenance"
            alert.informativeText = """
                \(summary) is currently in progress. Quitting now will interrupt the operation and \
                may leave incomplete temporary files or unindexed records on disk.

                Do you want to continue waiting or quit anyway?
                """
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Continue Waiting")
            let quitButton = alert.addButton(withTitle: "Quit Anyway")
            quitButton.hasDestructiveAction = true

            WindowSheetPresenter.presentAlert(alert, for: libraryWindowController?.window) { response in
                if response == .alertFirstButtonReturn {
                    NSApp.reply(toApplicationShouldTerminate: false)
                } else {
                    DatabaseMaintenanceCoordinator.shared.cancelAll()
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }

        libraryWindowController?.toolbarStateForCommands?.flushPendingLastView()
        session?.cancelExtractionTaskIfRunning()

        let hasOpenReaders = ReaderWindowController.hasOpenWindows || libraryWindowController?.currentReaderVC != nil
        let hasFeedServer = session?.feedServer != nil
        let hasPendingWrites = WidgetSnapshotWriter.shared.hasPendingWrite
            || CollectionAssignment.hasPendingWrites
            || AnnotationBackupManager.shared.hasPendingBackupsSync
        if hasOpenReaders || hasFeedServer || hasPendingWrites {
            Task { @MainActor in
                var didReply = false
                let replyOnce: () -> Void = {
                    guard !didReply else { return }
                    didReply = true
                    NSApp.reply(toApplicationShouldTerminate: true)
                }

                let timeoutTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    replyOnce()
                }

                await ReaderWindowController.flushAllOpenReaders()
                await self.libraryWindowController?.currentReaderVC?.flushPositionAndWait()
                await AnnotationBackupManager.shared.flushAllPending()
                await WidgetSnapshotWriter.shared.flushNow(session: self.session)
                if let session = self.session {
                    await CollectionAssignment.flushAndResetAndWait(for: session)
                    await session.feedServer?.stop()
                }
                await WidgetLoopbackServer.shared.stop()

                timeoutTask.cancel()
                replyOnce()
            }
            return .terminateLater
        }

        Task { await WidgetLoopbackServer.shared.stop() }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        CacheRegistry.shared.cancelBackgroundIdleTrim()
        for observer in idleMemoryObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        idleMemoryObservers.removeAll()
        if let observer = menuTrackingObserver {
            NotificationCenter.default.removeObserver(observer)
            menuTrackingObserver = nil
        }
        guard !Self.isRunningTests else { return }

        session?.cancelExtractionTaskIfRunning()
        // Clean up temp image directories created by EPUBParser.extractImages
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ambrosia")
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: - Reader windows

    /// Opens a reader window for the given book.
    /// Deduplication (one window per book.id) is handled by ReaderWindowController.open.
    /// EPUB path validation happens here so we can show a user-facing error early.
    func openReaderWindow(
        book: CalibreBook,
        jumpToSnippet: FTSOccurrenceSnippet? = nil,
        jumpToPassage: SemanticPassageMatch? = nil,
        jumpToAnnotation: Annotation? = nil,
        jumpToOffset: Int? = nil,
        searchQuery: String? = nil
    ) {
        guard let pathStr = LibraryRegistry.shared.activePath else {
            showOpenError("No library open.")
            return
        }
        let libraryRoot = URL(fileURLWithPath: pathStr)

        guard let epubURL = book.epubURL(libraryRoot: libraryRoot),
              FileManager.default.fileExists(atPath: epubURL.path) else {
            showOpenError("EPUB file not found: \(book.displayTitle)")
            return
        }

        // Record last opened date in AmbrosiaMetaDB for external readers;
        // ReaderWindowController records open events for the inbuilt reader.
        if ReaderPreferences.shared.preferredReader != .inbuilt {
            let bookID = book.id
            Task { [weak self] in
                if let metaDB = self?.session.metaDB {
                    try? await metaDB.markBookOpened(calibreID: bookID)
                }
            }
        }

        switch ReaderPreferences.shared.preferredReader {
        case .inbuilt:
            // ReaderWindowController.open is the single source of truth for
            // deduplication (keyed by book.id) and window lifecycle.
            ReaderWindowController.open(
                book: book,
                hostContext: ReaderHostContext.live(from: self),
                jumpToSnippet: jumpToSnippet,
                jumpToPassage: jumpToPassage,
                jumpToAnnotation: jumpToAnnotation,
                jumpToOffset: jumpToOffset,
                searchQuery: searchQuery
            )
        case .systemDefault:
            NSWorkspace.shared.open(epubURL)
        case .customApp:
            let appPath = ReaderPreferences.shared.customReaderAppPath
            let appURL = URL(fileURLWithPath: appPath)
            if !appPath.isEmpty && FileManager.default.fileExists(atPath: appPath) {
                NSWorkspace.shared.open([epubURL], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
                    if let error {
                        Task { @MainActor [weak self] in
                            self?.showOpenError("Failed to open with \(ReaderPreferences.shared.customReaderAppName): \(error.localizedDescription)")
                        }
                    }
                }
            } else {
                // Fall back to system default if custom app path was moved or missing
                NSWorkspace.shared.open(epubURL)
            }
        }
    }

    func openReaderWindow(
        target: ReadingTarget,
        jumpToSnippet: FTSOccurrenceSnippet? = nil,
        jumpToPassage: SemanticPassageMatch? = nil,
        searchQuery: String? = nil
    ) {
        switch target {
        case .singleBook(let book):
            openReaderWindow(book: book, jumpToSnippet: jumpToSnippet, jumpToPassage: jumpToPassage, searchQuery: searchQuery)
        case .series(let series):
            guard let pathStr = LibraryRegistry.shared.activePath else {
                showOpenError("No library open.")
                return
            }
            let libraryRoot = URL(fileURLWithPath: pathStr)
            var epubURLs: [URL] = []
            for book in series.works {
                guard let epubURL = book.epubURL(libraryRoot: libraryRoot),
                      FileManager.default.fileExists(atPath: epubURL.path) else {
                    showOpenError("EPUB file not found: \(book.displayTitle)")
                    return
                }
                epubURLs.append(epubURL)
            }

            switch ReaderPreferences.shared.preferredReader {
            case .inbuilt:
                ReaderWindowController.open(target: target, hostContext: ReaderHostContext.live(from: self))
            case .systemDefault:
                if let first = epubURLs.first {
                    NSWorkspace.shared.open(first)
                }
            case .customApp:
                let appPath = ReaderPreferences.shared.customReaderAppPath
                let appURL = URL(fileURLWithPath: appPath)
                if !appPath.isEmpty && FileManager.default.fileExists(atPath: appPath), let first = epubURLs.first {
                    NSWorkspace.shared.open([first], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
                        if let error {
                            Task { @MainActor [weak self] in
                                self?.showOpenError("Failed to open with \(ReaderPreferences.shared.customReaderAppName): \(error.localizedDescription)")
                            }
                        }
                    }
                } else if let first = epubURLs.first {
                    NSWorkspace.shared.open(first)
                }
            }
        }
    }

    func showOpenError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Could Not Open Book"
        alert.informativeText = message
        alert.alertStyle = .warning
        WindowSheetPresenter.presentAlert(alert, for: libraryWindowController?.window)
    }

    // MARK: - Library selection

    func chooseLibraryFolder() {
        showLibraryWindow()

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Library"
        panel.message = "Choose a Calibre library folder or a folder of EPUB files."

        let onCompletion = { [weak self] (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url, let self else { return }
            self.openLibraryAtURL(url)
        }

        if let win = libraryWindowController?.window, win.isVisible {
            panel.beginSheetModal(for: win, completionHandler: onCompletion)
        } else {
            panel.begin(completionHandler: onCompletion)
        }
    }

    func openLibraryAtURL(_ url: URL, activateLibraryWindow: Bool = true) {
        let prefsVisible = PreferencesWindowController.existingShared?.window?.isVisible == true
        if activateLibraryWindow && !prefsVisible {
            showLibraryWindow()
        }

        let dbPath = url.appendingPathComponent("metadata.db").path
        if FileManager.default.isReadableFile(atPath: dbPath) {
            Task { [weak self] in
                guard let self else { return }
                await self.session.open(url: url)
                await MainActor.run {
                    if activateLibraryWindow && !prefsVisible {
                        self.showLibraryWindow()
                    } else if prefsVisible {
                        self.libraryWindowController?.showWindow(nil)
                        PreferencesWindowController.existingShared?.window?.makeKeyAndOrderFront(nil)
                    }
                }
            }
            return
        }

        // Show immediate visual feedback: progress window scanning
        let progressController = ImportProgressWindowController()
        self.importProgressController = progressController
        progressController.showScanningState(folderURL: url)

        let cancellation = progressController.cancellation
        let checkCancelled: @Sendable () -> Bool = {
            cancellation.isCancelled
        }
        Task { @MainActor [weak self, weak progressController] in
            let epubs = await Task.detached(priority: .userInitiated) {
                EPUBFolderScanner.scan(rootURL: url, isCancelled: checkCancelled)
            }.value
            guard let self else { return }
            if progressController?.isCancelled == true {
                progressController?.close()
                self.importProgressController = nil
                return
            }
            if epubs.isEmpty {
                progressController?.close()
                self.importProgressController = nil
                let alert = NSAlert()
                alert.messageText = "Not a Calibre Library"
                alert.informativeText = "No readable metadata.db or EPUB files found in \"\(url.lastPathComponent)\"."
                alert.alertStyle = .warning
                _ = await WindowSheetPresenter.presentAlert(alert, for: self.libraryWindowController?.window)
                return
            }

            let count = epubs.count
            let sfx = count == 1 ? "" : "s"
            let alert = NSAlert()
            alert.messageText = "Set Up Ambrosia Library"
            alert.informativeText = "Ambrosia found \(count) EPUB file\(sfx) in \"\(url.lastPathComponent)\". "
                + "Would you like to set up a library here?"
            alert.addButton(withTitle: "Set Up Library")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .informational

            let handleAlertResponse = { (response: NSApplication.ModalResponse) in
                if response == .alertFirstButtonReturn {
                    progressController?.startIngestion(folderURL: url, epubs: epubs, createDB: true) { [weak self] success in
                        self?.importProgressController = nil
                        if success {
                            Task { @MainActor [weak self] in
                                await self?.session.open(url: url)
                                self?.showLibraryWindow()
                            }
                        }
                    }
                } else {
                    progressController?.close()
                    self.importProgressController = nil
                }
            }

            let response = await WindowSheetPresenter.presentAlert(alert, for: self.libraryWindowController?.window)
            handleAlertResponse(response)
        }
    }

    func scanLibraryForNewBooks() {
        guard let rootURL = session.activePath.map(URL.init(fileURLWithPath:)) else { return }

        let progressController = ImportProgressWindowController()
        self.importProgressController = progressController
        progressController.showScanningState(folderURL: rootURL)

        let cancellation = progressController.cancellation
        let checkCancelled: @Sendable () -> Bool = {
            cancellation.isCancelled
        }
        Task { @MainActor [weak self, weak progressController] in
            let scanResult: Swift.Result<[DiscoveredEPUB], Error> = await Task.detached(priority: .userInitiated) {
                let epubs = EPUBFolderScanner.scan(rootURL: rootURL, isCancelled: checkCancelled)
                do {
                    let existingPaths = try CalibreLibrary.existingBookPaths(in: rootURL)
                    let newEPUBs = epubs.filter { !existingPaths.contains($0.relativePath) }
                    return .success(newEPUBs)
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self else { return }
            switch scanResult {
            case .failure:
                progressController?.close()
                self.importProgressController = nil
                let alert = NSAlert()
                alert.messageText = "Could Not Scan Library"
                alert.informativeText = "Ambrosia could not read metadata.db in \"\(rootURL.lastPathComponent)\". "
                    + "Check that the library folder is connected and readable, then try again."
                alert.alertStyle = .warning
                _ = await WindowSheetPresenter.presentAlert(alert, for: self.libraryWindowController?.window)
                return

            case .success(let newEPUBs):
                guard !newEPUBs.isEmpty else {
                    progressController?.close()
                    self.importProgressController = nil
                    let alert = NSAlert()
                    alert.messageText = "Library Up to Date"
                    alert.informativeText = "No new EPUB files were found in \"\(rootURL.lastPathComponent)\"."
                    alert.alertStyle = .informational
                    _ = await WindowSheetPresenter.presentAlert(alert, for: self.libraryWindowController?.window)
                    return
                }

                let newCount = newEPUBs.count
                let sfx = newCount == 1 ? "" : "s"
                let alert = NSAlert()
                alert.messageText = "New Books Found"
                alert.informativeText = "Ambrosia found \(newCount) new EPUB file\(sfx) in \"\(rootURL.lastPathComponent)\". "
                    + "Would you like to add them to this library?"
                alert.addButton(withTitle: "Import Books")
                alert.addButton(withTitle: "Cancel")
                alert.alertStyle = .informational

                let handleAlertResponse = { (response: NSApplication.ModalResponse) in
                    if response == .alertFirstButtonReturn {
                        progressController?.startIngestion(folderURL: rootURL, epubs: newEPUBs, createDB: false) { [weak self] success in
                            self?.importProgressController = nil
                            if success {
                                Task {
                                    await self?.session.open(url: rootURL)
                                    await MainActor.run {
                                        self?.showLibraryWindow()
                                    }
                                }
                            }
                        }
                    } else {
                        progressController?.close()
                        self.importProgressController = nil
                    }
                }

                let response = await WindowSheetPresenter.presentAlert(alert, for: self.libraryWindowController?.window)
                handleAlertResponse(response)
            }
        }
    }

    // MARK: - Open from Finder / Dock & EPUB Import

    @MainActor
    func importBooksFromPanel() {
        guard session.activePath != nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Import EPUB Books"
        panel.message = "Select EPUB files or folders containing EPUBs to review and import."
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.epub]
        WindowSheetPresenter.presentPanel(panel, for: libraryWindowController?.window) { [weak self] response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            self?.presentImportTriage(urls: panel.urls)
        }
    }

    @MainActor
    func presentImportTriage(urls: [URL]) {
        guard session.activePath != nil else { return }
        showLibraryWindow()
        guard let hostController = libraryWindowController else { return }

        hostController.presentSwiftUISheet(
            EPUBImportConfirmationSheet(urls: urls, session: session) { [weak hostController] in
                hostController?.dismissAttachedSheet()
            },
            sizing: .resizable(
                min: NSSize(width: 760, height: 520),
                initial: NSSize(width: 780, height: 540)
            )
        )
    }

    /// Consolidated URL/file open handler (on macOS, implementing
    /// `application(_:open urls:)` supersedes `openFile:` and `openFiles:`).
    func application(_ application: NSApplication, open urls: [URL]) {
        var deepLinks: [URL] = []
        var epubURLs: [URL] = []
        var directoryURLs: [URL] = []

        for url in urls {
            if url.scheme?.lowercased() == "ambrosia" {
                deepLinks.append(url)
            } else if url.isFileURL {
                if url.pathExtension.lowercased() == "epub" {
                    epubURLs.append(url)
                } else {
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                        directoryURLs.append(url)
                    }
                }
            }
        }

        if !epubURLs.isEmpty {
            Task { @MainActor [weak self] in
                await self?.reopenTask?.value
                guard let self, self.session.activePath != nil else { return }
                self.presentImportTriage(urls: epubURLs)
            }
        }

        if let dirURL = directoryURLs.first {
            openLibraryAtURL(dirURL)
        }

        for link in deepLinks {
            Task { @MainActor [weak self] in
                await self?.reopenTask?.value
                guard let self else { return }
                await DeepLinkRouter.handle(link, appDelegate: self)
            }
        }
    }
}

// MARK: - Reader Menu Focus State & Controller

@MainActor
@Observable
final class ReaderMenuState {
    static let shared = ReaderMenuState()

    var isReaderFocused: Bool = false
    var canGoPreviousPage: Bool = false
    var canGoNextPage: Bool = false
    var canGoPreviousChapter: Bool = false
    var canGoNextChapter: Bool = false
    var isCurrentWorkLiked: Bool = false
    var isCurrentWorkInReadLater: Bool = false
    var isSeriesReader: Bool = false
    var seriesLikeState: SeriesLikeState = .none
    var seriesReadLaterState: SeriesLikeState = .none
    var libraryViewMode: LibraryViewMode = .list
    var hasSelectedLibraryBook: Bool = false
    var hasLibrarySelection: Bool = false
    var hasSelectedSeries: Bool = false
}

@MainActor
final class ReaderMenuController: NSObject {
    static let shared = ReaderMenuController()

    private var observers: [NSObjectProtocol] = []

    func startMonitoring() {
        guard observers.isEmpty else { return }

        let nc = NotificationCenter.default
        let notifications = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSApplication.didBecomeActiveNotification,
            NSApplication.didResignActiveNotification
        ]

        for note in notifications {
            observers.append(nc.addObserver(
                forName: note,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    AppDelegate.shared?.updateReaderMenuState()
                }
            })
        }

        AppDelegate.shared?.updateReaderMenuState()
    }

    func stopMonitoring() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }
}

extension ReaderHostContext {
    @MainActor
    static func live(from appDelegate: AppDelegate?, session overrideSession: LibrarySession? = nil) -> ReaderHostContext {
        let session = overrideSession ?? appDelegate?.session
        return ReaderHostContext(
            session: session,
            metaDB: session?.metaDB,
            library: session?.library,
            collectionStore: session?.collectionStore,
            libraryRootURL: session?.activeURL,
            updateReaderMenuState: { [weak appDelegate] in
                appDelegate?.updateReaderMenuState()
            },
            routeAO3Link: { [weak appDelegate] url, currentCalibreID, onOpenLocalBook in
                guard let appDelegate else { return }
                await DeepLinkRouter.routeAO3Link(
                    url,
                    currentCalibreID: currentCalibreID,
                    appDelegate: appDelegate,
                    onOpenLocalBook: onOpenLocalBook
                )
            },
            openBookWindow: { [weak appDelegate] book in
                appDelegate?.openReaderWindow(book: book)
            }
        )
    }
}

extension LibraryRouter {
    static func live(from appDelegate: AppDelegate) -> LibraryRouter {
        LibraryRouter(
            sessionProvider: { [weak appDelegate] in appDelegate?.session },
            libraryWindowControllerProvider: { [weak appDelegate] in appDelegate?.libraryWindowController },
            openReaderBookHandler: { [weak appDelegate] book in
                appDelegate?.openReaderWindow(book: book)
            },
            openReaderBookAnnotationHandler: { [weak appDelegate] book, annotation in
                appDelegate?.openReaderWindow(book: book, jumpToAnnotation: annotation)
            },
            openReaderBookSnippetHandler: { [weak appDelegate] book, snippet, query in
                appDelegate?.openReaderWindow(book: book, jumpToSnippet: snippet, searchQuery: query)
            },
            openReaderBookPassageHandler: { [weak appDelegate] book, passage, query in
                appDelegate?.openReaderWindow(book: book, jumpToPassage: passage, searchQuery: query)
            },
            openReaderTargetHandler: { [weak appDelegate] target in
                appDelegate?.openReaderWindow(target: target)
            },
            makeReaderHostContextHandler: { [weak appDelegate] session in
                ReaderHostContext.live(from: appDelegate, session: session)
            },
            revealBookInFinderHandler: { [weak appDelegate] book in
                appDelegate?.revealInFinder(book: book)
            },
            revealBooksInFinderHandler: { [weak appDelegate] books in
                appDelegate?.revealInFinder(books: books)
            },
            updateReaderMenuStateHandler: { [weak appDelegate] in
                appDelegate?.updateReaderMenuState()
            },
            presentImportTriageHandler: { [weak appDelegate] urls in
                appDelegate?.presentImportTriage(urls: urls)
            },
            chooseLibraryFolderHandler: { [weak appDelegate] in
                appDelegate?.chooseLibraryFolder()
            },
            openLibraryAtURLHandler: { [weak appDelegate] url, activate in
                appDelegate?.openLibraryAtURL(url, activateLibraryWindow: activate)
            },
            closeCurrentLibraryHandler: { [weak appDelegate] in
                appDelegate?.closeCurrentLibrary()
            },
            importBooksFromPanelHandler: { [weak appDelegate] in
                appDelegate?.importBooksFromPanel()
            },
            showLibraryWindowHandler: { [weak appDelegate] in
                appDelegate?.showLibraryWindow()
            },
            openLibraryFilterHandler: { [weak appDelegate] field, op, value in
                guard let appDelegate else { return }
                DeepLinkRouter.openLibraryFilter(field: field, op: op, value: value, appDelegate: appDelegate)
            }
        )
    }
}
