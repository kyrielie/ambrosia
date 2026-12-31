// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Shared keyboard-command dispatcher for `LibraryListCommand` so List mode and
/// Email/Split mode execute identical actions on the active selection.
@MainActor
enum LibraryCommandHandler {

    static func handle(
        _ command: LibraryListCommand,
        selected: [LibraryItem],
        displayController: LibraryDisplayController,
        presentCollectionPicker: ([Int], LibraryItem) -> Void,
        presentSeriesWorksPopover: ((SeriesGroup, LibraryItem) -> Void)? = nil
    ) {
        guard !selected.isEmpty else { return }
        let targetBooks = selected.flatMap(\.contextBooks)
        let targetIDs = targetBooks.map(\.id)

        switch command {
        case .openSelected:
            LibraryContextMenuBuilder.openItems(selected)
        case .toggleLike:
            for item in selected {
                switch item {
                case .series(let series):
                    if series.isFlaggable { displayController.toggleLiked(series: series) }
                case .book(let book), .orphanedSeriesEntry(let book, _):
                    displayController.toggleLiked(calibreIDs: [book.id])
                }
            }
        case .toggleReadLater:
            if selected.count == 1, let first = selected.first {
                switch first {
                case .series(let series):
                    if series.isFlaggable { displayController.toggleReadLater(series: series) }
                case .book(let book), .orphanedSeriesEntry(let book, _):
                    displayController.toggleReadLater(calibreIDs: [book.id])
                }
            } else {
                displayController.toggleReadLater(calibreIDs: targetIDs, desiredState: true)
            }
        case .markRead:
            displayController.markRead(calibreIDs: targetIDs)
        case .skip:
            displayController.skip(calibreIDs: targetIDs)
        case .addToCollection:
            guard let anchorItem = selected.first else { return }
            presentCollectionPicker(targetIDs, anchorItem)
        case .showSeriesWorks:
            guard selected.count == 1, case .series(let series) = selected.first else { return }
            presentSeriesWorksPopover?(series, selected[0])
        }
    }
}
