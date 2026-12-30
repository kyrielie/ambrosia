// SPDX-License-Identifier: GPL-3.0-only
import AppKit

final class IngestionCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _cancelled
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        _cancelled = true
    }
}

@MainActor
final class ImportProgressWindowController: NSWindowController {

    private let titleLabel = NSTextField(labelWithString: "Setting Up Library…")
    private let statusLabel = NSTextField(labelWithString: "Discovering EPUB files…")
    private let progressBar = NSProgressIndicator()
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    nonisolated let cancellation = IngestionCancellation()
    private var onCompletion: ((Bool) -> Void)?
    private var appearanceSync: AmbrosiaWindowAppearanceSync?

    nonisolated var isCancelled: Bool { cancellation.isCancelled }

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 160),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.center()
        window.isRestorable = false
        self.init(window: window)
        appearanceSync = AmbrosiaWindowAppearanceSync(window: window, scope: .library)
        setupUI()
    }

    private func setupUI() {
        guard let window = self.window else { return }
        window.title = "Ambrosia"

        let contentView = NSView(frame: window.contentView?.bounds ?? .zero)
        contentView.autoresizingMask = [.width, .height]
        window.contentView = contentView

        titleLabel.font = .systemFont(ofSize: 14, weight: .bold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        progressBar.isIndeterminate = true
        progressBar.style = .bar
        progressBar.translatesAutoresizingMaskIntoConstraints = false

        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        window.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance

        contentView.addSubview(titleLabel)
        contentView.addSubview(statusLabel)
        contentView.addSubview(progressBar)
        contentView.addSubview(cancelButton)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            statusLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            progressBar.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 14),
            progressBar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            progressBar.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            cancelButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16),
            cancelButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80)
        ])
    }

    @objc private func cancelTapped() {
        cancellation.cancel()
        cancelButton.isEnabled = false
        statusLabel.stringValue = "Cancelling…"
    }

    /// Shows scanning state while evaluating loose EPUBs.
    public func showScanningState(folderURL: URL) {
        titleLabel.stringValue = "Scanning Folder…"
        statusLabel.stringValue = "Looking for EPUB files in \"\(folderURL.lastPathComponent)\"…"
        progressBar.isIndeterminate = true
        progressBar.startAnimation(nil)
        self.showWindow(nil)
        self.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Starts the ingestion workflow for a folder of EPUBs.
    public func startIngestion(
        folderURL: URL,
        epubs: [DiscoveredEPUB],
        createDB: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        self.onCompletion = completion
        self.showWindow(nil)
        self.window?.makeKeyAndOrderFront(nil)

        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = Double(max(epubs.count, 1))
        progressBar.doubleValue = 0

        let token = self.cancellation
        Task { @MainActor [weak self] in
            let isCancelledClosure: @Sendable () -> Bool = {
                token.isCancelled
            }

            // Step 1: Create empty DB if requested
            if createDB {
                self?.titleLabel.stringValue = "Creating Library Database…"
                self?.statusLabel.stringValue = "Initializing Calibre schema…"
                do {
                    try await Task.detached(priority: .userInitiated) {
                        _ = try CalibreLibraryCreator.createEmptyLibrary(at: folderURL, overwrite: false)
                    }.value
                } catch {
                    await self?.showErrorAlert(error)
                    self?.close()
                    completion(false)
                    return
                }
            }

            // Step 2: Metadata Extraction & DB insertion
            self?.titleLabel.stringValue = "Extracting Metadata…"
            self?.progressBar.maxValue = Double(max(epubs.count, 1))
            self?.progressBar.doubleValue = 0

            do {
                let onImportProgress: @Sendable (CalibreLibraryWriter.ImportProgress) -> Void = { [weak self] info in
                    Task { @MainActor [weak self] in
                        self?.progressBar.doubleValue = Double(info.current)
                        self?.statusLabel.stringValue = "(\(info.current)/\(info.total)) \(info.currentTitle)"
                    }
                }
                _ = try await Task.detached(priority: .userInitiated) {
                    try CalibreLibraryWriter.importEPUBs(
                        epubs: epubs,
                        into: folderURL,
                        batchSize: 25,
                        progress: onImportProgress,
                        isCancelled: isCancelledClosure
                    )
                }.value
            } catch {
                await self?.showErrorAlert(error)
                self?.close()
                completion(false)
                return
            }

            if token.isCancelled {
                self?.close()
                completion(false)
                return
            }

            // Step 3: FTS Indexing
            self?.titleLabel.stringValue = "Building Full-Text Search…"
            self?.statusLabel.stringValue = "Indexing book text for instant search…"
            self?.progressBar.doubleValue = 0

            do {
                let onIndexProgress: @Sendable (CalibreFTSWriter.FTSProgress) -> Void = { [weak self] info in
                    Task { @MainActor [weak self] in
                        self?.progressBar.doubleValue = Double(info.current)
                        self?.statusLabel.stringValue = "(\(info.current)/\(info.total)) \(info.currentTitle)"
                    }
                }
                _ = try await DatabaseMaintenanceCoordinator.shared.withMaintenance(
                    kind: .indexingFTS,
                    detail: folderURL.lastPathComponent,
                    onCancel: {
                        token.cancel()
                    },
                    work: {
                        try await Task.detached(priority: .userInitiated) {
                            try CalibreFTSWriter.indexLibrary(
                                at: folderURL,
                                batchSize: 10,
                                progress: onIndexProgress,
                                isCancelled: isCancelledClosure
                            )
                        }.value
                    }
                )
            } catch {
                await self?.showErrorAlert(error)
            }

            let wasCancelled = token.isCancelled
            self?.close()
            completion(!wasCancelled)
        }
    }

    private func showErrorAlert(_ error: Error) async {
        let alert = NSAlert()
        alert.messageText = "Library Setup Failed"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .critical
        _ = await WindowSheetPresenter.presentAlert(alert, for: window)
    }
}
