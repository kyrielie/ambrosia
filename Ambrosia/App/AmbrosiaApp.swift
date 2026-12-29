import SwiftUI
import AppKit

@main
struct AmbrosiaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var readerMenuState = ReaderMenuState.shared

    let session = LibrarySession()

    init() {
        appDelegate.session = session
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            let activeSession = session
            Task {
                await WidgetLoopbackServer.shared.setActionHandler { request in
                    let handled = await MainActor.run {
                        guard activeSession.activeLibraryHash == request.libraryHash else { return false }
                        switch request.action {
                        case .toggleLike:
                            CollectionAssignment.toggleLiked(
                                calibreIDs: [request.calibreID],
                                session: activeSession,
                                desiredState: request.desiredState
                            )
                        case .toggleReadLater:
                            CollectionAssignment.toggleReadLater(
                                calibreIDs: [request.calibreID],
                                session: activeSession,
                                desiredState: request.desiredState
                            )
                        }
                        return true
                    }
                    guard handled else { return nil }
                    await WidgetSnapshotWriter.shared.flushNow(
                        session: activeSession,
                        affectedKinds: [WidgetKindID.randomBook, WidgetKindID.readLater],
                        force: true
                    )
                    return await WidgetLoopbackServer.shared.latestPayload()
                }
                await WidgetLoopbackServer.shared.start()
            }
        }
    }

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .environment(session)
        .commands {
            // ── Ambrosia → Settings… (⌘,) ────────────────────────────────
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    PreferencesWindowController.show()
                }
                .keyboardShortcut(",", modifiers: [.command])
            }

            CommandGroup(replacing: .help) {
                Button("Search & Keyboard Reference…") {
                    DocumentationWindowController.show(session: session)
                }
                .keyboardShortcut("?", modifiers: [.command])

                Divider()

                Button("Ambrosia Help") {
                    if let url = URL(string: "https://github.com/kyrielie/ambrosia") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }

            // Dead menu items: no NSDocument (no Save/Save As/Revert target),
            // no NSPrintOperation usage anywhere (no Print target), and the
            // app's real find is a hand-rolled WKWebView.find(...) under
            // Reader ▸ Find — this drops AppKit's unused NSTextFinder-backed
            // Edit ▸ Find submenu so there isn't a second, dead Find sitting
            // next to the working one.
            CommandGroup(replacing: .saveItem) { }
            CommandGroup(replacing: .printItem) { }

            CommandGroup(after: .pasteboard) {
                Divider()

                Menu("Find") {
                    Button("Find…") {
                        if let readerWindow = NSApp.keyWindow?.windowController as? ReaderWindowController {
                            readerWindow.readerViewController?.performFindAction(nil)
                        } else if let libraryWindow = NSApp.keyWindow?.windowController as? LibraryWindowController,
                                  libraryWindow.toolbarStateForCommands?.viewMode == .email,
                                  let rvc = libraryWindow.currentReaderVC {
                            rvc.performFindAction(nil)
                        } else {
                            AppDelegate.shared?.libraryWindowController?.focusSearchField(nil)
                        }
                    }
                    .keyboardShortcut("f", modifiers: [.command])

                    Button("Search Library Body Text…") {
                        FTSSearchResultsWindowController.show()
                    }
                    .disabled(
                        !(
                            (AppDelegate.shared?.session.hasFulltextIndex == true
                             && ReaderPreferences.shared.enableFullTextSearch)
                            || AppDelegate.shared?.session.hasPassageIndex == true
                        )
                    )

                    Button("Find Next") {
                        NSApp.sendAction(#selector(ReaderViewController.findNextAction(_:)),
                                         to: nil, from: nil)
                    }
                    .disabled(!readerMenuState.isReaderFocused)

                    Button("Find Previous") {
                        NSApp.sendAction(#selector(ReaderViewController.findPreviousAction(_:)),
                                         to: nil, from: nil)
                    }
                    .disabled(!readerMenuState.isReaderFocused)
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("Open Library…") {
                    AppDelegate.shared?.chooseLibraryFolder()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Scan Library for New Books…") {
                    AppDelegate.shared?.scanLibraryForNewBooks()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(session.activePath == nil)

                Button("Import Books…") {
                    AppDelegate.shared?.importBooksFromPanel()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(session.activePath == nil)

                Menu("Recent Libraries") {
                    RecentLibrariesMenuContent(session: session)
                }

                Button("Close Library") {
                    AppDelegate.shared?.closeCurrentLibrary()
                }
                .disabled(session.activePath == nil)

                Divider()

                Button("Open in External Reader") {
                    AppDelegate.shared?.openCurrentOrSelectedInExternalReader()
                }
                .disabled(session.activePath == nil || (!readerMenuState.isReaderFocused && !readerMenuState.hasSelectedLibraryBook))

                Button("Reveal in Finder") {
                    AppDelegate.shared?.revealCurrentOrLibraryInFinder()
                }
                .disabled(session.activePath == nil)

                Divider()

                Menu("Export") {
                    Button("Export EPUBs…") {
                        AppDelegate.shared?.libraryWindowController?.triggerEPUBExport()
                    }
                    Button("Export CSV…") {
                        AppDelegate.shared?.libraryWindowController?.triggerCSVExport()
                    }
                    Button("Export Annotations…") {
                        AppDelegate.shared?.libraryWindowController?.triggerAnnotationExport()
                    }
                    Button("Restore Annotations from Backup…") {
                        Task { @MainActor in
                            guard let rootPath = session.activePath, let metaDB = session.metaDB else { return }
                            let libraryURL = URL(fileURLWithPath: rootPath)
                            let backupDir = AnnotationBackupManager.backupDirectory(
                                libraryID: AnnotationBackupManager.libraryIdentifier(for: libraryURL)
                            )

                            let confirm = NSAlert()
                            confirm.messageText = "Restore Annotations from Backup?"
                            confirm.informativeText = "This will merge automatic annotation snapshots back into the active library."
                            confirm.alertStyle = .warning
                            confirm.addButton(withTitle: "Restore")
                            confirm.addButton(withTitle: "Cancel")
                            guard await WindowSheetPresenter.presentAlert(confirm) == .alertFirstButtonReturn else { return }

                            do {
                                let count = try await AnnotationBackupManager.shared.restoreAllSnapshots(
                                    libraryURL: libraryURL,
                                    metaDB: metaDB
                                )
                                let alert = NSAlert()
                                alert.messageText = count > 0 ? "Annotations Restored" : "No Backups Found"
                                alert.informativeText = count > 0
                                    ? "Restored \(count) annotation(s) from automatic snapshots."
                                    : "No annotation snapshot backups were found for this library."
                                alert.addButton(withTitle: "OK")
                                if count == 0 {
                                    alert.addButton(withTitle: "Reveal Backups Folder")
                                }
                                let response = await WindowSheetPresenter.presentAlert(alert)
                                if count == 0 && response == .alertSecondButtonReturn {
                                    let target = FileManager.default.fileExists(atPath: backupDir.path)
                                        ? backupDir
                                        : backupDir.deletingLastPathComponent()
                                    NSWorkspace.shared.open(target)
                                }
                            } catch {
                                let alert = NSAlert()
                                alert.messageText = "Restore Failed"
                                alert.informativeText = error.localizedDescription
                                alert.alertStyle = .warning
                                alert.addButton(withTitle: "OK")
                                alert.addButton(withTitle: "Reveal Backups Folder")
                                let response = await WindowSheetPresenter.presentAlert(alert)
                                if response == .alertSecondButtonReturn {
                                    let target = FileManager.default.fileExists(atPath: backupDir.path)
                                        ? backupDir
                                        : backupDir.deletingLastPathComponent()
                                    NSWorkspace.shared.open(target)
                                }
                            }
                        }
                    }
                    Divider()
                    Button("RSS Feed Server…") {
                        AppDelegate.shared?.libraryWindowController?.showRSSPanel()
                    }
                }
                .disabled(session.activePath == nil)
            }

            CommandGroup(after: .toolbar) {
                Menu("View Mode") {
                    Button {
                        AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.viewMode = .list
                    } label: {
                        if readerMenuState.libraryViewMode == .list {
                            Label("List View", systemImage: "checkmark")
                        } else {
                            Text("List View")
                        }
                    }

                    Button {
                        AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.viewMode = .email
                    } label: {
                        if readerMenuState.libraryViewMode == .email {
                            Label("Split Reading View", systemImage: "checkmark")
                        } else {
                            Text("Split Reading View")
                        }
                    }

                }

                Menu("Sort By") {
                    let toolbarState = AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands
                    let currentField = toolbarState?.sortField
                    let isRandom = currentField == .random

                    ForEach(SortField.userFacingCases, id: \.self) { field in
                        Button {
                            AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.sortField = field
                        } label: {
                            if currentField == field {
                                Label(field.label, systemImage: "checkmark")
                            } else {
                                Text(field.label)
                            }
                        }
                        .disabled(field == .kudos && !session.hasKudosData)
                    }

                    Divider()

                    Button {
                        AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.ascending = true
                    } label: {
                        if toolbarState?.ascending == true && !isRandom {
                            Label("Ascending", systemImage: "checkmark")
                        } else {
                            Text("Ascending")
                        }
                    }
                    .disabled(isRandom)

                    Button {
                        AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.ascending = false
                    } label: {
                        if toolbarState?.ascending == false && !isRandom {
                            Label("Descending", systemImage: "checkmark")
                        } else {
                            Text("Descending")
                        }
                    }
                    .disabled(isRandom)

                    if isRandom {
                        Divider()
                        Button("Reshuffle") {
                            AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.reshuffleToken.toggle()
                        }
                    }
                }
                .disabled(session.activePath == nil)

                Menu("Appearance") {
                    ForEach(LibraryAppearanceMode.allCases) { mode in
                        Button {
                            ReaderPreferences.shared.libraryAppearanceMode = mode
                        } label: {
                            if ReaderPreferences.shared.libraryAppearanceMode == mode {
                                Label(mode.label, systemImage: "checkmark")
                            } else {
                                Text(mode.label)
                            }
                        }
                    }

                    Divider()

                    Button("Toggle Dark/Light Mode") {
                        ReaderPreferences.shared.toggleLibraryAppearance()
                    }
                }

                Divider()

                Button("Reload Library") {
                    AppDelegate.shared?.reloadCurrentLibrary()
                }
                .disabled(session.activePath == nil)

                Button("Clear All Filters") {
                    AppDelegate.shared?.libraryWindowController?.clearAllFilters()
                }
                .disabled(AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.hasActiveFilter != true)

                Button("Show Failed Metadata Extractions") {
                    AppDelegate.shared?.showLibraryWindow()
                    AppDelegate.shared?.libraryWindowController?.showFailedExtractions()
                }
                .disabled(session.activePath == nil)

                Button("Error Log…") {
                    AppDelegate.shared?.showLibraryWindow()
                    AppDelegate.shared?.libraryWindowController?.showErrorLog()
                }
                .disabled(session.activePath == nil)

                Divider()

                Button("Toggle Sidebar") {
                    AppDelegate.shared?.libraryWindowController?.performSidebarToggleFromMenu()
                }
                .disabled(session.activePath == nil || readerMenuState.libraryViewMode != .email)

                Button("Toggle AO3 Style Filter") {
                    AppDelegate.shared?.libraryWindowController?.toggleAO3FilterWindow()
                }
                .disabled(session.activePath == nil)

                Button("Toggle Advanced Filter Drawer") {
                    guard let libraryWindowController = AppDelegate.shared?.libraryWindowController,
                          let toolbarState = libraryWindowController.toolbarStateForCommands else { return }
                    toolbarState.showFilterDrawer.toggle()
                }
                .disabled(session.activePath == nil)

                Toggle("Show Filter Ribbon", isOn: Binding(
                    get: { ReaderPreferences.shared.showFilterRibbon },
                    set: { ReaderPreferences.shared.showFilterRibbon = $0 }
                ))

                Button("Focus Library List") {
                    AppDelegate.shared?.libraryWindowController?.focusLibraryList(selectFirstIfEmpty: true)
                }
                .disabled(session.activePath == nil)

                Divider()

                Button("Previous Page") {
                    AppDelegate.shared?.libraryWindowController?.libraryViewController?.displayController.previousPage()
                }
                .disabled(AppDelegate.shared?.libraryWindowController?.libraryViewController?.displayController.hasPreviousPage != true)

                Button("Next Page") {
                    AppDelegate.shared?.libraryWindowController?.libraryViewController?.displayController.nextPage()
                }
                .disabled(AppDelegate.shared?.libraryWindowController?.libraryViewController?.displayController.hasNextPage != true)

                Divider()

                Toggle("Group by Series", isOn: Binding(
                    get: { ReaderPreferences.shared.groupBySeries },
                    set: { ReaderPreferences.shared.groupBySeries = $0 }
                ))
            }

            CommandGroup(after: .windowArrangement) {
                Divider()

                Button("Main Library") {
                    AppDelegate.shared?.showLibraryWindow()
                }
            }

            CommandMenu("Reader") {
                Button("Get Info…") {
                    if let libraryWindowController = AppDelegate.shared?.libraryWindowController,
                       libraryWindowController.window?.isKeyWindow == true,
                       !readerMenuState.isReaderFocused {
                        libraryWindowController.showBookInfoAction(nil)
                    } else {
                        NSApp.sendAction(#selector(ReaderWindowController.showBookInfoAction(_:)),
                                         to: nil, from: nil)
                    }
                }
                .disabled(!readerMenuState.isReaderFocused && !readerMenuState.hasSelectedLibraryBook)

                Divider()

                Menu("Navigation") {
                    Button("Next Page") {
                        NSApp.sendAction(#selector(ReaderViewController.goToNextPageAction(_:)),
                                         to: nil, from: nil)
                    }
                    .disabled(!readerMenuState.canGoNextPage)

                    Button("Previous Page") {
                        NSApp.sendAction(#selector(ReaderViewController.goToPreviousPageAction(_:)),
                                         to: nil, from: nil)
                    }
                    .disabled(!readerMenuState.canGoPreviousPage)

                    Divider()

                    Button("Next Chapter") {
                        NSApp.sendAction(#selector(ReaderViewController.nextChapterAction(_:)),
                                         to: nil, from: nil)
                    }
                    .disabled(!readerMenuState.canGoNextChapter)

                    Button("Previous Chapter") {
                        NSApp.sendAction(#selector(ReaderViewController.previousChapterAction(_:)),
                                         to: nil, from: nil)
                    }
                    .disabled(!readerMenuState.canGoPreviousChapter)

                    Divider()

                    Button("Beginning of Work") {
                        NSApp.sendAction(#selector(ReaderViewController.goToBeginningOfWorkAction(_:)),
                                         to: nil, from: nil)
                    }
                    .disabled(!readerMenuState.isReaderFocused)

                    Button("End of Work") {
                        NSApp.sendAction(#selector(ReaderViewController.goToEndOfWorkAction(_:)),
                                         to: nil, from: nil)
                    }
                    .disabled(!readerMenuState.isReaderFocused)
                }
                .disabled(!readerMenuState.isReaderFocused)

                Menu("Reader Text & Themes") {
                    Button("Increase Font Size") {
                        ReaderPreferences.shared.increaseFontSize()
                    }
                    .disabled(!readerMenuState.isReaderFocused)

                    Button("Decrease Font Size") {
                        ReaderPreferences.shared.decreaseFontSize()
                    }
                    .disabled(!readerMenuState.isReaderFocused)

                    Button("Reset Font Size") {
                        ReaderPreferences.shared.resetFontSize()
                    }
                    .disabled(!readerMenuState.isReaderFocused)

                    Divider()

                    Menu("Appearance Mode") {
                        ForEach(AppearanceMode.allCases) { mode in
                            Button {
                                ReaderPreferences.shared.appearanceMode = mode
                            } label: {
                                if ReaderPreferences.shared.appearanceMode == mode {
                                    Label(mode.displayName, systemImage: "checkmark")
                                } else {
                                    Text(mode.displayName)
                                }
                            }
                            .disabled(!readerMenuState.isReaderFocused)
                        }
                    }
                    .disabled(!readerMenuState.isReaderFocused)

                    Menu("Theme") {
                        ForEach(ReaderTheme.selectableCases) { theme in
                            Button {
                                ReaderPreferences.shared.applyTheme(theme)
                            } label: {
                                if ReaderPreferences.shared.selectedTheme == theme {
                                    Label(theme.label, systemImage: "checkmark")
                                } else {
                                    Text(theme.label)
                                }
                            }
                            .disabled(!readerMenuState.isReaderFocused)
                        }
                    }
                    .disabled(!readerMenuState.isReaderFocused)

                    Menu("Highlight Palette") {
                        ForEach(HighlightPalette.allCases) { palette in
                            Button {
                                ReaderPreferences.shared.highlightPalette = palette
                            } label: {
                                if ReaderPreferences.shared.highlightPalette == palette {
                                    Label(palette.displayName, systemImage: "checkmark")
                                } else {
                                    Text(palette.displayName)
                                }
                            }
                            .disabled(!readerMenuState.isReaderFocused)
                        }
                    }
                    .disabled(!readerMenuState.isReaderFocused)

                    Menu("Text Alignment") {
                        ForEach(ThemeTextAlignment.allCases) { align in
                            Button {
                                ReaderPreferences.shared.textAlignment = align
                            } label: {
                                if ReaderPreferences.shared.textAlignment == align {
                                    Label(align.label, systemImage: "checkmark")
                                } else {
                                    Text(align.label)
                                }
                            }
                            .disabled(!readerMenuState.isReaderFocused)
                        }
                    }
                    .disabled(!readerMenuState.isReaderFocused)

                    Menu("Columns (Paged Mode)") {
                        ForEach(ColsPerScreen.allCases, id: \.self) { cols in
                            Button {
                                ReaderPreferences.shared.colsPerScreen = cols
                            } label: {
                                if ReaderPreferences.shared.colsPerScreen == cols {
                                    Label(cols.label, systemImage: "checkmark")
                                } else {
                                    Text(cols.label)
                                }
                            }
                            .disabled(!readerMenuState.isReaderFocused)
                        }
                    }
                    .disabled(!readerMenuState.isReaderFocused)

                    Menu("AO3 Work Layout Order") {
                        ForEach(AO3WorkLayoutOrder.allCases, id: \.self) { order in
                            Button {
                                ReaderPreferences.shared.ao3WorkLayoutOrder = order
                            } label: {
                                if ReaderPreferences.shared.ao3WorkLayoutOrder == order {
                                    Label(order.label, systemImage: "checkmark")
                                } else {
                                    Text(order.label)
                                }
                            }
                            .disabled(!readerMenuState.isReaderFocused)
                        }
                    }
                    .disabled(!readerMenuState.isReaderFocused)
                }
                .disabled(!readerMenuState.isReaderFocused)

                Divider()

                Button("Toggle Reading Mode") {
                    NSApp.sendAction(#selector(ReaderViewController.toggleReadingMode(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.isReaderFocused)

                Button("Show Table of Contents") {
                    if let libraryWindowController = AppDelegate.shared?.libraryWindowController,
                       libraryWindowController.window?.isKeyWindow == true {
                        libraryWindowController.showTOCInEmailSidebar(nil)
                    } else {
                        NSApp.sendAction(#selector(ReaderViewController.showTOCSidebar(_:)),
                                         to: nil, from: nil)
                    }
                }
                .disabled(!readerMenuState.isReaderFocused)

                Button("Show Annotations") {
                    if let libraryWindowController = AppDelegate.shared?.libraryWindowController,
                       libraryWindowController.window?.isKeyWindow == true {
                        libraryWindowController.showEmailAnnotationSidebar(nil)
                    } else {
                        NSApp.sendAction(#selector(ReaderViewController.showAnnotationSidebar(_:)),
                                         to: nil, from: nil)
                    }
                }
                .disabled(!readerMenuState.isReaderFocused)

                Button("Add Annotation") {
                    NSApp.sendAction(#selector(ReaderViewController.addAnnotation(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.isReaderFocused)

                Divider()

                Button("Toggle Find Bar") {
                    NSApp.sendAction(#selector(ReaderViewController.toggleFindBarAction(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.isReaderFocused)

                Divider()

                Button(readerMenuState.isCurrentWorkLiked ? "Unlike This Work" : "Like This Work") {
                    NSApp.sendAction(#selector(ReaderViewController.toggleLikeCurrentWork(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.isReaderFocused)

                Button(readerMenuState.isCurrentWorkInReadLater ? "Remove from Read Later" : "Add to Read Later") {
                    NSApp.sendAction(#selector(ReaderViewController.toggleReadLaterCurrentWork(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.isReaderFocused)

                if readerMenuState.isSeriesReader {
                    Button(readerMenuState.seriesLikeState == .full ? "Unlike Series" : "Like Series") {
                        NSApp.sendAction(#selector(ReaderViewController.toggleLikeCurrentSeries(_:)), to: nil, from: nil)
                    }
                    Button(readerMenuState.seriesReadLaterState == .full ? "Remove Series from Read Later" : "Add Series to Read Later") {
                        NSApp.sendAction(#selector(ReaderViewController.toggleReadLaterCurrentSeries(_:)), to: nil, from: nil)
                    }
                }

                Divider()

                // Clears the shared, in-memory-only remembered reader window
                // size and re-sizes every currently-open reader window back
                // to the half-screen-portrait default.
                Button("Reset Reader Window Size to Default") {
                    ReaderWindowController.resetAllToDefaultSize()
                }
                .disabled(!readerMenuState.isReaderFocused)
            }
        }
        .commands {
            CommandMenu("Library") {
                Button("Open Book") {
                    AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.openSelected)
                }
                .disabled(!readerMenuState.hasLibrarySelection)

                Divider()

                Button("Toggle Like") {
                    AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.toggleLike)
                }
                .disabled(!readerMenuState.hasLibrarySelection)

                Button("Toggle Read Later") {
                    AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.toggleReadLater)
                }
                .disabled(!readerMenuState.hasLibrarySelection)

                Button("Mark as Read") {
                    AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.markRead)
                }
                .disabled(!readerMenuState.hasLibrarySelection)

                Button("Skip") {
                    AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.skip)
                }
                .disabled(!readerMenuState.hasLibrarySelection)

                Divider()

                Button("Add to Collection…") {
                    AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.addToCollection)
                }
                .disabled(!readerMenuState.hasLibrarySelection)

                Button("Show Series Works") {
                    AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.showSeriesWorks)
                }
                .disabled(!readerMenuState.hasSelectedSeries)

                Divider()

                Button("Collections…") {
                    AppDelegate.shared?.libraryWindowController?.showCollections()
                }
                .disabled(session.activePath == nil)

                Button("Reading Goals & Insights…") {
                    AppDelegate.shared?.libraryWindowController?.showReadingGoal()
                }
                .disabled(session.activePath == nil)

                Button("Activity…") {
                    AppDelegate.shared?.libraryWindowController?.showActivity()
                }
                .disabled(session.activePath == nil)

                Button("Browse All Annotations…") {
                    AnnotationsBrowserWindowController.show(session: session)
                }
                .disabled(session.activePath == nil)

                Button("Library Health & File Management…") {
                    LibraryHealthWindowController.show()
                }
                .disabled(session.activePath == nil)

                Button("Visibility Rules…") {
                    VisibilityRulesWindowController.show(session: session)
                }
                .disabled(session.activePath == nil)
            }
        }
    }
}

/// Recent libraries submenu — reads LibraryRegistry at render time.
struct RecentLibrariesMenuContent: View {
    let session: LibrarySession
    @State private var clearRevision: Int = 0

    var body: some View {
        let activePath = session.activePath
        let paths = clearRevision >= 0 ? LibraryRegistry.shared.knownPaths : []
        if paths.isEmpty {
            Text("No recent libraries")
                .foregroundStyle(.secondary)
        } else {
            ForEach(paths, id: \.self) { path in
                let name    = LibraryRegistry.shared.displayName(for: path)
                let isActive = path == activePath
                let valid   = LibraryRegistry.shared.isValid(path)
                Button {
                    guard !isActive else { return }
                    AppDelegate.shared?.openLibraryAtURL(URL(fileURLWithPath: path))
                } label: {
                    if isActive {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(valid ? name : "⚠ \(name) (not found)")
                    }
                }
                .disabled(isActive || !valid)
            }

            Divider()

            Button("Clear Recent Libraries") {
                LibraryRegistry.shared.knownPaths = activePath.map { [$0] } ?? []
                clearRevision &+= 1
            }
        }
    }
}
