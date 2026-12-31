import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - AO3 Extraction Diagnostics Sheet

struct AO3ExtractionDiagnosticsSheet: View {
    let session: LibrarySession
    @Environment(\.dismiss) private var dismiss
    @State private var diagnostics: [AO3ExtractionDiagnostic] = []
    @State private var bookDetails: [Int: (title: String, authors: String)] = [:]
    @State private var filterFailuresOnly = false
    @State private var isLoading = true

    var filteredDiagnostics: [AO3ExtractionDiagnostic] {
        if filterFailuresOnly {
            return diagnostics.filter { $0.status == "failed" || $0.reason.localizedCaseInsensitiveContains("error") }
        }
        return diagnostics
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("AO3 Extraction Diagnostics")
                        .font(.headline)
                    let failureCount = diagnostics.filter {
                        $0.status == "failed" || $0.reason.localizedCaseInsensitiveContains("error")
                    }.count
                    let nonAO3Count = diagnostics.count - failureCount
                    Text("\(diagnostics.count) total books without AO3 metadata (\(failureCount) errors, \(nonAO3Count) non-AO3/skipped)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("View in Library") {
                    LibraryRouter.shared.showLibraryWindow()
                    LibraryRouter.shared.libraryWindowController?.showFailedExtractions()
                    dismiss()
                }
                .controlSize(.small)
                .disabled(filteredDiagnostics.isEmpty)

                Toggle("Show failures only", isOn: $filterFailuresOnly)
                    .toggleStyle(.checkbox)
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()

            Divider()

            if isLoading {
                Spacer()
                ProgressView("Loading diagnostics…")
                Spacer()
            } else if filteredDiagnostics.isEmpty {
                Spacer()
                Text(filterFailuresOnly ? "No hard parsing errors found." : "All books in this library have AO3 metadata.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List(filteredDiagnostics) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                if let info = bookDetails[item.calibreID] {
                                    Text(info.title)
                                        .font(.callout.weight(.medium))
                                    if !info.authors.isEmpty {
                                        Text("by \(info.authors)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } else {
                                    Text(item.epubFilename ?? "Calibre ID \(item.calibreID)")
                                        .font(.callout.weight(.medium))
                                }
                            }
                            Spacer()
                            let isFailed = item.status == "failed" || item.reason.localizedCaseInsensitiveContains("error")
                            let badgeText: String = {
                                if isFailed { return "Failed" }
                                if item.reason.localizedCaseInsensitiveContains("no epub") { return "No EPUB" }
                                if item.reason.localizedCaseInsensitiveContains("preface") { return "No AO3 Preface" }
                                return item.status.capitalized
                            }()
                            Text(badgeText)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(isFailed ? Color.red.opacity(0.15) : Color.orange.opacity(0.15))
                                .foregroundStyle(isFailed ? Color.red : Color.orange)
                                .clipShape(Capsule())
                        }

                        Text("Reason: \(item.reason)")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if let filename = item.epubFilename,
                           let info = bookDetails[item.calibreID],
                           filename != info.title {
                            Text("File: \(filename)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }

                        if let path = item.epubPath {
                            Text(path)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        HStack(spacing: 8) {
                            Text("Calibre ID: \(item.calibreID)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            if let checked = item.spineItemsChecked {
                                Text("· Spine items scanned: \(checked)")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Button("Open in Reader") {
                                Task {
                                    if let book = await session.library?.booksForIDs([item.calibreID]).first {
                                        await MainActor.run {
                                            LibraryRouter.shared.openReaderWindow(book: book)
                                        }
                                    }
                                }
                            }
                            .controlSize(.mini)
                            Button("Show in Finder") {
                                Task {
                                    var resolved = item.epubPath
                                    if resolved == nil {
                                        resolved = await session.library?.epubURL(calibreID: item.calibreID)?.path
                                    }
                                    if let resolved, FileManager.default.fileExists(atPath: resolved) {
                                        await MainActor.run {
                                            _ = NSWorkspace.shared.selectFile(resolved, inFileViewerRootedAtPath: "")
                                        }
                                    }
                                }
                            }
                            .controlSize(.mini)
                            Button("Copy Details") {
                                let details = """
                                Calibre ID: \(item.calibreID)
                                Status: \(item.status)
                                Reason: \(item.reason)
                                File: \(item.epubPath ?? item.epubFilename ?? "none")
                                Date: \(item.attemptedAt)
                                """
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(details, forType: .string)
                            }
                            .controlSize(.mini)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(minWidth: 620, minHeight: 440)
        .task {
            var items: [AO3ExtractionDiagnostic] = []
            if let metaDB = session.metaDB {
                items = (try? await metaDB.ao3MetadataStore.allAO3Diagnostics(failedOnly: false)) ?? []
            }
            diagnostics = items.sorted { $0.calibreID < $1.calibreID }
            if let library = session.library {
                let books = await library.bookSummaries(for: diagnostics.map(\.calibreID))
                var map: [Int: (title: String, authors: String)] = [:]
                for book in books {
                    map[book.id] = (title: book.title, authors: book.authors.joined(separator: ", "))
                }
                bookDetails = map
            }
            isLoading = false
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
