// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Ambrosia

@Suite("DualModeParityBehavioral")
@MainActor
struct DualModeParityBehavioralTests {

    private func makeBook(id: Int, title: String) -> CalibreBook {
        CalibreBook(id: id, title: title, relativePath: "Author/\(title)", authors: ["Author"])
    }

    private func makeSeries(id: String, name: String, works: [CalibreBook]) -> SeriesGroup {
        SeriesGroup(
            id: id,
            seriesKey: id,
            seriesName: name,
            works: works,
            allFandoms: [],
            allRelationships: [],
            allCharacters: [],
            allCategories: [],
            allWarnings: [],
            allRatings: [],
            allAdditionalTags: [],
            allTags: [],
            allAuthors: ["Author"],
            allDescriptions: [],
            totalWordCount: 12000,
            chapterCurrentTotal: works.count,
            chapterTotalTotal: works.count,
            hasUnknownChapterTotal: false,
            earliestPublished: nil,
            latestUpdated: nil,
            workIndices: Array(1...works.count),
            missingIndices: [],
            isComplete: true
        )
    }

    private func nonEmptyTitles(of menu: NSMenu) -> [String] {
        menu.items.map(\.title).filter { !$0.isEmpty }
    }

    @Test("List mode and Email/Split mode build identical single-work and multi-work context menus")
    func singleAndMultiWorkContextMenuParity() {
        let session = LibrarySession()
        let toolbar = LibraryToolbarState()
        var expr = FilterExpression()
        expr.groups = [
            FilterGroup(rules: [FilterRule(field: .collection, op: .equals, value: "Favorites")])
        ]
        toolbar.filterExpression = expr
        let controller = LibraryDisplayController(session: session, toolbarState: toolbar)

        let bookA = makeBook(id: 101, title: "Work A")
        let bookB = makeBook(id: 102, title: "Work B")
        session.effectiveLikedIDs.insert(101)
        session.effectiveReadLaterIDs.insert(101)

        let listPresentation = LibraryContextMenuPresentation(
            presentBookInfo: { _ in },
            presentCollectionPicker: { _, _ in },
            presentSeriesWorksPopover: { _, _ in }
        )
        let emailPresentation = LibraryContextMenuPresentation(
            presentBookInfo: { _ in },
            presentCollectionPicker: { _, _ in }
        )

        let listSingle = LibraryContextMenuBuilder.makeMenu(
            clicked: .book(bookA),
            selected: [.book(bookA)],
            displayController: controller,
            presentation: listPresentation
        )
        let emailSingle = LibraryContextMenuBuilder.makeMenu(
            clicked: .book(bookA),
            selected: [.book(bookA)],
            displayController: controller,
            presentation: emailPresentation
        )
        #expect(nonEmptyTitles(of: listSingle) == nonEmptyTitles(of: emailSingle))
        #expect(nonEmptyTitles(of: emailSingle).contains("Unlike"))
        #expect(nonEmptyTitles(of: emailSingle).contains("Remove from Read Later"))
        #expect(nonEmptyTitles(of: emailSingle).contains("Remove from Collection"))

        let multiItems: [Ambrosia.LibraryItem] = [.book(bookA), .book(bookB)]
        let listMulti = LibraryContextMenuBuilder.makeMenu(
            clicked: multiItems[0],
            selected: multiItems,
            displayController: controller,
            presentation: listPresentation
        )
        let emailMulti = LibraryContextMenuBuilder.makeMenu(
            clicked: multiItems[0],
            selected: multiItems,
            displayController: controller,
            presentation: emailPresentation
        )
        #expect(nonEmptyTitles(of: listMulti) == nonEmptyTitles(of: emailMulti))
        #expect(nonEmptyTitles(of: emailMulti).contains("Open 2 Items"))
        #expect(nonEmptyTitles(of: emailMulti).contains("Skip Selected"))
    }

    @Test("Series context menu matches across modes except optional List-mode popover item")
    func seriesContextMenuParity() {
        let session = LibrarySession()
        let toolbar = LibraryToolbarState()
        let controller = LibraryDisplayController(session: session, toolbarState: toolbar)

        let series = makeSeries(
            id: "series:parity-test",
            name: "Parity Trilogy",
            works: [makeBook(id: 201, title: "Part 1"), makeBook(id: 202, title: "Part 2")]
        )
        let item = LibraryItem.series(series)

        let listTitles = nonEmptyTitles(of: LibraryContextMenuBuilder.makeMenu(
            clicked: item,
            selected: [item],
            displayController: controller,
            presentation: LibraryContextMenuPresentation(
                presentBookInfo: { _ in },
                presentCollectionPicker: { _, _ in },
                presentSeriesWorksPopover: { _, _ in }
            )
        ))
        let emailTitles = nonEmptyTitles(of: LibraryContextMenuBuilder.makeMenu(
            clicked: item,
            selected: [item],
            displayController: controller,
            presentation: LibraryContextMenuPresentation(
                presentBookInfo: { _ in },
                presentCollectionPicker: { _, _ in }
            )
        ))

        #expect(listTitles.contains("Show Individual Works"))
        #expect(!emailTitles.contains("Show Individual Works"))
        #expect(listTitles.filter { $0 != "Show Individual Works" } == emailTitles)
        #expect(emailTitles.contains("Export Series as Omnibus EPUB 3…"))
    }

    @Test("Optimistic skip updates session state identically via controller and command handler")
    func optimisticSkipParity() {
        let session = LibrarySession()
        let toolbar = LibraryToolbarState()
        let controller = LibraryDisplayController(session: session, toolbarState: toolbar)

        let bookA = makeBook(id: 301, title: "Skip A")
        let bookB = makeBook(id: 302, title: "Skip B")
        session.explicitReadLaterIDs = [301, 302]
        session.effectiveReadLaterIDs = [301, 302]
        let initialVisibilityVersion = session.visibilityVersion
        let initialCollectionVersion = session.collectionVersion

        controller.skip(calibreIDs: [bookA.id])
        #expect(session.cachedSkippedIDs.contains(301))
        #expect(!session.explicitReadLaterIDs.contains(301))
        #expect(!session.effectiveReadLaterIDs.contains(301))

        LibraryCommandHandler.handle(
            .skip,
            selected: [.book(bookB)],
            displayController: controller,
            presentCollectionPicker: { _, _ in }
        )
        #expect(session.cachedSkippedIDs.contains(302))
        #expect(!session.explicitReadLaterIDs.contains(302))
        #expect(!session.effectiveReadLaterIDs.contains(302))
        #expect(session.visibilityVersion >= initialVisibilityVersion + 2)
        #expect(session.collectionVersion >= initialCollectionVersion + 2)
    }

    @Test("Mixed book and series open routes identically via context menu and command handler")
    func mixedOpenRoutingParity() {
        let session = LibrarySession()
        let toolbar = LibraryToolbarState()
        let controller = LibraryDisplayController(session: session, toolbarState: toolbar)

        let standalone = makeBook(id: 401, title: "Standalone")
        let series = makeSeries(
            id: "series:open-test",
            name: "Open Series",
            works: [makeBook(id: 402, title: "S1"), makeBook(id: 403, title: "S2")]
        )
        let mixed: [Ambrosia.LibraryItem] = [.book(standalone), .series(series)]

        var menuOpenedBooks: [Int] = []
        var menuOpenedSeriesIDs: [String] = []
        var commandOpenedBooks: [Int] = []
        var commandOpenedSeriesIDs: [String] = []

        let previousRouter = LibraryRouter.shared
        defer { LibraryRouter.shared = previousRouter }

        LibraryRouter.shared = LibraryRouter(
            openReaderBookHandler: { book in menuOpenedBooks.append(book.id) },
            openReaderTargetHandler: { target in
                if case .series(let openedSeries) = target {
                    menuOpenedSeriesIDs.append(openedSeries.id)
                }
            }
        )
        LibraryContextMenuBuilder.openItems(mixed)

        LibraryRouter.shared = LibraryRouter(
            openReaderBookHandler: { book in commandOpenedBooks.append(book.id) },
            openReaderTargetHandler: { target in
                if case .series(let openedSeries) = target {
                    commandOpenedSeriesIDs.append(openedSeries.id)
                }
            }
        )
        LibraryCommandHandler.handle(
            .openSelected,
            selected: mixed,
            displayController: controller,
            presentCollectionPicker: { _, _ in }
        )

        #expect(menuOpenedBooks == [401])
        #expect(commandOpenedBooks == [401])
        #expect(menuOpenedSeriesIDs == ["series:open-test"])
        #expect(commandOpenedSeriesIDs == ["series:open-test"])
    }

    @Test("Registered toolbarState listCommandHandler dispatches Email-mode commands and ignores showSeriesWorks")
    func emailModeCommandHandlerParity() {
        let session = LibrarySession()
        let toolbar = LibraryToolbarState()
        let controller = LibraryDisplayController(session: session, toolbarState: toolbar)
        let series = makeSeries(
            id: "series:email-cmd",
            name: "Email Series",
            works: [makeBook(id: 501, title: "Part 1"), makeBook(id: 502, title: "Part 2")]
        )
        let item = LibraryItem.series(series)
        var pickedIDs: [Int] = []

        toolbar.listCommandHandler = { command in
            LibraryCommandHandler.handle(
                command,
                selected: [item],
                displayController: controller,
                presentCollectionPicker: { ids, _ in pickedIDs = ids }
            )
        }

        toolbar.listCommandHandler?(.addToCollection)
        #expect(pickedIDs == [501, 502])

        toolbar.listCommandHandler?(.showSeriesWorks)
        toolbar.listCommandHandler?(.skip)
        #expect(session.cachedSkippedIDs.contains(501))
        #expect(session.cachedSkippedIDs.contains(502))
    }
}
