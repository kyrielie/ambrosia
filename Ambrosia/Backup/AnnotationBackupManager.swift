import CryptoKit
import Foundation
import os

/// Automatic lossless per-book JSON snapshot backups (`annotations-snapshot.json`
/// per `calibreID`) stored outside the Calibre library folder under
/// `~/Library/Application Support/Ambrosia/Backups/<library-id>/Annotations/`.
actor AnnotationBackupManager {
    static let shared = AnnotationBackupManager()

    private struct PendingBackup {
        let id: UUID
        let calibreID: Int
        let libraryURL: URL
        let metaDB: AmbrosiaMetaDB
        let baseDirectory: URL?
        let task: Task<Void, Never>
    }

    private var pendingBackups: [String: PendingBackup] = [:]
    private let pendingCountLock = OSAllocatedUnfairLock(initialState: 0)

    /// Synchronous check for AppDelegate termination handling.
    nonisolated var hasPendingBackupsSync: Bool {
        pendingCountLock.withLock { $0 > 0 }
    }

    private func updatePendingCountMirror() {
        let count = pendingBackups.count
        pendingCountLock.withLock { $0 = count }
    }

    static func libraryIdentifier(for libraryURL: URL) -> String {
        Ambrosia.libraryHash(for: libraryURL)
    }

    static func backupDirectory(libraryID: String, baseDirectory: URL? = nil) -> URL {
        let appSupport = baseDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport
            .appendingPathComponent("Ambrosia", isDirectory: true)
            .appendingPathComponent("Backups", isDirectory: true)
            .appendingPathComponent(libraryID, isDirectory: true)
            .appendingPathComponent("Annotations", isDirectory: true)
    }

    struct BookSnapshot: Codable {
        let calibreID: Int
        let exportedAt: Date
        let annotations: [Annotation]
    }

    func scheduleDirtyBackup(
        calibreID: Int,
        libraryURL: URL,
        metaDB: AmbrosiaMetaDB,
        baseDirectory: URL? = nil
    ) {
        let libID = Self.libraryIdentifier(for: libraryURL)
        let key = "\(libID)-\(calibreID)"
        pendingBackups[key]?.task.cancel()
        let taskID = UUID()
        let task = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            try? await flushNow(
                calibreID: calibreID,
                libraryURL: libraryURL,
                metaDB: metaDB,
                baseDirectory: baseDirectory
            )
            if pendingBackups[key]?.id == taskID {
                pendingBackups.removeValue(forKey: key)
                updatePendingCountMirror()
            }
        }
        pendingBackups[key] = PendingBackup(
            id: taskID,
            calibreID: calibreID,
            libraryURL: libraryURL,
            metaDB: metaDB,
            baseDirectory: baseDirectory,
            task: task
        )
        updatePendingCountMirror()
    }

    func flushNow(
        calibreID: Int,
        libraryURL: URL,
        metaDB: AmbrosiaMetaDB,
        baseDirectory: URL? = nil
    ) async throws {
        let libID = Self.libraryIdentifier(for: libraryURL)
        let annotations = try await metaDB.annotations(for: calibreID)
        let dir = Self.backupDirectory(libraryID: libID, baseDirectory: baseDirectory)
        let fileURL = dir.appendingPathComponent("book-\(calibreID)-annotations-snapshot.json")

        if annotations.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let snapshot = BookSnapshot(calibreID: calibreID, exportedAt: Date(), annotations: annotations)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
    }

    func restoreAllSnapshots(
        libraryURL: URL,
        metaDB: AmbrosiaMetaDB,
        baseDirectory: URL? = nil
    ) async throws -> Int {
        let libID = Self.libraryIdentifier(for: libraryURL)
        let dir = Self.backupDirectory(libraryID: libID, baseDirectory: baseDirectory)
        guard FileManager.default.fileExists(atPath: dir.path) else { return 0 }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var restoredCount = 0
        for fileURL in files where fileURL.pathExtension == "json" {
            guard let data = try? Data(contentsOf: fileURL),
                  let snapshot = try? decoder.decode(BookSnapshot.self, from: data) else { continue }
            for annotation in snapshot.annotations {
                do {
                    try await metaDB.insertAnnotation(annotation, calibreID: snapshot.calibreID)
                    restoredCount += 1
                } catch {
                    #if DEBUG
                    AmbrosiaLog.debug("[AnnotationBackupManager] Skipping annotation \(annotation.id) in \(fileURL.lastPathComponent): \(error)")
                    #endif
                }
            }
        }
        return restoredCount
    }

    /// Cancels all debounced timers and flushes pending annotation backups immediately.
    func flushAllPending() async {
        let items = Array(pendingBackups.values)
        pendingBackups.removeAll()
        updatePendingCountMirror()
        for item in items {
            item.task.cancel()
        }
        for item in items {
            try? await flushNow(
                calibreID: item.calibreID,
                libraryURL: item.libraryURL,
                metaDB: item.metaDB,
                baseDirectory: item.baseDirectory
            )
        }
    }
}
