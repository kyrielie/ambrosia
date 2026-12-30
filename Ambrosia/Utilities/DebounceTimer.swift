import Foundation

final class DebounceTimer: @unchecked Sendable {
    private var workItem: DispatchWorkItem?
    private let lock = NSLock()
    private let queue: DispatchQueue
    private let delay: TimeInterval

    init(delay: TimeInterval, queue: DispatchQueue = .main) {
        self.delay = delay
        self.queue = queue
    }

    deinit {
        lock.withLock {
            workItem?.cancel()
            workItem = nil
        }
    }

    func schedule(_ action: @escaping @Sendable () -> Void) {
        lock.withLock {
            workItem?.cancel()
            let item = DispatchWorkItem(block: action)
            workItem = item
            queue.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    func cancel() {
        lock.withLock {
            workItem?.cancel()
            workItem = nil
        }
    }
}
