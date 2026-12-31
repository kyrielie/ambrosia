import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Data Tab
// ─────────────────────────────────────────────────────────────────────────────

/// Summarizes how much of the active library has AO3 metadata, using the
/// same three-set union (`existingAO3MetadataIDs`, `attemptedAO3ExtractionIDs`,
/// `existingBookIndexIDs`) that `LibrarySession.startAO3Extraction` uses to
/// compute what's still missing.
enum AO3ExtractionStatus {
    case noLibrary
    case running(completed: Int, total: Int)
    case complete(extracted: Int, total: Int)
    case partial(extracted: Int, total: Int, pending: Int)
}

enum StorageScope: String, CaseIterable, Identifiable {
    case active
    case all

    var id: String { rawValue }
}

struct DataTab: View {
    @Environment(LibrarySession.self) var session
    @Bindable var prefs = ReaderPreferences.shared
    @Bindable var tagSeedConfig = AO3TagSeedDatabaseConfig.shared
    @State var knownLibraries: [LibraryIndexEntry] = []
    @State var tagSynonymCacheMessage: String?
    @State var isRebuildingSynonyms: Bool = false
    @State var semanticIndexingTask: Task<Void, Never>?
    @State var ao3ExtractionStatus: AO3ExtractionStatus = .noLibrary
    @State var storageBreakdown: LibraryStorageBreakdown?
    @State var isCalculatingStorage: Bool = false
    @State var ftsActionMessage: String?
    @State var semanticIndexMessage: String?
    @State var isIndexingSemantic: Bool = false
    @State var semanticProgressCompleted: Int = 0
    @State var semanticProgressTotal: Int = 0
    @State var semanticIndexedCount: Int = 0
    @State var semanticStorageBytes: Int64 = 0
    @State var passageDBStatus: PassageDatabaseStatus?
    @State var isQueryModelAvailable: Bool = false
    @State var passageActionMessage: String?
    @State var showClearPassageConfirmation: Bool = false
    @State var showClearFTSConfirmation: Bool = false
    @State var showClearSemanticConfirmation: Bool = false
    @State var showClearActivityHistoryConfirmation: Bool = false
    @State var showClearReadingHistoryConfirmation: Bool = false
    @State var historyActionMessage: String?
    @State var libraryFootprints: [String: LibraryStorageBreakdown] = [:]
    @State var footprintTask: Task<Void, Never>?
    @State var showDiagnosticsSheet: Bool = false
    @State var nectarImportPreview: NectarBackupImporter.NectarMetadataImportPreview?
    @State var isInspectingNectarBackup: Bool = false
    @State var nectarImportStatusMessage: String?
    @State var outdatedEPUBs: [OutdatedEPUBRecord] = []
    @State var storageScope: StorageScope = .active
    @State var libraryReachability: [String: Bool] = [:]

    var totalAllLibrariesFootprint: LibraryStorageBreakdown? {
        guard !libraryFootprints.isEmpty else { return nil }
        return LibraryStorageBreakdown.combining(Array(libraryFootprints.values))
    }

    var activeScopeLabel: String {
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
            storageAndMetadataSections
            indexingAndPassageSections
            historySection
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
}
