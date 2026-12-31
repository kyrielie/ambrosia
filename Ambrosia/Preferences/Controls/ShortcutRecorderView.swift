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
        private let observerBag = AppKitObserverBag()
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

        func updateTitle(binding: KeyBinding?) {
            guard !isRecording else { return }
            title = binding?.displayString ?? "Click to set"
        }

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

            if let keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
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
            }) {
                observerBag.addEventMonitor(keyMonitor)
            }

            if let clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
                guard let self, self.isRecording else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                if !self.bounds.contains(point) {
                    self.stopRecording()
                }
                return event
            }) {
                observerBag.addEventMonitor(clickMonitor)
            }

            if let window {
                observerBag.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: window
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.stopRecording()
                    }
                }
            }
        }

        private func stopRecording() {
            isRecording = false
            observerBag.removeAll()
            title = previousTitle
        }
    }
}
