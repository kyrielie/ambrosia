import AppKit
import SwiftUI

// MARK: - Reader HUD & Error Overlay

extension ReaderViewController {
    // MARK: - Error display

    @MainActor
    func showError(_ message: String) {
        clearErrorView()
        let bookFolderURL = hostContext.libraryRootURL?.appendingPathComponent(book.relativePath)
        let errorView = ContentUnavailableView {
            Label("Could Not Open Book", systemImage: "book.closed")
                .foregroundStyle(.primary)
        } description: {
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        } actions: {
            HStack(spacing: 10) {
                Button("Retry") { [weak self] in
                    guard let self else { return }
                    self.clearErrorView()
                    Task { @MainActor in
                        await self.loadEPUB()
                    }
                }
                .buttonStyle(.borderedProminent)

                if let folderURL = bookFolderURL {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([folderURL])
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(ReaderPreferences.shared.resolvedLibraryColorScheme)

        let host = NSHostingView(rootView: errorView)
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.topAnchor.constraint(equalTo: view.topAnchor),
            host.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        errorHostingView = host
        webView.isHidden = true
    }

    @MainActor
    func clearErrorView() {
        errorHostingView?.removeFromSuperview()
        errorHostingView = nil
        webView?.isHidden = false
    }

    // MARK: - Context menu actions

    @objc func searchInBrowser() {
        webBridge.evaluate("window.getSelection().toString()") { result, _ in
            guard let text = result as? String, !text.isEmpty else { return }
            guard var comps = URLComponents(string: "https://www.google.com/search") else { return }
            comps.queryItems = [URLQueryItem(name: "q", value: text)]
            if let url = comps.url { NSWorkspace.shared.open(url) }
        }
    }

    @objc func shareSelection() {
        webBridge.evaluate("window.getSelection().toString()") { [weak self] result, _ in
            guard let self, let text = result as? String, !text.isEmpty else { return }
            let formatted = "\u{201C}\(text)\u{201D}\n\n\u{2014} \(self.book.displayTitle), by \(self.book.displayAuthors)"
            Task { @MainActor in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(formatted, forType: .string)
                self.showHUD("Copied to clipboard")
            }
        }
    }

    // MARK: - HUD

    func showHUD(_ message: String) {
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.isBezeled = false; label.isEditable = false
        label.backgroundColor = .clear; label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        label.sizeToFit()

        let padding: CGFloat = 14, vPad: CGFloat = 8
        let pillH = label.frame.height + vPad * 2

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        container.layer?.cornerRadius = pillH / 2

        container.addSubview(label)
        container.alphaValue = 0
        view.addSubview(container)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: vPad),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -vPad),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: padding),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -padding),
            container.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -40)
        ])

        NSAccessibility.post(
            element: view,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ]
        )

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            container.animator().alphaValue = 1
        } completionHandler: {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1500))
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.3
                    container.animator().alphaValue = 0
                } completionHandler: {
                    Task { @MainActor in
                        container.removeFromSuperview()
                    }
                }
            }
        }
    }

}

// MARK: - String UUID helper

extension String {
    func inserting(dashes: Bool) -> String {
        guard dashes, count == 32 else { return self }
        var uuid = self
        for dashOffset in [20, 16, 12, 8] { uuid.insert("-", at: uuid.index(uuid.startIndex, offsetBy: dashOffset)) }
        return uuid
    }
}
