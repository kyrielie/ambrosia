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
    private(set) var reopenTask: Task<Void, Never>?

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

    func reloadCurrentLibrary() {
        if let lvc = libraryWindowController?.contentViewController as? LibraryViewController {
            Task { @MainActor in
                await lvc.displayController.refreshVisibilitySnapshots(resetPage: false)
            }
        }
    }

    func closeCurrentLibrary() {
        ToolWindowManager.shared.closeAll()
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
}
