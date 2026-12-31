import AppKit
import SwiftUI

/// Simple viewer for `error_log` (see `AmbrosiaMetaDB.recentErrors`), opened
/// alongside the existing Activity Feed rather than merged into it — errors
/// aren't a user-facing "activity" the way sessions/annotations/collection
/// changes are, and most are not book-linked, so they don't fit
/// `ActivityFeedEntry`'s book-centric row model. Presented as a sheet from
/// the same toolbar menu as `CollectionsView`/`ReadingGoalView` (see
/// `LibraryWindowController.makeExportMenu`).
struct ErrorLogView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.dismiss) private var dismiss

    var onDismiss: (() -> Void)?
    @State private var entries: [ErrorLogEntry] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showClearConfirmation = false

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(minWidth: 520, minHeight: 420)
        .preventInitialButtonFocus()
        .onExitCommand { doDismiss() }
        .confirmationDialog(
            "Clear Error Log?",
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear All Errors", role: .destructive) {
                Task { await clear() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all logged error entries from this library.")
        }
        .task { await load() }
    }

    private func doDismiss() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    private var header: some View {
        HStack {
            Button("Clear", role: .destructive) { showClearConfirmation = true }
                .disabled(entries.isEmpty)
            Spacer()
            Text("Error Log")
                .font(.headline)
            Spacer()
            Button("Done") {
                doDismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding()
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            Text(errorMessage)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if entries.isEmpty {
            ContentUnavailableView(
                "No Errors Logged",
                systemImage: "checkmark.circle",
                description: Text("Failures in AO3 extraction, EPUB parsing, and the feed server will appear here.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(entries) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(entry.subsystem)
                            .font(.subheadline.weight(.semibold))
                        Text(entry.operation)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(Self.dateFormatter.string(from: entry.occurredAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(entry.message)
                        .font(.body)
                        .textSelection(.enabled)
                    HStack(spacing: 10) {
                        if let calibreID = entry.calibreID {
                            Button("Open Work #\(calibreID)") {
                                openWorkInReader(calibreID: calibreID)
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                        Spacer()
                        Button("Copy") {
                            copyEntry(entry)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(.vertical, 4)
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    @MainActor
    private func load() async {
        guard let metaDB = session.metaDB else {
            errorMessage = "Open a Calibre library to see the error log."
            isLoading = false
            return
        }
        isLoading = true
        do {
            entries = try await metaDB.maintenanceStore.recentErrors(limit: 500)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func copyEntry(_ entry: ErrorLogEntry) {
        var text = "[\(Self.dateFormatter.string(from: entry.occurredAt))] [\(entry.subsystem)/\(entry.operation)] \(entry.message)"
        if let calibreID = entry.calibreID {
            text += " (Work #\(calibreID))"
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    private func openWorkInReader(calibreID: Int) {
        guard let library = session.library else { return }
        Task { @MainActor in
            let books = await library.booksForIDs([calibreID])
            if let book = books.first {
                LibraryRouter.shared.openReaderWindow(book: book)
            }
        }
    }

    @MainActor
    private func clear() async {
        guard let metaDB = session.metaDB else { return }
        do {
            try await metaDB.maintenanceStore.clearErrorLog()
            entries = []
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
