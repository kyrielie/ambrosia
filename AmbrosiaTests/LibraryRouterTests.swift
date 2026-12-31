// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Ambrosia

@Suite("LibraryRouter")
@MainActor
struct LibraryRouterTests {

    @Test("Default router is safe no-op without AppDelegate")
    func defaultRouterNoOp() {
        let router = LibraryRouter()
        #expect(router.session == nil)
        #expect(router.libraryWindowController == nil)
        router.chooseLibraryFolder()
        router.updateReaderMenuState()
        router.showLibraryWindow()
    }

    @Test("Injected handlers receive book and filter actions")
    func injectedHandlersReceiveActions() {
        var openedBookIDs: [Int] = []
        var revealedBookIDs: [Int] = []
        var capturedFilter: (FilterField, FilterOperator, String)?

        let router = LibraryRouter(
            openReaderBookHandler: { book in openedBookIDs.append(book.id) },
            revealBookInFinderHandler: { book in revealedBookIDs.append(book.id) },
            openLibraryFilterHandler: { field, op, value in capturedFilter = (field, op, value) }
        )

        let book = CalibreBook(id: 42, title: "Router Test", relativePath: "Author/Router Test", authors: ["Author"])
        router.openReaderWindow(book: book)
        router.revealInFinder(book: book)
        router.openLibraryFilter(field: .tag, op: .equals, value: "Slow Burn")

        #expect(openedBookIDs == [42])
        #expect(revealedBookIDs == [42])
        #expect(capturedFilter?.0 == .tag)
        #expect(capturedFilter?.1 == .equals)
        #expect(capturedFilter?.2 == "Slow Burn")
    }
}
