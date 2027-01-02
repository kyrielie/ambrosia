// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension ReaderHostContext {
    @MainActor
    static func live(from appDelegate: AppDelegate?, session overrideSession: LibrarySession? = nil) -> ReaderHostContext {
        let session = overrideSession ?? appDelegate?.session
        return ReaderHostContext(
            session: session,
            metaDB: session?.metaDB,
            library: session?.library,
            collectionStore: session?.collectionStore,
            libraryRootURL: session?.activeURL,
            preferences: ReaderPreferences.shared,
            themePaletteStore: ThemePaletteStore.shared,
            annotationBackupManager: AnnotationBackupManager.shared,
            activeLibraryPath: { LibraryRegistry.shared.activePath },
            updateReaderMenuState: { [weak appDelegate] in
                appDelegate?.updateReaderMenuState()
            },
            routeAO3Link: { [weak appDelegate] url, currentCalibreID, onOpenLocalBook in
                guard let appDelegate else { return }
                await DeepLinkRouter.routeAO3Link(
                    url,
                    currentCalibreID: currentCalibreID,
                    appDelegate: appDelegate,
                    onOpenLocalBook: onOpenLocalBook
                )
            },
            openBookWindow: { [weak appDelegate] book in
                appDelegate?.openReaderWindow(book: book)
            }
        )
    }
}

extension LibraryRouter {
    static func live(from appDelegate: AppDelegate) -> LibraryRouter {
        LibraryRouter(
            sessionProvider: { [weak appDelegate] in appDelegate?.session },
            libraryWindowControllerProvider: { [weak appDelegate] in appDelegate?.libraryWindowController },
            openReaderBookHandler: { [weak appDelegate] book in
                appDelegate?.openReaderWindow(book: book)
            },
            openReaderBookAnnotationHandler: { [weak appDelegate] book, annotation in
                appDelegate?.openReaderWindow(book: book, jumpToAnnotation: annotation)
            },
            openReaderBookSnippetHandler: { [weak appDelegate] book, snippet, query in
                appDelegate?.openReaderWindow(book: book, jumpToSnippet: snippet, searchQuery: query)
            },
            openReaderBookPassageHandler: { [weak appDelegate] book, passage, query in
                appDelegate?.openReaderWindow(book: book, jumpToPassage: passage, searchQuery: query)
            },
            openReaderTargetHandler: { [weak appDelegate] target in
                appDelegate?.openReaderWindow(target: target)
            },
            makeReaderHostContextHandler: { [weak appDelegate] session in
                ReaderHostContext.live(from: appDelegate, session: session)
            },
            revealBookInFinderHandler: { [weak appDelegate] book in
                appDelegate?.revealInFinder(book: book)
            },
            revealBooksInFinderHandler: { [weak appDelegate] books in
                appDelegate?.revealInFinder(books: books)
            },
            updateReaderMenuStateHandler: { [weak appDelegate] in
                appDelegate?.updateReaderMenuState()
            },
            presentImportTriageHandler: { [weak appDelegate] urls in
                appDelegate?.presentImportTriage(urls: urls)
            },
            chooseLibraryFolderHandler: { [weak appDelegate] in
                appDelegate?.chooseLibraryFolder()
            },
            openLibraryAtURLHandler: { [weak appDelegate] url, activate in
                appDelegate?.openLibraryAtURL(url, activateLibraryWindow: activate)
            },
            closeCurrentLibraryHandler: { [weak appDelegate] in
                appDelegate?.closeCurrentLibrary()
            },
            importBooksFromPanelHandler: { [weak appDelegate] in
                appDelegate?.importBooksFromPanel()
            },
            showLibraryWindowHandler: { [weak appDelegate] in
                appDelegate?.showLibraryWindow()
            },
            openLibraryFilterHandler: { [weak appDelegate] field, op, value in
                guard let appDelegate else { return }
                DeepLinkRouter.openLibraryFilter(field: field, op: op, value: value, appDelegate: appDelegate)
            }
        )
    }
}
