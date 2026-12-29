import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Data Tab
// ─────────────────────────────────────────────────────────────────────────────

/// Summarizes how much of the active library has AO3 metadata, using the
/// same three-set union (`existingAO3MetadataIDs`, `attemptedAO3ExtractionIDs`,
/// `existingBookIndexIDs`) that `LibrarySession.startAO3Extraction` uses to
/// compute what's still missing.
private enum AO3ExtractionStatus {
    case noLibrary
    case running(completed: Int, total: Int)
    case complete(extracted: Int, total: Int)
    case partial(extracted: Int, total: Int, pending: Int)
}

private enum StorageScope: String, CaseIterable, Identifiable {
    case active
    case all

    var id: String { rawValue }
}

struct DataTab: View {
    @Environment(LibrarySession.self) private var session
    @Bindable private var prefs = ReaderPreferences.shared
    @Bindable private var tagSeedConfig = AO3TagSeedDatabaseConfig.shared
    @State private var knownLibraries: [LibraryIndexEntry] = []
    @State private var tagSynonymCacheMessage: String?
    @State private var isRebuildingSynonyms: Bool = false
    @State private var semanticIndexingTask: Task<Void, Never>?
    @State private var ao3ExtractionStatus: AO3ExtractionStatus = .noLibrary
    @State private var storageBreakdown: LibraryStorageBreakdown?
    @State private var isCalculatingStorage: Bool = false
    @State private var ftsActionMessage: String?
    @State private var semanticIndexMessage: String?
    @State private var isIndexingSemantic: Bool = false
    @State private var semanticProgressCompleted: Int = 0
    @State private var semanticProgressTotal: Int = 0
    @State private var semanticIndexedCount: Int = 0
    @State private var semanticStorageBytes: Int64 = 0
    @State private var passageDBStatus: PassageDatabaseStatus?
    @State private var isQueryModelAvailable: Bool = false
    @State private var passageActionMessage: String?
    @State private var showClearPassageConfirmation: Bool = false
    @State private var showClearFTSConfirmation: Bool = false
    @State private var showClearSemanticConfirmation: Bool = false
    @State private var showClearActivityHistoryConfirmation: Bool = false
    @State private var showClearReadingHistoryConfirmation: Bool = false
    @State private var historyActionMessage: String?
    @State private var libraryFootprints: [String: LibraryStorageBreakdown] = [:]
    @State private var footprintTask: Task<Void, Never>?
    @State private var showDiagnosticsSheet: Bool = false
    @State private var nectarImportPreview: NectarBackupImporter.NectarMetadataImportPreview?
    @State private var isInspectingNectarBackup: Bool = false
    @State private var nectarImportStatusMessage: String?
    @State private var outdatedEPUBs: [OutdatedEPUBRecord] = []
    @State private var storageScope: StorageScope = .active
    @State private var libraryReachability: [String: Bool] = [:]

    private var totalAllLibrariesFootprint: LibraryStorageBreakdown? {
        guard !libraryFootprints.isEmpty else { return nil }
        return LibraryStorageBreakdown.combining(Array(libraryFootprints.values))
    }

    private var activeScopeLabel: String {
        let activeHash = session.activeURL.map { Ambrosia.libraryHash(for: $0) }
        if let entry = knownLibraries.first(where: {
            $0.lastKnownPath == session.activePath || (activeHash != nil && $0.hash == activeHash)
        }) {
            return "Active (\(entry.displayName))"
        }
        return "Active Library"
    }

    var body: some View {
        Form {
            Section {
                if knownLibraries.isEmpty {
                    Text("No known libraries")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(knownLibraries) { entry in
                        libraryIndexRow(entry)
                    }
                }

                HStack {
                    Button {
                        AppDelegate.shared?.chooseLibraryFolder()
                    } label: {
                        Label("Open Library…", systemImage: "folder.badge.plus")
                    }

                    if knownLibraries.contains(where: { libraryReachability[$0.hash] == false }) {
                        Spacer()
                        Button("Remove Missing…") {
                            removeMissingLibraries()
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Label("Libraries", systemImage: "externaldrive").font(.headline)
            }

            Section {
                if knownLibraries.count > 1 {
                    Picker("Scope", selection: $storageScope) {
                        Text(activeScopeLabel).tag(StorageScope.active)
                        Text("All Libraries (\(knownLibraries.count))").tag(StorageScope.all)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(.bottom, 2)
                }

                switch storageScope {
                case .active:
                    if let breakdown = storageBreakdown {
                        storageBreakdownView(breakdown, scope: .active)
                    } else if isCalculatingStorage {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Calculating storage footprint…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("No library open to calculate storage.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                case .all:
                    if let breakdown = totalAllLibrariesFootprint {
                        storageBreakdownView(breakdown, scope: .all)
                    } else if knownLibraries.isEmpty {
                        Text("No known libraries to calculate storage.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Calculating total storage across libraries…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

            } header: {
                Label("Storage Footprint", systemImage: "internaldrive").font(.headline)
            } footer: {
                Text(
                    "Full-text search indexes every chapter word for typographic search cards and multi-snippets, " +
                    "which commonly exceeds the compressed EPUB file size."
                )
                .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Use AO3 tag synonyms", isOn: $tagSeedConfig.isEnabled)
                    .onChange(of: tagSeedConfig.isEnabled) { _, _ in
                        refreshTagSeedVisibility()
                    }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        if let path = tagSeedConfig.databasePath, !path.isEmpty {
                            Text(URL(fileURLWithPath: path).lastPathComponent)
                                .font(.callout)
                        } else {
                            Text("No database selected")
                                .font(.callout)
                        }
                        if let path = tagSeedConfig.databasePath, !path.isEmpty {
                            Text(path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer()
                    if let path = tagSeedConfig.databasePath, !path.isEmpty {
                        Button("Reveal in Finder") {
                            let url = URL(fileURLWithPath: path)
                            if FileManager.default.fileExists(atPath: url.path) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            } else {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
                            }
                        }
                        .controlSize(.small)

                        Button("Remove", role: .destructive) {
                            tagSeedConfig.clearDatabase()
                            tagSynonymCacheMessage = "Tag synonym database removed."
                            refreshTagSeedVisibility()
                        }
                        .controlSize(.small)
                    }
                    Button("Choose Database…") {
                        chooseTagSeedDatabase()
                    }
                    .controlSize(.small)
                }

                tagSeedStatusView

                HStack(spacing: 8) {
                    Button(tagSeedConfig.isEnabled ? "Rebuild Synonym Cache" : "Clear Synonym Cache") {
                        clearTagSynonymCache()
                    }
                    .disabled(AppDelegate.shared?.session?.metaDB == nil || isRebuildingSynonyms)

                    if isRebuildingSynonyms {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if let tagSynonymCacheMessage {
                    Text(tagSynonymCacheMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Label("Tag Synonyms", systemImage: "tag").font(.headline)
            } footer: {
                Text("Uses an optional external AO3 tag synonym database. When off or not configured, tag search uses the tags already in your library.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Button("Re-extract AO3 metadata") {
                        confirmReextract()
                    }
                    .disabled(AppDelegate.shared?.session?.isOpen != true)

                    Spacer()

                    Button("View Diagnostics…") {
                        showDiagnosticsSheet = true
                    }
                    .disabled(AppDelegate.shared?.session?.isOpen != true)
                    .controlSize(.small)
                }
                ao3ExtractionStatusView

                Divider()

                HStack {
                    Button {
                        chooseNectarBackupForMetadataImport()
                    } label: {
                        Label("Import AO3 Metadata from Nectar Backup…", systemImage: "square.and.arrow.down")
                    }
                    .disabled(AppDelegate.shared?.session?.isOpen != true || isInspectingNectarBackup)

                    if isInspectingNectarBackup {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Spacer()
                }

                if let nectarImportStatusMessage {
                    Text(nectarImportStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !outdatedEPUBs.isEmpty {
                    HStack {
                        Text("\(outdatedEPUBs.count) local EPUB(s) flagged as outdated against Nectar AO3 metadata")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Copy AO3 URLs") {
                            let urls = outdatedEPUBs.compactMap(\.canonicalAO3URL)
                            if !urls.isEmpty {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(urls.joined(separator: "\n"), forType: .string)
                                nectarImportStatusMessage = "Copied \(urls.count) outdated AO3 URL(s) to clipboard."
                            }
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Label("AO3 Metadata", systemImage: "text.magnifyingglass").font(.headline)
            } footer: {
                Text(
                    "Re-extract rescans local EPUB headers. Importing from a Nectar backup only backfills " +
                    "missing AO3 metadata and flags outdated EPUBs without modifying EPUB files, reading " +
                    "progress, or annotations."
                )
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Fix garbled ampersands (&amp;) from Calibre", isOn: $prefs.correctCalibreAmpEntities)
            } header: {
                Label("Calibre Display Cleanup", systemImage: "wand.and.stars").font(.headline)
            } footer: {
                Text(
                    "Calibre sometimes stores &amp; instead of & in titles and descriptions; " +
                    "turn this on to display it correctly. Applies to displayed titles and " +
                    "descriptions only — stored Calibre metadata is not changed."
                )
                    .font(.caption).foregroundStyle(.secondary)
            }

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

            Section {
                if session.metaDB != nil {
                    HStack {
                        Text("Review reading sessions, highlights, collection changes, and saved searches.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Activity…") {
                            AppDelegate.shared?.libraryWindowController?.showActivity()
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
        .formStyle(.grouped)
        .padding(.bottom, 8)
        .onAppear {
            if session.activeURL == nil && !knownLibraries.isEmpty {
                storageScope = .all
            }
            reloadKnownLibraries()
            tagSeedConfig.refreshValidation()
            Task { await reloadAO3ExtractionStatus() }
            Task { await reloadSemanticStatus() }
            Task { await reloadPassageStatus() }
            Task { await reloadStorageBreakdown() }
            if session.extractionProgress.isRunning {
                ao3ExtractionStatus = .running(
                    completed: session.extractionProgress.completed,
                    total: session.extractionProgress.total
                )
            }
        }
        .onChange(of: session.extractionProgress.isRunning) { _, running in
            if running {
                ao3ExtractionStatus = .running(
                    completed: session.extractionProgress.completed,
                    total: session.extractionProgress.total
                )
            } else {
                Task { await reloadAO3ExtractionStatus() }
            }
        }
        .onChange(of: session.extractionProgress.completed) { _, completed in
            if session.extractionProgress.isRunning {
                ao3ExtractionStatus = .running(
                    completed: completed,
                    total: session.extractionProgress.total
                )
            }
        }
        .onChange(of: session.activePath) { _, newPath in
            if newPath != nil {
                storageScope = .active
            }
            reloadKnownLibraries()
            Task {
                await reloadAO3ExtractionStatus()
                await reloadSemanticStatus()
                await reloadPassageStatus()
                await reloadStorageBreakdown()
            }
        }
        .onDisappear {
            footprintTask?.cancel()
            footprintTask = nil
        }
        .sheet(isPresented: $showDiagnosticsSheet) {
            AO3ExtractionDiagnosticsSheet(session: session)
                .preventInitialButtonFocus()
        }
        .sheet(item: $nectarImportPreview) { preview in
            NectarMetadataImportSheet(preview: preview) { selectedItems in
                applyNectarMetadataSelection(selectedItems, checkedAt: preview.exportedAt ?? Date())
            }
        }
        .confirmationDialog(
            "Delete Semantic Passage Database?",
            isPresented: $showClearPassageConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Database", role: .destructive) {
                clearPassageDatabase()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This will delete the semantic passage database and all computed passage vectors for this library.")
        }
        .confirmationDialog(
            "Clear Full-Text Search Index?",
            isPresented: $showClearFTSConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Index", role: .destructive) {
                clearFTSIndex()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This will delete the full-text search index for the active library. You can rebuild it later.")
        }
        .confirmationDialog(
            "Clear Semantic Search Index?",
            isPresented: $showClearSemanticConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Index", role: .destructive) {
                clearSemanticIndex()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This will delete all semantic search embeddings for the active library. You can rebuild them later.")
        }
        .confirmationDialog(
            "Clear Activity & Search History?",
            isPresented: $showClearActivityHistoryConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Activity & Search History", role: .destructive) {
                clearActivityAndSearchHistory()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Clears the Activity feed and saved searches. Reading positions, stats, collections, and annotations are kept.")
        }
        .confirmationDialog(
            "Clear Reading History?",
            isPresented: $showClearReadingHistoryConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Reading History", role: .destructive) {
                clearReadingHistory()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Clears recorded reading sessions and resets Daily Reading and Reading Insights charts. Reading positions and Finished collections are kept.")
        }
    }

    @ViewBuilder
    private var ao3ExtractionStatusView: some View {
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
    private var tagSeedStatusView: some View {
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

    @ViewBuilder
    private func storageBreakdownView(_ breakdown: LibraryStorageBreakdown, scope: StorageScope) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Proportional stacked bar
            GeometryReader { geo in
                let totalWidth = geo.size.width
                let props = breakdown.proportions
                let rawSegments: [(id: String, proportion: Double, color: Color)] = [
                    ("epubs", props.epubs, .blue),
                    ("fts", props.fts, .orange),
                    ("calibre", props.calibre, .purple),
                    ("ambrosia", props.ambrosia, .gray),
                    ("semantic", props.semantic, .indigo),
                    ("passages", props.passages, .teal)
                ]
                let activeSegments = rawSegments.filter { $0.proportion > 0 }
                let widths = Self.storageBarSegmentWidths(
                    proportions: activeSegments.map(\.proportion),
                    totalWidth: totalWidth
                )
                HStack(spacing: 2) {
                    ForEach(Array(activeSegments.enumerated()), id: \.element.id) { index, segment in
                        Rectangle()
                            .fill(segment.color)
                            .frame(width: widths[index])
                    }
                }
                .frame(width: totalWidth, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .frame(height: 12)
            .padding(.vertical, 4)

            // Storage component rows
            storageRow(
                label: "EPUB Books",
                size: breakdown.formattedEpubsSize,
                color: .blue,
                icon: "books.vertical.fill"
            )
            storageRow(
                label: scope == .active ? "Full-Text Search Index" : "Full-Text Search Indexes",
                size: breakdown.formattedFTSDBSize,
                color: .orange,
                icon: "text.magnifyingglass"
            )
            storageRow(
                label: scope == .active ? "Calibre Database (metadata.db)" : "Calibre Databases",
                size: breakdown.formattedCalibreDBSize,
                color: .purple,
                icon: "cylinder.split.1x2"
            )
            storageRow(
                label: "Ambrosia Metadata",
                size: breakdown.formattedAmbrosiaMetaDBSize,
                color: .gray,
                icon: "gearshape"
            )
            if breakdown.semanticVectorsSizeBytes > 0 {
                storageRow(
                    label: scope == .active ? "Semantic Vector Index" : "Semantic Vector Indexes",
                    size: breakdown.formattedSemanticVectorsSize,
                    color: .indigo,
                    icon: "sparkles"
                )
            }
            if breakdown.passageDBSizeBytes > 0 {
                storageRow(
                    label: scope == .active
                        ? "Semantic Passage Database"
                        : "Semantic Passage Databases",
                    size: breakdown.formattedPassageDBSize,
                    color: .teal,
                    icon: "text.quote"
                )
            }

            Divider()

            HStack {
                Text(scope == .active ? "Total Active Storage" : "Total Combined Storage")
                    .font(.callout.weight(.semibold))
                Spacer()
                Text(breakdown.formattedTotal)
                    .font(.callout.weight(.bold))
            }

            if scope == .active, knownLibraries.count > 1, let total = totalAllLibrariesFootprint, total.totalSizeBytes > 0 {
                let pct = percentageOfTotal(activeBytes: breakdown.totalSizeBytes, totalBytes: total.totalSizeBytes)
                Text("Represents \(pct) of \(total.formattedTotal) total across \(knownLibraries.count) libraries.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if scope == .all {
                Text("Combined footprint across \(knownLibraries.count) libraries.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if scope == .active {
                FlowLayout(spacing: 8) {
                    Button(DatabaseMaintenanceCoordinator.shared.isIndexingFTS ? "Indexing…" : "Index Unindexed Works") {
                        indexUnindexedBooks()
                    }
                    .controlSize(.small)
                    .disabled(!session.isOpen || DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                    .help("Scans for unindexed EPUBs in this library and indexes their text in the background, matching Calibre's behavior.")

                    Button(DatabaseMaintenanceCoordinator.shared.isCompacting ? "Compacting…" : "Compact & Vacuum") {
                        compactAndVacuumDatabases()
                    }
                    .controlSize(.small)
                    .disabled(!session.isOpen || DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                    .help("Optimizes search index segment trees, flushes WAL logs, and vacuums databases to reclaim unused disk space.")

                    Button("Clear Search Index…") {
                        showClearFTSConfirmation = true
                    }
                    .controlSize(.small)
                    .disabled(!session.isOpen || DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                    .help("Deletes the full-text search index to reclaim disk space.")

                    if breakdown.passageDBSizeBytes > 0 {
                        Button("Clear Passage DB") {
                            showClearPassageConfirmation = true
                        }
                        .controlSize(.small)
                        .disabled(!session.isOpen || DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                        .help("Deletes the semantic passage database to reclaim disk space.")
                    }

                    Button("Library Health & Duplicates…") {
                        LibraryHealthWindowController.show(tab: .duplicates)
                    }
                    .controlSize(.small)
                    .disabled(DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                    .help("Reviews version differences across duplicate AO3 works and migrates reading state.")

                    Button("Export Settings…") {
                        exportSettingsJSON()
                    }
                    .controlSize(.small)

                    Button("Import Settings…") {
                        importSettingsJSON()
                    }
                    .controlSize(.small)
                }
                .padding(.top, 4)
            }
        }
    }

    private func exportSettingsJSON() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ambrosia-settings.json"
        WindowSheetPresenter.presentPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let bundle = ReaderPreferences.shared.exportSettingsBundle()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(bundle)
                try data.write(to: url, options: .atomic)
            } catch {
                let alert = NSAlert(error: error)
                WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    private func importSettingsJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        WindowSheetPresenter.presentPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data = try Data(contentsOf: url)
                let bundle = try JSONDecoder().decode(AmbrosiaSettingsBundle.self, from: data)
                try ReaderPreferences.shared.importSettingsBundle(bundle)
            } catch {
                let alert = NSAlert(error: error)
                WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    private func percentageOfTotal(activeBytes: Int64, totalBytes: Int64) -> String {
        guard totalBytes > 0 else { return "0%" }
        let pct = (Double(activeBytes) / Double(totalBytes)) * 100.0
        return String(format: "%.0f%%", pct)
    }

    private func storageRow(label: String, size: String, color: Color, icon: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Label(label, systemImage: icon)
                .font(.callout)
            Spacer()
            Text(size)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func reloadStorageBreakdown() async {
        guard let url = session.activeURL else {
            storageBreakdown = nil
            return
        }
        isCalculatingStorage = true
        let result = await LibraryStorageCalculator.calculate(libraryURL: url)
        await MainActor.run {
            self.storageBreakdown = result
            self.isCalculatingStorage = false
        }
    }

    private func indexUnindexedBooks() {
        guard let url = session.activeURL else { return }
        ftsActionMessage = "Indexing works in background…"
        Task {
            let cancellation = IngestionCancellation()
            await DatabaseMaintenanceCoordinator.shared.withMaintenance(
                kind: .indexingFTS,
                detail: url.lastPathComponent,
                onCancel: {
                    cancellation.cancel()
                },
                work: {
                    let count = (try? await Task.detached(priority: .userInitiated) {
                        try CalibreFTSWriter.indexLibrary(at: url, isCancelled: { cancellation.isCancelled })
                    }.value) ?? 0

                    guard session.activeURL == url else { return }
                    ftsActionMessage = cancellation.isCancelled
                        ? "Indexing cancelled (\(count) works indexed)."
                        : "Indexing complete (\(count) works indexed)."
                    await session.open(url: url)
                    await self.reloadStorageBreakdown()
                }
            )
        }
    }

    private func compactAndVacuumDatabases() {
        guard let url = session.activeURL else { return }
        ftsActionMessage = "Compacting and vacuuming databases…"
        Task {
            await DatabaseMaintenanceCoordinator.shared.withMaintenance(
                kind: .compactAndVacuum,
                detail: url.lastPathComponent
            ) {
                let beforeBreakdown = await LibraryStorageCalculator.calculate(libraryURL: url)
                await session.detachFTSLibrary()
                await session.detachPassageDB()
                var compactionErrors: [String] = []
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try CalibreFTSWriter.compactAndVacuum(libraryURL: url)
                        try PassageDatabase.compactAndVacuum(libraryURL: url)
                    }.value
                } catch {
                    compactionErrors.append(error.localizedDescription)
                }
                guard session.activeURL == url else { return }
                session.reloadFTSLibrary()
                if ReaderPreferences.shared.enableSemanticSearch {
                    session.reloadPassageDB()
                }
                if let metaDB = session.metaDB {
                    do {
                        try await metaDB.vacuumAndCheckpoint()
                    } catch {
                        compactionErrors.append(error.localizedDescription)
                    }
                }
                let afterBreakdown = await LibraryStorageCalculator.calculate(libraryURL: url)
                let reclaimed = max(0, beforeBreakdown.totalSizeBytes - afterBreakdown.totalSizeBytes)
                let formattedReclaimed = ByteCountFormatter.string(fromByteCount: reclaimed, countStyle: .file)
                if compactionErrors.isEmpty {
                    ftsActionMessage = reclaimed > 0
                        ? "Compaction complete. Reclaimed \(formattedReclaimed) of disk space."
                        : "Compaction complete. Databases are already fully compacted."
                } else {
                    ftsActionMessage = "Compaction finished with errors: \(compactionErrors.joined(separator: "; "))"
                }
                await reloadStorageBreakdown()
                reloadKnownLibraries()
            }
        }
    }

    private func clearFTSIndex() {
        guard let url = session.activeURL else { return }
        Task {
            await DatabaseMaintenanceCoordinator.shared.withMaintenance(
                kind: .compactAndVacuum,
                detail: "Clear Search Index"
            ) {
                await session.detachFTSLibrary()
                let files = [
                    url.appendingPathComponent("full-text-search.db"),
                    url.appendingPathComponent("full-text-search.db-wal"),
                    url.appendingPathComponent("full-text-search.db-shm")
                ]
                var removeError: Error?
                for file in files where FileManager.default.fileExists(atPath: file.path) {
                    do {
                        try FileManager.default.removeItem(at: file)
                    } catch {
                        removeError = error
                    }
                }
                guard session.activeURL == url else { return }
                session.reloadFTSLibrary()
                if let removeError {
                    ftsActionMessage = "Could not clear full-text search index: \(removeError.localizedDescription)"
                } else {
                    ftsActionMessage = "Full-text search index cleared."
                }
                await reloadStorageBreakdown()
            }
        }
    }

    @ViewBuilder
    private func libraryIndexRow(_ entry: LibraryIndexEntry) -> some View {
        let reachable = libraryReachability[entry.hash] ?? true
        let isActive = (entry.lastKnownPath == session.activePath)
            || (session.activeURL.map { Ambrosia.libraryHash(for: $0) } == entry.hash)
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: reachable ? (isActive ? "checkmark.circle.fill" : "circle") : "exclamationmark.triangle.fill")
                .foregroundStyle(reachable ? (isActive ? Color.green : Color.secondary) : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.displayName)
                        .font(.callout.weight(.medium))
                    if isActive {
                        Text("Active")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
                Text(entry.lastKnownPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("Last opened \(entry.lastOpened)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                if let footprint = libraryFootprints[entry.hash] {
                    Text(
                        "\(footprint.formattedTotal) (EPUBs: \(footprint.formattedEpubsSize) · " +
                        "Search: \(footprint.formattedFTSDBSize) · Calibre: \(footprint.formattedCalibreDBSize))"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 8) {
                if reachable {
                    if !isActive {
                        Button("Switch") {
                            AppDelegate.shared?.openLibraryAtURL(URL(fileURLWithPath: entry.lastKnownPath), activateLibraryWindow: false)
                            reloadKnownLibraries()
                        }
                        .controlSize(.small)
                    }
                } else {
                    Button("Locate…") {
                        relink(entry)
                    }
                    .controlSize(.small)
                }

                Button {
                    confirmRemoval(of: entry)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Remove library from list")
            }
        }
        .contextMenu {
            if reachable {
                Button("Show in Finder") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: entry.lastKnownPath)
                }
                if !isActive {
                    Button("Switch to Library") {
                        AppDelegate.shared?.openLibraryAtURL(URL(fileURLWithPath: entry.lastKnownPath), activateLibraryWindow: false)
                        reloadKnownLibraries()
                    }
                }
                Divider()
            } else {
                Button("Locate Library…") {
                    relink(entry)
                }
                Divider()
            }

            Button("Remove from List…") {
                confirmRemoval(of: entry)
            }
        }
    }

    private func confirmRemoval(of entry: LibraryIndexEntry) {
        let isActive = (entry.lastKnownPath == session.activePath)
            || (session.activeURL.map { Ambrosia.libraryHash(for: $0) } == entry.hash)

        let alert = NSAlert()
        alert.messageText = "Remove \"\(entry.displayName)\"?"
        var message = "This will remove the library from Ambrosia's list of known libraries and recent menus."
        if isActive {
            message += "\n\nBecause this library is currently open, closing it will return to the empty library screen."
        }
        alert.informativeText = message
        alert.alertStyle = .warning
        _ = alert.addButton(withTitle: "Remove from List")
        let cancelButton = alert.addButton(withTitle: "Cancel")
        let deleteButton = alert.addButton(withTitle: "Remove & Delete Cached Data")
        cancelButton.keyEquivalent = "\u{1b}"
        deleteButton.hasDestructiveAction = true

        WindowSheetPresenter.presentAlert(alert) { response in
            switch response {
            case .alertFirstButtonReturn:
                removeLibrary(entry, deleteMetadata: false, closeIfActive: isActive)
            case .alertThirdButtonReturn:
                removeLibrary(entry, deleteMetadata: true, closeIfActive: isActive)
            default:
                break
            }
        }
    }

    private func removeMissingLibraries() {
        let missing = knownLibraries.filter { !FileManager.default.fileExists(atPath: $0.lastKnownPath) }
        guard !missing.isEmpty else { return }

        let alert = NSAlert()
        alert.messageText = "Remove \(missing.count) Missing " + (missing.count == 1 ? "Library?" : "Libraries?")
        alert.informativeText = "This will remove all missing or unreachable libraries from Ambrosia's list and delete their cached metadata."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove Missing")
        alert.addButton(withTitle: "Cancel")
        WindowSheetPresenter.presentAlert(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            for entry in missing {
                let isActive = (entry.lastKnownPath == session.activePath)
                    || (session.activeURL.map { Ambrosia.libraryHash(for: $0) } == entry.hash)
                removeLibrary(entry, deleteMetadata: true, closeIfActive: isActive)
            }
        }
    }

    private func removeLibrary(_ entry: LibraryIndexEntry, deleteMetadata: Bool, closeIfActive: Bool) {
        if closeIfActive {
            AppDelegate.shared?.closeCurrentLibrary()
        }
        LibraryIndexManager.shared.remove(hash: entry.hash, deleteAppSupportMetadata: deleteMetadata)
        LibraryRegistry.shared.remove(entry.lastKnownPath)
        reloadKnownLibraries()
    }

    private func reloadKnownLibraries() {
        footprintTask?.cancel()
        knownLibraries = LibraryIndexManager.shared.entries()
        let entries = knownLibraries
        let validHashes = Set(entries.map(\.hash))
        libraryFootprints = libraryFootprints.filter { validHashes.contains($0.key) }
        libraryReachability = libraryReachability.filter { validHashes.contains($0.key) }
        footprintTask = Task.detached(priority: .utility) {
            for entry in entries {
                guard !Task.isCancelled else { return }
                let path = entry.lastKnownPath
                let entryHash = entry.hash
                let reachable = FileManager.default.fileExists(atPath: path)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.libraryReachability[entryHash] = reachable
                }
                guard reachable else { continue }
                let url = URL(fileURLWithPath: path)
                let footprint = await LibraryStorageCalculator.calculate(libraryURL: url)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.libraryFootprints[entryHash] = footprint
                }
            }
        }
    }

    private func relink(_ entry: LibraryIndexEntry) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose the new location for \(entry.displayName)"
        WindowSheetPresenter.presentPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try LibraryIndexManager.shared.relink(oldHash: entry.hash, newLibraryURL: url)
                reloadKnownLibraries()
            } catch {
                let alert = NSAlert()
                alert.messageText = "Could Not Re-link Library"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    private func chooseTagSeedDatabase() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "db") ?? .data]
        panel.message = "Choose an AO3 tag synonym database"
        WindowSheetPresenter.presentPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            tagSeedConfig.chooseDatabase(url: url)
            refreshTagSeedVisibility()
        }
    }

    private func refreshTagSeedVisibility() {
        guard let metaDB = session.metaDB else { return }
        Task {
            _ = try? await metaDB.syncTagCanonicalMapIfNeeded()
            await session.recomputeBlockedIDs()
        }
    }

    private func clearTagSynonymCache() {
        tagSynonymCacheMessage = nil
        guard let metaDB = AppDelegate.shared?.session?.metaDB else { return }
        isRebuildingSynonyms = true
        Task {
            defer { isRebuildingSynonyms = false }
            do {
                try await metaDB.clearAO3TagSynonymCacheAndReloadSeeds()
                _ = try await metaDB.syncTagCanonicalMapIfNeeded()
                await session.recomputeBlockedIDs()
                if tagSeedConfig.isEnabled {
                    let counts = try await metaDB.ao3TagSeedCounts()
                    tagSynonymCacheMessage = counts.synonyms > 0
                        ? "Rebuilt synonym cache (\(counts.canonicalTags) canonical tags, \(counts.synonyms) synonyms)."
                        : "Synonym cache cleared (no active synonym database)."
                } else {
                    tagSynonymCacheMessage = "Synonym cache cleared."
                }
            } catch {
                tagSynonymCacheMessage = "Could not rebuild synonym cache: \(error.localizedDescription)"
            }
        }
    }

    /// Recomputes the persistent extracted/total/pending counts. Called once
    /// on appear, and again whenever `extractionProgress.isRunning` flips
    /// back to false (a run just finished) — the same trigger the toolbar's
    /// fic-count label uses to snap back from `statusText` to a plain count.
    private func reloadAO3ExtractionStatus() async {
        guard let library = session.library, let metaDB = session.metaDB else {
            ao3ExtractionStatus = .noLibrary
            return
        }
        let allIDs = await library.allBookIDs()
        let extracted = (try? await metaDB.existingAO3MetadataIDs()) ?? []
        let attempted = (try? await metaDB.attemptedAO3ExtractionIDs()) ?? []
        let indexed = (try? await metaDB.existingBookIndexIDs()) ?? []
        let processed = extracted.union(attempted).union(indexed)
        let pending = allIDs.filter { !processed.contains($0) }.count
        let total = allIDs.count
        ao3ExtractionStatus = pending == 0
            ? .complete(extracted: extracted.count, total: total)
            : .partial(extracted: extracted.count, total: total, pending: pending)
        outdatedEPUBs = (try? await metaDB.fetchOutdatedEPUBs()) ?? []
    }

    private func chooseNectarBackupForMetadataImport() {
        guard let library = session.library, let metaDB = session.metaDB else { return }
        let panel = NSOpenPanel()
        panel.title = "Select Nectar Backup Archive"
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let zipURL = panel.url else { return }

        isInspectingNectarBackup = true
        nectarImportStatusMessage = nil
        Task {
            do {
                let inspection = try await Task.detached(priority: .userInitiated) {
                    try NectarBackupImporter.inspectBackupMetadataOnly(zipURL: zipURL)
                }.value
                let allIDs = await library.allBookIDs()
                let books = await library.books(
                    ids: allIDs,
                    offset: 0,
                    limit: max(allIDs.count, 1),
                    sort: .title,
                    ascending: true,
                    context: "nectar-metadata-import"
                )
                let existingAO3 = (try? await metaDB.ao3Metadata(for: allIDs)) ?? [:]
                let preview = NectarBackupImporter.previewMetadataImport(
                    inspection: inspection,
                    libraryBooks: books,
                    existingAO3Metadata: existingAO3
                )
                await MainActor.run {
                    isInspectingNectarBackup = false
                    nectarImportPreview = preview
                }
            } catch {
                await MainActor.run {
                    isInspectingNectarBackup = false
                    nectarImportStatusMessage = "Failed to inspect backup: \(error.localizedDescription)"
                }
            }
        }
    }

    private func applyNectarMetadataSelection(
        _ selectedItems: [NectarBackupImporter.MetadataMatchItem],
        checkedAt: Date
    ) {
        guard let metaDB = session.metaDB, !selectedItems.isEmpty else { return }
        Task {
            do {
                let result = try await NectarBackupImporter.applyMetadataImport(
                    selectedItems: selectedItems,
                    metaDB: metaDB,
                    checkedAt: checkedAt
                )
                let updatedOutdated = (try? await metaDB.fetchOutdatedEPUBs()) ?? []
                await MainActor.run {
                    outdatedEPUBs = updatedOutdated
                    nectarImportStatusMessage =
                        "Updated \(result.updatedBooksCount) book(s) (\(result.backfilledFieldsCount) field(s) " +
                        "backfilled, \(result.outdatedEPUBsDetectedCount) outdated EPUB(s) detected)."
                }
                await reloadAO3ExtractionStatus()
            } catch {
                await MainActor.run {
                    nectarImportStatusMessage = "Metadata import failed: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Mirrors `LibraryWindowController.scheduleCounting()`: re-observes
    /// `extractionProgress` after every change so the status row updates
    /// live while a run is in progress, rather than only refreshing on tab
    /// re-open.
    private func confirmReextract() {
        let alert = NSAlert()
        alert.messageText = "Re-extract AO3 Metadata?"
        alert.informativeText = "Existing extracted AO3 metadata and series cache rows for the active library will be deleted and rebuilt."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Re-extract")
        alert.addButton(withTitle: "Cancel")
        WindowSheetPresenter.presentAlert(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            AppDelegate.shared?.session?.reextractAO3Metadata()
        }
    }

    private func reloadSemanticStatus() async {
        guard let url = session.activeURL else {
            semanticIndexedCount = 0
            semanticStorageBytes = 0
            return
        }
        let engine = session.semanticEngine ?? SemanticSearchEngine(storageURL: url)
        let status = await engine.status(in: url)
        semanticIndexedCount = status.indexedCount
        semanticStorageBytes = status.storageBytes
    }

    private func indexSemanticWorks(incremental: Bool) {
        guard let url = session.activeURL, let library = session.library else { return }
        semanticIndexingTask?.cancel()
        isIndexingSemantic = true
        semanticIndexMessage = nil
        semanticIndexingTask = Task {
            defer {
                isIndexingSemantic = false
                semanticIndexingTask = nil
            }
            await DatabaseMaintenanceCoordinator.shared.withMaintenance(
                kind: .semanticIndexing,
                detail: url.lastPathComponent
            ) {
                let allIDs = await library.allBookIDs()
                guard !Task.isCancelled, session.activeURL == url else { return }
                let engine = await session.ensureSemanticEngineLoaded() ?? SemanticSearchEngine(storageURL: url)
                let alreadyIndexed = incremental ? await engine.indexedIDSet() : []
                let idsToIndex = incremental ? allIDs.filter { !alreadyIndexed.contains($0) } : allIDs

                guard !idsToIndex.isEmpty else {
                    semanticIndexMessage = "All \(allIDs.count) works already indexed."
                    await reloadSemanticStatus()
                    return
                }

                semanticProgressCompleted = 0
                semanticProgressTotal = idsToIndex.count

                let metaDB = session.metaDB
                let batchSize = 500
                var docs: [(id: Int, text: String)] = []
                docs.reserveCapacity(idsToIndex.count)

                for start in stride(from: 0, to: idsToIndex.count, by: batchSize) {
                    if Task.isCancelled || session.activeURL != url { break }
                    let batchIDs = Array(idsToIndex[start..<min(start + batchSize, idsToIndex.count)])
                    let batchBooks = await library.booksForIDs(batchIDs)
                    let batchAO3 = (try? await metaDB?.ao3Metadata(for: batchIDs)) ?? [:]
                    let batchDocs = await Task.detached(priority: .userInitiated) {
                        batchBooks.map { book in
                            (id: book.id, text: WorkEmbeddingSynthesizer.synthesize(book: book, ao3: batchAO3[book.id]))
                        }
                    }.value
                    docs.append(contentsOf: batchDocs)
                }

                guard !Task.isCancelled, session.activeURL == url else { return }

                await engine.index(documents: docs, incremental: incremental) { completed, total in
                    Task { @MainActor in
                        semanticProgressCompleted = completed
                        semanticProgressTotal = total
                    }
                }

                guard !Task.isCancelled, session.activeURL == url else { return }
                await reloadSemanticStatus()
                await reloadStorageBreakdown()
                semanticIndexMessage = "Successfully indexed \(docs.count) works."
            }
        }
    }

    private func clearSemanticIndex() {
        guard let url = session.activeURL else { return }
        Task {
            await DatabaseMaintenanceCoordinator.shared.withMaintenance(
                kind: .semanticIndexing,
                detail: "Clear Semantic Index"
            ) {
                if let engine = session.semanticEngine {
                    await engine.clear(in: url)
                } else {
                    let engine = SemanticSearchEngine()
                    await engine.clear(in: url)
                }
                guard session.activeURL == url else { return }
                await reloadSemanticStatus()
                await reloadStorageBreakdown()
                semanticIndexMessage = "Semantic index cleared."
            }
        }
    }

    private func reloadPassageStatus() async {
        guard let db = session.passageDB else {
            await MainActor.run {
                self.passageDBStatus = nil
            }
            let modelAvail = await PassageQueryEmbedder.shared.isModelAvailable
            await MainActor.run {
                self.isQueryModelAvailable = modelAvail
            }
            return
        }
        let status = await db.status()
        let modelAvail = await PassageQueryEmbedder.shared.isModelAvailable
        await MainActor.run {
            self.passageDBStatus = status
            self.isQueryModelAvailable = modelAvail
        }
    }

    private func revealPassageDBInFinder() {
        guard let url = session.activeURL else { return }
        let dbURL = url.appendingPathComponent("ambrosia_semantic_passages.db")
        if FileManager.default.fileExists(atPath: dbURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([dbURL])
        } else {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
        }
    }

    private func importPassageDatabase() {
        guard let targetDir = session.activeURL else { return }
        let panel = NSOpenPanel()
        panel.title = "Select Semantic Passage Database"
        panel.prompt = "Import Database"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "db") ?? .data]
        WindowSheetPresenter.presentPanel(panel) { response in
            guard response == .OK, let sourceURL = panel.url else { return }
            let destURL = targetDir.appendingPathComponent("ambrosia_semantic_passages.db")
            if sourceURL.standardizedFileURL == destURL.standardizedFileURL {
                passageActionMessage = "Selected database is already active for this library."
                return
            }
            Task {
                await DatabaseMaintenanceCoordinator.shared.withMaintenance(
                    kind: .semanticIndexing,
                    detail: "Import \(targetDir.lastPathComponent)"
                ) {
                    await session.detachPassageDB()
                    defer {
                        if session.activeURL == targetDir {
                            session.reloadPassageDB()
                        }
                    }
                    do {
                        try await Task.detached(priority: .userInitiated) {
                            try Self.installPassageDatabase(from: sourceURL, into: targetDir)
                        }.value
                        passageActionMessage = "Successfully imported semantic passage database."
                        await reloadPassageStatus()
                        await reloadStorageBreakdown()
                    } catch {
                        passageActionMessage = "Failed to import database: \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    /// Atomically installs a semantic passage database into `targetDir`, clearing any stale
    /// WAL/SHM sidecars so SQLite cannot replay old frames onto the newly imported file.
    nonisolated static func installPassageDatabase(from sourceURL: URL, into targetDir: URL) throws {
        let fm = FileManager.default
        let destURL = targetDir.appendingPathComponent("ambrosia_semantic_passages.db")
        if sourceURL.standardizedFileURL == destURL.standardizedFileURL {
            return
        }
        let stagingURL = targetDir.appendingPathComponent(".ambrosia_semantic_passages.tmp-\(UUID().uuidString).db")
        let walURL = targetDir.appendingPathComponent("ambrosia_semantic_passages.db-wal")
        let shmURL = targetDir.appendingPathComponent("ambrosia_semantic_passages.db-shm")
        do {
            try fm.copyItem(at: sourceURL, to: stagingURL)
            try? fm.removeItem(at: walURL)
            try? fm.removeItem(at: shmURL)
            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: stagingURL)
            } else {
                try fm.moveItem(at: stagingURL, to: destURL)
            }
        } catch {
            try? fm.removeItem(at: stagingURL)
            throw error
        }
    }

    private func clearPassageDatabase() {
        guard let url = session.activeURL else { return }
        Task {
            await DatabaseMaintenanceCoordinator.shared.withMaintenance(
                kind: .semanticIndexing,
                detail: "Clear \(url.lastPathComponent)"
            ) {
                await session.detachPassageDB()
                defer {
                    if session.activeURL == url {
                        session.reloadPassageDB()
                    }
                }
                guard session.activeURL == url else { return }
                let dbFile = url.appendingPathComponent("ambrosia_semantic_passages.db")
                let walFile = url.appendingPathComponent("ambrosia_semantic_passages.db-wal")
                let shmFile = url.appendingPathComponent("ambrosia_semantic_passages.db-shm")
                try? FileManager.default.removeItem(at: dbFile)
                try? FileManager.default.removeItem(at: walFile)
                try? FileManager.default.removeItem(at: shmFile)
                passageActionMessage = "Semantic passage database deleted."
                await reloadPassageStatus()
                await reloadStorageBreakdown()
            }
        }
    }

    static func shellQuotedPath(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private extension DataTab {
    func clearActivityAndSearchHistory() {
        guard let metaDB = session.metaDB else { return }
        Task {
            do {
                try await metaDB.clearActivityAndSearchHistory()
                SearchActivityLog.shared.resetDeduplicationState()
                historyActionMessage = "Activity and search history cleared."
            } catch {
                historyActionMessage = "Failed to clear activity history: \(error.localizedDescription)"
            }
        }
    }

    func clearReadingHistory() {
        guard let metaDB = session.metaDB else { return }
        Task {
            do {
                try await metaDB.clearReadingHistory()
                NotificationCenter.default.post(name: .bookStateDidChange, object: nil)
                await WidgetSnapshotWriter.shared.flushNow(session: session, force: true)
                historyActionMessage = "Reading history cleared."
            } catch {
                historyActionMessage = "Failed to clear reading history: \(error.localizedDescription)"
            }
        }
    }

    func copyIngestionCLICommand() {
        guard let url = session.activeURL else { return }
        let quotedPath = Self.shellQuotedPath(url.path)
        let cmd = "python3 scripts/ambrosia_embed_cli.py --library \(quotedPath) --model Qwen/Qwen3-Embedding-0.6B --batch-size 32"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        passageActionMessage = "Copied CLI command to clipboard."
    }
}
