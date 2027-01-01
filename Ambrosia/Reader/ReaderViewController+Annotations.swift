import AppKit
import WebKit
import SwiftUI
import Combine

extension ReaderViewController {
    // MARK: - Point annotations (⌘D)

    func savePointAnnotationAtCurrentPosition() {
        guard let state = bookState else { return }

        let offset = state.lastCharacterOffset
        let spineIndex = state.lastSpineIndex
        let calibreID = activeCalibreID

        let sentenceJS = ReaderAnnotationCoordinator.pointSentenceExtractionScript(
            offset: offset,
            calibreID: calibreID
        )

        webBridge.evaluate(sentenceJS) { [weak self] result, _ in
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
                in: self.webBridge,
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

                self.annotationCoordinator.savePointAnnotationIfNew(
                    annotation,
                    calibreID: calibreID,
                    webBridge: self.webBridge,
                    onChanged: { [weak self] updated in self?.onAnnotationsChanged?(updated) },
                    onRollbackUI: { [weak self] in self?.refreshSidebarIfVisible() }
                )

                self.webBridge.evaluate("if (window.ambrosiaHighlight) { window.ambrosiaHighlight(\(offset)); }")
                self.flushPosition()
                self.refreshSidebarIfVisible()
                self.showHUD("Bookmark saved")
            }
        }
    }

    // MARK: - Ranged annotations (context menu -> popover)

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

        let resolvedRef = spineMap.ref(atGlobalIndex: pending.spineIndex)
        let calibreID = resolvedRef.flatMap { spineMap.workIDs.indices.contains($0.workIndex) ? spineMap.workIDs[$0.workIndex] : nil } ?? book.id
        let localSpineIndex = resolvedRef?.localIndex ?? pending.spineIndex
        let resolvedSpineHref: String? = resolvedRef.flatMap { ref in
            guard workParsers.indices.contains(ref.workIndex) else { return nil }
            let spine = workParsers[ref.workIndex].spine
            return spine.indices.contains(localSpineIndex) ? spine[localSpineIndex].href : nil
        }

        let popoverView = AnnotationPopover(
            selectedText: pending.selectedText,
            onSave: { [weak self] payload in
                guard let self else { return }
                self.annotationPopover?.close()
                self.annotationPopover = nil

                guard let outcome = self.annotationCoordinator.saveRangedAnnotation(
                    pending: pending,
                    localSpineIndex: localSpineIndex,
                    spineHref: resolvedSpineHref,
                    calibreID: calibreID,
                    defaultBookID: self.book.id,
                    payload: payload,
                    webBridge: self.webBridge,
                    onChanged: { [weak self] updated in self?.onAnnotationsChanged?(updated) },
                    onOverlap: { [weak self] in
                        self?.showHUD("Remove overlapping annotation before editing text")
                    },
                    onCommittedTextEdit: { [weak self] in
                        self?.reloadAfterTextEditMutation()
                    },
                    onRollbackUI: { [weak self] in
                        self?.refreshSidebarIfVisible()
                    }
                ) else { return }

                self.flushPosition()
                self.refreshSidebarIfVisible()

                if !outcome.saved.isPointAnnotation && !outcome.shouldReloadForTextEdit {
                    let snapshot = self.annotations
                    HighlightBridge.clearHighlights(from: self.webBridge) { [weak self] in
                        self?.restoreVisibleHighlights(from: snapshot)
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

                let updated = self.annotationCoordinator.updateAnnotation(
                    annotation,
                    payload: payload,
                    defaultBookID: self.book.id,
                    webBridge: self.webBridge,
                    onChanged: { [weak self] list in self?.onAnnotationsChanged?(list) },
                    onOverlap: { [weak self] in
                        self?.showHUD("Remove overlapping annotation before editing text")
                    },
                    onCommittedTextEdit: { [weak self] in
                        self?.reloadAfterTextEditMutation()
                    },
                    onRestoreHighlights: { [weak self] list in
                        self?.restoreVisibleHighlights(from: list)
                    },
                    onRefreshSidebar: { [weak self] in
                        self?.refreshSidebarIfVisible()
                    }
                )
                if updated {
                    self.showHUD("Annotation updated")
                }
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

    func restoreAnnotations(injectHighlights: Bool = true) {
        let workIDs = spineMap.workIDs.isEmpty ? [book.id] : spineMap.workIDs
        annotationCoordinator.restoreAll(
            workIDs: workIDs,
            metaDB: hostContext.metaDB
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
                        HighlightBridge.clearHighlights(from: self.webBridge) { [weak self] in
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
        ReaderAnnotationCoordinator.highlightSignature(for: annotations)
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
                    into: webBridge,
                    workCalibreID: workID
                ) { [weak self] report in
                    self?.handleBatchRenderReport(report, spineIndex: targetSpine, spineHref: targetHref)
                }
            }
        } else {
            let expectedGeneration = renderGeneration
            HighlightBridge.restoreHighlights(ranged, into: webBridge) { [weak self] report in
                self?.handleBatchRenderReport(
                    report,
                    spineIndex: targetSpine,
                    spineHref: targetHref,
                    expectedGeneration: expectedGeneration
                )
            }
        }
    }
}
