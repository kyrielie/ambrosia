// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI

/// Explicit app-shell router injected by `AppDelegate` at launch so `LibraryUI/`,
/// `Preferences/`, `Networking/`, `Database/`, and `Utilities/` never reach directly
/// into `AppDelegate.shared`.
@MainActor
final class LibraryRouter {
    /// Active router installed by `AppDelegate.applicationDidFinishLaunching`.
    /// Defaults to a no-op instance safe for SwiftUI previews and unit tests.
    static var shared = LibraryRouter()

    var sessionProvider: () -> LibrarySession?
    var libraryWindowControllerProvider: () -> LibraryWindowController?
    var openReaderBookHandler: (CalibreBook) -> Void
    var openReaderBookAnnotationHandler: (CalibreBook, Annotation) -> Void
    var openReaderBookSnippetHandler: (CalibreBook, FTSOccurrenceSnippet?, String) -> Void
    var openReaderBookPassageHandler: (CalibreBook, SemanticPassageMatch, String) -> Void
    var openReaderTargetHandler: (ReadingTarget) -> Void
    var makeReaderHostContextHandler: (LibrarySession?) -> ReaderHostContext
    var revealBookInFinderHandler: (CalibreBook) -> Void
    var revealBooksInFinderHandler: ([CalibreBook]) -> Void
    var updateReaderMenuStateHandler: () -> Void
    var presentImportTriageHandler: ([URL]) -> Void
    var chooseLibraryFolderHandler: () -> Void
    var openLibraryAtURLHandler: (URL, Bool) -> Void
    var closeCurrentLibraryHandler: () -> Void
    var importBooksFromPanelHandler: () -> Void
    var showLibraryWindowHandler: () -> Void
    var openLibraryFilterHandler: (FilterField, FilterOperator, String) -> Void

    init(
        sessionProvider: @escaping () -> LibrarySession? = { nil },
        libraryWindowControllerProvider: @escaping () -> LibraryWindowController? = { nil },
        openReaderBookHandler: @escaping (CalibreBook) -> Void = { _ in },
        openReaderBookAnnotationHandler: @escaping (CalibreBook, Annotation) -> Void = { _, _ in },
        openReaderBookSnippetHandler: @escaping (CalibreBook, FTSOccurrenceSnippet?, String) -> Void = { _, _, _ in },
        openReaderBookPassageHandler: @escaping (CalibreBook, SemanticPassageMatch, String) -> Void = { _, _, _ in },
        openReaderTargetHandler: @escaping (ReadingTarget) -> Void = { _ in },
        makeReaderHostContextHandler: @escaping (LibrarySession?) -> ReaderHostContext = { _ in ReaderHostContext() },
        revealBookInFinderHandler: @escaping (CalibreBook) -> Void = { _ in },
        revealBooksInFinderHandler: @escaping ([CalibreBook]) -> Void = { _ in },
        updateReaderMenuStateHandler: @escaping () -> Void = {},
        presentImportTriageHandler: @escaping ([URL]) -> Void = { _ in },
        chooseLibraryFolderHandler: @escaping () -> Void = {},
        openLibraryAtURLHandler: @escaping (URL, Bool) -> Void = { _, _ in },
        closeCurrentLibraryHandler: @escaping () -> Void = {},
        importBooksFromPanelHandler: @escaping () -> Void = {},
        showLibraryWindowHandler: @escaping () -> Void = {},
        openLibraryFilterHandler: @escaping (FilterField, FilterOperator, String) -> Void = { _, _, _ in }
    ) {
        self.sessionProvider = sessionProvider
        self.libraryWindowControllerProvider = libraryWindowControllerProvider
        self.openReaderBookHandler = openReaderBookHandler
        self.openReaderBookAnnotationHandler = openReaderBookAnnotationHandler
        self.openReaderBookSnippetHandler = openReaderBookSnippetHandler
        self.openReaderBookPassageHandler = openReaderBookPassageHandler
        self.openReaderTargetHandler = openReaderTargetHandler
        self.makeReaderHostContextHandler = makeReaderHostContextHandler
        self.revealBookInFinderHandler = revealBookInFinderHandler
        self.revealBooksInFinderHandler = revealBooksInFinderHandler
        self.updateReaderMenuStateHandler = updateReaderMenuStateHandler
        self.presentImportTriageHandler = presentImportTriageHandler
        self.chooseLibraryFolderHandler = chooseLibraryFolderHandler
        self.openLibraryAtURLHandler = openLibraryAtURLHandler
        self.closeCurrentLibraryHandler = closeCurrentLibraryHandler
        self.importBooksFromPanelHandler = importBooksFromPanelHandler
        self.showLibraryWindowHandler = showLibraryWindowHandler
        self.openLibraryFilterHandler = openLibraryFilterHandler
    }

    var session: LibrarySession? { sessionProvider() }
    var libraryWindowController: LibraryWindowController? { libraryWindowControllerProvider() }

    func openReaderWindow(book: CalibreBook) {
        openReaderBookHandler(book)
    }

    func openReaderWindow(book: CalibreBook, jumpToAnnotation annotation: Annotation) {
        openReaderBookAnnotationHandler(book, annotation)
    }

    func openReaderWindow(book: CalibreBook, jumpToSnippet snippet: FTSOccurrenceSnippet?, searchQuery: String) {
        openReaderBookSnippetHandler(book, snippet, searchQuery)
    }

    func openReaderWindow(book: CalibreBook, jumpToPassage passage: SemanticPassageMatch, searchQuery: String) {
        openReaderBookPassageHandler(book, passage, searchQuery)
    }

    func openReaderWindow(target: ReadingTarget) {
        openReaderTargetHandler(target)
    }

    func makeReaderHostContext(session: LibrarySession?) -> ReaderHostContext {
        makeReaderHostContextHandler(session)
    }

    func revealInFinder(book: CalibreBook) {
        revealBookInFinderHandler(book)
    }

    func revealInFinder(books: [CalibreBook]) {
        revealBooksInFinderHandler(books)
    }

    func updateReaderMenuState() {
        updateReaderMenuStateHandler()
    }

    func presentImportTriage(urls: [URL]) {
        presentImportTriageHandler(urls)
    }

    func chooseLibraryFolder() {
        chooseLibraryFolderHandler()
    }

    func openLibraryAtURL(_ url: URL, activateLibraryWindow: Bool = true) {
        openLibraryAtURLHandler(url, activateLibraryWindow)
    }

    func closeCurrentLibrary() {
        closeCurrentLibraryHandler()
    }

    func importBooksFromPanel() {
        importBooksFromPanelHandler()
    }

    func showLibraryWindow() {
        showLibraryWindowHandler()
    }

    func openLibraryFilter(field: FilterField, op: FilterOperator, value: String) {
        openLibraryFilterHandler(field, op, value)
    }
}

private struct LibraryRouterKey: EnvironmentKey {
    static var defaultValue: LibraryRouter {
        MainActor.assumeIsolated { LibraryRouter.shared }
    }
}

extension EnvironmentValues {
    var libraryRouter: LibraryRouter {
        get { self[LibraryRouterKey.self] }
        set { self[LibraryRouterKey.self] = newValue }
    }
}
