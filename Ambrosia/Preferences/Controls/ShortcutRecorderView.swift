import SwiftUI
import AppKit

/// A "click to record" control backed by a local NSEvent key-down monitor
/// while focused. Captures the next keystroke, hands it to the caller for
/// validation, and displays either the current binding or "Recording…"/an
/// unbound placeholder.
struct ShortcutRecorderView: NSViewRepresentable {
    var currentBinding: KeyBinding?
    var onRecord: (KeyBinding) -> Void

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.onRecord = onRecord
        button.updateTitle(binding: currentBinding)
        return button
    }

    func updateNSView(_ nsView: RecorderButton, context: Context) {
        nsView.onRecord = onRecord
        nsView.updateTitle(binding: currentBinding)
    }

    final class RecorderButton: NSButton {
        var onRecord: ((KeyBinding) -> Void)?
        nonisolated(unsafe) private var monitor: Any?
        private var isRecording = false

        init() {
            super.init(frame: .zero)
            bezelStyle = .rounded
            setButtonType(.momentaryPushIn)
            target = self
            action = #selector(startRecording)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let mouseDownMonitor { NSEvent.removeMonitor(mouseDownMonitor) }
            if let windowResignObserver { NotificationCenter.default.removeObserver(windowResignObserver) }
        }

        func updateTitle(binding: KeyBinding?) {
            guard !isRecording else { return }
            title = binding?.displayString ?? "Click to set"
        }

        nonisolated(unsafe) private var mouseDownMonitor: Any?
        nonisolated(unsafe) private var windowResignObserver: NSObjectProtocol?
        private var previousTitle: String = "Click to set"

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil, isRecording {
                stopRecording()
            }
        }

        override func resignFirstResponder() -> Bool {
            if isRecording { stopRecording() }
            return super.resignFirstResponder()
        }

        @objc private func startRecording() {
            guard !isRecording else { return }
            isRecording = true
            previousTitle = title
            title = "Type shortcut…"

            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }

                if event.keyCode == 53 { // Esc cancels
                    self.stopRecording()
                    return nil
                }

                if let binding = KeyBinding(event: event) {
                    self.stopRecording()
                    self.onRecord?(binding)
                    return nil
                }

                return event
            }

            mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, self.isRecording else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                if !self.bounds.contains(point) {
                    self.stopRecording()
                }
                return event
            }

            if let window {
                windowResignObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.stopRecording()
                    }
                }
            }
        }

        private func stopRecording() {
            isRecording = false
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            if let mouseDownMonitor {
                NSEvent.removeMonitor(mouseDownMonitor)
                self.mouseDownMonitor = nil
            }
            if let windowResignObserver {
                NotificationCenter.default.removeObserver(windowResignObserver)
                self.windowResignObserver = nil
            }
            title = previousTitle
        }
    }
}
