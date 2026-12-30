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

            let js = """
            if (window.ambrosiaNavigateToOffset) { window.ambrosiaNavigateToOffset(\(offset)); }
            if (window.ambrosiaGlowPassage) { window.ambrosiaGlowPassage(\(offset), \(length), \(anchorLiteral)); }
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
            savePaginatedProgress()
        } else {
            scrollToCharOffset(offset, spineIndex: targetSpine)
            let js = """
            if (window.ambrosiaGlowPassage) { window.ambrosiaGlowPassage(\(offset), \(length), \(anchorLiteral), \(targetSpine)); }
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - Jump to FTS snippet

    func jumpToSnippet(_ snippet: FTSOccurrenceSnippet, query: String? = nil) {
        guard isReaderContentReady else {
            pendingFTSJump = (snippet, query)
            return
        }

        let cleanSnippet = snippet.text.replacingOccurrences(of: "\u{1D}", with: "")
        let components = snippet.text.components(separatedBy: "\u{1D}")
        let matchedTerm = components.count >= 3 ? components[1] : ""
        let term = !matchedTerm.isEmpty ? matchedTerm : (query ?? cleanSnippet)

        if ReaderPreferences.shared.autoOpenFindBarForFullTextSearch && !term.isEmpty {
            showLocalFind()
            setLocalFindText(term)
        }

        let rawPct = snippet.approximatePercent
        let normalizedPct = rawPct > 1.0 ? rawPct / 100.0 : rawPct
        let fraction = min(max(normalizedPct, 0.0), 1.0)
        if currentMode == .paginated {
            let totalSpines = max(1, spineMap.count)
            let targetSpine = min(totalSpines - 1, max(0, Int((Double(totalSpines) * fraction).rounded(.down))))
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
            webView.evaluateJavaScript(js) { [weak self] _, _ in
                guard let self, !term.isEmpty else { return }
                self.performFindAndJump(term)
            }
        }
    }

    // MARK: - Jump to annotation

    func jumpToOffset(_ offset: Int) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.currentMode == .paginated {
                let js = "if (window.ambrosiaNavigateToOffset) { window.ambrosiaNavigateToOffset(\(offset)); }"
                self.webView.evaluateJavaScript(js, completionHandler: nil)
                self.savePaginatedProgress()
                return
            }
            self.scrollToCharOffset(offset)
        }
    }

    func jumpToAnnotation(_ annotation: Annotation) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let offset = annotation.startChar
            // annotation.spineIndex is work-local; resolve which work owns
            // it (via annotationCalibreID) to find the corresponding global
            // spine index for paginated navigation. Falls back to treating
            // it as already-global if ownership isn't known (shouldn't
            // normally happen once restoreAnnotations has run).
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

                let js = """
                if (window.ambrosiaNavigateToOffset) { window.ambrosiaNavigateToOffset(\(offset)); }
                if (window.ambrosiaHighlight) { window.ambrosiaHighlight(\(offset)); }
                """
                self.webView.evaluateJavaScript(js, completionHandler: nil)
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

    /// - Parameter workCalibreID: scopes the treewalker to that work's
    ///   `.ambrosia-work` container (present only in a series merge), since
    ///   `offset` is local to the owning work, not the whole merged
    ///   document. Falls back to document.body when nil or not found
    ///   (single-book read), reproducing the offset exactly as before this
    ///   fix. See ambrosia_series_fix_plan.md Task 2c.
    func scrollToCharOffset(_ offset: Int, workCalibreID: Int? = nil, spineIndex: Int? = nil) {
        let workRootJS: String
        if let spineIndex {
            workRootJS = "document.querySelector('section[data-spine-index=\"\(spineIndex)\"]') || document.body"
        } else if let workCalibreID {
            workRootJS = "document.querySelector('[data-work-calibre-id=\"\(workCalibreID)\"]') || document.body"
        } else {
            workRootJS = "document.body"
        }
        let js = """
        (function() {
            var target = \(offset);
            var workRoot = \(workRootJS);
            var nodes;
            if (window.ambrosiaAnnotationEngine && window.ambrosiaAnnotationEngine.buildTextIndex) {
                nodes = window.ambrosiaAnnotationEngine.buildTextIndex(workRoot).nodes;
            } else {
                nodes = [];
                var walker = document.createTreeWalker(workRoot, NodeFilter.SHOW_TEXT, null);
                var wNode;
                while ((wNode = walker.nextNode()) !== null) nodes.push(wNode);
            }
            var remaining = target;
            for (var i = 0; i < nodes.length; i++) {
                var node = nodes[i];
                if (remaining <= node.length) {
                    var range = document.createRange();
                    range.setStart(node, remaining);
                    range.collapse(true);
                    var marker = document.createElement('span');
                    marker.style.cssText = 'display:inline;font-size:0;line-height:0;';
                    range.insertNode(marker);
                    var rect = marker.getBoundingClientRect();
                    var y = rect.top + window.scrollY - 80;
                    marker.parentNode.removeChild(marker);
                    window.scrollTo({ top: Math.max(0, y), behavior: 'smooth' });
                    return;
                }
                remaining -= node.length;
            }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
        let spineLiteral = spineIndex.map(String.init) ?? "null"
        webView.evaluateJavaScript(
            "if (window.ambrosiaHighlight) window.ambrosiaHighlight(\(offset), \(spineLiteral));",
            completionHandler: nil
        )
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

    /// WKWebView.find(_:configuration:) highlights the match but does not
    /// scroll to it in paged mode — the highlight can land in a column that's
    /// currently off-screen. After a successful find, query the selection's X
    /// position and snap to its column.
    func snapFoundSelectionToColumn() {
        guard currentMode == .paginated else { return }
        webView.evaluateJavaScript("""
        (function() {
            var sel = window.getSelection();
            if (!sel || sel.rangeCount === 0) return -1;
            var rect = sel.getRangeAt(0).getBoundingClientRect();
            var docX = rect.left + window.scrollX;
            return window._colAndGap > 0 ? Math.max(0, Math.floor(docX / window._colAndGap)) : -1;
        })()
        """) { [weak self] result, _ in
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
                let nsText = cachedText as NSString
                var count = 0
                var searchRange = NSRange(location: 0, length: nsText.length)
                while searchRange.length > 0 {
                    let match = nsText.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange)
                    guard match.location != NSNotFound, match.length > 0 else { break }
                    count += 1
                    let next = NSMaxRange(match)
                    searchRange = NSRange(location: next, length: nsText.length - next)
                }
                completion(count)
                return
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: [query]),
              let json = String(data: data, encoding: .utf8) else {
            completion(0)
            return
        }
        let js = """
        (() => {
            const query = \(json)[0].toLocaleLowerCase();
            if (!query) return 0;
            const text = (document.body ? document.body.textContent : document.documentElement.textContent || '').toLocaleLowerCase();
            let count = 0;
            let index = 0;
            while ((index = text.indexOf(query, index)) !== -1) {
                count += 1;
                index += Math.max(query.length, 1);
            }
            return count;
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] value, _ in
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
        searchDebounceTask?.cancel()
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

        searchDebounceTask = Task { @MainActor [weak self, weak bar] in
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
        let prefs = ReaderPreferences.shared
        let removeIndents = prefs.removeParagraphIndents
        let collapseSpacers = prefs.collapseSpacerParagraphs
        let ao3Order = prefs.ao3WorkLayoutOrder
        let hideAfterword = !prefs.showStandardAO3Afterword
        let showChapterCommentLinks = prefs.showChapterCommentLinks

        workSearchTask?.cancel()
        workSearchTask = Task.detached(priority: .userInitiated) { [weak self, weak bar] in
            let (results, updatedTexts) = Self.collectWorkSearchResults(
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

    nonisolated private static func collectWorkSearchResults(
        for query: String,
        limit: Int,
        parsers: [EPUBParser],
        spineMap: SeriesSpineMap,
        cachedPlainText: [String: String],
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true
    ) -> ([BookSearchResult], [String: String]) {
        var results: [BookSearchResult] = []
        var newlyCached: [String: String] = [:]
        for (workIndex, parser) in parsers.enumerated() {
            if Task.isCancelled { return ([], newlyCached) }
            let workID = spineMap.workIDs.indices.contains(workIndex) ? spineMap.workIDs[workIndex] : workIndex
            let openedArchive = try? parser.openArchive()
            for item in parser.spine {
                if Task.isCancelled { return ([], newlyCached) }
                guard let globalIdx = spineMap.globalIndex(workIndex: workIndex, localIndex: item.index) else { continue }
                let cacheKey = "\(workID):\(item.index)"
                let text: String
                if let cached = cachedPlainText[cacheKey] {
                    text = cached
                } else {
                    let opts = EPUBParser.DOMTransformOptions(
                        isFirstSpineItem: item.index == 0,
                        removeParagraphIndents: removeParagraphIndents,
                        collapseSpacerParagraphs: collapseSpacerParagraphs,
                        ao3Order: ao3Order,
                        hideStandardAO3Afterword: hideStandardAO3Afterword,
                        showChapterCommentLinks: showChapterCommentLinks,
                        ao3Record: parser.ao3Record,
                        seriesNavigation: parser.seriesNavigation
                    )
                    if let extracted = try? parser.plainText(for: item, options: opts, archive: openedArchive) {
                        text = extracted
                        newlyCached[cacheKey] = extracted
                    } else {
                        continue
                    }
                }
                let nsText = text as NSString
                var searchRange = NSRange(location: 0, length: nsText.length)
                while searchRange.length > 0 && results.count < limit {
                    let match = nsText.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange)
                    guard match.location != NSNotFound, match.length > 0 else { break }
                    let nextLocation = NSMaxRange(match)
                    searchRange = NSRange(location: nextLocation, length: nsText.length - nextLocation)

                    let built = ReaderSearchExcerpt.make(text: text, matchRange: match)
                    results.append(BookSearchResult(
                        spineIndex: globalIdx,
                        characterOffset: match.location,
                        excerpt: built.excerpt,
                        matchRangeInExcerpt: built.matchRangeInExcerpt
                    ))
                }
                if results.count >= limit { break }
            }
            if results.count >= limit { break }
        }
        return (results, newlyCached)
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

enum ReaderSearchExcerpt {
    static func make(text: String, matchRange: NSRange) -> (excerpt: String, matchRangeInExcerpt: NSRange) {
        let nsText = text as NSString
        guard matchRange.location != NSNotFound, NSMaxRange(matchRange) <= nsText.length else {
            return ("", NSRange(location: NSNotFound, length: 0))
        }

        var before = max(0, matchRange.location - 26)
        if before > 0 {
            let searchLimit = min(matchRange.location, before + 10)
            var snapped = before
            while snapped < searchLimit {
                let scalar = nsText.character(at: snapped)
                if let uni = UnicodeScalar(scalar), CharacterSet.whitespacesAndNewlines.contains(uni) {
                    snapped += 1
                    break
                }
                snapped += 1
            }
            if snapped < matchRange.location {
                before = snapped
            }
        }

        var after = min(nsText.length, NSMaxRange(matchRange) + 60)
        if after < nsText.length {
            let searchLimit = max(NSMaxRange(matchRange), after - 10)
            var snapped = after
            while snapped > searchLimit {
                let scalar = nsText.character(at: snapped - 1)
                if let uni = UnicodeScalar(scalar), CharacterSet.whitespacesAndNewlines.contains(uni) {
                    snapped -= 1
                    break
                }
                snapped -= 1
            }
            if snapped > NSMaxRange(matchRange) {
                after = snapped
            }
        }

        let prefixRaw = nsText.substring(with: NSRange(location: before, length: matchRange.location - before))
        let matchRaw = nsText.substring(with: matchRange)
        let suffixRaw = nsText.substring(with: NSRange(location: NSMaxRange(matchRange), length: after - NSMaxRange(matchRange)))

        func collapseSpaces(_ text: String) -> String {
            text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        }

        var normalizedPrefix = collapseSpaces(prefixRaw)
        normalizedPrefix = normalizedPrefix.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression)
        if before > 0 {
            normalizedPrefix = "…" + normalizedPrefix
        }

        let normalizedMatch = collapseSpaces(matchRaw)
        var normalizedSuffix = collapseSpaces(suffixRaw)
        normalizedSuffix = normalizedSuffix.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        if after < nsText.length {
            normalizedSuffix += "…"
        }

        let finalExcerpt = normalizedPrefix + normalizedMatch + normalizedSuffix
        let matchLoc = (normalizedPrefix as NSString).length
        let matchLen = (normalizedMatch as NSString).length
        return (finalExcerpt, NSRange(location: matchLoc, length: matchLen))
    }
}
