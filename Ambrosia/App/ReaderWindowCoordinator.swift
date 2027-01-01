// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation

/// Coordinates opening single-book and series reader windows (inbuilt or
/// external reader apps) and presenting EPUB open errors on behalf of
/// `AppDelegate`.
@MainActor
enum ReaderWindowCoordinator {

    static func openReaderWindow(
        appDelegate: AppDelegate,
        book: CalibreBook,
        jumpToSnippet: FTSOccurrenceSnippet? = nil,
        jumpToPassage: SemanticPassageMatch? = nil,
        jumpToAnnotation: Annotation? = nil,
        jumpToOffset: Int? = nil,
        searchQuery: String? = nil
    ) {
        guard let pathStr = LibraryRegistry.shared.activePath else {
            showOpenError(appDelegate: appDelegate, message: "No library open.")
            return
        }
        let libraryRoot = URL(fileURLWithPath: pathStr)

        guard let epubURL = book.epubURL(libraryRoot: libraryRoot),
              FileManager.default.fileExists(atPath: epubURL.path) else {
            showOpenError(appDelegate: appDelegate, message: "EPUB file not found: \(book.displayTitle)")
            return
        }

        if ReaderPreferences.shared.preferredReader != .inbuilt {
            let bookID = book.id
            Task { [weak appDelegate] in
                if let metaDB = appDelegate?.session.metaDB {
                    try? await metaDB.markBookOpened(calibreID: bookID)
                }
            }
        }

        switch ReaderPreferences.shared.preferredReader {
        case .inbuilt:
            ReaderWindowController.open(
                book: book,
                hostContext: ReaderHostContext.live(from: appDelegate),
                jumpToSnippet: jumpToSnippet,
                jumpToPassage: jumpToPassage,
                jumpToAnnotation: jumpToAnnotation,
                jumpToOffset: jumpToOffset,
                searchQuery: searchQuery
            )
        case .systemDefault:
            NSWorkspace.shared.open(epubURL)
        case .customApp:
            openInCustomOrDefaultApp(epubURL: epubURL, appDelegate: appDelegate)
        }
    }

    static func openReaderWindow(
        appDelegate: AppDelegate,
        target: ReadingTarget,
        jumpToSnippet: FTSOccurrenceSnippet? = nil,
        jumpToPassage: SemanticPassageMatch? = nil,
        searchQuery: String? = nil
    ) {
        switch target {
        case .singleBook(let book):
            openReaderWindow(
                appDelegate: appDelegate,
                book: book,
                jumpToSnippet: jumpToSnippet,
                jumpToPassage: jumpToPassage,
                searchQuery: searchQuery
            )
        case .series(let series):
            guard let pathStr = LibraryRegistry.shared.activePath else {
                showOpenError(appDelegate: appDelegate, message: "No library open.")
                return
            }
            let libraryRoot = URL(fileURLWithPath: pathStr)
            var epubURLs: [URL] = []
            for book in series.works {
                guard let epubURL = book.epubURL(libraryRoot: libraryRoot),
                      FileManager.default.fileExists(atPath: epubURL.path) else {
                    showOpenError(appDelegate: appDelegate, message: "EPUB file not found: \(book.displayTitle)")
                    return
                }
                epubURLs.append(epubURL)
            }

            switch ReaderPreferences.shared.preferredReader {
            case .inbuilt:
                ReaderWindowController.open(target: target, hostContext: ReaderHostContext.live(from: appDelegate))
            case .systemDefault:
                if let first = epubURLs.first {
                    NSWorkspace.shared.open(first)
                }
            case .customApp:
                if let first = epubURLs.first {
                    openInCustomOrDefaultApp(epubURL: first, appDelegate: appDelegate)
                }
            }
        }
    }

    static func showOpenError(appDelegate: AppDelegate, message: String) {
        let alert = NSAlert()
        alert.messageText = "Could Not Open Book"
        alert.informativeText = message
        alert.alertStyle = .warning
        WindowSheetPresenter.presentAlert(alert, for: appDelegate.libraryWindowController?.window)
    }

    private static func openInCustomOrDefaultApp(epubURL: URL, appDelegate: AppDelegate) {
        let appPath = ReaderPreferences.shared.customReaderAppPath
        let appURL = URL(fileURLWithPath: appPath)
        if !appPath.isEmpty && FileManager.default.fileExists(atPath: appPath) {
            NSWorkspace.shared.open([epubURL], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { [weak appDelegate] _, error in
                if let error {
                    Task { @MainActor [weak appDelegate] in
                        guard let appDelegate else { return }
                        showOpenError(
                            appDelegate: appDelegate,
                            message: "Failed to open with \(ReaderPreferences.shared.customReaderAppName): \(error.localizedDescription)"
                        )
                    }
                }
            }
        } else {
            NSWorkspace.shared.open(epubURL)
        }
    }
}
