// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation

/// Presentation anchor hooks supplied by either List mode (`LibraryRootView`) or
/// Email/Split mode (`EmailLibraryViewController`) when building a shared context menu.
@MainActor
struct LibraryContextMenuPresentation {
    let presentBookInfo: (CalibreBook) -> Void
    let presentCollectionPicker: ([Int], LibraryItem) -> Void
    let presentSeriesWorksPopover: ((SeriesGroup, LibraryItem) -> Void)?

    init(
        presentBookInfo: @escaping (CalibreBook) -> Void,
        presentCollectionPicker: @escaping ([Int], LibraryItem) -> Void,
        presentSeriesWorksPopover: ((SeriesGroup, LibraryItem) -> Void)? = nil
    ) {
        self.presentBookInfo = presentBookInfo
        self.presentCollectionPicker = presentCollectionPicker
        self.presentSeriesWorksPopover = presentSeriesWorksPopover
    }
}

/// Single canonical `NSMenu` builder shared by List mode and Email/Split mode so
/// single-work, grouped-series, and multi-selection context menus remain at 100% parity.
@MainActor
enum LibraryContextMenuBuilder {

    static func makeMenu(
        clicked: LibraryItem,
        selected: [LibraryItem],
        displayController: LibraryDisplayController,
        presentation: LibraryContextMenuPresentation
    ) -> NSMenu {
        let menu = NSMenu()
        let effectiveSelected = selected.isEmpty ? [clicked] : selected
        let isMulti = effectiveSelected.count > 1
        let targetBooks = effectiveSelected.flatMap(\.contextBooks)
        let session = displayController.session
        let activeCollectionID = displayController.activeCollectionFilterName

        if !isMulti, case .series(let series) = clicked {
            addSeriesMenuItems(
                to: menu,
                series: series,
                clicked: clicked,
                displayController: displayController,
                activeCollectionID: activeCollectionID,
                presentation: presentation
            )
            return menu
        }

        if isMulti {
            menu.addItem(ClosureMenuItem(title: "Open \(effectiveSelected.count) Items") {
                openItems(effectiveSelected)
            })
        } else {
            menu.addItem(ClosureMenuItem(title: "Open") {
                LibraryRouter.shared.openReaderWindow(book: clicked.primaryBook)
            })
            menu.addItem(ClosureMenuItem(title: "Book Info…") {
                presentation.presentBookInfo(clicked.primaryBook)
            })
        }

        menu.addItem(ClosureMenuItem(title: isMulti ? "Reveal Selected in Finder" : "Reveal in Finder") {
            LibraryRouter.shared.revealInFinder(books: targetBooks)
        })
        menu.addItem(.separator())

        if !isMulti {
            let book = clicked.primaryBook
            let isLiked = session.effectiveLikedIDs.contains(book.id)
            let isInReadLater = session.effectiveReadLaterIDs.contains(book.id)
            menu.addItem(ClosureMenuItem(title: isLiked ? "Unlike" : "Like") {
                displayController.toggleLiked(calibreIDs: [book.id])
            })
            menu.addItem(ClosureMenuItem(title: isInReadLater ? "Remove from Read Later" : "Add to Read Later") {
                displayController.toggleReadLater(calibreIDs: [book.id])
            })
        } else {
            let ids = targetBooks.map(\.id)
            menu.addItem(ClosureMenuItem(title: "Like Selected") {
                displayController.toggleLiked(calibreIDs: ids, desiredState: true)
            })
            menu.addItem(ClosureMenuItem(title: "Unlike Selected") {
                displayController.toggleLiked(calibreIDs: ids, desiredState: false)
            })
            menu.addItem(ClosureMenuItem(title: "Add Selected to Read Later") {
                displayController.toggleReadLater(calibreIDs: ids, desiredState: true)
            })
        }

        let ids = targetBooks.map(\.id)
        menu.addItem(ClosureMenuItem(title: isMulti ? "Mark Selected as Read" : "Mark as Read") {
            displayController.markRead(calibreIDs: ids)
        })
        menu.addItem(ClosureMenuItem(title: "Reset Reading Progress") {
            displayController.resetProgress(calibreIDs: ids)
        })
        menu.addItem(ClosureMenuItem(title: isMulti ? "Skip Selected" : "Skip") {
            displayController.skip(calibreIDs: ids)
        })
        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem(title: "Add to Collection…") {
            presentation.presentCollectionPicker(ids, clicked)
        })
        if let activeCollectionID {
            menu.addItem(ClosureMenuItem(title: "Remove from Collection") {
                displayController.removeFromCollection(named: activeCollectionID, calibreIDs: ids)
            })
        }

        if !isMulti, let primary = targetBooks.first,
           let blockMenuItem = BlockedMenuBuilder.makeSubmenuItem(
               for: targetBooks,
               ao3Metadata: displayController.ao3Metadata[primary.id],
               session: session
           ) {
            menu.addItem(.separator())
            menu.addItem(blockMenuItem)
        }

        return menu
    }

    // swiftlint:disable:next function_parameter_count
    private static func addSeriesMenuItems(
        to menu: NSMenu,
        series: SeriesGroup,
        clicked: LibraryItem,
        displayController: LibraryDisplayController,
        activeCollectionID: String?,
        presentation: LibraryContextMenuPresentation
    ) {
        let session = displayController.session
        let workIDs = series.works.map(\.id)

        menu.addItem(ClosureMenuItem(title: "Open Series") {
            LibraryRouter.shared.openReaderWindow(target: .series(series))
        })
        if let presentSeriesWorksPopover = presentation.presentSeriesWorksPopover {
            menu.addItem(ClosureMenuItem(title: "Show Individual Works") {
                presentSeriesWorksPopover(series, clicked)
            })
        }
        menu.addItem(ClosureMenuItem(title: "Reveal in Finder") {
            LibraryRouter.shared.revealInFinder(books: series.works)
        })
        menu.addItem(.separator())

        let likeState = session.seriesLikeState(for: series, collectionID: SystemCollectionID.liked)
        let likeItem = ClosureMenuItem(title: likeState == .full ? "Unlike Series" : "Like Series") {
            displayController.toggleLiked(series: series)
        }
        likeItem.isEnabled = series.isFlaggable
        menu.addItem(likeItem)

        let rlState = session.seriesLikeState(for: series, collectionID: SystemCollectionID.readLater)
        let rlItem = ClosureMenuItem(
            title: rlState == .full ? "Remove Series from Read Later" : "Add Series to Read Later"
        ) {
            displayController.toggleReadLater(series: series)
        }
        rlItem.isEnabled = series.isFlaggable
        menu.addItem(rlItem)

        menu.addItem(ClosureMenuItem(title: "Mark Series as Read") {
            displayController.markRead(calibreIDs: workIDs)
        })
        menu.addItem(ClosureMenuItem(title: "Reset Series Reading Progress") {
            displayController.resetProgress(calibreIDs: workIDs)
        })
        menu.addItem(ClosureMenuItem(title: "Skip Series") {
            displayController.skip(calibreIDs: workIDs)
        })
        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem(title: "Add to Collection…") {
            presentation.presentCollectionPicker(workIDs, clicked)
        })
        if let activeCollectionID {
            menu.addItem(ClosureMenuItem(title: "Remove from Collection") {
                displayController.removeFromCollection(named: activeCollectionID, calibreIDs: workIDs)
            })
        }
        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem(title: "Export Missing Works Manifest…") {
            SeriesListRow.exportManifest(for: series)
        })
        menu.addItem(ClosureMenuItem(title: "Export Series as Omnibus EPUB 3…") {
            SeriesListRow.exportOmnibus(for: series)
        })
    }

    static func openItems(_ targets: [LibraryItem]) {
        for item in targets {
            switch item.readingTarget {
            case .singleBook(let book):
                LibraryRouter.shared.openReaderWindow(book: book)
            case .series(let series):
                LibraryRouter.shared.openReaderWindow(target: .series(series))
            }
        }
    }
}
