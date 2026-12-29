import AppKit
import WebKit
import SwiftUI
import Combine

extension ReaderViewController {
    // MARK: - Point annotations (⌘D)

    func savePointAnnotationAtCurrentPosition() {
        guard let state = bookState else { return }

        let offset = state.lastCharacterOffset
        let spineIndex = state.lastSpineIndex   // work-local (Task 2c)
        let calibreID = activeCalibreID

        let sentenceJS = """
        (function() {
            var target = Math.max(0, \(offset));
            // Scope to the active work's own container, since `offset` is
            // local to that work, not to the whole (possibly multi-work)
            // merged document. Falls back to document.body when no such
            // container exists (single-book read, or paginated mode, where
            // document.body already contains only the active work's own
            // spine item). See ambrosia_series_fix_plan.md Task 2c.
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

        webView.evaluateJavaScript(sentenceJS) { [weak self] result, _ in
            guard let self else { return }
            let previewText = (result as? String) ?? ""
            let currentRef = self.spineMap.ref(atGlobalIndex: self.currentSpineIndex)
            let spineHref: String = {
                guard let currentRef, self.workParsers.indices.contains(currentRef.workIndex) else { return "" }
                let spine = self.workParsers[currentRef.workIndex].spine
                return spine.indices.contains(spineIndex) ? spine[spineIndex].href : ""
            }()

            let workCalibreID = self.spineMap.workIDs.count > 1 ? calibreID : nil
            HighlightBridge.capturePointContext(
                offset: offset,
                in: self.webView,
                workCalibreID: workCalibreID
            ) { [weak self] quotePrefix, quoteSuffix, chapterTitle in
                guard let self else { return }
                let annotation = Annotation(
                    spineIndex: spineIndex,
                    spineHref: spineHref,
                    startChar: offset,
                    endChar: offset,
                    selectedText: previewText,
                    quotePrefix: quotePrefix,
                    quoteSuffix: quoteSuffix,
                    chapterTitle: chapterTitle,
                    colorHex: ReaderPreferences.shared.highlightPalette.hexSet(
                        isDark: ReaderPreferences.shared.effectiveIsDark
                    ).yellow
                )

                var existing = self.annotations
                if !existing.contains(where: {
                    $0.startChar == offset && $0.spineIndex == spineIndex && $0.isPointAnnotation
                        && self.annotationCalibreID[$0.id] == calibreID
                }) {
                    let previousAnnotations = self.annotations
                    let previousCalibreIDs = self.annotationCalibreID
                    existing.append(annotation)
                    self.annotations = existing
                    self.annotationCalibreID[annotation.id] = calibreID
                    self.onAnnotationsChanged?(existing)
                    self.annotationPersistence.saveAnnotation(annotation, calibreID: calibreID) { [weak self] in
                        guard let self else { return }
                        self.annotations = previousAnnotations
                        self.annotationCalibreID = previousCalibreIDs
                        self.onAnnotationsChanged?(previousAnnotations)
                        HighlightBridge.removeHighlight(id: annotation.id, from: self.webView)
                        self.refreshSidebarIfVisible()
                    }
                }

                self.webView.evaluateJavaScript(
                    "if (window.ambrosiaHighlight) { window.ambrosiaHighlight(\(offset)); }",
                    completionHandler: nil
                )
                self.flushPosition()
                self.refreshSidebarIfVisible()
                self.showHUD("Bookmark saved")
            }
        }
    }

    // MARK: - Ranged annotations (context menu → popover)

    @objc func addAnnotationFromSelection() {
        guard let pending = pendingAnnotation, !pending.selectedText.isEmpty else {
            showHUD("Select text first, then right-click")
            return
        }
        presentAnnotationPopover(for: pending)
        pendingAnnotation = nil
    }

    func presentAnnotationPopover(for pending: Annotation) {
        annotationPopover?.close()

        // pending.spineIndex arrives from JS (selectionListenerJS's
        // ambrosiaResolveSpineIndex / window.currentSpineIndex) as a GLOBAL
        // series-wide index; resolve it to the owning work's calibreID and
        // that work's own LOCAL spine index before storing, per Task 2c's
        // per-work keying (startChar/endChar are already work-local, since
        // HighlightBridge's getCharOffset scopes to the enclosing
        // .ambrosia-work container).
        let resolvedRef = spineMap.ref(atGlobalIndex: pending.spineIndex)
        let calibreID = resolvedRef.flatMap { spineMap.workIDs.indices.contains($0.workIndex) ? spineMap.workIDs[$0.workIndex] : nil } ?? book.id
        let localSpineIndex = resolvedRef?.localIndex ?? pending.spineIndex

        let popoverView = AnnotationPopover(
            selectedText: pending.selectedText,
            onSave: { [weak self] payload in
                guard let self else { return }
                self.annotationPopover?.close()
                self.annotationPopover = nil

                var final = pending
                final.spineIndex = localSpineIndex
                if let ref = resolvedRef, self.workParsers.indices.contains(ref.workIndex) {
                    let spine = self.workParsers[ref.workIndex].spine
                    if spine.indices.contains(localSpineIndex) {
                        final.spineHref = spine[localSpineIndex].href
                    }
                }
                final.note     = payload.note
                final.colorKey = payload.colorKey
                final.colorHex = payload.colorHex
                final.hasHighlight = payload.hasHighlight
                if let repl = payload.replacementText {
                    let workAnnotations = self.annotations.filter {
                        (self.annotationCalibreID[$0.id] ?? self.book.id) == calibreID
                    }
                    if TextReplacementOffsetShift.hasOverlap(
                        startChar: pending.startChar,
                        endChar: pending.endChar,
                        spineIndex: localSpineIndex,
                        annotations: workAnnotations,
                        excludingID: final.id
                    ) {
                        self.showHUD("Remove overlapping annotation before editing text")
                        return
                    }
                    final.originalText = final.selectedText
                    final.replacementText = repl
                }

                let previousAnnotations = self.annotations
                let previousCalibreIDs = self.annotationCalibreID
                var existing = self.annotations
                existing.append(final)
                self.annotations = existing
                self.annotationCalibreID[final.id] = calibreID
                let shouldReloadForTextEdit = !final.isPointAnnotation && final.replacementText != nil
                if shouldReloadForTextEdit, let repl = final.replacementText {
                    let delta = repl.utf16.count - final.selectedText.utf16.count
                    self.applyDownstreamTextReplacementShifts(
                        editEnd: final.endChar,
                        delta: delta,
                        spineIndex: final.spineIndex,
                        calibreID: calibreID,
                        excludingID: final.id
                    )
                }
                self.onAnnotationsChanged?(self.annotations)
                self.annotationPersistence.saveAnnotation(
                    final,
                    calibreID: calibreID,
                    onCommitted: shouldReloadForTextEdit ? { [weak self] in
                        self?.reloadAfterTextEditMutation()
                    } : nil
                ) { [weak self] in
                    guard let self else { return }
                    self.annotations = previousAnnotations
                    self.annotationCalibreID = previousCalibreIDs
                    self.onAnnotationsChanged?(previousAnnotations)
                    HighlightBridge.removeHighlight(id: final.id, from: self.webView)
                    self.refreshSidebarIfVisible()
                }
                self.flushPosition()
                self.refreshSidebarIfVisible()

                if !final.isPointAnnotation && !shouldReloadForTextEdit {
                    HighlightBridge.clearHighlights(from: self.webView) { [weak self] in
                        guard let self else { return }
                        self.restoreVisibleHighlights(from: existing)
                    }
                }
                self.showHUD("Annotation saved")
            },
            onCancel: { [weak self] in
                self?.annotationPopover?.close()
                self?.annotationPopover = nil
            }
        )

        let popover = NSPopover()
        popover.appearance = ReaderPreferences.shared.resolvedReaderNSAppearance
        popover.contentViewController = NSHostingController(
            rootView: popoverView.ambrosiaWindowStyling(role: .window, fallback: .clear, scope: .reader)
        )
        popover.behavior = .semitransient
        annotationPopover = popover

        let anchor = pendingMenuAnchorPoint.map(webViewAnchorRect(point:))
            ?? webViewAnchorRect(clientX: pendingCursorX, clientY: pendingCursorY)
        pendingMenuAnchorPoint = nil
        popover.show(relativeTo: anchor, of: webView, preferredEdge: .minY)
    }

    func presentEditAnnotationPopover(
        for annotation: Annotation,
        clientX: CGFloat,
        clientY: CGFloat
    ) {
        annotationPopover?.close()
        let popoverView = AnnotationPopover(
            selectedText: annotation.selectedText,
            initialNote: annotation.note,
            initialColorKey: annotation.colorKey,
            initialHasHighlight: annotation.hasHighlight,
            initialReplacementText: annotation.replacementText,
            allowTextEdit: !annotation.isPointAnnotation,
            isExisting: true,
            onSave: { [weak self] payload in
                guard let self else { return }
                self.annotationPopover?.close()
                self.annotationPopover = nil

                guard let idx = self.annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
                let activeWorkID = self.annotationCalibreID[annotation.id] ?? self.book.id
                let workAnnotations = self.annotations.filter {
                    (self.annotationCalibreID[$0.id] ?? self.book.id) == activeWorkID
                }
                if payload.replacementText != nil, TextReplacementOffsetShift.hasOverlap(
                    startChar: annotation.startChar,
                    endChar: annotation.endChar,
                    spineIndex: annotation.spineIndex,
                    annotations: workAnnotations,
                    excludingID: annotation.id
                ) {
                    self.showHUD("Remove overlapping annotation before editing text")
                    return
                }

                let previousAnnotations = self.annotations
                let didChangeText = (annotation.replacementText != payload.replacementText)
                self.annotations[idx].note = payload.note
                self.annotations[idx].colorKey = payload.colorKey
                self.annotations[idx].colorHex = payload.colorHex
                self.annotations[idx].hasHighlight = payload.hasHighlight
                let oldRenderedLen = (annotation.replacementText ?? annotation.selectedText).utf16.count
                let newRenderedLen = (payload.replacementText ?? annotation.selectedText).utf16.count
                self.annotations[idx].originalText = payload.replacementText != nil ? annotation.selectedText : nil
                self.annotations[idx].replacementText = payload.replacementText
                self.annotations[idx].updatedAt = Date()
                if didChangeText {
                    let delta = newRenderedLen - oldRenderedLen
                    self.applyDownstreamTextReplacementShifts(
                        editEnd: annotation.endChar,
                        delta: delta,
                        spineIndex: annotation.spineIndex,
                        calibreID: activeWorkID,
                        excludingID: annotation.id
                    )
                }

                self.onAnnotationsChanged?(self.annotations)
                self.refreshSidebarIfVisible()
                if !didChangeText {
                    HighlightBridge.clearHighlights(from: self.webView) { [weak self] in
                        guard let self else { return }
                        self.restoreVisibleHighlights(from: self.annotations)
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
                self.annotationPersistence.updateAnnotation(
                    id: annotation.id,
                    update: detailsUpdate,
                    calibreID: activeWorkID,
                    onCommitted: didChangeText ? { [weak self] in
                        self?.reloadAfterTextEditMutation()
                    } : nil
                ) { [weak self] in
                    guard let self else { return }
                    self.annotations = previousAnnotations
                    self.onAnnotationsChanged?(previousAnnotations)
                    self.refreshSidebarIfVisible()
                    HighlightBridge.clearHighlights(from: self.webView) { [weak self] in
                        guard let self else { return }
                        self.restoreVisibleHighlights(from: previousAnnotations)
                    }
                }
                self.showHUD("Annotation updated")
            },
            onCancel: { [weak self] in
                self?.annotationPopover?.close()
                self?.annotationPopover = nil
            },
            onDelete: { [weak self] in
                guard let self else { return }
                self.annotationPopover?.close()
                self.annotationPopover = nil
                self.deleteAnnotation(id: annotation.id)
            }
        )
        let popover = NSPopover()
        popover.appearance = ReaderPreferences.shared.resolvedReaderNSAppearance
        popover.contentViewController = NSHostingController(
            rootView: popoverView.ambrosiaWindowStyling(role: .window, fallback: .clear, scope: .reader)
        )
        popover.behavior = .semitransient
        annotationPopover = popover
        let anchor = webViewAnchorRect(clientX: clientX, clientY: clientY)
        popover.show(relativeTo: anchor, of: webView, preferredEdge: .minY)
    }

    private func reloadAfterTextEditMutation() {
        saveCurrentPositionSync { [weak self] in
            guard let self else { return }
            if self.currentMode == .paginated {
                let fraction = self.bookState(for: self.activeCalibreID).lastScrollOffset
                self.loadSpineItem(index: self.currentSpineIndex, restorePosition: .fraction(fraction))
            } else {
                self.reloadHTML()
            }
        }
    }

    func webViewAnchorRect(clientX: CGFloat, clientY: CGFloat) -> CGRect {
        webViewAnchorRect(point: webViewPoint(clientX: clientX, clientY: clientY))
    }

    func setPendingMenuAnchorPoint(_ point: CGPoint) {
        pendingMenuAnchorPoint = point
    }

    func webViewAnchorRect(point: CGPoint) -> CGRect {
        let maxX = max(0, webView.bounds.width - 1)
        let maxY = max(0, webView.bounds.height - 1)
        let x = min(max(point.x, 0), maxX)
        let y = min(max(point.y, 0), maxY)
        return CGRect(x: x, y: y, width: 1, height: 1)
    }

    func webViewPoint(clientX: CGFloat, clientY: CGFloat) -> CGPoint {
        CGPoint(x: clientX, y: clientY)
    }

    // MARK: - Restore annotations

    /// Loads and merges annotations from every work in the (possibly
    /// multi-work) reading target, keeping ownership in `annotationCalibreID`.
    /// The merged flat list feeds the sidebar exactly as a single-book read
    /// would — AnnotationSidebarView needs no changes, since it's agnostic
    /// to which work each entry came from. See ambrosia_series_fix_plan.md
    /// Task 2c step 8.
    func restoreAnnotations(injectHighlights: Bool = true) {
        let workIDs = spineMap.workIDs.isEmpty ? [book.id] : spineMap.workIDs
        annotationCoordinator.restoreAll(
            workIDs: workIDs,
            metaDB: AppDelegate.shared?.session.metaDB
        ) { [weak self] merged, _ in
            guard let self else { return }
            self.onAnnotationsChanged?(merged)
            if injectHighlights || self.didPaginatedSpineLoadForCurrentLoad {
                let visibleRanged = merged.filter {
                    !$0.isPointAnnotation && (self.currentMode != .paginated || self.annotationBelongsToCurrentSpineItem($0))
                }
                let nextSignature = Self.highlightSignature(for: visibleRanged)
                let alreadyMatchesInjected = self.didPaginatedSpineLoadForCurrentLoad
                    && !injectHighlights
                    && nextSignature == self.lastInjectedHighlightSignature
                if !alreadyMatchesInjected {
                    let shouldClear = self.hasInjectedHighlightsForCurrentLoad
                    self.lastInjectedHighlightSignature = nextSignature
                    self.hasInjectedHighlightsForCurrentLoad = !visibleRanged.isEmpty
                    if shouldClear {
                        HighlightBridge.clearHighlights(from: self.webView) { [weak self] in
                            guard let self else { return }
                            if !visibleRanged.isEmpty {
                                self.restoreVisibleHighlights(from: merged)
                            }
                        }
                    } else if !visibleRanged.isEmpty {
                        self.restoreVisibleHighlights(from: merged)
                    }
                }
            }
            self.refreshSidebarIfVisible()
            self.refreshTOCSidebarIfVisible()
        }
    }

    static func highlightSignature(for annotations: [Annotation]) -> [String] {
        annotations.map { item in
            "\(item.id.uuidString)|\(item.startChar)|\(item.endChar)|\(item.colorKey)|\(item.hasHighlight)|\(item.replacementText ?? "")"
        }
    }

    func restoreVisibleHighlights(from source: [Annotation]) {
        let ranged = source.filter {
            !$0.isPointAnnotation && (currentMode != .paginated || annotationBelongsToCurrentSpineItem($0))
        }
        let targetSpine = currentSpineIndex
        let targetHref = spineMap.ref(atGlobalIndex: targetSpine).flatMap { ref -> String? in
            guard workParsers.indices.contains(ref.workIndex),
                  workParsers[ref.workIndex].spine.indices.contains(ref.localIndex) else { return nil }
            return workParsers[ref.workIndex].spine[ref.localIndex].href
        } ?? ""
        if currentMode == .scroll, spineMap.workIDs.count > 1 {
            let grouped = Dictionary(grouping: ranged) { ann in
                annotationCalibreID[ann.id] ?? book.id
            }
            for (workID, workAnnotations) in grouped {
                HighlightBridge.restoreHighlights(
                    workAnnotations,
                    into: webView,
                    workCalibreID: workID
                ) { [weak self] report in
                    self?.handleBatchRenderReport(report, spineIndex: targetSpine, spineHref: targetHref)
                }
            }
        } else {
            HighlightBridge.restoreHighlights(ranged, into: webView) { [weak self] report in
                self?.handleBatchRenderReport(report, spineIndex: targetSpine, spineHref: targetHref)
            }
        }
    }

    func applyDownstreamTextReplacementShifts(
        editEnd: Int,
        delta: Int,
        spineIndex: Int,
        calibreID: Int,
        excludingID: UUID
    ) {
        guard delta != 0 else { return }
        let workAnnotations = annotations.filter {
            (annotationCalibreID[$0.id] ?? book.id) == calibreID
        }
        let shifts = TextReplacementOffsetShift.downstreamShifts(
            editEnd: editEnd,
            delta: delta,
            spineIndex: spineIndex,
            annotations: workAnnotations,
            excludingID: excludingID
        )
        guard !shifts.isEmpty else { return }
        let shiftByID = Dictionary(uniqueKeysWithValues: shifts.map { ($0.id, $0) })
        for idx in annotations.indices {
            if let shifted = shiftByID[annotations[idx].id] {
                annotations[idx].startChar = shifted.startChar
                annotations[idx].endChar = shifted.endChar
            }
        }
        let dbPayload: [(id: UUID, startChar: Int, endChar: Int, quotePrefix: String?, quoteSuffix: String?)] = shifts.map {
            (id: $0.id, startChar: $0.startChar, endChar: $0.endChar, quotePrefix: nil, quoteSuffix: nil)
        }
        Task {
            try? await AppDelegate.shared?.session.metaDB?.shiftAnnotationOffsets(dbPayload)
        }
    }
}
