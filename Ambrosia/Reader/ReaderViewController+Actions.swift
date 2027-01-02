// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation

extension ReaderViewController {
    // MARK: - Keyboard events

    override func keyDown(with event: NSEvent) {
        // Note: Cmd+D (Add Annotation), Cmd+B (Show Annotations), Cmd+F
        // (Toggle Find Bar), Cmd+G (Find Next), and Cmd+Shift+G (Find
        // Previous) are NOT handled here. They're routed once, from the
        // "Reader" CommandMenu in AmbrosiaApp.swift (with live-updating
        // shortcuts driven by preferences.keyBindings), through
        // the responder chain to the @objc methods below. Keeping a second,
        // independent case here for the same keys previously meant hardcoded
        // copies of the same binding that could silently diverge if only one
        // was ever changed (see design-philosophy audit, Finding 2; Find/
        // Find-Next/Find-Previous were migrated into this same scheme in
        // Pass A rather than left as a separate, undocumented exception).
        if event.keyCode == 53 {
            if let bar = searchBarVC, !bar.view.isHidden { hideSearchBar(); return }
        }
        super.keyDown(with: event)
    }

    // MARK: - Responder-chain actions

    @objc func toggleReadingMode(_ sender: Any?) {
        setReadingMode(currentMode == .scroll ? .paginated : .scroll)
    }

    @objc func addAnnotation(_ sender: Any?) { savePointAnnotationAtCurrentPosition() }
    @objc func showAnnotationSidebar(_ sender: Any?) { toggleAnnotationSidebar() }
    @objc func showTOCSidebar(_ sender: Any?) { toggleTOCPopup(sender: sender) }
    @objc func toggleFindBarAction(_ sender: Any?) { toggleSearchBar() }
    @objc func findNextAction(_ sender: Any?) {
        if let bar = searchBarVC, !bar.view.isHidden {
            searchBarDidRequestNext(bar)
        } else {
            findNext()
        }
    }
    @objc func findPreviousAction(_ sender: Any?) {
        if let bar = searchBarVC, !bar.view.isHidden {
            searchBarDidRequestPrevious(bar)
        } else {
            findPrevious()
        }
    }
    @objc func performFindAction(_ sender: Any?) { toggleSearchBar() }
    @objc func goToNextPageAction(_ sender: Any?) { goToNextPage() }
    @objc func goToPreviousPageAction(_ sender: Any?) { goToPreviousPage() }
    @objc func nextChapterAction(_ sender: Any?) { goToNextChapter() }
    @objc func previousChapterAction(_ sender: Any?) { goToPreviousChapter() }
    @objc func goToBeginningOfWorkAction(_ sender: Any?) {
        if currentMode == .paginated {
            loadSpineItem(index: 0, restorePosition: .start)
        } else {
            webBridge.evaluate("window.scrollTo({top: 0, behavior: 'smooth'});")
        }
    }
    @objc func goToEndOfWorkAction(_ sender: Any?) {
        if currentMode == .paginated {
            if !spineMap.isEmpty {
                loadSpineItem(index: spineMap.count - 1, restorePosition: .start)
            }
        } else {
            webBridge.evaluate("window.scrollTo({top: document.body.scrollHeight, behavior: 'smooth'});")
        }
    }
    /// Toggles Like on whichever work is currently on screen — `activeCalibreID`,
    /// not the reading target's primary book, so paging into a later work of a
    /// multi-work series toggles *that* work, matching what the reader is
    /// actually displaying.
    @objc func toggleLikeCurrentWork(_ sender: Any?) {
        guard let session = hostContext.session else { return }
        CollectionAssignment.toggleLiked(calibreIDs: [activeCalibreID], session: session)
        (view.window?.windowController as? ReaderWindowController)?.updateToolbarState()
        hostContext.updateReaderMenuState()
    }

    /// Toggles Read Later on whichever work is currently on screen.
    @objc func toggleReadLaterCurrentWork(_ sender: Any?) {
        guard let session = hostContext.session else { return }
        CollectionAssignment.toggleReadLater(calibreIDs: [activeCalibreID], session: session)
        (view.window?.windowController as? ReaderWindowController)?.updateToolbarState()
        hostContext.updateReaderMenuState()
    }

    @objc func toggleLikeCurrentSeries(_ sender: Any?) {
        guard case .series(let series) = target,
              let session = hostContext.session else { return }
        CollectionAssignment.toggleLiked(series: series, session: session)
        (view.window?.windowController as? ReaderWindowController)?.updateToolbarState()
        hostContext.updateReaderMenuState()
    }

    @objc func toggleReadLaterCurrentSeries(_ sender: Any?) {
        guard case .series(let series) = target,
              let session = hostContext.session else { return }
        CollectionAssignment.toggleReadLater(series: series, session: session)
        (view.window?.windowController as? ReaderWindowController)?.updateToolbarState()
        hostContext.updateReaderMenuState()
    }

    // MARK: - Helpers

    static func cgFloat(from value: Any?) -> CGFloat {
        if let numericValue = value as? CGFloat { return numericValue }
        if let numericValue = value as? Double { return CGFloat(numericValue) }
        if let numericValue = value as? Int { return CGFloat(numericValue) }
        if let numericValue = value as? NSNumber { return CGFloat(truncating: numericValue) }
        return 0
    }

    static func double(from value: Any?) -> Double? {
        if let numericValue = value as? Double { return numericValue }
        if let numericValue = value as? Int { return Double(numericValue) }
        if let numericValue = value as? NSNumber { return numericValue.doubleValue }
        return nil
    }
}
