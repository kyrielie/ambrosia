// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// Centralized `@MainActor` presenter for alerts and file panels.
///
/// Presents as a window-attached sheet (`beginSheetModal(for:)`) whenever a host
/// window is visible, falling back to `runModal()` / `begin(...)` only when no
/// window exists. Under `AppEnvironment.isRunningTests`, never blocks the test
/// runner; tests can optionally install `testAlertHandler` / `testPanelHandler`.
@MainActor
enum WindowSheetPresenter {

    /// Optional test hook invoked instead of showing an alert when running tests.
    static var testAlertHandler: ((NSAlert) -> NSApplication.ModalResponse)?

    /// Optional test hook invoked instead of showing a file panel when running tests.
    static var testPanelHandler: ((NSSavePanel) -> NSApplication.ModalResponse)?

    static func resolveHostWindow(preferred: NSWindow? = nil) -> NSWindow? {
        if let preferred, preferred.isVisible {
            return preferred
        }
        if let key = NSApp.keyWindow, key.isVisible {
            return key
        }
        if let main = NSApp.mainWindow, main.isVisible {
            return main
        }
        if let library = LibraryRouter.shared.libraryWindowController?.window, library.isVisible {
            return library
        }
        return NSApp.windows.first(where: { $0.isVisible && !$0.isSheet })
    }

    static func presentAlert(
        _ alert: NSAlert,
        for window: NSWindow? = nil,
        completion: ((NSApplication.ModalResponse) -> Void)? = nil
    ) {
        if AppEnvironment.isRunningTests {
            let response = testAlertHandler?(alert) ?? .alertSecondButtonReturn
            completion?(response)
            return
        }

        if let host = resolveHostWindow(preferred: window) {
            if let attached = host.attachedSheet {
                alert.beginSheetModal(for: attached) { response in
                    completion?(response)
                }
            } else {
                alert.beginSheetModal(for: host) { response in
                    completion?(response)
                }
            }
        } else {
            let response = alert.runModal()
            completion?(response)
        }
    }

    @discardableResult
    static func presentAlert(
        _ alert: NSAlert,
        for window: NSWindow? = nil
    ) async -> NSApplication.ModalResponse {
        if AppEnvironment.isRunningTests {
            return testAlertHandler?(alert) ?? .alertSecondButtonReturn
        }
        return await withCheckedContinuation { continuation in
            presentAlert(alert, for: window) { response in
                continuation.resume(returning: response)
            }
        }
    }

    static func presentPanel(
        _ panel: NSSavePanel,
        for window: NSWindow? = nil,
        completion: @escaping (NSApplication.ModalResponse) -> Void
    ) {
        if AppEnvironment.isRunningTests {
            let response = testPanelHandler?(panel) ?? .cancel
            completion(response)
            return
        }

        if let host = resolveHostWindow(preferred: window) {
            if let attached = host.attachedSheet {
                panel.beginSheetModal(for: attached, completionHandler: completion)
            } else {
                panel.beginSheetModal(for: host, completionHandler: completion)
            }
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    @discardableResult
    static func presentPanel(
        _ panel: NSSavePanel,
        for window: NSWindow? = nil
    ) async -> NSApplication.ModalResponse {
        if AppEnvironment.isRunningTests {
            return testPanelHandler?(panel) ?? .cancel
        }
        return await withCheckedContinuation { continuation in
            presentPanel(panel, for: window) { response in
                continuation.resume(returning: response)
            }
        }
    }
}
