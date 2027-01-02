// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import Foundation
import OSLog
import SQLite

enum TrashDestination: Equatable, Sendable {
    case calibreTrash
    case macOSTrash

    var displayName: String {
        switch self {
        case .calibreTrash: return "Calibre Trash (.caltrash)"
        case .macOSTrash: return "macOS Trash"
        }
    }
}

struct CalibreTrashResult: Sendable {
    let trashedIDs: [Int]
    let destination: TrashDestination
    let reclaimedBytes: Int64
    let backupURL: URL?

    init(
        trashedIDs: [Int],
        destination: TrashDestination,
        reclaimedBytes: Int64,
        backupURL: URL? = nil
    ) {
        self.trashedIDs = trashedIDs
        self.destination = destination
        self.reclaimedBytes = reclaimedBytes
        self.backupURL = backupURL
    }
}

enum CalibreTrashError: Error, LocalizedError {
    case noActiveLibrary
    case bookOpenInReader([Int])
    case calibreAppRunning
    case hardlinkDetected(Int)
    case backupFailed(String)
    case calibredbFailed(String)
    case sqliteFailed(String)
    case trashFailed(String)

    var errorDescription: String? {
        switch self {
        case .noActiveLibrary:
            return "No active library is currently open."
        case .bookOpenInReader(let ids):
            let idList = ids.map { "#\($0)" }.joined(separator: ", ")
            return "Close the open Reader window for book \(idList) before trashing it."
        case .calibreAppRunning:
            return "Calibre is currently running. Quit Calibre before modifying the library to prevent database corruption."
        case .hardlinkDetected(let id):
            return "Book #\(id) shares the same underlying file (hardlink) as another copy. Refusing to trash."
        case .backupFailed(let msg):
            return "Backup failed before deletion (no files were removed): \(msg)"
        case .calibredbFailed(let msg):
            return "calibredb remove failed: \(msg)"
        case .sqliteFailed(let msg):
            return "Database cleanup failed (files were restored): \(msg)"
        case .trashFailed(let msg):
            return "Could not move file(s) to macOS Trash: \(msg)"
        }
    }
}

/// Archives EPUB files, Calibre metadata.opf, and a JSON manifest into a timestamped backup
/// folder before duplicate removal so no work or reading state is ever lost.
enum DuplicateBackupManager {
    private static let customFolderKey = "libraryHealth.customBackupFolder"

    struct BackupManifestEntry: Codable, Sendable {
        let calibreID: Int
        let winnerID: Int?
        let copiedFiles: [String]
        let annotationCount: Int
    }

    struct BackupManifest: Codable, Sendable {
        let createdAtISO8601: String
        let libraryPath: String
        let entries: [BackupManifestEntry]
    }

    static var defaultBackupRootURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("Ambrosia", isDirectory: true)
            .appendingPathComponent("DuplicateBackups", isDirectory: true)
    }

    private static var defaults: UserDefaults {
        AppEnvironment.isRunningTests
            ? (UserDefaults(suiteName: "com.ambrosia.test-calibre-trash") ?? .standard)
            : .standard
    }

    static func backupRootURL() -> URL {
        if let custom = defaults.string(forKey: customFolderKey), !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return defaultBackupRootURL
    }

    static func setCustomBackupFolder(_ url: URL?) {
        if let url {
            defaults.set(url.path, forKey: customFolderKey)
        } else {
            defaults.removeObject(forKey: customFolderKey)
        }
    }

    private struct BackupItemPlan: Sendable {
        let calibreID: Int
        let winnerID: Int?
        let epubURL: URL?
        let annotationCount: Int
    }

    static func backupBooks(
        loserIDs: [Int],
        winnerByLoserID: [Int: Int],
        libraryURL: URL,
        library: CalibreLibrary?,
        metaDB: AmbrosiaMetaDB?,
        destinationRoot: URL? = nil
    ) async throws -> URL {
        let root = destinationRoot ?? backupRootURL()
        var plans: [BackupItemPlan] = []
        plans.reserveCapacity(loserIDs.count)
        for id in loserIDs {
            let epubURL = await library?.epubURL(calibreID: id)
            let annCount = await metaDB?.annotationCount(for: id) ?? 0
            plans.append(BackupItemPlan(
                calibreID: id,
                winnerID: winnerByLoserID[id],
                epubURL: epubURL,
                annotationCount: annCount
            ))
        }

        let libraryPath = libraryURL.path
        let capturedPlans = plans
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HHmmss"
            let folderName = formatter.string(from: Date())
            let bundleURL = root.appendingPathComponent(folderName, isDirectory: true)

            do {
                try fm.createDirectory(at: bundleURL, withIntermediateDirectories: true)
            } catch {
                throw CalibreTrashError.backupFailed(error.localizedDescription)
            }

            var manifestEntries: [BackupManifestEntry] = []
            manifestEntries.reserveCapacity(capturedPlans.count)
            for item in capturedPlans {
                var copied: [String] = []
                let bookDir = bundleURL.appendingPathComponent("book_\(item.calibreID)", isDirectory: true)
                do {
                    try fm.createDirectory(at: bookDir, withIntermediateDirectories: true)
                    if let epubURL = item.epubURL, fm.fileExists(atPath: epubURL.path) {
                        let dst = bookDir.appendingPathComponent(epubURL.lastPathComponent)
                        if !fm.fileExists(atPath: dst.path) {
                            try fm.copyItem(at: epubURL, to: dst)
                        }
                        copied.append(epubURL.lastPathComponent)

                        let opfURL = epubURL.deletingLastPathComponent().appendingPathComponent("metadata.opf")
                        if fm.fileExists(atPath: opfURL.path) {
                            let opfDst = bookDir.appendingPathComponent("metadata.opf")
                            if !fm.fileExists(atPath: opfDst.path) {
                                try fm.copyItem(at: opfURL, to: opfDst)
                            }
                            copied.append("metadata.opf")
                        }
                    }
                } catch {
                    throw CalibreTrashError.backupFailed(
                        "Failed archiving #\(item.calibreID): \(error.localizedDescription)"
                    )
                }

                manifestEntries.append(BackupManifestEntry(
                    calibreID: item.calibreID,
                    winnerID: item.winnerID,
                    copiedFiles: copied,
                    annotationCount: item.annotationCount
                ))
            }

            let manifest = BackupManifest(
                createdAtISO8601: DateFormatters.iso8601String(from: Date()),
                libraryPath: libraryPath,
                entries: manifestEntries
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            do {
                let data = try encoder.encode(manifest)
                try data.write(
                    to: bundleURL.appendingPathComponent("ambrosia_backup_manifest.json"),
                    options: [.atomic]
                )
            } catch {
                throw CalibreTrashError.backupFailed(error.localizedDescription)
            }

            return bundleURL
        }.value
    }
}

/// Safely removes superseded or duplicate books from Calibre/Standalone libraries
/// using Tier 1 (`calibredb remove`), Tier 2 (Standalone trash-first SQLite), or Tier 3 (guarded SQLite fallback).
enum CalibreTrashManager {
    private static let logger = Logger(subsystem: "com.kyrielie.ambrosia", category: "CalibreTrashManager")

    /// Predicts the destination that will be used for trashing in `rootURL`.
    static func predictedDestination(for rootURL: URL) -> TrashDestination {
        let mode = CalibreCLIBridge.detectMutationMode(at: rootURL)
        if mode == .calibreManaged, CalibreCLIBridge.resolveCalibredbURL() != nil {
            return .calibreTrash
        }
        return .macOSTrash
    }

    /// Safely migrates state (if `winnerByLoserID` provides a winner), removes books from `metadata.db`
    /// and disk (reversibly via `.caltrash` or macOS Trash), cleans `ambrosia_meta.db`, and refreshes `session`.
    @MainActor
    static func trashBooks(
        winnerByLoserID: [Int: Int] = [:],
        loserIDs: [Int],
        session: LibrarySession,
        openReaderBookIDsProvider: @MainActor () -> Set<Int> = { CalibreCLIBridge.openReaderBookIDs() }
    ) async throws -> CalibreTrashResult {
        guard let activePath = session.activePath else {
            throw CalibreTrashError.noActiveLibrary
        }
        let rootURL = URL(fileURLWithPath: activePath)
        let uniqueLosers = Array(Set(loserIDs)).sorted()
        guard !uniqueLosers.isEmpty else {
            return CalibreTrashResult(trashedIDs: [], destination: predictedDestination(for: rootURL), reclaimedBytes: 0)
        }

        // 1. Reject if any loser is open in a Reader window
        let openIDs = openReaderBookIDsProvider()
        let openLosers = uniqueLosers.filter { openIDs.contains($0) }
        if !openLosers.isEmpty {
            throw CalibreTrashError.bookOpenInReader(openLosers)
        }

        // Pre-trash annotation snapshot checkpoint
        if let metaDB = session.metaDB {
            for loserID in uniqueLosers where await metaDB.annotationCount(for: loserID) > 0 {
                try? await AnnotationBackupManager.shared.flushNow(
                    calibreID: loserID,
                    libraryURL: rootURL,
                    metaDB: metaDB
                )
            }
        }

        // 2. Reject hardlinks to winners
        if let library = session.library {
            for loserID in uniqueLosers {
                if let winnerID = winnerByLoserID[loserID],
                   let winnerURL = await library.epubURL(calibreID: winnerID),
                   let loserURL = await library.epubURL(calibreID: loserID),
                   DuplicateVerificationService.isSamePhysicalFile(winnerURL, loserURL) {
                    throw CalibreTrashError.hardlinkDetected(loserID)
                }
            }
        }

        // 3. Preflight mutation mode & Calibre app lock before any ambrosia_meta.db mutation
        let mode = CalibreCLIBridge.detectMutationMode(at: rootURL)
        if mode == .calibreManaged, CalibreCLIBridge.isCalibreAppRunning() {
            throw CalibreTrashError.calibreAppRunning
        }

        // 3.5 Archive EPUBs, metadata.opf, and manifest before any destructive step
        let createdBackupURL: URL?
        if !AppEnvironment.isRunningTests {
            createdBackupURL = try await DuplicateBackupManager.backupBooks(
                loserIDs: uniqueLosers,
                winnerByLoserID: winnerByLoserID,
                libraryURL: rootURL,
                library: session.library,
                metaDB: session.metaDB
            )
        } else {
            createdBackupURL = nil
        }

        // 4. Execute deletion via Tier 1, Tier 2, or Tier 3
        let rawResult: CalibreTrashResult
        if mode == .calibreManaged {
            if let calibredbURL = CalibreCLIBridge.resolveCalibredbURL() {
                rawResult = try await trashViaCalibredb(
                    binaryURL: calibredbURL,
                    rootURL: rootURL,
                    bookIDs: uniqueLosers
                )
            } else {
                rawResult = try await trashViaDirectSQLite(
                    rootURL: rootURL,
                    bookIDs: uniqueLosers,
                    mode: .calibreManaged
                )
            }
        } else {
            rawResult = try await trashViaDirectSQLite(
                rootURL: rootURL,
                bookIDs: uniqueLosers,
                mode: .standalone
            )
        }
        let result = CalibreTrashResult(
            trashedIDs: rawResult.trashedIDs,
            destination: rawResult.destination,
            reclaimedBytes: rawResult.reclaimedBytes,
            backupURL: createdBackupURL
        )

        // 5. Migrate reading state, annotations, and collection memberships to winners after removal succeeds
        var migrationError: Error?
        if let metaDB = session.metaDB {
            migrationError = await migrateAndCleanupMetadata(
                uniqueLosers: uniqueLosers,
                winnerByLoserID: winnerByLoserID,
                transfer: { loserID, winnerID in
                    try await metaDB.transferBookState(fromLoserID: loserID, toWinnerID: winnerID)
                },
                cleanup: { ids in
                    try await metaDB.cleanupDeletedBooks(calibreIDs: ids)
                }
            )
        }

        // 6. Always refresh session caches and UI even if metadata migration had a partial failure
        await session.checkForLibraryChanges(force: true)
        if let migrationError {
            throw migrationError
        }
        return result
    }

    /// Migrates paired loser metadata to its winner and only cleans up losers
    /// whose transfer succeeded (plus unpaired losers with no winner).
    static func migrateAndCleanupMetadata(
        uniqueLosers: [Int],
        winnerByLoserID: [Int: Int],
        transfer: @Sendable (_ loserID: Int, _ winnerID: Int) async throws -> Void,
        cleanup: @Sendable (_ calibreIDs: [Int]) async throws -> Void
    ) async -> Error? {
        var migrationError: Error?
        var idsSafeToClean: [Int] = []
        for loserID in uniqueLosers {
            if let winnerID = winnerByLoserID[loserID] {
                do {
                    try await transfer(loserID, winnerID)
                    idsSafeToClean.append(loserID)
                } catch {
                    if migrationError == nil { migrationError = error }
                }
            } else {
                idsSafeToClean.append(loserID)
            }
        }
        if !idsSafeToClean.isEmpty {
            do {
                try await cleanup(idsSafeToClean)
            } catch {
                if migrationError == nil { migrationError = error }
            }
        }
        return migrationError
    }

    // MARK: - Tier 1: calibredb remove

    private static func trashViaCalibredb(
        binaryURL: URL,
        rootURL: URL,
        bookIDs: [Int]
    ) async throws -> CalibreTrashResult {
        let sizeBytes = totalDiskSize(rootURL: rootURL, bookIDs: bookIDs)
        let args = ["remove"] + bookIDs.map(String.init)
        let (exitCode, stdout, stderr) = try await CalibreCLIBridge.runCalibredb(
            binaryURL: binaryURL,
            libraryRoot: rootURL,
            arguments: args
        )
        guard exitCode == 0 else {
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CalibreTrashError.calibredbFailed(detail.isEmpty ? fallback : detail)
        }
        return CalibreTrashResult(trashedIDs: bookIDs, destination: .calibreTrash, reclaimedBytes: sizeBytes)
    }

    // MARK: - Tier 2 & 3: Trash-First Pairwise Commit

    private static func trashViaDirectSQLite(
        rootURL: URL,
        bookIDs: [Int],
        mode: LibraryMutationMode
    ) async throws -> CalibreTrashResult {
        try await Task.detached(priority: .userInitiated) {
            let dbURL = rootURL.appendingPathComponent("metadata.db")
            let targets = resolveTrashTargets(rootURL: rootURL, dbURL: dbURL, bookIDs: bookIDs, mode: mode)
            let reclaimed = targets.reduce(Int64(0)) { $0 + fileSize(at: $1) }

            // Step A: Move files/directories to macOS Trash first, recording restore pairs
            var trashedPairs: [(original: URL, trashed: URL)] = []
            let fm = FileManager.default
            do {
                for url in targets where fm.fileExists(atPath: url.path) {
                    var resultingURL: NSURL?
                    try fm.trashItem(at: url, resultingItemURL: &resultingURL)
                    if let restoredFrom = resultingURL as URL? {
                        trashedPairs.append((original: url, trashed: restoredFrom))
                    } else {
                        Self.logger.warning(
                            "trashItem succeeded without resultingURL for \(url.lastPathComponent, privacy: .public); rollback cannot restore this item"
                        )
                    }
                }
            } catch {
                restoreTrashedItems(trashedPairs)
                throw CalibreTrashError.trashFailed(error.localizedDescription)
            }

            // Step B: Delete rows in metadata.db with foreign keys + Calibre functions
            do {
                let conn = try Connection(dbURL.path)
                conn.busyTimeout = 5.0
                CalibreFunctions.register(on: conn)
                try conn.execute("PRAGMA foreign_keys = ON;")
                try conn.execute("BEGIN IMMEDIATE;")
                do {
                    for bookID in bookIDs {
                        try conn.run("DELETE FROM books WHERE id = ?", bookID)
                    }
                    try conn.execute("COMMIT;")
                } catch {
                    try? conn.execute("ROLLBACK;")
                    throw error
                }
            } catch {
                let unRestored = restoreTrashedItems(trashedPairs)
                if unRestored.isEmpty {
                    throw CalibreTrashError.sqliteFailed(error.localizedDescription)
                }
                let joined = unRestored.joined(separator: ", ")
                throw CalibreTrashError.sqliteFailed(
                    "\(error.localizedDescription) (could not restore from Trash: \(joined))"
                )
            }

            // Step C: Remove deleted books from full-text-search.db if present so FTS stays in sync
            removeBooksFromFTSIfPresent(rootURL: rootURL, bookIDs: bookIDs)

            return CalibreTrashResult(trashedIDs: bookIDs, destination: .macOSTrash, reclaimedBytes: reclaimed)
        }.value
    }

    static func resolveTrashTargets(
        rootURL: URL,
        dbURL: URL,
        bookIDs: [Int],
        mode: LibraryMutationMode
    ) -> [URL] {
        guard let conn = try? Connection(dbURL.path, readonly: true) else { return [] }
        let stdRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = stdRoot.hasSuffix("/") ? stdRoot : stdRoot + "/"
        var urls: [URL] = []
        for bookID in bookIDs {
            if let relPath = try? conn.scalar("SELECT path FROM books WHERE id = ?", bookID) as? String,
               !relPath.isEmpty {
                let target = rootURL.appendingPathComponent(relPath).resolvingSymlinksInPath().standardizedFileURL
                if target.path.hasPrefix(rootPrefix), target.path != stdRoot {
                    urls.append(target)
                }
            }
            if mode == .standalone {
                let cover = rootURL.appendingPathComponent(".covers/\(bookID).jpg").resolvingSymlinksInPath().standardizedFileURL
                if cover.path.hasPrefix(rootPrefix), FileManager.default.fileExists(atPath: cover.path) {
                    urls.append(cover)
                }
            }
        }
        return urls
    }

    static func removeBooksFromFTSIfPresent(rootURL: URL, bookIDs: [Int]) {
        guard !bookIDs.isEmpty else { return }
        let ftsURL = rootURL.appendingPathComponent("full-text-search.db")
        guard FileManager.default.fileExists(atPath: ftsURL.path) else { return }
        do {
            let ftsConn = try Connection(ftsURL.path)
            ftsConn.busyTimeout = 5.0
            try CalibreTokenizerRegistration.register(on: ftsConn)
            try ftsConn.transaction {
                for bookID in bookIDs {
                    try ftsConn.run("DELETE FROM books_text WHERE book = ?", bookID)
                }
            }
        } catch {
            Self.logger.warning("Failed to prune trashed books from FTS: \(error.localizedDescription, privacy: .public)")
        }
    }

    @discardableResult
    private static func restoreTrashedItems(_ pairs: [(original: URL, trashed: URL)]) -> [String] {
        let fm = FileManager.default
        var failedPaths: [String] = []
        for pair in pairs.reversed() {
            let parent = pair.original.deletingLastPathComponent()
            do {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                try fm.moveItem(at: pair.trashed, to: pair.original)
            } catch {
                Self.logger.error("Failed to restore \(pair.original.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                failedPaths.append(pair.original.lastPathComponent)
            }
        }
        return failedPaths
    }

    private static func totalDiskSize(rootURL: URL, bookIDs: [Int]) -> Int64 {
        let dbURL = rootURL.appendingPathComponent("metadata.db")
        let targets = resolveTrashTargets(rootURL: rootURL, dbURL: dbURL, bookIDs: bookIDs, mode: .calibreManaged)
        return targets.reduce(Int64(0)) { $0 + fileSize(at: $1) }
    }

    private static func fileSize(at url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
            total += Int64(vals?.fileSize ?? 0)
        }
        return total
    }
}
