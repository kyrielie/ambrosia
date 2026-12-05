import AppKit
import SwiftUI

// MARK: - FTS Search Results Window Controller

@MainActor
final class FTSSearchResultsWindowController: ToolWindowController {

    static let shared = FTSSearchResultsWindowController()

    private let viewModel = FTSSearchViewModel()

    private init() {
        super.init(
            title: "Search Book Text",
            initialSize: NSSize(width: 780, height: 720),
            minSize: NSSize(width: 560, height: 460),
            autosaveName: "AmbrosiaFTSSearchWindow"
        )
    }

    override func windowWillClose(_ notification: Notification) {
        viewModel.clearResultsOnWindowClose()
        clearRootView()
    }

    static func show() {
        if !shared.hasRootView {
            shared.setRootView(FTSSearchResultsView(viewModel: shared.viewModel))
        }
        shared.presentWindow()
    }
}
