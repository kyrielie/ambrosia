import Foundation
import AppKit

/// Manages asynchronous persistence for reader annotations with rollback on failure
/// and error logging to `error_log` (F3 Class A).
@MainActor
final class AnnotationPersistence {
    typealias InsertHandler = (Annotation, Int) async throws -> Void
    typealias UpdateHandler = (UUID, AmbrosiaMetaDB.AnnotationDetailsUpdate, Int) async throws -> Void
    typealias DeleteHandler = (UUID, Int) async throws -> Void

    private let insertHandler: InsertHandler
    private let updateHandler: UpdateHandler
    private let deleteHandler: DeleteHandler
    private weak var metaDB: AmbrosiaMetaDB?
    private let libraryPath: String?
    private let backupManager: AnnotationBackupManager

    init(
        metaDB: AmbrosiaMetaDB?,
        libraryPath: String? = nil,
        backupManager: AnnotationBackupManager = ReaderHostContext.defaultAnnotationBackupManager,
        insertHandler: @escaping InsertHandler,
        updateHandler: @escaping UpdateHandler = { _, _, _ in },
        deleteHandler: @escaping DeleteHandler
    ) {
        self.metaDB = metaDB
        self.libraryPath = libraryPath
        self.backupManager = backupManager
        self.insertHandler = insertHandler
        self.updateHandler = updateHandler
        self.deleteHandler = deleteHandler
    }

    convenience init(
        metaDB: AmbrosiaMetaDB?,
        libraryPath: String? = nil,
        backupManager: AnnotationBackupManager = ReaderHostContext.defaultAnnotationBackupManager
    ) {
        self.init(
            metaDB: metaDB,
            libraryPath: libraryPath,
            backupManager: backupManager,
            insertHandler: { annotation, calibreID in
                try await metaDB?.annotationStore.insertAnnotation(annotation, calibreID: calibreID)
            },
            updateHandler: { id, update, _ in
                try await metaDB?.annotationStore.updateAnnotationDetails(id: id, update: update)
            },
            deleteHandler: { id, calibreID in
                try await metaDB?.annotationStore.deleteAnnotation(id: id, calibreID: calibreID)
            }
        )
    }

    /// Persists an inserted annotation asynchronously, executing `onCommitted` on success
    /// or `onRollback` if persistence fails.
    func saveAnnotation(
        _ annotation: Annotation,
        calibreID: Int,
        onCommitted: (() -> Void)? = nil,
        onRollback: @escaping () -> Void
    ) {
        Task {
            do {
                try await insertHandler(annotation, calibreID)
                onCommitted?()
                if let path = libraryPath, let metaDB {
                    await backupManager.scheduleDirtyBackup(
                        calibreID: calibreID,
                        libraryURL: URL(fileURLWithPath: path),
                        metaDB: metaDB
                    )
                }
            } catch {
                _ = try? await metaDB?.maintenanceStore.logError(
                    subsystem: "Reader",
                    operation: "insertAnnotation",
                    message: "Failed to persist annotation: \(error.localizedDescription)",
                    calibreID: calibreID
                )
                onRollback()
                presentErrorAlert(message: "Failed to save annotation: \(error.localizedDescription)")
            }
        }
    }

    /// Persists an updated annotation asynchronously, executing `onCommitted` on success
    /// or `onRollback` if persistence fails.
    func updateAnnotation(
        id: UUID,
        update: AmbrosiaMetaDB.AnnotationDetailsUpdate,
        calibreID: Int,
        onCommitted: (() -> Void)? = nil,
        onRollback: @escaping () -> Void
    ) {
        Task {
            do {
                try await updateHandler(id, update, calibreID)
                onCommitted?()
                if let path = libraryPath, let metaDB {
                    await backupManager.scheduleDirtyBackup(
                        calibreID: calibreID,
                        libraryURL: URL(fileURLWithPath: path),
                        metaDB: metaDB
                    )
                }
            } catch {
                _ = try? await metaDB?.maintenanceStore.logError(
                    subsystem: "Reader",
                    operation: "updateAnnotationDetails",
                    message: "Failed to update annotation: \(error.localizedDescription)",
                    calibreID: calibreID
                )
                onRollback()
                presentErrorAlert(message: "Failed to update annotation: \(error.localizedDescription)")
            }
        }
    }

    /// Deletes an annotation asynchronously, executing `onRollback` if removal fails.
    func removeAnnotation(
        id: UUID,
        calibreID: Int,
        onRollback: @escaping () -> Void
    ) {
        Task {
            do {
                try await deleteHandler(id, calibreID)
                if let path = libraryPath, let metaDB {
                    await backupManager.scheduleDirtyBackup(
                        calibreID: calibreID,
                        libraryURL: URL(fileURLWithPath: path),
                        metaDB: metaDB
                    )
                }
            } catch {
                _ = try? await metaDB?.maintenanceStore.logError(
                    subsystem: "Reader",
                    operation: "deleteAnnotation",
                    message: "Failed to delete annotation: \(error.localizedDescription)",
                    calibreID: calibreID
                )
                onRollback()
                presentErrorAlert(message: "Failed to delete annotation: \(error.localizedDescription)")
            }
        }
    }

    private func presentErrorAlert(message: String) {
        let alert = NSAlert()
        alert.messageText = "Annotation Error"
        alert.informativeText = message
        alert.alertStyle = .warning
        WindowSheetPresenter.presentAlert(alert)
    }
}
