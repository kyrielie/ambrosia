// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

/// Embeds a zero-size `NSView` in the SwiftUI hierarchy and invokes `onWindow`
/// with the hosting `NSWindow` whenever it updates. Necessary when a view lives
/// inside a `.sheet()`, which AppKit renders in a child window separate from the
/// main window.
struct WindowAccessorView: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let callback = onWindow
        DispatchQueue.main.async { [weak nsView] in
            MainActor.assumeIsolated {
                guard let nsView else { return }
                callback(nsView.window)
            }
        }
    }
}
