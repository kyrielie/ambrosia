import AppKit

/// Safely removes an AppKit `NSEvent` monitor token from a nonisolated `deinit`,
/// ensuring `NSEvent.removeMonitor` always executes on the main thread.
enum MainThreadEventMonitorCleanup {
    private struct TokenBox: @unchecked Sendable {
        let token: Any
    }

    static func remove(_ monitor: Any?) {
        guard let monitor else { return }
        if Thread.isMainThread {
            NSEvent.removeMonitor(monitor)
        } else {
            let box = TokenBox(token: monitor)
            DispatchQueue.main.async {
                NSEvent.removeMonitor(box.token)
            }
        }
    }
}

/// Owns local AppKit scroll-wheel and key-down event monitors for paginated reader mode
/// and guarantees cleanup in `deinit`.
@MainActor
final class ReaderInputMonitor {
    private nonisolated(unsafe) var scrollWheelMonitor: Any?
    private nonisolated(unsafe) var keyDownMonitor: Any?
    private var swipeAccumulatedDeltaX: CGFloat = 0

    deinit {
        MainThreadEventMonitorCleanup.remove(scrollWheelMonitor)
        MainThreadEventMonitorCleanup.remove(keyDownMonitor)
    }

    func install(
        in view: NSView,
        isPaginated: @escaping @MainActor () -> Bool,
        onNextPage: @escaping @MainActor () -> Void,
        onPreviousPage: @escaping @MainActor () -> Void
    ) {
        installScrollWheelMonitor(in: view, isPaginated: isPaginated, onNextPage: onNextPage, onPreviousPage: onPreviousPage)
        installKeyDownMonitor(in: view, isPaginated: isPaginated, onNextPage: onNextPage, onPreviousPage: onPreviousPage)
    }

    func removeAll() {
        if let monitor = scrollWheelMonitor {
            NSEvent.removeMonitor(monitor)
            scrollWheelMonitor = nil
        }
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
            keyDownMonitor = nil
        }
    }

    private func installScrollWheelMonitor(
        in view: NSView,
        isPaginated: @escaping @MainActor () -> Bool,
        onNextPage: @escaping @MainActor () -> Void,
        onPreviousPage: @escaping @MainActor () -> Void
    ) {
        guard scrollWheelMonitor == nil else { return }
        scrollWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self, weak view] event in
            guard let self, let view,
                  isPaginated(),
                  event.window === view.window else { return event }
            let localPoint = view.convert(event.locationInWindow, from: nil)
            guard view.bounds.contains(localPoint) else { return event }

            let isHorizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            switch event.phase {
            case .began:
                self.swipeAccumulatedDeltaX = 0
                return isHorizontal ? nil : event
            case .changed:
                guard isHorizontal || abs(self.swipeAccumulatedDeltaX) > 0 else { return event }
                self.swipeAccumulatedDeltaX += event.scrollingDeltaX
                return nil
            case .ended:
                let dx = self.swipeAccumulatedDeltaX
                self.swipeAccumulatedDeltaX = 0
                if abs(dx) > 30 {
                    if dx < 0 {
                        onNextPage()
                    } else {
                        onPreviousPage()
                    }
                    return nil
                }
                return isHorizontal ? nil : event
            case .cancelled:
                self.swipeAccumulatedDeltaX = 0
                return event
            default:
                if !event.momentumPhase.isEmpty && isHorizontal {
                    return nil
                }
                return event
            }
        }
    }

    private func installKeyDownMonitor(
        in view: NSView,
        isPaginated: @escaping @MainActor () -> Bool,
        onNextPage: @escaping @MainActor () -> Void,
        onPreviousPage: @escaping @MainActor () -> Void
    ) {
        guard keyDownMonitor == nil else { return }
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let view,
                  isPaginated(),
                  event.window === view.window else { return event }
            guard let responder = view.window?.firstResponder as? NSView,
                  responder.isDescendant(of: view) else { return event }
            if responder is NSText { return event }

            let disallowedModifiers: NSEvent.ModifierFlags = [.command, .option, .control]
            switch event.keyCode {
            case 123, 126:       // ← ↑
                guard event.modifierFlags.isDisjoint(with: disallowedModifiers.union(.shift)) else { return event }
                guard !event.isARepeat else { return nil }
                onPreviousPage()
                return nil
            case 124, 125:       // → ↓
                guard event.modifierFlags.isDisjoint(with: disallowedModifiers.union(.shift)) else { return event }
                guard !event.isARepeat else { return nil }
                onNextPage()
                return nil
            case 49:              // Space
                guard event.modifierFlags.isDisjoint(with: disallowedModifiers) else { return event }
                guard !event.isARepeat else { return nil }
                if event.modifierFlags.contains(.shift) {
                    onPreviousPage()
                } else {
                    onNextPage()
                }
                return nil
            default:
                return event
            }
        }
    }
}
