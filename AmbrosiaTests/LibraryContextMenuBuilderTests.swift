// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Ambrosia

@Suite("LibraryContextMenuBuilder")
@MainActor
struct LibraryContextMenuBuilderTests {

    private func makeBook(id: Int, title: String) -> CalibreBook {
        CalibreBook(id: id, title: title, relativePath: "Author/\(title)", authors: ["Author"])
    }

    @Test("Single book menu reflects liked, read-later, and active collection state")
    func singleBookMenuTitles() {
        let session = LibrarySession()
        let toolbar = LibraryToolbarState()
        var expr = FilterExpression()
        expr.groups = [
            FilterGroup(rules: [FilterRule(field: .collection, op: .equals, value: "Comfort Reads")])
        ]
        toolbar.filterExpression = expr
        let controller = LibraryDisplayController(session: session, toolbarState: toolbar)
        let book = makeBook(id: 10, title: "Single Work")
        session.effectiveLikedIDs.insert(10)

        let menu = LibraryContextMenuBuilder.makeMenu(
            clicked: .book(book),
            selected: [.book(book)],
            displayController: controller,
            presentation: LibraryContextMenuPresentation(
                presentBookInfo: { _ in },
                presentCollectionPicker: { _, _ in }
            )
        )
        let titles = menu.items.map(\.title).filter { !$0.isEmpty }
        #expect(titles.contains("Open"))
        #expect(titles.contains("Book Info…"))
        #expect(titles.contains("Unlike"))
        #expect(titles.contains("Add to Read Later"))
        #expect(titles.contains("Remove from Collection"))
    }

    @Test("Multi-selection menu exposes bulk Like, Unlike, Read Later, and Skip")
    func multiSelectionMenuTitles() {
        let session = LibrarySession()
        let toolbar = LibraryToolbarState()
        let controller = LibraryDisplayController(session: session, toolbarState: toolbar)
        let itemA = LibraryItem.book(makeBook(id: 1, title: "Work A"))
        let itemB = LibraryItem.book(makeBook(id: 2, title: "Work B"))

        let menu = LibraryContextMenuBuilder.makeMenu(
            clicked: itemA,
            selected: [itemA, itemB],
            displayController: controller,
            presentation: LibraryContextMenuPresentation(
                presentBookInfo: { _ in },
                presentCollectionPicker: { _, _ in }
            )
        )
        let titles = menu.items.map(\.title).filter { !$0.isEmpty }
        #expect(titles.contains("Open 2 Items"))
        #expect(titles.contains("Like Selected"))
        #expect(titles.contains("Unlike Selected"))
        #expect(titles.contains("Add Selected to Read Later"))
        #expect(titles.contains("Skip Selected"))
        #expect(!titles.contains("Book Info…"))
    }
}
