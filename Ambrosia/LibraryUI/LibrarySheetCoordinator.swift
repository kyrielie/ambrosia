import AppKit
import SwiftUI

/// Coordinates modal sheet and companion tool-window presentation for
/// `LibraryWindowController` so the window controller extension stays focused
/// on responder-chain forwarding.
@MainActor
enum LibrarySheetCoordinator {

    static func showFilterDrawerSheet(on windowController: LibraryWindowController) {
        guard let toolbarState = windowController.toolbarState,
              let session = windowController.session,
              let displayController = windowController.libraryViewController?.displayController else { return }
        windowController.presentSwiftUISheet(
            FilterDrawerView(
                expression: Binding(
                    get: { toolbarState.filterExpression },
                    set: { toolbarState.filterExpression = $0 }
                ),
                onApply: {
                    displayController.applyFilterRules()
                },
                onClear: {
                    if toolbarState.filterExpression.hasCompleteRules {
                        displayController.applyFilterRules()
                    } else {
                        displayController.clearAllFilters()
                    }
                },
                onDismiss: { [weak windowController] in
                    windowController?.toolbarState?.showFilterDrawer = false
                    windowController?.dismissAttachedSheet()
                }
            )
            .environment(toolbarState)
            .environment(session),
            onEnd: { [weak windowController] in
                windowController?.toolbarState?.showFilterDrawer = false
            }
        )
    }

    static func showCollectionsSheet(on windowController: LibraryWindowController) {
        guard let session = windowController.session else { return }
        CollectionsWindowController.show(session: session) { [weak windowController] collectionName in
            guard let windowController else { return }
            let lvc = windowController.libraryViewController ?? (windowController.contentViewController as? LibraryViewController)
            lvc?.displayController.addOrReplaceRule(
                FilterRule(field: .collection, op: .equals, value: collectionName)
            )
        }
    }

    static func showReadingGoalSheet(on windowController: LibraryWindowController) {
        guard let session = windowController.session else { return }
        ReadingGoalWindowController.show(session: session)
    }

    static func showActivityWindow(on windowController: LibraryWindowController) {
        guard let session = windowController.session else { return }
        ActivityWindowController.show(
            session: session,
            onApplySearch: { [weak windowController] searchText, filterExpression in
                guard let windowController, let toolbarState = windowController.toolbarState else { return }
                toolbarState.searchText = searchText
                toolbarState.filterExpression = filterExpression
                let lvc = windowController.libraryViewController ?? (windowController.contentViewController as? LibraryViewController)
                lvc?.displayController.applyFilterRules()
                windowController.window?.makeKeyAndOrderFront(nil)
            },
            onFilterTag: { [weak windowController] tagValue, field in
                guard let windowController else { return }
                let lvc = windowController.libraryViewController ?? (windowController.contentViewController as? LibraryViewController)
                lvc?.displayController.addOrReplaceRule(
                    FilterRule(field: field, op: .equals, value: tagValue)
                )
                windowController.window?.makeKeyAndOrderFront(nil)
            }
        )
    }

    static func showErrorLogSheet(on windowController: LibraryWindowController) {
        guard let session = windowController.session else { return }
        windowController.presentSwiftUISheet(
            ErrorLogView(
                onDismiss: { [weak windowController] in
                    windowController?.dismissAttachedSheet()
                }
            )
            .environment(session)
        )
    }

    static func showRSSPanel(on windowController: LibraryWindowController) {
        guard let session = windowController.session else { return }
        if session.feedServer?.isRunning == true {
            guard let feedServer = session.feedServer else { return }
            showManageFeedsSheet(on: windowController, feedServer: feedServer)
        } else {
            showRSSWarningSheet(on: windowController)
        }
    }

    static func showRSSWarningSheet(on windowController: LibraryWindowController) {
        windowController.presentSwiftUISheet(
            RSSPublishWarningView(
                onPublish: { [weak windowController] in
                    guard let windowController, let session = windowController.session else { return }
                    windowController.dismissAttachedSheet()
                    Task { @MainActor in
                        await session.startFeedServerAndWaitUntilListening()
                        guard let feedServer = session.feedServer else { return }
                        showManageFeedsSheet(on: windowController, feedServer: feedServer)
                    }
                },
                onCancel: { [weak windowController] in
                    windowController?.dismissAttachedSheet()
                }
            )
        )
    }

    static func showManageFeedsSheet(
        on windowController: LibraryWindowController,
        feedServer: LocalFeedServer
    ) {
        Task { @MainActor [weak windowController] in
            let collections = await feedServer.collectionList()
            guard let windowController,
                  windowController.window?.isVisible == true,
                  windowController.window?.attachedSheet == nil else { return }
            let baseURL = feedServer.localNetworkURLSync ?? "http://localhost:\(feedServer.port)"
            let libHash = windowController.session?.activePath.map { libraryHash(for: URL(fileURLWithPath: $0)) } ?? ""
            let snapshot = CurrentSearchSnapshot.load(libraryHash: libHash)

            windowController.presentSwiftUISheet(
                ManageFeedsView(
                    collections: collections,
                    baseURL: baseURL,
                    hasSearchSnapshot: snapshot != nil,
                    snapshotLabel: snapshot?.label,
                    onPublishSearch: { [weak windowController] in
                        Task { await windowController?.publishCurrentSearchSnapshot() }
                    },
                    onExportOPML: { [weak windowController] anchorView in
                        guard let windowController else { return }
                        windowController.exportOPML(feedServer: feedServer, anchorView: anchorView)
                    },
                    onSaveOPML: { [weak windowController] in
                        guard let windowController else { return }
                        windowController.saveOPML(feedServer: feedServer)
                    },
                    onStopServer: { [weak windowController] in
                        windowController?.dismissAttachedSheet()
                        windowController?.session?.stopFeedServer()
                        windowController?.refreshExportMenu()
                    },
                    onDone: { [weak windowController] in
                        windowController?.dismissAttachedSheet()
                    }
                )
            )
        }
    }
}
