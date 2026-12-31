// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Ambrosia

@Suite("LibraryCommandHandler")
@MainActor
struct LibraryCommandHandlerTests {

    @Test("openSelected and addToCollection dispatch expected book IDs")
    func openAndCollectionDispatch() {
        let session = LibrarySession()
        let toolbar = LibraryToolbarState()
        let controller = LibraryDisplayController(session: session, toolbarState: toolbar)

        var openedBookIDs: [Int] = []
        let previousRouter = LibraryRouter.shared
        LibraryRouter.shared = LibraryRouter(openReaderBookHandler: { book in
            openedBookIDs.append(book.id)
        })
        defer { LibraryRouter.shared = previousRouter }

        let bookA = CalibreBook(id: 11, title: "Alpha", relativePath: "A/Alpha", authors: ["A"])
        let bookB = CalibreBook(id: 22, title: "Beta", relativePath: "B/Beta", authors: ["B"])
        let items: [LibraryItem] = [.book(bookA), .book(bookB)]

        LibraryCommandHandler.handle(
            .openSelected,
            selected: items,
            displayController: controller,
            presentCollectionPicker: { _, _ in }
        )
        #expect(openedBookIDs == [11, 22])

        var pickedIDs: [Int] = []
        var anchorID: String?
        LibraryCommandHandler.handle(
            .addToCollection,
            selected: items,
            displayController: controller,
            presentCollectionPicker: { ids, anchor in
                pickedIDs = ids
                anchorID = anchor.id
            }
        )
        #expect(pickedIDs == [11, 22])
        #expect(anchorID == items[0].id)
    }
}
