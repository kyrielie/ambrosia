import Foundation

/// Lock-synchronized task slot registry that allows safe cancellation from
/// `nonisolated deinit` without `nonisolated(unsafe)` task properties.
final class TaskSlotRegistry<Key: Hashable & Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [Key: Task<Void, Never>] = [:]

    subscript(key: Key) -> Task<Void, Never>? {
        get {
            lock.withLock { tasks[key] }
        }
        set {
            lock.withLock {
                tasks[key] = newValue
            }
        }
    }

    func cancel(_ key: Key) {
        let task = lock.withLock { tasks.removeValue(forKey: key) }
        task?.cancel()
    }

    func cancelAll() {
        let all = lock.withLock { () -> [Task<Void, Never>] in
            let values = Array(tasks.values)
            tasks.removeAll()
            return values
        }
        for task in all {
            task.cancel()
        }
    }
}
