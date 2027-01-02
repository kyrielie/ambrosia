// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import os

/// Thread-safe keyed registry for cancellable `Task<Void, Never>` handles.
///
/// Storing a `NamedTaskSlotRegistry` on a `@MainActor` controller allows replacing a
/// named slot (automatically cancelling any superseded in-flight task) and
/// cancelling all remaining tasks from `deinit` cleanly under Swift 6 strict concurrency.
final class NamedTaskSlotRegistry: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [String: Task<Void, Never>]())

    deinit {
        cancelAll()
    }

    @discardableResult
    func register(slot: String, task: Task<Void, Never>) -> Task<Void, Never> {
        let previous = lock.withLock { slots -> Task<Void, Never>? in
            let old = slots[slot]
            slots[slot] = task
            return old
        }
        previous?.cancel()
        return task
    }

    @MainActor
    @discardableResult
    func replace(
        slot: String,
        priority: TaskPriority? = nil,
        operation: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        let task = Task(priority: priority) { @MainActor in
            await operation()
        }
        return register(slot: slot, task: task)
    }

    @discardableResult
    func replaceDetached(
        slot: String,
        priority: TaskPriority? = nil,
        operation: @escaping @Sendable () async -> Void
    ) -> Task<Void, Never> {
        let task = Task.detached(priority: priority, operation: operation)
        return register(slot: slot, task: task)
    }

    func cancel(slot: String) {
        let existing = lock.withLock { slots in
            slots.removeValue(forKey: slot)
        }
        existing?.cancel()
    }

    func cancelAll() {
        let drained = lock.withLock { slots -> [Task<Void, Never>] in
            let all = Array(slots.values)
            slots.removeAll()
            return all
        }
        for task in drained {
            task.cancel()
        }
    }

    var activeSlots: Set<String> {
        lock.withLock { Set($0.keys) }
    }
}
