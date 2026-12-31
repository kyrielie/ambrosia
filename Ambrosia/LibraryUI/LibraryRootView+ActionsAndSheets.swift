import AmbrosiaShared
import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension LibraryRootView {

    // MARK: - Row Actions & Mutations

    func removeFromCollection(named collectionName: String, calibreIDs: [Int]) {
        CollectionAssignment.removeFromCollection(
            named: collectionName, calibreIDs: calibreIDs, session: session
        ) {
            await displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func toggleLike(for book: CalibreBook) {
        CollectionAssignment.toggleLiked(calibreIDs: [book.id], session: session) {
            await displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func toggleLike(for series: SeriesGroup) {
        CollectionAssignment.toggleLiked(series: series, session: session) {
            await displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func toggleReadLater(for book: CalibreBook) {
        CollectionAssignment.toggleReadLater(calibreIDs: [book.id], session: session) {
            await displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func toggleReadLater(for series: SeriesGroup) {
        CollectionAssignment.toggleReadLater(series: series, session: session) {
            await displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func open(_ books: [CalibreBook]) {
        for book in books {
            AppDelegate.shared?.openReaderWindow(book: book)
        }
    }

    func addToReadLater(_ books: [CalibreBook]) {
        let ids = books.map(\.id)
        guard !ids.isEmpty else { return }
        CollectionAssignment.toggleReadLater(
            calibreIDs: ids,
            session: session,
            desiredState: true
        ) {
            await displayController.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func skip(_ books: [CalibreBook]) {
        let ids = books.map(\.id)
        guard !ids.isEmpty else { return }
        let targetStore = session.collectionStore
        let prevSkipped = session.cachedSkippedIDs
        let prevExplicitRL = session.explicitReadLaterIDs
        let prevEffectiveRL = session.effectiveReadLaterIDs

        session.cachedSkippedIDs.formUnion(ids)
        session.explicitReadLaterIDs.subtract(ids)
        session.effectiveReadLaterIDs.subtract(ids)
        session.bumpVisibilityVersion()
        session.bumpCollectionVersion()

        Task { @MainActor in
            do {
                try await targetStore?.skip(calibreIDs: ids)
                guard session.collectionStore === targetStore else { return }
                await displayController.refreshVisibilitySnapshots(resetPage: false)
            } catch {
                if session.collectionStore === targetStore {
                    session.cachedSkippedIDs = prevSkipped
                    session.explicitReadLaterIDs = prevExplicitRL
                    session.effectiveReadLaterIDs = prevEffectiveRL
                    session.bumpVisibilityVersion()
                    session.bumpCollectionVersion()
                    await displayController.refreshVisibilitySnapshots(resetPage: false)
                }
                let alert = NSAlert()
                alert.messageText = "Could Not Skip Works"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                await WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    func markRead(_ books: [CalibreBook]) {
        CollectionAssignment.markRead(calibreIDs: books.map(\.id), session: session) {
            displayController.refreshBookStates()
        }
    }

    func resetProgress(_ books: [CalibreBook]) {
        CollectionAssignment.resetProgress(calibreIDs: books.map(\.id), session: session) {
            displayController.refreshBookStates()
        }
    }

    // MARK: - Footer & Pagination

    var footer: some View {
        HStack(spacing: 16) {
            Button {
                displayController.previousPage()
            } label: {
                Label("Previous", systemImage: "chevron.left")
            }
            .disabled(!displayController.hasPreviousPage)
            .buttonStyle(.borderless)
            .help("Previous Page (⌃⌘←)")
            Spacer()
            if session.isOpen {
                HStack(spacing: 10) {
                    if displayController.shouldGroupSeriesRows {
                        if let total = displayController.visibleTotalCount {
                            let totalPages = max(1, Int(ceil(Double(total) / Double(displayController.pageSize))))
                            Text("Page \(displayController.offsetState.currentPage + 1) of \(totalPages)")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            Text("\(displayController.items.count) item\(displayController.items.count == 1 ? "" : "s") on this page")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    } else {
                        let start = displayController.books.isEmpty ? 0 : displayController.offsetState.currentPage * displayController.pageSize + 1
                        let end   = displayController.offsetState.currentPage * displayController.pageSize + displayController.books.count
                        Text("\(start)–\(end) of \(displayController.visibleTotalCount ?? displayCount)").font(.callout).foregroundStyle(.secondary)
                    }
                    let showingHidden = !prefs.hideBlockedBooks && !session.cachedBlockedIDs.isEmpty
                    if !prefs.showFilterRibbon && (toolbarState.hasActiveFilter || displayController.activeFullTextPhrase != nil || showingHidden) {
                        Button {
                            prefs.showFilterRibbon = true
                        } label: {
                            Label("Show Filters", systemImage: "line.3.horizontal.decrease.circle")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help("Show Filter Ribbon (⌃⌘F)")
                    }
                }
            }
            Spacer()
            Button {
                displayController.nextPage()
            } label: {
                HStack(spacing: 4) {
                    Text("Next")
                    Image(systemName: "chevron.right")
                }
            }
            .disabled(!displayController.hasNextPage)
            .buttonStyle(.borderless)
            .help("Next Page (⌃⌘→)")
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(libraryBGColor)
    }

    // MARK: - Empty States

    var emptyLibraryState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "books.vertical")
                .font(.system(size: 56))
                .foregroundStyle(.tertiary)
            Text("No Library Open")
                .font(.title2.weight(.semibold))
            Text("Open an existing Calibre library or select a folder of EPUB files to get started.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("Open Library…") {
                AppDelegate.shared?.chooseLibraryFolder()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 4)

            let recents = LibraryRegistry.shared.knownPaths.filter { LibraryRegistry.shared.isValid($0) }
            if !recents.isEmpty {
                VStack(spacing: 8) {
                    Text("Recent Libraries")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .padding(.top, 16)

                    ForEach(recents.prefix(3), id: \.self) { path in
                        Button {
                            AppDelegate.shared?.openLibraryAtURL(URL(fileURLWithPath: path))
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder")
                                Text(LibraryRegistry.shared.displayName(for: path))
                            }
                            .font(.callout)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preventInitialButtonFocus()
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: NSURL.self) { item, _ in
                guard let url = item as? URL else { return }
                Task { @MainActor in
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                        AppDelegate.shared?.openLibraryAtURL(url)
                    }
                }
            }
            return true
        }
    }

    var disconnectedVolumeState: some View {
        let volName = session.disconnectedVolumeName ?? "External Drive"
        return VStack(spacing: 16) {
            Spacer()
            Image(systemName: "externaldrive.badge.xmark")
                .font(.system(size: 56))
                .foregroundStyle(.orange)
            Text("Drive Disconnected")
                .font(.title2.weight(.semibold))
            Text("The library is located on \"\(volName)\" which is currently disconnected. Reconnect the drive to resume reading.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            HStack(spacing: 12) {
                Button("Open Another Library…") {
                    AppDelegate.shared?.chooseLibraryFolder()
                }
                .buttonStyle(.borderedProminent)

                Button("Locate Library…") {
                    locateMissingLibrary()
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preventInitialButtonFocus()
    }

    var missingLibraryState: some View {
        let libName = session.missingLibraryName ?? "Library"
        let path = session.activePath ?? ""
        return VStack(spacing: 16) {
            Spacer()
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 56))
                .foregroundStyle(.orange)
            Text("Library Not Found")
                .font(.title2.weight(.semibold))
            Text("Ambrosia could not find \"\(libName)\" at:\n\(path)\n\nThe folder may have been moved, renamed, or deleted.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            HStack(spacing: 12) {
                Button("Locate Library…") {
                    locateMissingLibrary()
                }
                .buttonStyle(.borderedProminent)

                Button("Choose Another Library…") {
                    AppDelegate.shared?.chooseLibraryFolder()
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preventInitialButtonFocus()
    }

    func locateMissingLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Library"
        panel.message = "Locate the moved or renamed library folder."

        let currentPath = session.activePath
        WindowSheetPresenter.presentPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            if let currentPath {
                let oldHash = Ambrosia.libraryHash(for: URL(fileURLWithPath: currentPath))
                do {
                    try LibraryIndexManager.shared.relink(oldHash: oldHash, newLibraryURL: url)
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Could Not Re-link Library"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    WindowSheetPresenter.presentAlert(alert)
                }
            }
            AppDelegate.shared?.openLibraryAtURL(url)
        }
    }

    var loadingState: some View {
        VStack(spacing: 12) {
            Spacer(); ProgressView(); Text("Loading…").foregroundStyle(.secondary); Spacer()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var emptyBooksState: some View {
        let hiddenBySettings = session.totalCount > 0
        return VStack(spacing: 10) {
            Spacer()
            Image(systemName: "books.vertical").font(.system(size: 40)).foregroundStyle(.quaternary)
            Text(hiddenBySettings ? "All works are hidden by your settings" : "This library has no works")
                .font(.title3).foregroundStyle(.secondary)
            if hiddenBySettings {
                Button("Open Library Settings…") { PreferencesWindowController.show(tab: .library) }
            } else {
                Button("Import Books…") { AppDelegate.shared?.importBooksFromPanel() }
                    .buttonStyle(.borderedProminent)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var noResultsState: some View {
        let hasActiveFilters = !toolbarState.searchText.isEmpty || !toolbarState.filterExpression.isEmpty
        return VStack(spacing: 10) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(.system(size: 36))
                .foregroundStyle(.quaternary)
            Text("No matching works")
                .font(.title3)
                .foregroundStyle(.secondary)
            if hasActiveFilters {
                Button("Clear Filters") {
                    toolbarState.searchText = ""
                    displayController.clearAllFilters()
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Sheets & Export Presentation

    func attachSheets<V: View>(to view: V) -> some View {
        view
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
                if toolbarState.triggerEPUBExport {
                    toolbarState.triggerEPUBExport = false
                    guard let libraryRoot = session.library?.root else { return }
                    Task { @MainActor in
                        let rows = await ExportManager.buildExportRows(
                            currentPageBooks: displayController.books,
                            session: session,
                            filterResult: toolbarState.activeFilterResult,
                            toolbarState: toolbarState
                        )
                        let count = rows.count
                        guard count > 0 else {
                            let alert = NSAlert()
                            alert.messageText = "Nothing to Export"
                            alert.informativeText = "No matching EPUBs found with the current filter."
                            _ = await WindowSheetPresenter.presentAlert(alert)
                            return
                        }

                        let confirm = NSAlert()
                        confirm.messageText = "Export \(count) EPUB\(count == 1 ? "" : "s")?"
                        confirm.informativeText = "This will copy \(count) EPUB file\(count == 1 ? "" : "s") " +
                            "to a folder you choose. Large libraries may take a minute."
                        confirm.addButton(withTitle: "Export")
                        confirm.addButton(withTitle: "Cancel")
                        guard await WindowSheetPresenter.presentAlert(confirm) == .alertFirstButtonReturn else { return }

                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.canCreateDirectories = true
                        panel.prompt = "Choose Export Folder"
                        guard await WindowSheetPresenter.presentPanel(panel) == .OK, let destination = panel.url else { return }

                        let progressAlert = NSAlert()
                        progressAlert.messageText = "Exporting EPUBs…"
                        progressAlert.informativeText = "Copying 0 of \(count)"
                        let okButton = progressAlert.addButton(withTitle: "OK")
                        okButton.isEnabled = false
                        let cancelButton = progressAlert.addButton(withTitle: "Cancel")
                        let progressBar = NSProgressIndicator()
                        progressBar.style = .bar
                        progressBar.isIndeterminate = false
                        progressBar.minValue = 0
                        progressBar.maxValue = Double(count)
                        progressBar.doubleValue = 0
                        progressBar.frame = NSRect(x: 0, y: 0, width: 300, height: 20)
                        progressAlert.accessoryView = progressBar

                        var exportTask: Task<Void, Never>?
                        let win = AppDelegate.shared?.libraryWindowController?.window ?? NSApp.mainWindow ?? NSApp.keyWindow
                        exportLogger.info("Starting EPUB export UI session. Target window resolved: \(win != nil)")
                        if let win {
                            if let existingSheet = win.attachedSheet {
                                exportLogger.warning("Dismissing pre-existing sheet before attaching export progress sheet")
                                win.endSheet(existingSheet)
                            }
                            progressAlert.beginSheetModal(for: win) { response in
                                if response == .alertSecondButtonReturn {
                                    exportTask?.cancel()
                                }
                                exportLogger.info("Export progress sheet callback invoked (dismissed)")
                            }
                        }
                        let task = Task {
                            let ao3Map = LibraryQueryHelpers.indexed(rows.compactMap { row in
                                row.ao3.map { (row.book.id, $0) }
                            })
                            let seriesEntriesByBook = await LibraryEPUBExportCoordinator.visibleSeriesEntries(
                                for: rows.map(\.book.id),
                                groupBySeries: toolbarState.groupBySeries,
                                session: session
                            )
                            guard !Task.isCancelled else { return }
                            let (copied, skipped) = await ExportManager.exportEPUBs(
                                books: rows.map(\.book),
                                libraryRoot: libraryRoot,
                                options: ExportManager.ExportEPUBsOptions(
                                    destination: destination,
                                    ao3Map: ao3Map,
                                    groupBySeries: toolbarState.groupBySeries,
                                    seriesEntries: seriesEntriesByBook
                                ),
                                progress: { done in
                                    Task { @MainActor in
                                        progressBar.doubleValue = Double(done)
                                        progressAlert.informativeText = "Copying \(done) of \(count)"
                                    }
                                }
                            )
                            guard !Task.isCancelled else { return }

                            await MainActor.run {
                                exportLogger.info("Export completed (\(copied) copied, \(skipped.count) skipped). Updating alert in-place.")
                                if skipped.isEmpty {
                                    progressAlert.messageText = "Export Complete"
                                    let sfx = copied == 1 ? "" : "s"
                                    progressAlert.informativeText = "Successfully exported \(copied) EPUB\(sfx) to:\n\(destination.path)"
                                    progressAlert.alertStyle = .informational
                                } else {
                                    progressAlert.messageText = "Export Finished with Warnings"
                                    let skippedList = skipped.prefix(8).joined(separator: "\n")
                                    let more = skipped.count > 8 ? "\n… and \(skipped.count - 8) more." : ""
                                    let sfx = copied == 1 ? "" : "s"
                                    progressAlert.informativeText = "Copied \(copied) EPUB\(sfx).\n\nCould not copy:\n\(skippedList)\(more)"
                                    progressAlert.alertStyle = .warning
                                }
                                progressBar.isHidden = true
                                cancelButton.isEnabled = false
                                okButton.isEnabled = true
                                okButton.keyEquivalent = "\r"
                            }
                        }
                        exportTask = task
                        await task.value
                    }
                }
            }
    }
}

struct RowCardStyleModifier: ViewModifier {
    let useInsetCards: Bool
    let showCardBorder: Bool
    let rowDensity: RowDensity
    let cornerRadius: CGFloat
    let background: Color
    let hairlineColor: Color

    func body(content: Content) -> some View {
        let base = content
            .padding(.horizontal, 16)
            .padding(.vertical, rowDensity.rowVerticalPadding)
            .background(background)

        if useInsetCards {
            base
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                .overlay {
                    if showCardBorder {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .stroke(hairlineColor.opacity(0.85), lineWidth: 0.5)
                    }
                }
                .padding(.horizontal, 12)
        } else {
            base
        }
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        self.target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func invoke() {
        handler()
    }
}
