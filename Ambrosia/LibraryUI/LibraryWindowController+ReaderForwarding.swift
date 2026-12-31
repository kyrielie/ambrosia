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
        guard let toolbarState,
              let session,
              let displayController = libraryViewController?.displayController else { return }
        presentSwiftUISheet(
            FilterDrawerView(
                expression: Binding(
                    get: { toolbarState.filterExpression },
                    set: { toolbarState.filterExpression = $0 }
                ),
                onApply: {
                    displayController.applyFilterRules()
                },
                onClear: {
                    if toolbarState.filterExpression.hasCompleteRules {
                        displayController.applyFilterRules()
                    } else {
                        displayController.clearAllFilters()
                    }
                },
                onDismiss: { [weak self] in
                    self?.toolbarState?.showFilterDrawer = false
                    self?.dismissAttachedSheet()
                }
            )
            .environment(toolbarState)
            .environment(session),
            onEnd: { [weak self] in
                self?.toolbarState?.showFilterDrawer = false
            }
        )
    }

    @MainActor
    func showCollectionsSheet() {
        guard let session else { return }
        CollectionsWindowController.show(session: session) { [weak self] collectionName in
            guard let self else { return }
            let lvc = self.libraryViewController ?? (self.contentViewController as? LibraryViewController)
            lvc?.displayController.addOrReplaceRule(
                FilterRule(field: .collection, op: .equals, value: collectionName)
            )
        }
    }

    @MainActor
    func showReadingGoalSheet() {
        guard let session else { return }
        ReadingGoalWindowController.show(session: session)
    }

    @MainActor
    func showActivityWindow() {
        guard let session else { return }
        ActivityWindowController.show(
            session: session,
            onApplySearch: { [weak self] searchText, filterExpression in
                guard let self, let toolbarState = self.toolbarState else { return }
                toolbarState.searchText = searchText
                toolbarState.filterExpression = filterExpression
                let lvc = self.libraryViewController ?? (self.contentViewController as? LibraryViewController)
                lvc?.displayController.applyFilterRules()
                self.window?.makeKeyAndOrderFront(nil)
            },
            onFilterTag: { [weak self] tagValue, field in
                guard let self else { return }
                let lvc = self.libraryViewController ?? (self.contentViewController as? LibraryViewController)
                lvc?.displayController.addOrReplaceRule(
                    FilterRule(field: field, op: .equals, value: tagValue)
                )
                self.window?.makeKeyAndOrderFront(nil)
            }
        )
    }

    @MainActor
    func showErrorLogSheet() {
        guard let session else { return }
        presentSwiftUISheet(
            ErrorLogView(
                onDismiss: { [weak self] in
                    self?.dismissAttachedSheet()
                }
            )
            .environment(session)
        )
    }
    @objc func triggerCSVExport() { toolbarState?.triggerExport      = true }
    @objc func triggerEPUBExport() { toolbarState?.triggerEPUBExport  = true }
    @objc func triggerAnnotationExport() { toolbarState?.triggerAnnotationExport = true }
    @objc func showDuplicateManager() {
        LibraryHealthWindowController.show(tab: .duplicates)
    }

    @objc func showLibraryHealth() {
        LibraryHealthWindowController.show()
    }
    @objc func showRSSPanel() {
        guard let session else { return }

        if session.feedServer?.isRunning == true {
            // Server already running — go straight to Manage Feeds.
            guard let feedServer = session.feedServer else { return }
            showManageFeedsSheet(feedServer: feedServer)
        } else {
            // Show the warning/confirmation sheet before starting.
            showRSSWarningSheet()
        }
    }

    @MainActor
    func showRSSWarningSheet() {
        presentSwiftUISheet(
            RSSPublishWarningView(
                onPublish: { [weak self] in
                    guard let self, let session = self.session else { return }
                    self.dismissAttachedSheet()
                    Task { @MainActor in
                        await session.startFeedServerAndWaitUntilListening()
                        guard let feedServer = session.feedServer else { return }
                        self.showManageFeedsSheet(feedServer: feedServer)
                    }
                },
                onCancel: { [weak self] in
                    self?.dismissAttachedSheet()
                }
            )
        )
    }

    @MainActor
    func showManageFeedsSheet(feedServer: LocalFeedServer) {
        Task { @MainActor [weak self] in
            let collections = await feedServer.collectionList()
            guard let self, self.window?.isVisible == true, self.window?.attachedSheet == nil else { return }
            let baseURL = feedServer.localNetworkURLSync ?? "http://localhost:\(feedServer.port)"
            let libHash = self.session?.activePath.map { libraryHash(for: URL(fileURLWithPath: $0)) } ?? ""
            let snapshot = CurrentSearchSnapshot.load(libraryHash: libHash)

            self.presentSwiftUISheet(
                ManageFeedsView(
                    collections: collections,
                    baseURL: baseURL,
                    hasSearchSnapshot: snapshot != nil,
                    snapshotLabel: snapshot?.label,
                    onPublishSearch: { [weak self] in
                        Task { await self?.publishCurrentSearchSnapshot() }
                    },
                    onExportOPML: { [weak self] anchorView in
                        guard let self else { return }
                        self.exportOPML(feedServer: feedServer, anchorView: anchorView)
                    },
                    onSaveOPML: { [weak self] in
                        guard let self else { return }
                        self.saveOPML(feedServer: feedServer)
                    },
                    onStopServer: { [weak self] in
                        self?.dismissAttachedSheet()
                        self?.session?.stopFeedServer()
                        self?.refreshExportMenu()
                    },
                    onDone: { [weak self] in
                        self?.dismissAttachedSheet()
                    }
                )
            )
        }
    }

    /// Builds the calibre IDs and label for the current search, writing a
    /// frozen snapshot to UserDefaults so `/feed/search.xml` serves it.
    /// Called from ManageFeedsView when the user clicks "Publish Current Search".
    func publishCurrentSearchSnapshot() async {
        guard let session else { return }
        let label: String
        if let ts = toolbarState, !ts.searchText.isEmpty {
            label = ts.searchText
        } else if let ts = toolbarState, ts.filterExpression.hasCompleteRules {
            label = FilterSummary.humanReadable(expression: ts.filterExpression)
        } else {
            label = "All books"
        }
        let ids: [Int]
        if let result = toolbarState?.activeFilterResult {
            if result.isSQLBacked {
                let searchQuery = toolbarState?.searchText.isEmpty == false
                    ? SearchQueryParser.parse(toolbarState?.searchText ?? "")
                    : SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: [])
                ids = await session.library?.fetchAllMatchingIDs(query: searchQuery, filter: toolbarState?.filterExpression, restrictIDs: nil) ?? []
            } else {
                ids = result.calibreIDs
            }
        } else {
            let searchQuery = toolbarState?.searchText.isEmpty == false
                ? SearchQueryParser.parse(toolbarState?.searchText ?? "")
                : SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: [])
            ids = await session.library?.fetchAllMatchingIDs(query: searchQuery, filter: nil, restrictIDs: nil) ?? []
        }
        let libHash = session.activePath.map { libraryHash(for: URL(fileURLWithPath: $0)) } ?? ""
        // §SeriesGrouping Phase 3: this is the same fetchAllMatchingIDs raw
        // result the paging methods used to publish ungrouped — a match on
        // a non-leading series member would previously publish that one
        // book with no series context, instead of the whole series. Expand
        // it the same way Phase 1 does for the in-app paging paths, so
        // /feed/search.xml's grouping (in groupedDisplayUnits) has the full
        // membership to work with once it also switches to this ID set's
        // expanded form.
        let expandedIDs = await SeriesMatchExpansion.expand(
            matchedIDs: ids,
            shouldGroupSeriesRows: toolbarState?.groupBySeries ?? false,
            filter: toolbarState?.filterExpression,
            library: session.library,
            metaDB: session.metaDB
        )
        CurrentSearchSnapshot.publish(calibreIDs: expandedIDs, label: label, libraryHash: libHash)
    }

    /// Exports all collection feeds (plus the daily-story and current-search
    /// feeds, when applicable) as an OPML file and presents the system share
    /// sheet so the user can AirDrop, email, or otherwise send it.
    ///
    /// `anchorView` is the actual "Share OPML…" `NSButton` (see
    /// `OPMLShareAnchorButton` in RSSPublishView.swift) — anchoring to the
    /// Manage Feeds sheet's whole content view previously positioned the
    /// popover at the sheet's corner instead of over the button; anchoring to
    /// the button itself fixes the position while keeping the earlier fix
    /// (using the sheet's own view, not `self.window`'s, so the picker
    /// doesn't render beneath the active sheet).
    @MainActor
    func exportOPML(feedServer: LocalFeedServer, anchorView: NSView) {
        Task { @MainActor in
            guard let tmp = await writeOPMLToTemporaryFile(feedServer: feedServer) else { return }
            let picker = NSSharingServicePicker(items: [tmp as NSURL])
            picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        }
    }

    /// Exports all collection feeds as an OPML file via a save panel, so the
    /// user can put it wherever they like on disk without going through the
    /// system share sheet at all.
    @MainActor
    func saveOPML(feedServer: LocalFeedServer) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "opml") ?? .xml]
        panel.nameFieldStringValue = "ambrosia-feeds.opml"
        panel.message = "Choose a location to save the OPML export."
        panel.prompt = "Save"

        guard let sheetWindow = window?.attachedSheet else {
            panel.begin { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                Task { @MainActor in await self?.writeOPML(feedServer: feedServer, to: url) }
            }
            return
        }
        panel.beginSheetModal(for: sheetWindow) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await self?.writeOPML(feedServer: feedServer, to: url) }
        }
    }

    /// Shared OPML-generation + write-with-alert-on-failure, used by both
    /// `saveOPML` (writes directly to the user-chosen `url`) and `exportOPML`
    /// (writes to a temp file first, since the share sheet needs a file URL).
    /// Returns `true` on success.
    @discardableResult
    @MainActor
    func writeOPML(feedServer: LocalFeedServer, to url: URL) async -> Bool {
        let baseURL = feedServer.localNetworkURLSync ?? "http://localhost:\(feedServer.port)"
        let opml = await feedServer.generateOPML(baseURL: baseURL)
        do {
            try opml.write(to: url, atomically: true, encoding: .utf8)
            return true
        } catch {
            #if DEBUG
            print("OPML export failed: \(error)")
            #endif
            let alert = NSAlert()
            alert.messageText = "Export Failed"
            alert.informativeText = "The OPML file could not be written: \(error.localizedDescription)"
            _ = await WindowSheetPresenter.presentAlert(alert, for: window)
            return false
        }
    }

    @MainActor
    func writeOPMLToTemporaryFile(feedServer: LocalFeedServer) async -> URL? {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-feeds.opml")
        return await writeOPML(feedServer: feedServer, to: tmp) ? tmp : nil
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
