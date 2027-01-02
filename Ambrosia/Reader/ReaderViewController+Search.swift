import AppKit
import WebKit
import SwiftUI
import Combine

extension ReaderViewController {
    // MARK: - Jump to Semantic Passage

    func jumpToPassage(_ passage: SemanticPassageMatch) {
        guard isReaderContentReady else {
            pendingPassageJump = passage
            return
        }

        let targetSpine = passage.spineIndex
        let offset = passage.startOffset
        let length = passage.charLength
        let anchorLiteral = Self.jsStringLiteral(passage.anchorPhrase)

        if currentMode == .paginated {
            if targetSpine != currentSpineIndex {
                pendingPassageJump = passage
                loadSpineItem(index: targetSpine, restorePosition: .start)
                return
            }

            webBridge.evaluate(ReaderSearchCoordinator.paginatedPassageJumpScript(
                offset: offset,
                length: length,
                anchorLiteral: anchorLiteral
            ))
            savePaginatedProgress()
        } else {
            scrollToCharOffset(offset, spineIndex: targetSpine)
            webBridge.evaluate(ReaderSearchCoordinator.scrollPassageGlowScript(
                offset: offset,
                length: length,
                anchorLiteral: anchorLiteral,
                spineIndex: targetSpine
            ))
        }
    }

    // MARK: - Jump to FTS snippet

    func jumpToSnippet(_ snippet: FTSOccurrenceSnippet, query: String? = nil) {
        guard isReaderContentReady else {
            pendingFTSJump = (snippet, query)
            return
        }

        let term = ReaderSearchCoordinator.extractSnippetTerm(
            snippetText: snippet.text,
            fallbackQuery: query
        )

        if preferences.autoOpenFindBarForFullTextSearch && !term.isEmpty {
            showLocalFind()
            setLocalFindText(term)
        }

        let fraction = ReaderSearchCoordinator.normalizedSnippetFraction(
            approximatePercent: snippet.approximatePercent
        )
        if currentMode == .paginated {
            let targetSpine = ReaderSearchCoordinator.targetSpineIndex(
                forFraction: fraction,
                totalSpines: spineMap.count
            )
            if targetSpine != currentSpineIndex {
                if !term.isEmpty {
                    pendingSearchTerm = term
                }
                loadSpineItem(index: targetSpine, restorePosition: .start)
            } else if !term.isEmpty {
                performFindAndJump(term)
                snapFoundSelectionToColumn()
            }
        } else {
            let js = "window.scrollTo(0, document.body.scrollHeight * \(fraction));"
            webBridge.evaluate(js) { [weak self] _, _ in
                guard let self, !term.isEmpty else { return }
                self.performFindAndJump(term)
            }
        }
    }

    // MARK: - Jump to annotation

    func jumpToOffset(_ offset: Int) {
        taskSlots.replace(slot: "nav") { [weak self] in
            guard let self else { return }
            if self.currentMode == .paginated {
                let js = "if (window.ambrosiaNavigateToOffset) { window.ambrosiaNavigateToOffset(\(offset)); }"
                self.webBridge.evaluate(js)
                self.savePaginatedProgress()
                return
            }
            self.scrollToCharOffset(offset)
        }
    }

    func jumpToAnnotation(_ annotation: Annotation) {
        taskSlots.replace(slot: "nav") { [weak self] in
            guard let self else { return }
            let offset = annotation.startChar
            let calibreID = self.annotationCalibreID[annotation.id]
            let workIndex = calibreID.flatMap { self.spineMap.workIDs.firstIndex(of: $0) }
            let globalIndex = workIndex.flatMap { self.spineMap.globalIndex(workIndex: $0, localIndex: annotation.spineIndex) }
                ?? annotation.spineIndex

            if self.currentMode == .paginated {
                if globalIndex != self.currentSpineIndex {
                    self.pendingAnnotationJump = annotation
                    self.loadSpineItem(index: globalIndex, restorePosition: .start)
                    return
                }

                self.webBridge.evaluate(ReaderSearchCoordinator.paginatedAnnotationJumpScript(offset: offset))
                self.savePaginatedProgress()
                return
            }

            if offset > 0 || annotation.selectedText.isEmpty {
                self.scrollToCharOffset(offset, workCalibreID: calibreID, spineIndex: globalIndex)
            } else {
                self.performFindAndJump(annotation.selectedText)
            }
        }
    }

    func scrollToCharOffset(_ offset: Int, workCalibreID: Int? = nil, spineIndex: Int? = nil) {
        webBridge.evaluate(ReaderSearchCoordinator.scrollToCharOffsetScript(
            offset: offset,
            workCalibreID: workCalibreID,
            spineIndex: spineIndex
        ))
        webBridge.evaluate(ReaderSearchCoordinator.highlightCharOffsetScript(
            offset: offset,
            spineIndex: spineIndex
        ))
    }

    // MARK: - Search in Work (Honeycrisp Search Bar)

    func toggleSearchBar() {
        if let bar = searchBarVC, !bar.view.isHidden {
            hideSearchBar()
        } else {
            showSearchBar()
        }
    }

    func showSearchBar(with text: String? = nil) {
        guard let bar = searchBarVC else { return }
        bar.view.isHidden = false
        bar.beginSearch(with: text ?? (findSearchText.isEmpty ? nil : findSearchText))
        publishLocalFindState()
    }

    func hideSearchBar() {
        guard let bar = searchBarVC else { return }
        if let window = view.window,
           let responder = window.firstResponder as? NSView,
           responder.isDescendant(of: bar.view) {
            window.makeFirstResponder(webView)
        }
        bar.view.isHidden = true
        bar.clear()
        pendingSearchTerm = nil
        pendingSearchOffset = nil
        if #available(macOS 13.0, *) {
            webView.find("", configuration: WKFindConfiguration()) { _ in }
        }
        publishLocalFindState()
    }

    // MARK: - Find bar (Compatibility)

    func showLocalFind() {
        showSearchBar()
    }

    func setLocalFindText(_ text: String) {
        guard findSearchText != text else { return }
        findSearchText = text
        if let bar = searchBarVC, !bar.view.isHidden {
            bar.beginSearch(with: text)
        } else {
            performFind(findSearchText)
        }
        publishLocalFindState()
    }

    func currentLocalFindState() -> LocalReaderFindState {
        let isVis = searchBarVC?.view.isHidden == false
        return LocalReaderFindState(
            query: searchBarVC?.searchFieldValue ?? findSearchText,
            matchCurrent: findMatchCurrent,
            matchTotal: findMatchTotal,
            isVisible: isVis
        )
    }

    func snapFoundSelectionToColumn() {
        guard currentMode == .paginated else { return }
        webBridge.evaluate(ReaderSearchCoordinator.snapFoundSelectionToColumnScript) { [weak self] result, _ in
            if let col = result as? Int, col >= 0 {
                self?.paginationEngine?.scrollToColumn(col)
            }
        }
    }

    func performFind(_ query: String) {
        guard #available(macOS 13.0, *) else { return }
        guard !query.isEmpty else {
            findMatchCurrent = 0; findMatchTotal = 0
            webView.find("", configuration: WKFindConfiguration()) { _ in }
            publishLocalFindState(); return
        }
        let config = WKFindConfiguration()
        config.caseSensitive = false; config.wraps = true; config.backwards = false
        updateLiteralMatchCount(for: query) { [weak self] total in
            guard let self else { return }
            self.findMatchTotal = total
            self.findMatchCurrent = total > 0 ? 1 : 0
            self.publishLocalFindState()
        }
        webView.find(query, configuration: config) { [weak self] result in
            guard let self else { return }
            if !result.matchFound {
                self.findMatchCurrent = 0
            } else {
                if self.findMatchTotal == 0 {
                    self.findMatchTotal = 1
                    self.findMatchCurrent = 1
                }
                self.snapFoundSelectionToColumn()
            }
            self.publishLocalFindState()
        }
    }

    func findNext() {
        guard #available(macOS 13.0, *), !findSearchText.isEmpty else { return }
        let config = WKFindConfiguration()
        config.caseSensitive = false; config.wraps = true; config.backwards = false
        webView.find(findSearchText, configuration: config) { [weak self] result in
            guard let self else { return }
            if result.matchFound {
                self.findMatchCurrent = (self.findMatchCurrent % max(1, self.findMatchTotal)) + 1
                self.snapFoundSelectionToColumn()
            }
            self.publishLocalFindState()
        }
    }

    func findPrevious() {
        guard #available(macOS 13.0, *), !findSearchText.isEmpty else { return }
        let config = WKFindConfiguration()
        config.caseSensitive = false; config.wraps = true; config.backwards = true
        webView.find(findSearchText, configuration: config) { [weak self] result in
            guard let self else { return }
            if result.matchFound {
                self.findMatchCurrent = self.findMatchCurrent > 1
                    ? self.findMatchCurrent - 1 : self.findMatchTotal
                self.snapFoundSelectionToColumn()
            }
            self.publishLocalFindState()
        }
    }

    func updateLiteralMatchCount(for query: String, completion: @escaping (Int) -> Void) {
        findCountToken += 1
        let token = findCountToken
        if currentMode == .paginated,
           let ref = spineMap.ref(atGlobalIndex: currentSpineIndex),
           spineMap.workIDs.indices.contains(ref.workIndex) {
            let cacheKey = "\(spineMap.workIDs[ref.workIndex]):\(ref.localIndex)"
            if let cachedText = spinePlainTextCache[cacheKey] {
                completion(ReaderSearchCoordinator.countLiteralMatches(of: query, in: cachedText))
                return
            }
        }
        guard let js = ReaderSearchCoordinator.literalMatchCountScript(query: query) else {
            completion(0)
            return
        }
        webBridge.evaluate(js) { [weak self] value, _ in
            guard let self, self.findCountToken == token else { return }
            if let number = value as? NSNumber {
                completion(number.intValue)
            } else if let int = value as? Int {
                completion(int)
            } else {
                completion(0)
            }
        }
    }

    func performFindAndJump(_ text: String, completion: (() -> Void)? = nil) {
        guard #available(macOS 13.0, *), !text.isEmpty else {
            completion?()
            return
        }
        let config = WKFindConfiguration()
        config.caseSensitive = false; config.wraps = true; config.backwards = false
        webView.find(text, configuration: config) { _ in
            completion?()
        }
    }

    func publishLocalFindState() {
        onLocalFindStateChanged?(currentLocalFindState())
        refreshSidebarIfVisible()
    }
}

extension ReaderViewController: SearchBarDelegate {

    func searchBar(_ bar: SearchBarViewController, didSearch term: String) {
        taskSlots.cancel(slot: "searchDebounce")
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingSearchTerm = query
        guard !query.isEmpty else {
            bar.showResults([], chapterTitles: [:])
            if #available(macOS 13.0, *) {
                webView.find("", configuration: WKFindConfiguration()) { _ in }
            }
            findSearchText = ""
            findMatchTotal = 0
            findMatchCurrent = 0
            publishLocalFindState()
            return
        }

        taskSlots.replace(slot: "searchDebounce") { [weak self, weak bar] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, let bar else { return }
            self.performAsyncWorkSearch(for: query, bar: bar)
        }
    }

    private func performAsyncWorkSearch(for query: String, bar: SearchBarViewController) {
        let titleMap = Dictionary(globalTOC.map { ($0.spineIndex, $0.title) }, uniquingKeysWith: { first, _ in first })
        let parsersSnapshot = workParsers
        let spineMapSnapshot = spineMap
        let cachedTexts = spinePlainTextCache
        let prefs = preferences
        let removeIndents = prefs.removeParagraphIndents
        let collapseSpacers = prefs.collapseSpacerParagraphs
        let ao3Order = prefs.ao3WorkLayoutOrder
        let hideAfterword = !prefs.showStandardAO3Afterword
        let showChapterCommentLinks = prefs.showChapterCommentLinks

        taskSlots.replaceDetached(slot: "workSearch", priority: .userInitiated) { [weak self, weak bar] in
            let (results, updatedTexts) = ReaderSearchCoordinator.collectWorkSearchResults(
                for: query,
                limit: 250,
                parsers: parsersSnapshot,
                spineMap: spineMapSnapshot,
                cachedPlainText: cachedTexts,
                removeParagraphIndents: removeIndents,
                collapseSpacerParagraphs: collapseSpacers,
                ao3Order: ao3Order,
                hideStandardAO3Afterword: hideAfterword,
                showChapterCommentLinks: showChapterCommentLinks
            )
            if !updatedTexts.isEmpty {
                await MainActor.run { [weak self] in
                    guard let self, !self.isTornDown else { return }
                    self.spinePlainTextCache.merge(updatedTexts) { _, latest in latest }
                }
            }
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self, weak bar] in
                guard let self, !self.isTornDown, let bar, self.pendingSearchTerm == query else { return }
                bar.showResults(results, chapterTitles: titleMap)
                self.findSearchText = query
                self.findMatchTotal = results.count
                self.findMatchCurrent = results.isEmpty ? 0 : 1
                self.publishLocalFindState()
                if !results.isEmpty {
                    self.performFindAndJump(query)
                }
            }
        }
    }

    func searchBar(_ bar: SearchBarViewController, didSelect result: BookSearchResult) {
        let query = bar.searchFieldValue
        if result.spineIndex != currentSpineIndex {
            if currentMode == .paginated {
                pendingSearchOffset = result.characterOffset
                pendingSearchTerm = query
                loadSpineItem(index: result.spineIndex, restorePosition: .start)
            } else {
                scrollToCharOffset(result.characterOffset, spineIndex: result.spineIndex)
                performFindAndJump(query)
            }
        } else {
            if currentMode == .paginated {
                paginationEngine?.scrollToOffset(result.characterOffset)
            } else {
                scrollToCharOffset(result.characterOffset, spineIndex: result.spineIndex)
            }
            performFindAndJump(query) { [weak self] in
                self?.snapFoundSelectionToColumn()
            }
        }
    }

    func searchBarDidRequestNext(_ bar: SearchBarViewController) {
        if bar.resultCount > 0 {
            bar.stepResult(by: 1)
        } else {
            findNext()
        }
    }

    func searchBarDidRequestPrevious(_ bar: SearchBarViewController) {
        if bar.resultCount > 0 {
            bar.stepResult(by: -1)
        } else {
            findPrevious()
        }
    }

    func searchBarDidDismiss(_ bar: SearchBarViewController) {
        hideSearchBar()
    }
}
