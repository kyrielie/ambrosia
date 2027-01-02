// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import AppKit
import Foundation

extension AppDelegate {
    // MARK: - Reader windows

    func openReaderWindow(
        book: CalibreBook,
        jumpToSnippet: FTSOccurrenceSnippet? = nil,
        jumpToPassage: SemanticPassageMatch? = nil,
        jumpToAnnotation: Annotation? = nil,
        jumpToOffset: Int? = nil,
        searchQuery: String? = nil
    ) {
        ReaderWindowCoordinator.openReaderWindow(
            appDelegate: self,
            book: book,
            jumpToSnippet: jumpToSnippet,
            jumpToPassage: jumpToPassage,
            jumpToAnnotation: jumpToAnnotation,
            jumpToOffset: jumpToOffset,
            searchQuery: searchQuery
        )
    }

    func openReaderWindow(
        target: ReadingTarget,
        jumpToSnippet: FTSOccurrenceSnippet? = nil,
        jumpToPassage: SemanticPassageMatch? = nil,
        searchQuery: String? = nil
    ) {
        ReaderWindowCoordinator.openReaderWindow(
            appDelegate: self,
            target: target,
            jumpToSnippet: jumpToSnippet,
            jumpToPassage: jumpToPassage,
            searchQuery: searchQuery
        )
    }

    func showOpenError(_ message: String) {
        ReaderWindowCoordinator.showOpenError(appDelegate: self, message: message)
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
}
