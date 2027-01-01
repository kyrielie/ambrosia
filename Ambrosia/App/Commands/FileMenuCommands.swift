import AppKit
import SwiftUI

struct FileMenuCommands: Commands {
    let session: LibrarySession
    let readerMenuState: ReaderMenuState

    var body: some Commands {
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
        // Reader ▸ Find.
        CommandGroup(replacing: .saveItem) { }
        CommandGroup(replacing: .printItem) { }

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
                    let activeSession = session
                    Task { @MainActor in
                        await Self.restoreAnnotationsFromBackup(session: activeSession)
                    }
                }
                Divider()
                Button("RSS Feed Server…") {
                    AppDelegate.shared?.libraryWindowController?.showRSSPanel()
                }
            }
            .disabled(session.activePath == nil)
        }
    }

    @MainActor
    private static func restoreAnnotationsFromBackup(session: LibrarySession) async {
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

/// Recent libraries submenu that reads LibraryRegistry at render time.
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
                let name = LibraryRegistry.shared.displayName(for: path)
                let isActive = path == activePath
                let valid = LibraryRegistry.shared.isValid(path)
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
