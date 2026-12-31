import Foundation
import WebKit

/// Coordinates in-memory annotation ownership, persistence, and highlight restore/re-anchoring for a reader window.
@MainActor
final class ReaderAnnotationCoordinator {
    let persistence: AnnotationPersistence
    var annotations: [Annotation] = []
    var annotationCalibreID: [UUID: Int] = [:]
    var pendingAnnotation: Annotation?
    var pendingCursorX: CGFloat = 0
    var pendingCursorY: CGFloat = 0
    var pendingMenuAnchorPoint: CGPoint?
    var pendingAnnotationJump: Annotation?

    init(metaDB: AmbrosiaMetaDB?, libraryPath: String? = nil) {
        self.persistence = AnnotationPersistence(metaDB: metaDB, libraryPath: libraryPath)
    }

    func restoreAll(
        workIDs: [Int],
        metaDB: AmbrosiaMetaDB?,
        onLoaded: @escaping @MainActor ([Annotation], [UUID: Int]) -> Void
    ) {
        Task {
            var merged: [Annotation] = []
            var owners: [UUID: Int] = [:]
            for calibreID in workIDs {
                let loaded = (try? await metaDB?.annotations(for: calibreID)) ?? []
                for annotation in loaded {
                    merged.append(annotation)
                    owners[annotation.id] = calibreID
                }
            }
            await MainActor.run {
                self.annotations = merged
                self.annotationCalibreID = owners
                onLoaded(merged, owners)
            }
        }
    }
}
