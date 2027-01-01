// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import UniformTypeIdentifiers

/// Coordinates Finder/Dock URL opening, EPUB file panel selection, and import
/// triage sheet presentation on behalf of `AppDelegate`.
@MainActor
enum FinderEPUBImportCoordinator {

    static func importBooksFromPanel(appDelegate: AppDelegate) {
        guard appDelegate.session.activePath != nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Import EPUB Books"
        panel.message = "Select EPUB files or folders containing EPUBs to review and import."
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.epub]
        WindowSheetPresenter.presentPanel(panel, for: appDelegate.libraryWindowController?.window) { [weak appDelegate] response in
            guard response == .OK, !panel.urls.isEmpty, let appDelegate else { return }
            presentImportTriage(appDelegate: appDelegate, urls: panel.urls)
        }
    }

    static func presentImportTriage(appDelegate: AppDelegate, urls: [URL]) {
        guard appDelegate.session.activePath != nil else { return }
        appDelegate.showLibraryWindow()
        guard let hostController = appDelegate.libraryWindowController else { return }

        hostController.presentSwiftUISheet(
            EPUBImportConfirmationSheet(urls: urls, session: appDelegate.session) { [weak hostController] in
                hostController?.dismissAttachedSheet()
            },
            sizing: .resizable(
                min: NSSize(width: 760, height: 520),
                initial: NSSize(width: 780, height: 540)
            )
        )
    }

    static func handleOpenURLs(_ urls: [URL], appDelegate: AppDelegate) {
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
            Task { @MainActor [weak appDelegate] in
                await appDelegate?.reopenTask?.value
                guard let appDelegate, appDelegate.session.activePath != nil else { return }
                presentImportTriage(appDelegate: appDelegate, urls: epubURLs)
            }
        }

        if let dirURL = directoryURLs.first {
            appDelegate.openLibraryAtURL(dirURL)
        }

        for link in deepLinks {
            Task { @MainActor [weak appDelegate] in
                await appDelegate?.reopenTask?.value
                guard let appDelegate else { return }
                await DeepLinkRouter.handle(link, appDelegate: appDelegate)
            }
        }
    }
}
