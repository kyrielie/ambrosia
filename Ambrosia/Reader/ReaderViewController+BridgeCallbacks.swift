// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import WebKit

extension ReaderViewController {
    // MARK: - WebView Bridge Callbacks

    func handleWebViewDidFinish() {
        guard !isTornDown else { return }
        #if DEBUG
        webBridge.evaluate(ReaderNavigationRouter.debugConsoleBridgeScript)
        #endif

        hasInjectedHighlightsForCurrentLoad = false
        lastInjectedHighlightSignature.removeAll()
        if currentMode == .paginated {
            didPaginatedSpineLoadForCurrentLoad = false
            // CSS was pre-loaded. Just inject JS and restore position.
            paginationEngine?.applyLayout(restorePosition: pendingRestorePosition)
        } else {
            restoreScrollPosition()
            injectScrollTracker()
        }

        HighlightBridge.injectSelectionListener(into: webBridge)
        restoreAnnotations(injectHighlights: currentMode != .paginated)

        startAutoSave()
        isReaderContentReady = true
        if let pending = pendingFTSJump {
            pendingFTSJump = nil
            jumpToSnippet(pending.snippet, query: pending.query)
        }
        if let pendingPassage = pendingPassageJump {
            pendingPassageJump = nil
            jumpToPassage(pendingPassage)
        }
        if let pendingOffset = pendingOffsetJump {
            pendingOffsetJump = nil
            jumpToOffset(pendingOffset)
        }
        if let pendingAnn = pendingAnnotationJump {
            if currentMode == .scroll {
                pendingAnnotationJump = nil
                jumpToAnnotation(pendingAnn)
            } else if !annotationBelongsToCurrentSpineItem(pendingAnn) {
                jumpToAnnotation(pendingAnn)
            }
        }
        onReaderContentReady?()
    }

    /// Returns true only for safe non-link initial document loads (`about:blank` or
    /// the active work's extracted image base URL), rejecting redirects/forms/external URLs.
    static func isAllowedNonLinkNavigation(
        type: WKNavigationType,
        url: URL?,
        allowedBaseURLs: [URL]
    ) -> Bool {
        ReaderWebViewBridge.isAllowedNonLinkNavigation(
            type: type,
            url: url,
            allowedBaseURLs: allowedBaseURLs
        )
    }

    func makeWebViewBridgeCallbacks() -> ReaderWebViewBridgeCallbacks {
        ReaderWebViewBridgeCallbacks(
            isTornDown: { [weak self] in self?.isTornDown ?? true },
            onDidFinish: { [weak self] in self?.handleWebViewDidFinish() },
            onNavigateInternalLink: { [weak self] url in self?.navigateToInternalLink(url) },
            onRouteAO3Link: { [weak self] url in
                guard let self else { return }
                let currentID = self.activeCalibreID
                let openInPlace = self.onRequestOpenLocalBook
                let routeAO3 = self.hostContext.routeAO3Link
                self.taskSlots.replace(slot: "externalLink") {
                    await routeAO3(url, currentID, openInPlace)
                }
            },
            onOpenAmbrosiaBookID: { [weak self] targetID in
                guard let self else { return }
                let library = self.hostContext.library
                let openInPlace = self.onRequestOpenLocalBook
                let openBookWindow = self.hostContext.openBookWindow
                self.taskSlots.replace(slot: "externalLink") {
                    await ReaderNavigationRouter.openAmbrosiaBook(
                        targetID: targetID,
                        library: library,
                        openInPlace: openInPlace,
                        openBookWindow: openBookWindow
                    )
                }
            },
            onPositionUpdate: { [weak self] col, total, spineIndex, fraction, percent in
                guard let self else { return }
                if let col, let total {
                    self.currentColumn = col
                    self.totalColumns = total
                }
                if let spineIndex, let fraction {
                    self.applySpineProgress(globalIndex: spineIndex, fraction: fraction, totalPercent: percent)
                } else if let fraction {
                    let wholeBookPercent = self.estimatedWholeBookPercent(globalIndex: self.currentSpineIndex, fraction: fraction)
                    self.applySpineProgress(globalIndex: self.currentSpineIndex, fraction: fraction, totalPercent: wholeBookPercent)
                } else if let percent {
                    let cid = self.activeCalibreID
                    var st = self.bookState(for: cid)
                    let clamped = min(max(percent, 0), 1)
                    st.lastScrollOffset = clamped
                    st.totalReadPercent = clamped
                    self.bookStates[cid] = st
                }
                self.onReadingProgressChanged?()
            },
            onNextSpineItem: { [weak self] in self?.loadNextSpineItem() },
            onPrevSpineItem: { [weak self] in self?.loadPreviousSpineItem() },
            onHighlightAdded: { [weak self] annotation, cursorX, cursorY in
                guard let self else { return }
                self.pendingAnnotation = annotation
                self.pendingCursorX = cursorX > 0 ? cursorX : self.webView.bounds.midX
                self.pendingCursorY = cursorY > 0 ? cursorY : self.webView.bounds.midY
            },
            onHighlightTapped: { [weak self] uuid, clientX, clientY in
                guard let self, let annotation = self.annotations.first(where: { $0.id == uuid }) else { return }
                self.taskSlots.replace(slot: "highlightPopover") { [weak self] in
                    self?.presentEditAnnotationPopover(for: annotation, clientX: clientX, clientY: clientY)
                }
            }
        )
    }

    /// Resolves an in-book file:// link (from a TOC chapter, footnote, etc.)
    /// against the known EPUB spine by filename, then navigates to it through
    /// the normal spine-loading pipeline instead of letting WKWebView load
    /// the (nonexistent) file:// URL directly. No-ops silently if the link
    /// doesn't match any spine item.
    func navigateToInternalLink(_ url: URL) {
        guard let target = ReaderNavigationRouter.resolveInternalLink(
            url,
            currentSpineIndex: currentSpineIndex,
            spineMap: spineMap,
            workParsers: workParsers,
            workImageBaseURLs: workImageBaseURLs
        ) else { return }

        if case .loadSpine(let index, _) = coordinator.dispatchInternalLink(
            targetIndex: target.targetIndex,
            fragment: target.fragment
        ) {
            loadSpineItem(index: index, restorePosition: .start)
        }
    }

    static func jsStringLiteral(_ value: String) -> String {
        ReaderWebViewBridge.jsStringLiteral(value)
    }
}
