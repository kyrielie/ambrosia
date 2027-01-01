import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Embedded Reader Action Forwarding

extension LibraryWindowController {

    // MARK: - Embedded Reader Action Forwarding

    @objc func toggleReadingMode(_ sender: Any?) {
        currentReaderVC?.toggleReadingMode(sender)
    }

    @objc func addAnnotation(_ sender: Any?) {
        currentReaderVC?.addAnnotation(sender)
    }

    @objc func toggleFindBarAction(_ sender: Any?) {
        currentReaderVC?.toggleFindBarAction(sender)
    }

    @objc func findNextAction(_ sender: Any?) {
        currentReaderVC?.findNextAction(sender)
    }

    @objc func findPreviousAction(_ sender: Any?) {
        currentReaderVC?.findPreviousAction(sender)
    }

    @objc func toggleLikeCurrentWork(_ sender: Any?) {
        if let currentReaderVC {
            currentReaderVC.toggleLikeCurrentWork(sender)
        } else if let book = currentSelectedBook, let session {
            CollectionAssignment.toggleLiked(calibreIDs: [book.id], session: session)
        }
    }

    @objc func toggleReadLaterCurrentWork(_ sender: Any?) {
        if let currentReaderVC {
            currentReaderVC.toggleReadLaterCurrentWork(sender)
        } else if let book = currentSelectedBook, let session {
            CollectionAssignment.toggleReadLater(calibreIDs: [book.id], session: session)
        }
    }

    @objc func goToNextPageAction(_ sender: Any?) {
        currentReaderVC?.goToNextPageAction(sender)
    }

    @objc func goToPreviousPageAction(_ sender: Any?) {
        currentReaderVC?.goToPreviousPageAction(sender)
    }

    @objc func nextChapterAction(_ sender: Any?) {
        currentReaderVC?.nextChapterAction(sender)
    }

    @objc func previousChapterAction(_ sender: Any?) {
        currentReaderVC?.previousChapterAction(sender)
    }

    @objc func goToBeginningOfWorkAction(_ sender: Any?) {
        currentReaderVC?.goToBeginningOfWorkAction(sender)
    }

    @objc func goToEndOfWorkAction(_ sender: Any?) {
        currentReaderVC?.goToEndOfWorkAction(sender)
    }

    @objc func showCollections() { showCollectionsSheet() }
    @objc func showReadingGoal() { showReadingGoalSheet() }
    @objc func showActivity() { showActivityWindow() }
    @objc func showErrorLog() { showErrorLogSheet() }

    func startObservingFilterDrawer() {
        withObservationTracking {
            _ = toolbarState?.showFilterDrawer
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.toolbarState?.showFilterDrawer == true {
                    self.showFilterDrawerSheet()
                } else {
                    self.dismissAttachedSheet()
                }
                self.startObservingFilterDrawer()
            }
        }
    }

    @MainActor
    func showFilterDrawerSheet() {
        LibrarySheetCoordinator.showFilterDrawerSheet(on: self)
    }

    @MainActor
    func showCollectionsSheet() {
        LibrarySheetCoordinator.showCollectionsSheet(on: self)
    }

    @MainActor
    func showReadingGoalSheet() {
        LibrarySheetCoordinator.showReadingGoalSheet(on: self)
    }

    @MainActor
    func showActivityWindow() {
        LibrarySheetCoordinator.showActivityWindow(on: self)
    }

    @MainActor
    func showErrorLogSheet() {
        LibrarySheetCoordinator.showErrorLogSheet(on: self)
    }

    @objc func triggerCSVExport() { toolbarState?.triggerExport = true }
    @objc func triggerEPUBExport() { toolbarState?.triggerEPUBExport = true }
    @objc func triggerAnnotationExport() { toolbarState?.triggerAnnotationExport = true }
    @objc func showDuplicateManager() {
        LibraryHealthWindowController.show(tab: .duplicates)
    }

    @objc func showLibraryHealth() {
        LibraryHealthWindowController.show()
    }

    @objc func showRSSPanel() {
        LibrarySheetCoordinator.showRSSPanel(on: self)
    }

    @MainActor
    func showRSSWarningSheet() {
        LibrarySheetCoordinator.showRSSWarningSheet(on: self)
    }

    @MainActor
    func showManageFeedsSheet(feedServer: LocalFeedServer) {
        LibrarySheetCoordinator.showManageFeedsSheet(on: self, feedServer: feedServer)
    }

    /// Builds the calibre IDs and label for the current search, writing a
    /// frozen snapshot to UserDefaults so `/feed/search.xml` serves it.
    func publishCurrentSearchSnapshot() async {
        await OPMLFeedExporter.publishCurrentSearchSnapshot(
            session: session,
            toolbarState: toolbarState
        )
    }

    @MainActor
    func exportOPML(feedServer: LocalFeedServer, anchorView: NSView) {
        OPMLFeedExporter.exportOPML(
            feedServer: feedServer,
            anchorView: anchorView,
            presentingAlertsOn: window
        )
    }

    @MainActor
    func saveOPML(feedServer: LocalFeedServer) {
        OPMLFeedExporter.saveOPML(feedServer: feedServer, window: window)
    }

    @discardableResult
    @MainActor
    func writeOPML(feedServer: LocalFeedServer, to url: URL) async -> Bool {
        await OPMLFeedExporter.writeOPML(
            feedServer: feedServer,
            to: url,
            presentingAlertsOn: window
        )
    }

    @MainActor
    func writeOPMLToTemporaryFile(feedServer: LocalFeedServer) async -> URL? {
        await OPMLFeedExporter.writeOPMLToTemporaryFile(
            feedServer: feedServer,
            presentingAlertsOn: window
        )
    }

    @objc func reshuffleSort() {
        Task { @MainActor [weak self] in
            await self?.session?.library?.reshuffleRandom()
            // Toggle reshuffleToken to trigger reload in both views
            self?.toolbarState?.reshuffleToken.toggle()
        }
    }

    @objc func sortMenuItemSelected(_ sender: NSMenuItem) {
        guard let field = sender.representedObject as? SortField else { return }
        toolbarState?.sortField = field
    }
    @objc func setSortAscending() { toolbarState?.ascending = true  }
    @objc func setSortDescending() { toolbarState?.ascending = false }

    @objc func viewModeSegmentChanged(_ sender: NSSegmentedControl) {
        switch sender.selectedSegment {
        case 1:  toolbarState?.viewMode = .email
        default: toolbarState?.viewMode = .list
        }
    }
}
