// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import WebKit

/// Coordinates in-memory annotation ownership, persistence, optimistic rollback,
/// point/ranged annotation saving, and highlight restore/re-anchoring for a reader window.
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

    init(
        metaDB: AmbrosiaMetaDB?,
        libraryPath: String? = nil,
        backupManager: AnnotationBackupManager = ReaderHostContext.defaultAnnotationBackupManager
    ) {
        self.persistence = AnnotationPersistence(
            metaDB: metaDB,
            libraryPath: libraryPath,
            backupManager: backupManager
        )
    }

    static func pointSentenceExtractionScript(offset: Int, calibreID: Int) -> String {
        """
        (function() {
            var target = Math.max(0, \(offset));
            var workRoot = document.querySelector('[data-work-calibre-id="\(calibreID)"]') || document.body;
            var nodes;
            if (window.ambrosiaAnnotationEngine && window.ambrosiaAnnotationEngine.buildTextIndex) {
                nodes = window.ambrosiaAnnotationEngine.buildTextIndex(workRoot).nodes;
            } else {
                nodes = [];
                var walker = document.createTreeWalker(workRoot, NodeFilter.SHOW_TEXT, null);
                var n;
                while ((n = walker.nextNode()) !== null) nodes.push(n);
            }
            var remaining = target;
            for (var nodeIdx = 0; nodeIdx < nodes.length; nodeIdx++) {
                var node = nodes[nodeIdx];
                if (remaining <= node.length) {
                    var charIdx = remaining;
                    var collected = '', charPos = charIdx - 1, ni = nodeIdx;
                    while (ni >= 0 && collected.length < 150) {
                        var txt = nodes[ni].data;
                        var from = (ni === nodeIdx) ? charPos : txt.length - 1;
                        for (var i = from; i >= 0 && collected.length < 150; i--) {
                            var ch = txt[i];
                            if (ch === '.' || ch === '!' || ch === '?' || ch === '\\n') break;
                            collected = ch + collected;
                        }
                        if (collected.length < 150) ni--;
                    }
                    var before = collected.trimStart();
                    collected = ''; charPos = charIdx; ni = nodeIdx;
                    while (ni < nodes.length && collected.length < 150) {
                        var txt2 = nodes[ni].data;
                        var from2 = (ni === nodeIdx) ? charPos : 0;
                        for (var j = from2; j < txt2.length && collected.length < 150; j++) {
                            var ch2 = txt2[j];
                            collected += ch2;
                            if (ch2 === '.' || ch2 === '!' || ch2 === '?') break;
                        }
                        if (collected.length < 150 && !collected.match(/[.!?]$/)) ni++;
                        else break;
                    }
                    var after = collected.trimEnd();
                    return (before + after).trim().replace(/\\s+/g, ' ');
                }
                remaining -= node.length;
            }
            return '';
        })();
        """
    }

    static func highlightSignature(for annotations: [Annotation]) -> [String] {
        annotations.map { item in
            "\(item.id.uuidString)|\(item.startChar)|\(item.endChar)|\(item.colorKey)|\(item.hasHighlight)|\(item.replacementText ?? "")"
        }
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
                let loaded = (try? await metaDB?.annotationStore.annotations(for: calibreID)) ?? []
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

    func annotationBelongsToSpineItem(
        _ annotation: Annotation,
        currentSpineIndex: Int,
        spineMap: SeriesSpineMap,
        workParsers: [EPUBParser]
    ) -> Bool {
        guard let ref = spineMap.ref(atGlobalIndex: currentSpineIndex),
              workParsers.indices.contains(ref.workIndex) else { return false }
        let calibreID = spineMap.workIDs[ref.workIndex]
        guard annotationCalibreID[annotation.id] == calibreID else { return false }

        let spine = workParsers[ref.workIndex].spine
        if !annotation.spineHref.isEmpty, spine.indices.contains(ref.localIndex) {
            let currentHref = spine[ref.localIndex].href
            let normalizedCurrent = ReaderProgressTracker.normalizedSpineHref(currentHref)
            let normalizedAnn = ReaderProgressTracker.normalizedSpineHref(annotation.spineHref)
            if !normalizedCurrent.isEmpty && normalizedCurrent == normalizedAnn {
                return true
            }
        }
        return annotation.spineIndex == ref.localIndex
    }

    func savePointAnnotationIfNew(
        _ annotation: Annotation,
        calibreID: Int,
        webBridge: ReaderWebBridge,
        onChanged: @escaping @MainActor ([Annotation]) -> Void,
        onRollbackUI: @escaping @MainActor () -> Void
    ) {
        let alreadyExists = annotations.contains {
            $0.startChar == annotation.startChar
                && $0.spineIndex == annotation.spineIndex
                && $0.isPointAnnotation
                && annotationCalibreID[$0.id] == calibreID
        }
        guard !alreadyExists else { return }

        let previousAnnotations = annotations
        let previousCalibreIDs = annotationCalibreID
        annotations.append(annotation)
        annotationCalibreID[annotation.id] = calibreID
        onChanged(annotations)

        persistence.saveAnnotation(annotation, calibreID: calibreID) { [weak self] in
            guard let self else { return }
            self.annotations = previousAnnotations
            self.annotationCalibreID = previousCalibreIDs
            onChanged(previousAnnotations)
            HighlightBridge.removeHighlight(id: annotation.id, from: webBridge)
            onRollbackUI()
        }
    }

    // swiftlint:disable:next function_parameter_count
    func saveRangedAnnotation(
        pending: Annotation,
        localSpineIndex: Int,
        spineHref: String?,
        calibreID: Int,
        defaultBookID: Int,
        payload: AnnotationPopover.SavePayload,
        webBridge: ReaderWebBridge,
        onChanged: @escaping @MainActor ([Annotation]) -> Void,
        onOverlap: @escaping @MainActor () -> Void,
        onCommittedTextEdit: @escaping @MainActor () -> Void,
        onRollbackUI: @escaping @MainActor () -> Void
    ) -> (saved: Annotation, shouldReloadForTextEdit: Bool)? {
        var final = pending
        final.spineIndex = localSpineIndex
        if let spineHref {
            final.spineHref = spineHref
        }
        final.note = payload.note
        final.colorKey = payload.colorKey
        final.colorHex = payload.colorHex
        final.hasHighlight = payload.hasHighlight

        if let repl = payload.replacementText {
            let workAnnotations = annotations.filter {
                (annotationCalibreID[$0.id] ?? defaultBookID) == calibreID
            }
            if TextReplacementOffsetShift.hasOverlap(
                startChar: pending.startChar,
                endChar: pending.endChar,
                spineIndex: localSpineIndex,
                annotations: workAnnotations,
                excludingID: final.id
            ) {
                onOverlap()
                return nil
            }
            final.originalText = final.selectedText
            final.replacementText = repl
        }

        let previousAnnotations = annotations
        let previousCalibreIDs = annotationCalibreID
        annotations.append(final)
        annotationCalibreID[final.id] = calibreID

        let shouldReloadForTextEdit = !final.isPointAnnotation && final.replacementText != nil
        if !final.isPointAnnotation {
            let workAnns = annotations.filter {
                (annotationCalibreID[$0.id] ?? defaultBookID) == calibreID && $0.id != final.id
            }
            let canonical = TextReplacementOffsetShift.toUnmodifiedRange(
                liveStart: final.startChar,
                liveEnd: final.endChar,
                spineIndex: final.spineIndex,
                annotations: workAnns
            )
            final.startChar = canonical.startChar
            final.endChar = canonical.endChar
            if let idx = annotations.firstIndex(where: { $0.id == final.id }) {
                annotations[idx].startChar = canonical.startChar
                annotations[idx].endChar = canonical.endChar
            }
        }

        onChanged(annotations)
        let committedCallback: (() -> Void)? = shouldReloadForTextEdit ? { onCommittedTextEdit() } : nil
        persistence.saveAnnotation(
            final,
            calibreID: calibreID,
            onCommitted: committedCallback
        ) { [weak self] in
            guard let self else { return }
            self.annotations = previousAnnotations
            self.annotationCalibreID = previousCalibreIDs
            onChanged(previousAnnotations)
            HighlightBridge.removeHighlight(id: final.id, from: webBridge)
            onRollbackUI()
        }
        return (final, shouldReloadForTextEdit)
    }

    // swiftlint:disable:next function_parameter_count
    func updateAnnotation(
        _ annotation: Annotation,
        payload: AnnotationPopover.SavePayload,
        defaultBookID: Int,
        webBridge: ReaderWebBridge,
        onChanged: @escaping @MainActor ([Annotation]) -> Void,
        onOverlap: @escaping @MainActor () -> Void,
        onCommittedTextEdit: @escaping @MainActor () -> Void,
        onRestoreHighlights: @escaping @MainActor ([Annotation]) -> Void,
        onRefreshSidebar: @escaping @MainActor () -> Void
    ) -> Bool {
        guard let idx = annotations.firstIndex(where: { $0.id == annotation.id }) else { return false }
        let activeWorkID = annotationCalibreID[annotation.id] ?? defaultBookID
        let workAnnotations = annotations.filter {
            (annotationCalibreID[$0.id] ?? defaultBookID) == activeWorkID
        }
        if payload.replacementText != nil, TextReplacementOffsetShift.hasOverlap(
            startChar: annotation.startChar,
            endChar: annotation.endChar,
            spineIndex: annotation.spineIndex,
            annotations: workAnnotations,
            excludingID: annotation.id
        ) {
            onOverlap()
            return false
        }

        let previousAnnotations = annotations
        let didChangeText = (annotation.replacementText != payload.replacementText)
        annotations[idx].note = payload.note
        annotations[idx].colorKey = payload.colorKey
        annotations[idx].colorHex = payload.colorHex
        annotations[idx].hasHighlight = payload.hasHighlight
        annotations[idx].originalText = payload.replacementText != nil ? annotation.selectedText : nil
        annotations[idx].replacementText = payload.replacementText
        annotations[idx].updatedAt = Date()

        onChanged(annotations)
        onRefreshSidebar()
        if !didChangeText {
            let currentSnapshot = annotations
            HighlightBridge.clearHighlights(from: webBridge) {
                onRestoreHighlights(currentSnapshot)
            }
        }

        let detailsUpdate = AmbrosiaMetaDB.AnnotationDetailsUpdate(
            note: payload.note,
            colorKey: payload.colorKey,
            colorHex: payload.colorHex,
            hasHighlight: payload.hasHighlight,
            originalText: payload.replacementText != nil ? annotation.selectedText : nil,
            replacementText: payload.replacementText
        )
        let committedCallback: (() -> Void)? = didChangeText ? { onCommittedTextEdit() } : nil
        persistence.updateAnnotation(
            id: annotation.id,
            update: detailsUpdate,
            calibreID: activeWorkID,
            onCommitted: committedCallback
        ) { [weak self] in
            guard let self else { return }
            self.annotations = previousAnnotations
            onChanged(previousAnnotations)
            onRefreshSidebar()
            HighlightBridge.clearHighlights(from: webBridge) {
                onRestoreHighlights(previousAnnotations)
            }
        }
        return true
    }

    func applyBatchRenderReport(
        _ report: HighlightBridge.BatchRenderReport,
        spineHref: String,
        metaDB: AmbrosiaMetaDB?
    ) {
        let now = Date()
        var reanchoredUpdates: [(id: UUID, update: AmbrosiaMetaDB.ReanchorUpdate)] = []
        for item in report.reanchored {
            if let idx = annotations.firstIndex(where: { $0.id == item.id }) {
                let resolvedSpineIndex = annotations[idx].spineIndex
                let resolvedSpineHref = annotations[idx].spineHref.isEmpty ? spineHref : annotations[idx].spineHref
                annotations[idx].spineIndex = resolvedSpineIndex
                annotations[idx].spineHref = resolvedSpineHref
                annotations[idx].startChar = item.startChar
                annotations[idx].endChar = item.endChar
                annotations[idx].quotePrefix = item.quotePrefix
                annotations[idx].quoteSuffix = item.quoteSuffix
                if let resolvedChapterTitle = item.chapterTitle, !resolvedChapterTitle.isEmpty {
                    annotations[idx].chapterTitle = resolvedChapterTitle
                }
                annotations[idx].needsReanchor = false
                annotations[idx].lastReanchoredAt = now
                annotations[idx].orphanedAt = nil
                reanchoredUpdates.append((
                    id: item.id,
                    update: .init(
                        spineIndex: resolvedSpineIndex,
                        spineHref: resolvedSpineHref,
                        startChar: item.startChar,
                        endChar: item.endChar,
                        quotePrefix: item.quotePrefix,
                        quoteSuffix: item.quoteSuffix,
                        chapterTitle: item.chapterTitle
                    )
                ))
            }
        }
        for orphanID in report.orphanedIDs {
            if let idx = annotations.firstIndex(where: { $0.id == orphanID }) {
                annotations[idx].needsReanchor = false
                if annotations[idx].orphanedAt == nil {
                    annotations[idx].orphanedAt = now
                }
            }
        }
        let orphanedIDs = report.orphanedIDs
        Task {
            guard let metaDB else { return }
            for entry in reanchoredUpdates {
                do {
                    try await metaDB.annotationStore.reanchorAnnotation(id: entry.id, update: entry.update)
                } catch {
                    try? await metaDB.maintenanceStore.logError(
                        subsystem: "Reader",
                        operation: "reanchorAnnotation",
                        message: error.localizedDescription
                    )
                }
            }
            for orphanID in orphanedIDs {
                do {
                    try await metaDB.annotationStore.markAnnotationOrphaned(id: orphanID)
                } catch {
                    try? await metaDB.maintenanceStore.logError(
                        subsystem: "Reader",
                        operation: "markAnnotationOrphaned",
                        message: error.localizedDescription
                    )
                }
            }
        }
    }
}
