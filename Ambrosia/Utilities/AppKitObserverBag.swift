// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import os

/// Thread-safe RAII container for `NotificationCenter` observers, `NSEvent` monitors,
/// and `NSKeyValueObservation` tokens.
///
/// Storing an `AppKitObserverBag` on a `@MainActor` controller or view allows `deinit`
/// to deregister all tokens cleanly without `nonisolated(unsafe)` storage properties.
final class AppKitObserverBag: @unchecked Sendable {
    private struct EventMonitorBox: @unchecked Sendable {
        let token: Any
    }

    private struct NotificationEntry: @unchecked Sendable {
        let center: NotificationCenter
        let token: NSObjectProtocol
    }

    private struct State: @unchecked Sendable {
        var notifications: [NotificationEntry] = []
        var eventMonitors: [EventMonitorBox] = []
        var kvoTokens: [NSKeyValueObservation] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    deinit {
        removeAll()
    }

    @discardableResult
    func addObserver(
        forName name: Notification.Name?,
        object: Any? = nil,
        center: NotificationCenter = .default,
        queue: OperationQueue? = .main,
        using block: @escaping @Sendable (Notification) -> Void
    ) -> NSObjectProtocol {
        let token = center.addObserver(forName: name, object: object, queue: queue, using: block)
        let entry = NotificationEntry(center: center, token: token)
        lock.withLock { state in
            state.notifications.append(entry)
        }
        return token
    }

    func store(notificationTokens: [NSObjectProtocol], center: NotificationCenter = .default) {
        let entries = notificationTokens.map { NotificationEntry(center: center, token: $0) }
        lock.withLock { state in
            state.notifications.append(contentsOf: entries)
        }
    }

    func addEventMonitor(_ token: Any) {
        let box = EventMonitorBox(token: token)
        lock.withLock { state in
            state.eventMonitors.append(box)
        }
    }

    func addKVO(_ observation: NSKeyValueObservation) {
        lock.withLock { state in
            state.kvoTokens.append(observation)
        }
    }

    var isEmpty: Bool {
        lock.withLock { state in
            state.notifications.isEmpty && state.eventMonitors.isEmpty && state.kvoTokens.isEmpty
        }
    }

    func removeAll() {
        let drained = lock.withLock { state -> State in
            let copy = state
            state = State()
            return copy
        }

        for entry in drained.notifications {
            entry.center.removeObserver(entry.token)
        }
        for observation in drained.kvoTokens {
            observation.invalidate()
        }
        if !drained.eventMonitors.isEmpty {
            let monitors = drained.eventMonitors
            if Thread.isMainThread {
                for box in monitors {
                    NSEvent.removeMonitor(box.token)
                }
            } else {
                DispatchQueue.main.async {
                    for box in monitors {
                        NSEvent.removeMonitor(box.token)
                    }
                }
            }
        }
    }
}
