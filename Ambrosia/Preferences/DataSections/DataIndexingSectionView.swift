import AppKit
import SwiftUI

extension DataTab {

    @ViewBuilder
    var indexingAndPassageSections: some View {
            Section {
                Toggle("Enable Calibre full-text search", isOn: $prefs.enableFullTextSearch)

                if session.isOpen {
                    HStack {
                        Text("Calibre FTS Database")
                        Spacer()
                        Text(session.hasFulltextIndex ? "Available" : "Not Found")
                            .foregroundStyle(session.hasFulltextIndex ? Color.secondary : Color.orange)
                    }
                    .font(.callout)

                    if prefs.enableFullTextSearch {
                        HStack {
                            Button(DatabaseMaintenanceCoordinator.shared.isIndexingFTS
                                ? "Indexing…"
                                : (session.hasFulltextIndex ? "Index Unindexed Works" : "Build Full-Text Search Index")) {
                                indexUnindexedBooks()
                            }
                            .disabled(!session.isOpen || DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                            .controlSize(.small)

                            if session.hasFulltextIndex {
                                Button("Clear Index…") {
                                    showClearFTSConfirmation = true
                                }
                                .disabled(!session.isOpen || DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                                .controlSize(.small)
                            }

                            Spacer()

                            if let ftsActionMessage {
                                HStack(spacing: 6) {
                                    if DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress {
                                        ProgressView()
                                            .controlSize(.small)
                                    }
                                    Text(ftsActionMessage)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            } header: {
                Label("Full-Text Search (FTS)", systemImage: "doc.text.magnifyingglass").font(.headline)
            } footer: {
                Text(
                    "Searches book body text using Calibre's SQLite FTS5 index. When disabled or unavailable, " +
                    "the toolbar search button is hidden. Building the index is strictly opt-in."
                )
                .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Enable on-device semantic search", isOn: $prefs.enableSemanticSearch)

                HStack {
                    Text("Embedding Engine")
                    Spacer()
                    Text("Apple NaturalLanguage (384-dim)")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)

                if session.isOpen {
                    HStack {
                        Text("Vector Index Status")
                        Spacer()
                        if isIndexingSemantic {
                            Text("Indexing (\(semanticProgressCompleted)/\(semanticProgressTotal))…")
                                .foregroundStyle(.secondary)
                        } else if semanticIndexedCount > 0 {
                            let sizeStr = ByteCountFormatter.string(fromByteCount: semanticStorageBytes, countStyle: .file)
                            if semanticIndexedCount >= session.totalCount && session.totalCount > 0 {
                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                    Text("\(semanticIndexedCount) works indexed (\(sizeStr))")
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                HStack(spacing: 4) {
                                    Image(systemName: "exclamationmark.circle.fill")
                                        .foregroundStyle(.orange)
                                    Text("\(semanticIndexedCount) of \(session.totalCount) works indexed (\(sizeStr))")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            Text("Not Indexed (0 of \(session.totalCount) works)")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.callout)

                    if isIndexingSemantic {
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: Double(semanticProgressCompleted), total: Double(max(1, semanticProgressTotal)))
                            HStack {
                                Text("Generating embeddings on Neural Engine…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(semanticProgressCompleted) / \(semanticProgressTotal)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if prefs.enableSemanticSearch {
                        HStack {
                            if semanticIndexedCount < session.totalCount && !isIndexingSemantic {
                                Button(semanticIndexedCount == 0 ? "Build Semantic Index" : "Index Unindexed Works") {
                                    indexSemanticWorks(incremental: semanticIndexedCount > 0)
                                }
                                .controlSize(.small)
                            }

                            Button("Rebuild Index") {
                                indexSemanticWorks(incremental: false)
                            }
                            .disabled(!session.isOpen || isIndexingSemantic)
                            .controlSize(.small)

                            if isIndexingSemantic {
                                Button("Cancel") {
                                    semanticIndexingTask?.cancel()
                                    semanticIndexingTask = nil
                                    isIndexingSemantic = false
                                    semanticIndexMessage = "Semantic indexing cancelled."
                                }
                                .controlSize(.small)
                            }

                            if semanticIndexedCount > 0 {
                                Button("Clear Index…") {
                                    showClearSemanticConfirmation = true
                                }
                                .disabled(!session.isOpen || isIndexingSemantic)
                                .controlSize(.small)
                            }

                            Spacer()

                            if let semanticIndexMessage {
                                Text(semanticIndexMessage)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Label("Semantic Search", systemImage: "sparkles").font(.headline)
            } footer: {
                Text(
                    "Synthesizes work profiles and embeds them locally using Apple Neural Engine sentence embeddings. " +
                    "Enables conceptual trope and vibe discovery via semantic: queries with zero external network access."
                )
                .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if session.isOpen {
                    HStack {
                        Text("Passage Database")
                        Spacer()
                        if let status = passageDBStatus, status.isLoaded {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                let sizeStr = ByteCountFormatter.string(fromByteCount: status.storageBytes, countStyle: .file)
                                Text("Available · \(status.chunkCount.formatted()) scenes (\(sizeStr))")
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .foregroundStyle(.orange)
                                Text("Not Found")
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    .font(.callout)

                    if let status = passageDBStatus, status.isLoaded {
                        HStack {
                            Text("Indexed Scope")
                            Spacer()
                            Text("\(status.bookCount.formatted()) of \(session.totalCount.formatted()) works")
                                .foregroundStyle(.secondary)
                        }
                        .font(.callout)

                        HStack {
                            Text("Embedding Model")
                            Spacer()
                            let modelLabel = status.modelID.isEmpty ? "Qwen/Qwen3-Embedding-0.6B" : status.modelID
                            Text("\(modelLabel) (\(status.dimension)-dim FP16)")
                                .foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }

                    HStack {
                        Text("CoreML Query Embedder")
                        Spacer()
                        if isQueryModelAvailable {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                Text("Ready (Neural Engine / Metal)")
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .foregroundStyle(.orange)
                                Text("Model Not Found")
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    .font(.callout)

                    HStack(spacing: 8) {
                        if let status = passageDBStatus, status.isLoaded {
                            Button("Reveal in Finder") {
                                revealPassageDBInFinder()
                            }
                            .controlSize(.small)

                            Button("Clear Database…") {
                                showClearPassageConfirmation = true
                            }
                            .controlSize(.small)
                            .disabled(DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                        } else {
                            Button("Import Database…") {
                                importPassageDatabase()
                            }
                            .controlSize(.small)
                            .disabled(DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)

                            Button("Copy CLI Command") {
                                copyIngestionCLICommand()
                            }
                            .controlSize(.small)
                        }

                        Button("Refresh") {
                            Task {
                                session.reloadPassageDB()
                                await reloadPassageStatus()
                                await reloadStorageBreakdown()
                            }
                        }
                        .controlSize(.small)

                        Spacer()

                        if let passageActionMessage {
                            Text(passageActionMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 2)
                } else {
                    Text("Open a library to view or manage its semantic passage database.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Label("Full-Text Semantic Search (Passages)", systemImage: "sparkle.magnifyingglass").font(.headline)
            } footer: {
                Text(
                    "Stores passage vectors and chapter anchors for fine-grained scene search. " +
                    "Import a generated semantic passage database file or copy the embedding command to build one on another machine."
                )
                .font(.caption).foregroundStyle(.secondary)
            }

    }

    @ViewBuilder
    var historySection: some View {
            Section {
                if session.metaDB != nil {
                    HStack {
                        Text("Review reading sessions, highlights, collection changes, and saved searches.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Activity…") {
                            LibraryRouter.shared.libraryWindowController?.showActivity()
                        }
                    }

                    HStack {
                        Button("Clear Activity & Search History…", role: .destructive) {
                            showClearActivityHistoryConfirmation = true
                        }
                        Spacer()
                        Button("Clear Reading History…", role: .destructive) {
                            showClearReadingHistoryConfirmation = true
                        }
                    }

                    if let historyActionMessage {
                        Text(historyActionMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Open a library to manage activity and reading history.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Label("History & Activity", systemImage: "clock.arrow.circlepath").font(.headline)
            } footer: {
                Text(
                    "Clearing Activity & Search History keeps reading stats, positions, collections, and annotations intact. " +
                    "Clearing Reading History resets Daily Reading and Reading Insights charts while keeping reading positions and Finished collections."
                )
                .font(.caption).foregroundStyle(.secondary)
            }
    }

    @ViewBuilder
    var ao3ExtractionStatusView: some View {
        switch ao3ExtractionStatus {
        case .noLibrary:
            Label("Open a library to see extraction status.", systemImage: "pause.circle")
                .foregroundStyle(.secondary)
        case .running(let completed, let total):
            Label("Enriching library \(completed)/\(total)…", systemImage: "arrow.triangle.2.circlepath")
                .foregroundStyle(.secondary)
        case .complete(let extracted, let total):
            Label("\(extracted) of \(total) books have AO3 metadata", systemImage: "checkmark.circle")
                .foregroundStyle(.green)
        case .partial(let extracted, let total, let pending):
            Label("\(extracted) of \(total) books have AO3 metadata — \(pending) not yet processed",
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    var tagSeedStatusView: some View {
        switch tagSeedConfig.validationStatus {
        case .disabled:
            Label("Synonym matching is off.", systemImage: "pause.circle")
                .foregroundStyle(.secondary)
        case .notConfigured:
            Label("Choose a tag synonym database file to enable synonym matching.", systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary)
        case .valid(let counts):
            Label(
                "\(counts.canonicalTags) canonical tags, \(counts.synonyms) synonyms, \(counts.hierarchyEdges) hierarchy edges",
                systemImage: "checkmark.circle"
            )
            .foregroundStyle(.green)
        case .invalid(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
    }

    /// Computes segment widths for the stacked storage bar so active segments plus
    /// inter-segment spacing never exceed `totalWidth`.
    nonisolated static func storageBarSegmentWidths(
        proportions: [Double],
        totalWidth: CGFloat,
        spacing: CGFloat = 2,
        minSegmentWidth: CGFloat = 4
    ) -> [CGFloat] {
        let activeCount = proportions.filter { $0 > 0 }.count
        guard activeCount > 0, totalWidth > 0 else { return [] }
        let totalSpacing = spacing * CGFloat(max(0, activeCount - 1))
        let usableWidth = max(0, totalWidth - totalSpacing)
        guard usableWidth > 0 else { return Array(repeating: 0, count: activeCount) }

        let active = proportions.filter { $0 > 0 }
        let rawWidths = active.map { max(usableWidth * CGFloat($0), minSegmentWidth) }
        let rawSum = rawWidths.reduce(0, +)
        guard rawSum > usableWidth, rawSum > 0 else { return rawWidths }
        let scale = usableWidth / rawSum
        return rawWidths.map { $0 * scale }
    }
}
