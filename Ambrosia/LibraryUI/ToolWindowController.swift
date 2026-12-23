// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

/// Base `NSWindowController` for non-modal tool windows (Search Book Text,
/// Annotations Browser, Library Health, Reading Goals, Collections, Activity, Visibility Rules).
///
/// Standardizes:
/// - `isReleasedWhenClosed = false`, `isRestorable = false`
/// - Frame autosave with `center()` fallback
/// - Live `ReaderPreferences.shared.libraryAppearanceMode` tracking
/// - `.preferredColorScheme`, `.appAccentTint()`, and `.preventInitialButtonFocus()`
/// - No Esc-to-close (D1): Esc is handled by focused controls; `⌘W` closes.
@MainActor
class ToolWindowController: NSWindowController, NSWindowDelegate {

    init(
        title: String,
        initialSize: NSSize,
        minSize: NSSize,
        autosaveName: String,
        styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
    ) {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.minSize = minSize
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.setFrameAutosaveName(autosaveName)
        if !window.setFrameUsingName(autosaveName) {
            window.center()
        }
        super.init(window: window)
        window.delegate = self
        appearanceSync = AmbrosiaWindowAppearanceSync(window: window, scope: .library)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var appearanceSync: AmbrosiaWindowAppearanceSync?
    private(set) var hasRootView = false

    func setRootView<Content: View>(_ view: Content) {
        let wrapped = view
            .ambrosiaWindowStyling(role: .window, scope: .library)
            .preventInitialButtonFocus()
        let hosting = NSHostingView(rootView: wrapped)
        hosting.sizingOptions = []
        window?.contentView = hosting
        hasRootView = true
    }

    func clearRootView() {
        window?.contentView = nil
        hasRootView = false
    }

    func presentWindow() {
        appearanceSync?.apply()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    open func windowWillClose(_ notification: Notification) {
        // Subclasses may override to release transient state.
    }
}
