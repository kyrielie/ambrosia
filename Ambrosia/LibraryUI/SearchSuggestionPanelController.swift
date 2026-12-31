import AppKit
import SwiftUI

// MARK: - SearchSuggestionPanelController

extension LibraryWindowController {

    // MARK: - NSSearchFieldDelegate

    /// Called on every keypress via the field's action (target/action set above).
    /// The field text is a draft until Return or a suggestion is selected.
    /// `toolbarState.searchText` is the committed query observed by the list,
    /// so writing each edit there starts result paging while the user types.
    @objc func searchFieldChanged(_ sender: NSSearchField) {
        let text = sender.stringValue
        if text.isEmpty {
            closeSuggestionPanel()
            // Clearing the field is an explicit request to clear the committed
            // search; nonempty draft text remains uncommitted until Return or
            // an autocomplete row is chosen.
            toolbarState?.searchText = ""
        } else {
            suggestionDebouncer.schedule { [weak self] in
                self?.refreshSuggestions(for: text)
            }
        }
    }

    /// Called when the user presses Return in the search field.
    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        let flatSuggestions = currentSuggestionSections.flatMap(\.suggestions)
        let panelOpen = suggestionPanel?.isVisible == true && !flatSuggestions.isEmpty

        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if panelOpen, let idx = selectedSuggestionIndex, flatSuggestions.indices.contains(idx) {
                commitSuggestion(flatSuggestions[idx])
                return true
            }
            commitCurrentSearchText()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if suggestionPanel?.isVisible == true {
                closeSuggestionPanel()
                return true
            }
            return false  // let NSSearchToolbarItem handle the Cancel button normally
        }
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            if panelOpen {
                let next = selectedSuggestionIndex.map { ($0 + 1) % flatSuggestions.count } ?? 0
                selectedSuggestionIndex = next
                refreshSuggestionPanelView()
                return true
            }
            focusLibraryList(selectFirstIfEmpty: true)
            return true
        }
        if commandSelector == #selector(NSResponder.moveUp(_:)), panelOpen {
            let prev = selectedSuggestionIndex.map { ($0 - 1 + flatSuggestions.count) % flatSuggestions.count } ?? (flatSuggestions.count - 1)
            selectedSuggestionIndex = prev
            refreshSuggestionPanelView()
            return true
        }
        return false
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        if sender.stringValue.trimmingCharacters(in: .whitespaces).isEmpty && !(toolbarState?.hasActiveFilter ?? false) {
            toolbarState?.clearRelevanceSortIfNeeded()
        }
        // Delay so a panel row click fires before we close.
        // mouseUp on the NSPanel row arrives ~50 ms after endSearching.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.closeSuggestionPanel()
        }
    }

    // MARK: - Commit: search text → filter rule or live search

    /// Called when the user presses Return. If the text is a recognised scoped
    /// filter prefix the whole value is committed as a FilterRule and the field
    /// is cleared. Otherwise the text stays in the field for live title/fulltext search.
    func commitCurrentSearchText() {
        guard let field = searchToolbarItem?.searchField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { closeSuggestionPanel(); return }

        let metaDB = session?.metaDB

        // Multi-token scoped search check (e.g. "author:Alice tag:Romance")
        let multiQuery = SearchQueryParser.parseMultiToken(text)
        let totalScopedCount = multiQuery.tagTerms.count + multiQuery.authorTerms.count
            + multiQuery.titleTerms.count + multiQuery.seriesTerms.count + multiQuery.statusTerms.count

        searchCommitTask?.cancel()
        if totalScopedCount > 1 && multiQuery.plainTerms.isEmpty {
            let committedText = text
            searchCommitTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let rules = await multiQuery.asFilterRules { tag in
                    if let metaDB {
                        return await metaDB.ao3MetadataStore.canonicalTerm(for: tag)
                    }
                    return tag
                }
                guard !Task.isCancelled,
                      session?.metaDB === metaDB,
                      self.searchToolbarItem?.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == committedText else {
                    return
                }
                if !rules.isEmpty {
                    self.toolbarState?.suppressNextSearchTextReload()
                    self.clearSearchField()
                    for rule in rules {
                        self.commitFilterRule(rule)
                    }
                }
                self.focusLibraryList(selectFirstIfEmpty: false)
                self.closeSuggestionPanel()
            }
            return
        }

        let query = SearchQueryParser.parse(text)

        // If the query is a single tag term, resolve the canonical form before
        // building the FilterRule. This was previously done synchronously inside
        // asSingleFilterRule via AO3TagSearchResolver (Invariant 10 violation).
        if query.tagTerms.count == 1, let metaDB {
            let committedText = text
            searchCommitTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let resolved = await metaDB.ao3MetadataStore.canonicalTerm(for: query.tagTerms[0])
                guard !Task.isCancelled,
                      session?.metaDB === metaDB,
                      self.searchToolbarItem?.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == committedText else {
                    return
                }
                if let rule = query.asSingleFilterRule(resolvedTagTerm: resolved) {
                    LibraryFilterDebug.log("commit.scopedSearch", [
                        "field": rule.field.rawValue,
                        "op": rule.op.rawValue,
                        "value": rule.value
                    ])
                    self.toolbarState?.suppressNextSearchTextReload()
                    self.clearSearchField()
                    self.commitFilterRule(rule)
                }
                self.focusLibraryList(selectFirstIfEmpty: false)
                self.closeSuggestionPanel()
            }
            return
        }

        if let rule = query.asSingleFilterRule() {
            // Scoped token: add as filter rule and clear the search field
            LibraryFilterDebug.log("commit.scopedSearch", [
                "field": rule.field.rawValue,
                "op": rule.op.rawValue,
                "value": rule.value
            ])
            toolbarState?.suppressNextSearchTextReload()
            clearSearchField()
            commitFilterRule(rule)
        } else {
            // Plain text, semantic, or fulltext: commit the draft query.
            toolbarState?.searchText = text
        }

        closeSuggestionPanel()
        focusLibraryList(selectFirstIfEmpty: false)
    }

    /// Commits a suggestion row tap: always produces a filter rule and clears the field.
    func commitSuggestion(_ suggestion: SearchSuggestion) {
        if suggestion.kind == .semantic {
            let semanticQuery = FilterRuleFactory.semanticQueryString(for: suggestion.value)
            searchToolbarItem?.searchField.stringValue = semanticQuery
            toolbarState?.searchText = semanticQuery
            focusLibraryList(selectFirstIfEmpty: false)
            closeSuggestionPanel()
            return
        }

        searchCommitTask?.cancel()
        let metaDB = session?.metaDB
        searchCommitTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let rule = await FilterRuleFactory.rule(for: suggestion, metaDB: metaDB) else { return }
            guard !Task.isCancelled, session?.metaDB === metaDB else { return }
            LibraryFilterDebug.log("commit.suggestion", [
                "kind": "\(suggestion.kind)",
                "value": suggestion.value,
                "field": rule.field.rawValue,
                "op": rule.op.rawValue
            ])
            self.toolbarState?.suppressNextSearchTextReload()
            self.clearSearchField()
            self.commitFilterRule(rule)
            self.focusLibraryList(selectFirstIfEmpty: false)
            self.closeSuggestionPanel()
        }
    }

    /// Delivers a FilterRule to the active content view via the registered handler.
    func commitFilterRule(_ rule: FilterRule) {
        toolbarState?.filterCommitHandler?(rule)
    }

    func clearSearchField() {
        searchCommitTask?.cancel()
        searchCommitTask = nil
        searchToolbarItem?.searchField.stringValue = ""
        toolbarState?.searchText = ""
    }

    // MARK: - Suggestion panel

    func refreshSuggestions(for text: String) {
        suggestionTask?.cancel()
        guard let library = session?.library else { closeSuggestionPanel(); return }
        let hasTrailingPrefixWarning = SearchQueryParser.parse(text).hasTrailingPrefixWarning
        let hasFulltext = shouldShowFTSToolbarItem
        let hasSemantic = ReaderPreferences.shared.enableSemanticSearch && (session?.hasSemanticIndex ?? false)
        suggestionGeneration += 1
        let gen = suggestionGeneration
        suggestionTask = Task { @MainActor [weak self] in
            let sections = await computeSectionedSuggestions(
                for: text,
                library: library,
                hasFulltext: hasFulltext,
                hasSemantic: hasSemantic
            )
            guard !Task.isCancelled, let self, gen == self.suggestionGeneration else { return }
            if sections.allSatisfy({ $0.suggestions.isEmpty }) && !hasTrailingPrefixWarning {
                self.closeSuggestionPanel()
            } else {
                self.showSuggestionPanel(sections: sections, hasTrailingPrefixWarning: hasTrailingPrefixWarning)
            }
        }
    }

    func refreshSuggestionPanelView() {
        guard let vc = suggestionHostingVC else { return }
        vc.rootView = SearchSuggestionsView(
            sections: currentSuggestionSections,
            showsTrailingPrefixWarning: currentSuggestionHasTrailingWarning,
            selectedIndex: selectedSuggestionIndex
        ) { [weak self] suggestion in
            self?.commitSuggestion(suggestion)
        }
    }

    func showSuggestionPanel(sections: [SuggestionSection], hasTrailingPrefixWarning: Bool = false) {
        guard let searchField = searchToolbarItem?.searchField,
              let parentWindow = window else { return }

        currentSuggestionSections = sections
        currentSuggestionHasTrailingWarning = hasTrailingPrefixWarning
        selectedSuggestionIndex = nil

        let view = SearchSuggestionsView(
            sections: sections,
            showsTrailingPrefixWarning: hasTrailingPrefixWarning,
            selectedIndex: selectedSuggestionIndex
        ) { [weak self] suggestion in
            self?.commitSuggestion(suggestion)
        }

        // Update content in-place if already visible — avoids flicker on each keystroke.
        if let panel = suggestionPanel, panel.isVisible, let vc = suggestionHostingVC {
            vc.rootView = view
            DispatchQueue.main.async { [weak self, weak panel] in
                MainActor.assumeIsolated {
                    guard let panel else { return }
                    self?.repositionPanel(panel)
                }
            }
            return
        }

        // Build hosting controller
        let vc = NSHostingController(rootView: view)
        vc.view.frame = NSRect(x: 0, y: 0, width: 320, height: 200)
        vc.view.layoutSubtreeIfNeeded()
        let fittingSize = vc.sizeThatFits(in: NSSize(width: 360, height: 600))

        // NSPanel with .nonactivatingPanel never steals key focus.
        // The search field stays first responder throughout the suggestion lifecycle.
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: fittingSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
        panel.contentViewController = vc
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu

        // No layer clipping needed — the SwiftUI content draws its own
        // rounded-rectangle background with material and border.
        vc.view.wantsLayer = true
        vc.view.layer?.backgroundColor = CGColor.clear

        suggestionHostingVC = vc
        suggestionPanel = panel

        repositionPanel(panel)

        // Attach as child so it follows the parent window and hides on miniaturise.
        parentWindow.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        installSuggestionMouseMonitor()

        // Restore first responder. orderFront can shift the key window on first show.
        // After makeFirstResponder, NSSearchField selects-all by default — move the
        // insertion point to end of string so the next keystroke appends rather than
        // replacing the whole query.
        parentWindow.makeFirstResponder(searchField)
        if let editor = searchField.currentEditor() {
            let end = (searchField.stringValue as NSString).length
            editor.selectedRange = NSRange(location: end, length: 0)
        }
    }

    /// Positions the panel immediately below the visible search toolbar item.
    func repositionPanel(_ panel: NSPanel) {
        guard let anchor = searchPanelAnchorView(),
              let anchorWindow = anchor.window else { return }
        anchor.layoutSubtreeIfNeeded()
        anchorWindow.layoutIfNeeded()
        let anchorFrameInWindow = anchor.convert(anchor.bounds, to: nil)
        let anchorFrameOnScreen = anchorWindow.convertToScreen(anchorFrameInWindow)
        let size: NSSize
        if let vc = suggestionHostingVC {
            let fitting = vc.sizeThatFits(in: NSSize(width: 360, height: 600))
            size = NSSize(width: max(fitting.width, anchorFrameOnScreen.width), height: fitting.height)
        } else {
            size = NSSize(width: max(panel.frame.width, anchorFrameOnScreen.width), height: panel.frame.height)
        }
        // Fall back to the screen under the anchor's own point rather than
        // NSScreen.main (the key screen), since anchorWindow.screen can be
        // transiently nil independent of which screen the anchor is
        // actually on.
        let screenFrame = anchorWindow.screen?.visibleFrame
            ?? Self.screen(containing: anchorFrameOnScreen.origin)?.visibleFrame
            ?? anchorFrameOnScreen
        let proposedX = anchorFrameOnScreen.minX
        let clampedX = min(max(proposedX, screenFrame.minX), max(screenFrame.minX, screenFrame.maxX - size.width))

        // Prefer the panel below the anchor (standard autocomplete UX). If
        // there isn't ~size.height of room below, flip it above the anchor
        // instead of clamping into overlap with the anchor itself. Only
        // clamp into the screen's vertical bounds as a last resort, when
        // neither placement fully fits (a screen shorter than the panel).
        let belowY = anchorFrameOnScreen.minY - size.height - 4
        let aboveY = anchorFrameOnScreen.maxY + 4
        let y: CGFloat
        if belowY >= screenFrame.minY {
            y = belowY
        } else if aboveY + size.height <= screenFrame.maxY {
            y = aboveY
        } else {
            y = min(max(belowY, screenFrame.minY), max(screenFrame.minY, screenFrame.maxY - size.height))
        }
        let origin = NSPoint(x: clampedX, y: y)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// The screen whose frame contains the given point, if any.
    static func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    }

    func searchPanelAnchorView() -> NSView? {
        if let searchField = searchToolbarItem?.searchField,
           let toolbarItemView = searchField.superview,
           toolbarItemView.window != nil {
            return toolbarItemView
        }
        if let searchField = searchToolbarItem?.searchField, searchField.window != nil {
            return searchField
        }
        return nil
    }

    func repositionSuggestionPanelIfNeeded() {
        guard let panel = suggestionPanel, panel.isVisible else { return }
        repositionPanel(panel)
    }

    func installWindowMoveResizeObservers(for window: NSWindow) {
        removeWindowMoveResizeObservers()
        let center = NotificationCenter.default
        let notifications: [Notification.Name] = [
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification
        ]
        windowMoveResizeObservers = notifications.map { name in
            center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.repositionSuggestionPanelIfNeeded() }
            }
        }
    }

    nonisolated func removeWindowMoveResizeObservers() {
        let center = NotificationCenter.default
        windowMoveResizeObservers.forEach { center.removeObserver($0) }
        windowMoveResizeObservers = []
    }

    func closeSuggestionPanel() {
        suggestionTask?.cancel()
        suggestionTask = nil
        if let panel = suggestionPanel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        suggestionPanel = nil
        suggestionHostingVC = nil
        removeSuggestionMouseMonitor()
    }

    func installSuggestionMouseMonitor() {
        guard suggestionMouseMonitor == nil else { return }
        suggestionMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.suggestionPanel != nil else { return event }
            if self.eventHitsSearchSuggestions(event) {
                return event
            }
            self.closeSuggestionPanel()
            return event
        }
    }

    nonisolated func removeSuggestionMouseMonitor() {
        if let monitor = suggestionMouseMonitor {
            NSEvent.removeMonitor(monitor)
            suggestionMouseMonitor = nil
        }
    }

    func installSearchDismissMouseMonitor() {
        guard searchDismissMouseMonitor == nil else { return }
        searchDismissMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self,
                  let window = self.window,
                  event.window === window,
                  let searchField = self.searchToolbarItem?.searchField else {
                return event
            }
            let editor = searchField.currentEditor()
            let isSearchFocused = (window.firstResponder === searchField) || (editor != nil && window.firstResponder === editor)
            guard isSearchFocused else { return event }

            if self.eventHitsSearchSuggestions(event) {
                return event
            }
            window.makeFirstResponder(nil)
            return event
        }
    }

    nonisolated func removeSearchDismissMouseMonitor() {
        if let monitor = searchDismissMouseMonitor {
            NSEvent.removeMonitor(monitor)
            searchDismissMouseMonitor = nil
        }
    }

    func eventHitsSearchSuggestions(_ event: NSEvent) -> Bool {
        if event.window === suggestionPanel {
            return true
        }
        guard let searchField = searchToolbarItem?.searchField,
              event.window === searchField.window else {
            return false
        }
        let point = searchField.convert(event.locationInWindow, from: nil)
        return searchField.bounds.contains(point)
    }

}
