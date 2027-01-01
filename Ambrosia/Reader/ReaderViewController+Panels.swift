import AppKit
import WebKit
import SwiftUI
import Combine

extension ReaderViewController {
    // MARK: - Annotation sidebar

    func toggleAnnotationSidebar() {
        if let panel = sidebarPanel, panel.isVisible {
            ReaderPanelCoordinator.detachPanel(panel)
            tearDownAnnotationSidebarState()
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
        ReaderPanelCoordinator.clampedPanelFrame(
            preferredX: preferredX,
            preferredY: preferredY,
            width: width,
            contentHeight: contentHeight,
            styleMask: styleMask,
            visibleFrame: currentScreenVisibleFrame()
        )
    }

    func openAnnotationSidebar() {
        guard let screenRect = readerScreenRect(),
              let readerWindow = view.window else { return }

        removeReaderWindowObservers()
        sidebarAppearanceSync?.stop()

        let handles = ReaderPanelCoordinator.openFloatingPanel(
            title: "Annotations",
            rootView: makeAnnotationSidebarView(),
            edge: .trailing,
            screenRect: screenRect,
            parentWindow: readerWindow,
            visibleFrame: currentScreenVisibleFrame(),
            onSync: { [weak self] panel in self?.syncSidebarPanel(panel) },
            onWillClose: { [weak self] in self?.tearDownAnnotationSidebarState() }
        )
        sidebarPanel = handles.panel
        sidebarHostingView = handles.hostingView
        sidebarAppearanceSync = handles.appearanceSync
        sidebarPanelObservers = handles.observers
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

    private func currentScreenVisibleFrame() -> NSRect? {
        (view.window?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
    }

    /// Repositions and resizes the annotation panel to stay flush with the right
    /// edge of the reader view in screen space. Called from both the window
    /// move/resize observers and from `viewDidLayout` (which fires on split-view
    /// divider drags that don't produce a window resize notification).
    func syncSidebarPanel(_ panel: NSPanel? = nil) {
        ReaderPanelCoordinator.syncFloatingPanel(
            panel ?? sidebarPanel,
            edge: .trailing,
            screenRect: readerScreenRect(),
            visibleFrame: currentScreenVisibleFrame()
        )
    }

    func removeReaderWindowObservers() {
        ReaderPanelCoordinator.removeObservers(sidebarPanelObservers)
        sidebarPanelObservers = []
    }

    private func tearDownAnnotationSidebarState() {
        removeReaderWindowObservers()
        sidebarAppearanceSync?.stop()
        sidebarAppearanceSync = nil
        sidebarPanel = nil
        sidebarHostingView = nil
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
        onAnnotationsChanged?(annotations)
        flushPosition()
        refreshSidebarIfVisible()
        HighlightBridge.removeHighlight(id: id, from: webBridge)

        annotationPersistence.removeAnnotation(id: id, calibreID: calibreID) { [weak self] in
            guard let self else { return }
            self.annotations = previousAnnotations
            self.annotationCalibreID = previousCalibreIDs
            self.onAnnotationsChanged?(previousAnnotations)
            self.refreshSidebarIfVisible()
            if !deleted.isPointAnnotation {
                HighlightBridge.clearHighlights(from: self.webBridge) { [weak self] in
                    guard let self else { return }
                    self.restoreVisibleHighlights(from: previousAnnotations)
                }
            } else {
                self.webBridge.evaluate("if (window.ambrosiaHighlight) { window.ambrosiaHighlight(\(deleted.startChar)); }")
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
            ReaderPanelCoordinator.detachPanel(panel)
            tearDownTOCSidebarState()
        }
    }

    // MARK: - Table of contents floating panel

    func toggleTOCSidebar() {
        if let panel = tocPanel, panel.isVisible {
            ReaderPanelCoordinator.detachPanel(panel)
            tearDownTOCSidebarState()
        } else {
            openTOCSidebar()
        }
    }

    func openTOCSidebar() {
        guard let screenRect = readerScreenRect(), let readerWindow = view.window else { return }

        removeTOCWindowObservers()
        tocAppearanceSync?.stop()

        let handles = ReaderPanelCoordinator.openFloatingPanel(
            title: "Contents",
            rootView: makeTOCSidebarView(),
            edge: .leading,
            screenRect: screenRect,
            parentWindow: readerWindow,
            visibleFrame: currentScreenVisibleFrame(),
            onSync: { [weak self] panel in self?.syncTOCPanel(panel) },
            onWillClose: { [weak self] in self?.tearDownTOCSidebarState() }
        )
        tocPanel = handles.panel
        tocHostingView = handles.hostingView
        tocAppearanceSync = handles.appearanceSync
        tocPanelObservers = handles.observers
    }

    func syncTOCPanel(_ panel: NSPanel? = nil) {
        ReaderPanelCoordinator.syncFloatingPanel(
            panel ?? tocPanel,
            edge: .leading,
            screenRect: readerScreenRect(),
            visibleFrame: currentScreenVisibleFrame()
        )
    }

    func removeTOCWindowObservers() {
        ReaderPanelCoordinator.removeObservers(tocPanelObservers)
        tocPanelObservers = []
    }

    private func tearDownTOCSidebarState() {
        removeTOCWindowObservers()
        tocAppearanceSync?.stop()
        tocAppearanceSync = nil
        tocPanel = nil
        tocHostingView = nil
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
    /// series-wide list of `TOCPanelEntry` (spine-global), via `spineMap`.
    var globalTOC: [TOCPanelEntry] {
        if let cached = cachedGlobalTOC { return cached }
        let result = ReaderPanelCoordinator.buildGlobalTOC(
            target: target,
            workParsers: workParsers,
            spineMap: spineMap
        )
        cachedGlobalTOC = result
        return result
    }

    /// Exposed for the email-mode split-view sidebar (EmailLibraryViewController),
    /// which builds its own TOCSidebarView outside of the floating-panel path above.
    var globalTOCEntries: [TOCPanelEntry] { globalTOC }
    var currentSpineIndexValue: Int { currentSpineIndex }

    /// `entry.spineIndex` is already global (see `globalTOC`), so this needs
    /// no further resolution.
    func jumpToTOCEntry(_ entry: TOCPanelEntry) {
        Task { @MainActor [weak self] in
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

            self.currentSpineIndex = entry.spineIndex
            let js = ReaderPanelCoordinator.scrollModeTOCJumpScript(
                spineIndex: entry.spineIndex,
                fragmentLiteral: entry.fragment.map(Self.jsStringLiteral)
            )
            self.webBridge.evaluate(js)
        }
    }
}
