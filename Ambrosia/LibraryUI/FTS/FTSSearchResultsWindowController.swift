import AppKit
import SwiftUI

// MARK: - FTS Search Results Window Controller

final class FTSSearchResultsWindowController: NSWindowController, NSWindowDelegate {

    static let shared = FTSSearchResultsWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Search Library Body Text"
        window.minSize = NSSize(width: 550, height: 450)
        window.center()
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.setFrameAutosaveName("AmbrosiaFTSSearchWindow")
        if !window.setFrameUsingName("AmbrosiaFTSSearchWindow") {
            window.center()
        }

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
    }

    @MainActor
    static func show() {
        if shared.window?.contentView == nil {
            shared.window?.contentView = NSHostingView(rootView: FTSSearchResultsView())
        }
        shared.showWindow(nil)
        shared.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
