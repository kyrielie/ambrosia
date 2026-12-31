import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension DataTab {

    func indexUnindexedBooks() {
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

    func compactAndVacuumDatabases() {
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
                        try await metaDB.maintenanceStore.vacuumAndCheckpoint()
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

    func clearFTSIndex() {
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

    func reloadSemanticStatus() async {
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

    func indexSemanticWorks(incremental: Bool) {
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
                    let batchAO3 = (try? await metaDB?.ao3MetadataStore.ao3Metadata(for: batchIDs)) ?? [:]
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

    func clearSemanticIndex() {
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

    func reloadPassageStatus() async {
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

    func revealPassageDBInFinder() {
        guard let url = session.activeURL else { return }
        let dbURL = url.appendingPathComponent("ambrosia_semantic_passages.db")
        if FileManager.default.fileExists(atPath: dbURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([dbURL])
        } else {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
        }
    }

    func importPassageDatabase() {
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
        try PassageDatabase.install(from: sourceURL, into: targetDir)
    }

    func clearPassageDatabase() {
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

extension DataTab {
    func clearActivityAndSearchHistory() {
        guard let metaDB = session.metaDB else { return }
        Task {
            do {
                try await metaDB.maintenanceStore.clearActivityAndSearchHistory()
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
                try await metaDB.readingHistoryStore.clearReadingHistory()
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
