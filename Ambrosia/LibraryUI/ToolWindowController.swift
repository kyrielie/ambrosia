// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Observation
import SwiftUI

/// Base `NSWindowController` for non-modal tool windows (Search Book Text,
/// Annotations Browser, Library Health, Reading Goals, Collections, Visibility Rules).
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
        window.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance

        super.init(window: window)
        window.delegate = self
        observeLibraryAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private(set) var hasRootView = false

    func setRootView<Content: View>(_ view: Content) {
        let wrapped = ToolWindowAppearanceWrapper {
            view
                .appAccentTint()
                .preventInitialButtonFocus()
        }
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
        applyLibraryAppearance()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    open func windowWillClose(_ notification: Notification) {
        // Subclasses may override to release transient state.
    }

    private func applyLibraryAppearance() {
        window?.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
    }

    private func observeLibraryAppearance() {
        withObservationTracking {
            _ = ReaderPreferences.shared.libraryAppearanceMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.applyLibraryAppearance()
                self?.observeLibraryAppearance()
            }
        }
    }
}

private struct ToolWindowAppearanceWrapper<Content: View>: View {
    @Bindable private var prefs = ReaderPreferences.shared
    let content: () -> Content

    var body: some View {
        content()
            .preferredColorScheme(prefs.resolvedLibraryColorScheme)
    }
}
