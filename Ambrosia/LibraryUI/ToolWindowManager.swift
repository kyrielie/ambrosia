// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation

/// Identifies secondary utility windows owned by the library shell.
enum ToolWindowID: Hashable, CaseIterable, Sendable {
    case activity
    case annotationsBrowser
    case collections
    case ftsSearchResults
    case ao3FilterPopup
    case libraryHealth
    case readingGoal
    case visibilityRules
}

/// Centralized registry for secondary tool `NSWindowController` instances,
/// providing uniform creation, focus restoration, and bulk teardown on library
/// close/switch instead of scattered ad-hoc singletons.
@MainActor
final class ToolWindowManager {
    static let shared = ToolWindowManager()

    private var controllers: [ToolWindowID: NSWindowController] = [:]

    func windowController(for id: ToolWindowID) -> NSWindowController? {
        controllers[id]
    }

    @discardableResult
    func show<T: NSWindowController>(
        _ id: ToolWindowID,
        factory: () -> T
    ) -> T {
        if let existing = controllers[id] as? T {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        let created = factory()
        controllers[id] = created
        created.showWindow(nil)
        created.window?.makeKeyAndOrderFront(nil)
        return created
    }

    func close(_ id: ToolWindowID) {
        controllers[id]?.close()
        controllers.removeValue(forKey: id)
    }

    func closeAll() {
        for controller in controllers.values {
            controller.close()
        }
        controllers.removeAll()
    }
}
