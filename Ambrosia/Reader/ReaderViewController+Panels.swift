import AppKit
import WebKit
import SwiftUI
import Combine

extension ReaderViewController {
    // MARK: - Annotation sidebar

    func toggleAnnotationSidebar() {
        if let panel = sidebarPanel, panel.isVisible {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            removeReaderWindowObservers()
            sidebarAppearanceSync?.stop()
            sidebarAppearanceSync = nil
            sidebarPanel = nil
            sidebarHostingView = nil
            return
        }
        openAnnotationSidebar()
    }

    func clampedPanelFrame(
        preferredX: CGFloat,
        preferredY: CGFloat,
        width: CGFloat,
        contentHeight: CGFloat,
        styleMask: NSWindow.StyleMask
    ) -> NSRect {
        let initialContent = CGRect(x: preferredX, y: preferredY, width: width, height: contentHeight)
        var frame = NSPanel.frameRect(forContentRect: initialContent, styleMask: styleMask)
        guard let visibleFrame = (view.window?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return frame
        }
        frame.size.height = min(frame.height, visibleFrame.height)
        frame.origin.x = min(max(frame.origin.x, visibleFrame.minX), max(visibleFrame.minX, visibleFrame.maxX - frame.width))
        frame.origin.y = min(max(frame.origin.y, visibleFrame.minY), max(visibleFrame.minY, visibleFrame.maxY - frame.height))
        return frame
    }

    func openAnnotationSidebar() {
        guard let screenRect = readerScreenRect(),
              let readerWindow = view.window else { return }

        let sidebar = makeAnnotationSidebarView()
        let hosting = NSHostingView(rootView: sidebar)
        // Invariant 9: sizingOptions = [] lets Auto Layout (the panel's content
        // layout pass) own the hosting view's size. Without this NSHostingView
        // reports its SwiftUI intrinsic size, fights the window layout, and
        // collapses the panel — repositioning it to the left.
        hosting.sizingOptions = []
        sidebarHostingView = hosting

        let panelWidth: CGFloat = 280
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .resizable]
        let frame = clampedPanelFrame(
            preferredX: screenRect.maxX,
            preferredY: screenRect.minY,
            width: panelWidth,
            contentHeight: screenRect.height,
            styleMask: styleMask
        )
        let contentRect = NSPanel.contentRect(forFrameRect: frame, styleMask: styleMask)

        let panel = NSPanel(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        panel.title = "Annotations"
        panel.isFloatingPanel = true
        panel.contentView = hosting  // frame is managed by window layout; sizingOptions=[] keeps hosting stable
        sidebarAppearanceSync?.stop()
        sidebarAppearanceSync = AmbrosiaWindowAppearanceSync(window: panel, scope: .reader)
        readerWindow.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        sidebarPanel = panel

        // Observe window-level move/resize (handles whole-window drags and resizes).
        // Split-view-internal resizes are handled in viewDidLayout via syncSidebarPanel.
        removeReaderWindowObservers()
        let nc = NotificationCenter.default
        let move = nc.addObserver(forName: NSWindow.didMoveNotification, object: readerWindow, queue: .main) { [weak self, weak panel] _ in
            MainActor.assumeIsolated { self?.syncSidebarPanel(panel) }
        }
        let resize = nc.addObserver(forName: NSWindow.didResizeNotification, object: readerWindow, queue: .main) { [weak self, weak panel] _ in
            MainActor.assumeIsolated { self?.syncSidebarPanel(panel) }
        }
        let close = nc.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.removeReaderWindowObservers()
                self?.sidebarAppearanceSync?.stop()
                self?.sidebarAppearanceSync = nil
                self?.sidebarPanel = nil
                self?.sidebarHostingView = nil
            }
        }
        sidebarPanelObservers = [move, resize, close]
    }

    /// Returns the reader view's frame in screen coordinates.
    ///
    /// This is the correct anchor for the annotation panel in all hosting
    /// configurations. In a standalone reader window `view.window.frame` and
    /// this value are identical, but in email mode `ReaderViewController` is
    /// embedded as a child inside a split view: `view.window.frame` would return
    /// the whole library window's frame, placing the panel at the wrong x
    /// position whenever the split-view divider moves.
    func readerScreenRect() -> NSRect? {
        guard let window = view.window else { return nil }
        let viewRectInWindow = view.convert(view.bounds, to: nil)
        return window.convertToScreen(viewRectInWindow)
    }

    /// Repositions and resizes the annotation panel to stay flush with the right
    /// edge of the reader view in screen space. Called from both the window
    /// move/resize observers and from `viewDidLayout` (which fires on split-view
    /// divider drags that don't produce a window resize notification).
    func syncSidebarPanel(_ panel: NSPanel? = nil) {
        let target = panel ?? sidebarPanel
        guard let target, target.isVisible,
              let screenRect = readerScreenRect() else { return }
        let newFrame = clampedPanelFrame(
            preferredX: screenRect.maxX,
            preferredY: screenRect.minY,
            width: target.frame.width,
            contentHeight: screenRect.height,
            styleMask: target.styleMask
        )
        if target.frame != newFrame {
            target.setFrame(newFrame, display: target.frame.size != newFrame.size)
        }
    }

    func removeReaderWindowObservers() {
        sidebarPanelObservers.forEach { NotificationCenter.default.removeObserver($0) }
        sidebarPanelObservers = []
    }

    func makeAnnotationSidebarView() -> AnnotationSidebarView {
        AnnotationSidebarView(
            annotations: annotations,
            onJump: { [weak self] annotation in self?.jumpToAnnotation(annotation) },
            onDelete: { [weak self] id in
                self?.deleteAnnotation(id: id)
            }
        )
    }

    func deleteAnnotation(id: UUID) {
        guard let deleted = annotations.first(where: { $0.id == id }) else { return }
        let calibreID = annotationCalibreID[id] ?? book.id
        let previousAnnotations = annotations
        let previousCalibreIDs = annotationCalibreID

        annotations = annotations.filter { $0.id != id }
        annotationCalibreID.removeValue(forKey: id)
        if !deleted.isPointAnnotation, let repl = deleted.replacementText {
            let reverseDelta = deleted.selectedText.utf16.count - repl.utf16.count
            applyDownstreamTextReplacementShifts(
                editEnd: deleted.endChar,
                delta: reverseDelta,
                spineIndex: deleted.spineIndex,
                calibreID: calibreID,
                excludingID: id
            )
        }
        onAnnotationsChanged?(annotations)
        flushPosition()
        refreshSidebarIfVisible()
        HighlightBridge.removeHighlight(id: id, from: webView)

        annotationPersistence.removeAnnotation(id: id, calibreID: calibreID) { [weak self] in
            guard let self else { return }
            self.annotations = previousAnnotations
            self.annotationCalibreID = previousCalibreIDs
            self.onAnnotationsChanged?(previousAnnotations)
            self.refreshSidebarIfVisible()
            if !deleted.isPointAnnotation {
                HighlightBridge.clearHighlights(from: self.webView) { [weak self] in
                    guard let self else { return }
                    self.restoreVisibleHighlights(from: previousAnnotations)
                }
            } else {
                self.webView.evaluateJavaScript("if (window.ambrosiaHighlight) { window.ambrosiaHighlight(\(deleted.startChar)); }", completionHandler: nil)
            }
        }
    }

    func deleteAnnotationFromSidebar(id: UUID) {
        deleteAnnotation(id: id)
    }

    func refreshSidebarIfVisible() {
        guard let panel = sidebarPanel, panel.isVisible,
              let hosting = sidebarHostingView else { return }
        panel.appearance = ReaderPreferences.shared.resolvedReaderNSAppearance
        hosting.rootView = makeAnnotationSidebarView()
    }

    // MARK: - Table of Contents Popup & Floating Panel

    func toggleTOCPopup(sender: Any? = nil) {
        toggleTOCSidebar()
    }

    func closeTOCPopup() {
        if let panel = tocPanel, panel.isVisible {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            removeTOCWindowObservers()
            tocAppearanceSync?.stop()
            tocAppearanceSync = nil
            tocPanel = nil
            tocHostingView = nil
        }
    }

    // MARK: - Table of contents floating panel

    func toggleTOCSidebar() {
        if let panel = tocPanel, panel.isVisible {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            removeTOCWindowObservers()
            tocAppearanceSync?.stop()
            tocAppearanceSync = nil
            tocPanel = nil
            tocHostingView = nil
        } else {
            openTOCSidebar()
        }
    }

    func openTOCSidebar() {
        guard let screenRect = readerScreenRect(), let readerWindow = view.window else { return }

        let sidebar = makeTOCSidebarView()
        let hosting = NSHostingView(rootView: sidebar)
        hosting.sizingOptions = []   // Invariant 9 — matches AnnotationSidebarView's own hosting.
        tocHostingView = hosting

        let panelWidth: CGFloat = 280
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .resizable]
        let frame = clampedPanelFrame(
            preferredX: screenRect.minX - panelWidth,
            preferredY: screenRect.minY,
            width: panelWidth,
            contentHeight: screenRect.height,
            styleMask: styleMask
        )
        let contentRect = NSPanel.contentRect(forFrameRect: frame, styleMask: styleMask)

        let panel = NSPanel(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        panel.title = "Contents"
        panel.isFloatingPanel = true
        panel.contentView = hosting
        tocAppearanceSync?.stop()
        tocAppearanceSync = AmbrosiaWindowAppearanceSync(window: panel, scope: .reader)
        readerWindow.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        tocPanel = panel

        removeTOCWindowObservers()
        let nc = NotificationCenter.default
        let move = nc.addObserver(forName: NSWindow.didMoveNotification, object: readerWindow, queue: .main) { [weak self, weak panel] _ in
            MainActor.assumeIsolated { self?.syncTOCPanel(panel) }
        }
        let resize = nc.addObserver(forName: NSWindow.didResizeNotification, object: readerWindow, queue: .main) { [weak self, weak panel] _ in
            MainActor.assumeIsolated { self?.syncTOCPanel(panel) }
        }
        let close = nc.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.removeTOCWindowObservers()
                self?.tocAppearanceSync?.stop()
                self?.tocAppearanceSync = nil
                self?.tocPanel = nil
                self?.tocHostingView = nil
            }
        }
        tocPanelObservers = [move, resize, close]
    }

    func syncTOCPanel(_ panel: NSPanel? = nil) {
        let target = panel ?? tocPanel
        guard let target, target.isVisible, let screenRect = readerScreenRect() else { return }
        let newFrame = clampedPanelFrame(
            preferredX: screenRect.minX - target.frame.width,
            preferredY: screenRect.minY,
            width: target.frame.width,
            contentHeight: screenRect.height,
            styleMask: target.styleMask
        )
        if target.frame != newFrame {
            target.setFrame(newFrame, display: target.frame.size != newFrame.size)
        }
    }

    func removeTOCWindowObservers() {
        tocPanelObservers.forEach { NotificationCenter.default.removeObserver($0) }
        tocPanelObservers = []
    }

    func makeTOCSidebarView() -> TOCSidebarView {
        TOCSidebarView(
            entries: globalTOC,
            currentSpineIndex: currentSpineIndex,
            onJump: { [weak self] entry in self?.jumpToTOCEntry(entry) }
        )
    }

    func refreshTOCSidebarIfVisible() {
        guard let panel = tocPanel, panel.isVisible, let hosting = tocHostingView else { return }
        panel.appearance = ReaderPreferences.shared.resolvedReaderNSAppearance
        hosting.rootView = makeTOCSidebarView()
    }

    /// Flattens every work's own `EPUBParser.toc` (spine-local) into one
    /// series-wide list of `TOCPanelEntry` (spine-global), via `spineMap` —
    /// the same GlobalSpineRef mapping used for navigation and BookState/
    /// annotation resolution (Task 2a/2c). `workTitle` is set to that work's
    /// display title only on entries belonging to a `.series` target, so
    /// TOCSidebarView's section-header grouping activates automatically;
    /// for `.singleBook` every entry's `workTitle` is nil and the sidebar
    /// renders a flat list, identical to a standalone read.
    var globalTOC: [TOCPanelEntry] {
        if let cached = cachedGlobalTOC { return cached }
        guard !workParsers.isEmpty else { return [] }
        var seriesWorks: [CalibreBook]?
        if case .series(let series) = target { seriesWorks = series.works }

        var result: [TOCPanelEntry] = []
        for (workIndex, parser) in workParsers.enumerated() {
            let workTitle = seriesWorks.flatMap { works in
                works.indices.contains(workIndex) ? works[workIndex].displayTitle : nil
            }
            for entry in parser.toc {
                guard let globalIndex = spineMap.globalIndex(workIndex: workIndex, localIndex: entry.spineIndex) else { continue }
                result.append(TOCPanelEntry(
                    id: "\(workIndex)-\(entry.id)",
                    title: entry.title,
                    spineIndex: globalIndex,
                    depth: entry.depth,
                    workTitle: workTitle,
                    fragment: entry.fragment
                ))
            }
        }
        cachedGlobalTOC = result
        return result
    }

    /// Exposed for the email-mode split-view sidebar (EmailLibraryViewController),
    /// which builds its own TOCSidebarView outside of the floating-panel path above.
    var globalTOCEntries: [TOCPanelEntry] { globalTOC }
    var currentSpineIndexValue: Int { currentSpineIndex }

    /// `entry.spineIndex` is already global (see `globalTOC`), so this needs
    /// no further resolution — unlike `jumpToAnnotation`, which has to map a
    /// work-local `Annotation.spineIndex` back to a global index via
    /// `annotationCalibreID` first.
    func jumpToTOCEntry(_ entry: TOCPanelEntry) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.currentMode == .paginated {
                if entry.spineIndex != self.currentSpineIndex {
                    self.pendingLinkFragment = entry.fragment
                    self.loadSpineItem(index: entry.spineIndex, restorePosition: .start)
                } else if let fragment = entry.fragment {
                    self.paginationEngine?.scrollToAnchor(fragment)
                } else {
                    self.paginationEngine?.scrollToColumn(0)
                }
                return
            }

            // Scroll mode
            self.currentSpineIndex = entry.spineIndex
            if let fragment = entry.fragment {
                let fragmentLiteral = Self.jsStringLiteral(fragment)
                let js = """
                (function() {
                    var frag = \(fragmentLiteral);
                    var el = document.getElementById(frag) ||
                             document.getElementsByName(frag)[0] ||
                             document.querySelector('[data-spine-index=\"\(entry.spineIndex)\"]');
                    if (el) {
                        el.scrollIntoView({ behavior: 'smooth', block: 'start' });
                    }
                })();
                """
                self.webView.evaluateJavaScript(js, completionHandler: nil)
            } else {
                let js = """
                (function() {
                    var el = document.querySelector('[data-spine-index=\"\(entry.spineIndex)\"]');
                    if (el) {
                        el.scrollIntoView({ behavior: 'smooth', block: 'start' });
                    }
                })();
                """
                self.webView.evaluateJavaScript(js, completionHandler: nil)
            }
        }
    }
}
