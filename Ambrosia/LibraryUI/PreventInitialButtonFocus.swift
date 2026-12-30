import AppKit
import SwiftUI

// MARK: - PreventInitialButtonFocusModifier
//
// macOS 14 & 15 SwiftUI automatically focuses the first focusable control
// (usually the first button) in newly-opened sheets, panels, and windows,
// causing an unwanted focus ring / active highlight.
// This modifier removes that initial focus on appearance if the focused
// view is a button, while preserving keyboard focus if the user explicitly
// navigates via Tab.

struct PreventInitialButtonFocusModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(InitialFocusClearerRepresentable())
            .onAppear {
                InitialFocusClearer.scheduleClear(in: NSApp.keyWindow)
            }
    }
}

private enum InitialFocusClearer {
    @MainActor
    static func scheduleClear(in window: NSWindow?) {
        DispatchQueue.main.async { [weak window] in
            MainActor.assumeIsolated {
                if let window {
                    clearIfUnwantedFocus(in: window)
                } else {
                    for visibleWindow in NSApp.windows where visibleWindow.isVisible {
                        clearIfUnwantedFocus(in: visibleWindow)
                    }
                }
            }
        }
        Task { @MainActor [weak window] in
            try? await Task.sleep(for: .milliseconds(60))
            if let window {
                clearIfUnwantedFocus(in: window)
            }
        }
    }

    @MainActor
    private static func clearIfUnwantedFocus(in window: NSWindow) {
        guard window.isVisible,
              let responder = window.firstResponder,
              responder !== window else { return }

        // Preserve intentional focus on text inputs, tables, outlines, and reader web views.
        if responder is NSText || responder is NSTextField || responder is NSTableView {
            return
        }
        let typeName = String(describing: type(of: responder))
        if typeName.contains("WKWebView") || typeName.contains("TextView") || typeName.contains("TextField") {
            return
        }

        // Clear AppKit button/control responders and SwiftUI hosting/bridge responders
        // (macOS 15 SwiftUI often focuses the hosting/platform view for the first Button/Toggle/Picker).
        let isControlOrHosting =
            responder is NSButton ||
            responder is NSSegmentedControl ||
            responder is NSPopUpButton ||
            typeName.contains("Button") ||
            typeName.contains("HostingView") ||
            typeName.contains("PlatformViewHost") ||
            typeName.contains("SwiftUI")

        if isControlOrHosting {
            window.makeFirstResponder(nil)
        }
    }
}

private struct InitialFocusClearerRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> InitialFocusAnchorView {
        let view = InitialFocusAnchorView()
        view.setFrameSize(.zero)
        return view
    }

    func updateNSView(_ nsView: InitialFocusAnchorView, context: Context) {}
}

private final class InitialFocusAnchorView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        InitialFocusClearer.scheduleClear(in: window)
    }
}

extension View {
    func preventInitialButtonFocus() -> some View {
        modifier(PreventInitialButtonFocusModifier())
    }
}
