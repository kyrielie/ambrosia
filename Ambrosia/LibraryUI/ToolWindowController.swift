import AppKit
import SwiftUI

/// Shared base class for Ambrosia's standalone tool windows (Collections,
/// Reading Goals, Activity, Library Health, Visibility Rules, Annotations
/// Browser, FTS Search Results).
///
/// Consolidates standard window chrome, frame autosave, appearance syncing,
/// SwiftUI root-view hosting, and `ToolWindowManager` lifecycle registration.
class ToolWindowController: NSWindowController, NSWindowDelegate {

    private let registryKey: String

    init(
        title: String,
        initialSize: NSSize,
        minSize: NSSize,
        autosaveName: String,
        styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
    ) {
        self.registryKey = autosaveName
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
        ToolWindowManager.shared.register(key: registryKey, controller: self)
        appearanceSync?.apply()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    open func windowWillClose(_ notification: Notification) {
        ToolWindowManager.shared.unregister(key: registryKey)
    }
}
