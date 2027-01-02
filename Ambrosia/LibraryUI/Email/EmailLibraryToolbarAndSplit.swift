// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

// MARK: - EmailToolbarActionCarrier

struct EmailToolbarActionCarrier: View {
    let toolbarState: LibraryToolbarState
    let session: LibrarySession
    let displayController: LibraryDisplayController

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: toolbarState.triggerExport) {
                if toolbarState.triggerExport {
                    ExportManager.presentExportPanel(
                        books: displayController.books,
                        session: session,
                        filterResult: toolbarState.activeFilterResult,
                        toolbarState: toolbarState
                    )
                    toolbarState.triggerExport = false
                }
            }
            .onChange(of: toolbarState.triggerAnnotationExport) {
                if toolbarState.triggerAnnotationExport {
                    AnnotationExportManager.presentExportPanel(session: session)
                    toolbarState.triggerAnnotationExport = false
                }
            }
            .onChange(of: toolbarState.triggerEPUBExport) {
                guard let libraryRoot = LibraryEPUBExportCoordinator.consumeExportTrigger(
                    toolbarState: toolbarState,
                    session: session
                ) else { return }
                Task {
                    let rows = await ExportManager.buildExportRows(
                        currentPageBooks: displayController.books,
                        session: session,
                        filterResult: toolbarState.activeFilterResult,
                        toolbarState: toolbarState
                    )
                    let ao3Map = LibraryQueryHelpers.indexed(rows.compactMap { row in
                        row.ao3.map { (row.book.id, $0) }
                    })
                    let seriesEntriesByBook = await LibraryEPUBExportCoordinator.visibleSeriesEntries(
                        for: rows.map(\.book.id),
                        groupBySeries: toolbarState.groupBySeries,
                        session: session
                    )
                    ExportManager.presentEPUBExportPanel(
                        books: rows.map(\.book),
                        libraryRoot: libraryRoot,
                        ao3Map: ao3Map,
                        groupBySeries: toolbarState.groupBySeries,
                        seriesEntries: seriesEntriesByBook
                    )
                }
            }
    }
}

// MARK: - AmbrosiaEmailSplitViewController

final class AmbrosiaEmailSplitViewController: NSSplitViewController {

    var onDividerResize: (() -> Void)?

    override func splitView(
        _ splitView: NSSplitView,
        constrainSplitPosition proposedPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        guard dividerIndex >= 0, dividerIndex < splitViewItems.count - 1 else { return proposedPosition }
        let leadingItem = splitViewItems[dividerIndex]
        guard !leadingItem.isCollapsed else { return proposedPosition }
        let leadingOrigin = splitView.subviews[dividerIndex].frame.minX
        let minPosition = leadingOrigin + leadingItem.minimumThickness
        let maxPosition = leadingOrigin + leadingItem.maximumThickness
        return min(max(proposedPosition, minPosition), maxPosition)
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        onDividerResize?()
    }
}
