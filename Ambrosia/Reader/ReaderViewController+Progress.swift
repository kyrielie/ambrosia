import AppKit
import WebKit
import SwiftUI
import Combine

extension ReaderViewController {
    // MARK: - Scroll mode: position save/restore

    /// Given a target Y coordinate (document/page coordinates, not viewport-
    /// relative), finds the `section[data-spine-index]` it falls in and
    /// returns `{spineIndex, fraction}`, where fraction is progress within
    /// that section only, clamped to [0, 1]. This is the same unit paginated
    /// mode already uses for `lastScrollOffset` (progress within the current
    /// spine item); scroll mode's save/restore paths below use it too so both
    /// modes agree on what a saved fraction means when switching between them
    /// (ambrosia_reader_fix_plan.md Task 2 Phase A).
    static var spineFractionJS: String { ReaderScriptBundle.scrollTracker }

    func restoreScrollPosition() {
        let (globalIndex, fraction) = resumeSpinePosition()
        guard globalIndex >= 0 else { return }
        let clampedFraction = max(0.0, min(1.0, fraction))
        let js = """
        (function() {
            var el = document.querySelector('section[data-spine-index="\(globalIndex)"]');
            if (!el) return;
            var targetY = el.offsetTop + \(clampedFraction) * (el.offsetHeight || 1);
            window.scrollTo(0, targetY);
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func injectScrollTracker() {
        let js = """
        (function() {
            \(Self.spineFractionJS)
            var lastSentAt = 0;
            var lastSpine = -1;
            var lastPercentInt = -1;
            var trailingTimer = null;
            function sendPosition(force) {
                var doc = document.documentElement;
                var maxScroll = Math.max(1, doc.scrollHeight - window.innerHeight);
                var globalPercent = Math.max(0, Math.min(1, window.scrollY / maxScroll));
                var spine = ambrosiaSpineFraction(window.scrollY);
                var bestSection = spine.element || document.querySelector('section[data-spine-index="' + spine.spineIndex + '"]');
                var workEl = bestSection ? bestSection.closest('.ambrosia-work') : null;
                var reportedPercent = globalPercent;
                if (workEl) {
                    var workTop = workEl.offsetTop;
                    var workMax = Math.max(1, workEl.offsetHeight - window.innerHeight);
                    reportedPercent = Math.max(0, Math.min(1, (window.scrollY - workTop) / workMax));
                }
                var percentInt = Math.round(reportedPercent * 100);
                var now = Date.now();
                if (!force && spine.spineIndex === lastSpine && percentInt === lastPercentInt && (now - lastSentAt) < 200) {
                    return;
                }
                lastSentAt = now;
                lastSpine = spine.spineIndex;
                lastPercentInt = percentInt;
                window.webkit.messageHandlers.positionUpdate.postMessage(
                    JSON.stringify({
                        scrollY: window.scrollY,
                        percent: reportedPercent,
                        spineIndex: spine.spineIndex,
                        fraction: spine.fraction
                    })
                );
            }
            var ticking = false;
            window.addEventListener('scroll', function() {
                if (!ticking) {
                    window.requestAnimationFrame(function() {
                        sendPosition(false);
                        ticking = false;
                    });
                    ticking = true;
                }
                clearTimeout(trailingTimer);
                trailingTimer = setTimeout(function() { sendPosition(true); }, 200);
            }, { passive: true });
            sendPosition(true);
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - Paginated mode: position restore
    //
    // Position restore is now handled by PaginationEngine.applyLayout(restorePosition:),
    // called from webView(_:didFinish:) with pendingRestorePosition — there is no
    // separate restore step here.

    func performPendingAnnotationJumpIfNeeded() {
        guard let annotation = pendingAnnotationJump,
              currentMode == .paginated,
              annotationBelongsToCurrentSpineItem(annotation) else { return }

        pendingAnnotationJump = nil
        let offset = annotation.startChar
        let js = """
        if (window.ambrosiaNavigateToOffset) { window.ambrosiaNavigateToOffset(\(offset)); }
        if (window.ambrosiaHighlight) { window.ambrosiaHighlight(\(offset)); }
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
        savePaginatedProgress()
    }

    /// True if `annotation` belongs to whichever work/local-spine-item
    /// `currentSpineIndex` currently resolves to — i.e. it's visible on the
    /// single spine item paginated mode has loaded right now. Resolves via
    /// annotationCalibreID + spineMap rather than comparing
    /// annotation.spineIndex (work-local) directly against currentSpineIndex
    /// (global). See ambrosia_series_fix_plan.md Task 2c.
    func annotationBelongsToCurrentSpineItem(_ annotation: Annotation) -> Bool {
        guard let ref = spineMap.ref(atGlobalIndex: currentSpineIndex),
              workParsers.indices.contains(ref.workIndex) else { return false }
        let calibreID = spineMap.workIDs[ref.workIndex]
        guard annotationCalibreID[annotation.id] == calibreID else { return false }

        let spine = workParsers[ref.workIndex].spine
        if !annotation.spineHref.isEmpty, spine.indices.contains(ref.localIndex) {
            let currentHref = spine[ref.localIndex].href
            let normalizedCurrent = Self.normalizedSpineHref(currentHref)
            let normalizedAnn = Self.normalizedSpineHref(annotation.spineHref)
            if !normalizedCurrent.isEmpty && normalizedCurrent == normalizedAnn {
                return true
            }
        }
        return annotation.spineIndex == ref.localIndex
    }

    static func normalizedSpineHref(_ href: String) -> String {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var components: [String] = []
        for part in trimmed.split(separator: "/") {
            if part == "." || part.isEmpty { continue }
            if part == ".." {
                if !components.isEmpty { components.removeLast() }
            } else {
                components.append(String(part))
            }
        }
        return components.joined(separator: "/")
    }

    func handleBatchRenderReport(
        _ report: HighlightBridge.BatchRenderReport?,
        spineIndex: Int,
        spineHref: String,
        expectedGeneration: UInt64? = nil
    ) {
        guard !isTornDown else { return }
        if let expectedGeneration, expectedGeneration != renderGeneration { return }
        guard let report, !report.reanchored.isEmpty || !report.orphanedIDs.isEmpty else { return }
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
        onAnnotationsChanged?(annotations)
        refreshSidebarIfVisible()
        Task {
            guard let metaDB = AppDelegate.shared?.session.metaDB else { return }
            for entry in reanchoredUpdates {
                do {
                    try await metaDB.reanchorAnnotation(
                        id: entry.id,
                        update: entry.update
                    )
                } catch {
                    try? await metaDB.logError(
                        subsystem: "Reader",
                        operation: "reanchorAnnotation",
                        message: error.localizedDescription
                    )
                }
            }
            for orphanID in report.orphanedIDs {
                do {
                    try await metaDB.markAnnotationOrphaned(id: orphanID)
                } catch {
                    try? await metaDB.logError(
                        subsystem: "Reader",
                        operation: "markAnnotationOrphaned",
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    func scrollPageVertically(multiplier: CGFloat) {
        let distance = max(80, view.bounds.height * abs(multiplier))
        let direction = multiplier < 0 ? -distance : distance
        let js = "window.scrollBy({ top: \(Int(direction)), left: 0, behavior: 'smooth' });"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func goToNextPage() {
        if currentMode == .paginated {
            paginationEngine?.handleKeyDown(.forward)
        } else {
            scrollPageVertically(multiplier: 0.85)
        }
    }

    func goToPreviousPage() {
        if currentMode == .paginated {
            paginationEngine?.handleKeyDown(.backward)
        } else {
            scrollPageVertically(multiplier: -0.85)
        }
    }

    func goToNextChapter() {
        if currentMode == .paginated {
            loadNextSpineItem()
        } else {
            let nextIndex = currentSpineIndex + 1
            if nextIndex < spineMap.count {
                let js = """
                (function() {
                    var el = document.querySelector('section[data-spine-index="\(nextIndex)"]');
                    if (el) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
                })();
                """
                webView.evaluateJavaScript(js, completionHandler: nil)
            }
        }
    }

    func goToPreviousChapter() {
        if currentMode == .paginated {
            loadPreviousSpineItem()
        } else {
            let prevIndex = max(0, currentSpineIndex - 1)
            let js = """
            (function() {
                var el = document.querySelector('section[data-spine-index="\(prevIndex)"]');
                if (el) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
            })();
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    var canGoPrevious: Bool {
        switch currentMode {
        case .paginated:
            return currentColumn > 0 || currentSpineIndex > 0
        case .scroll:
            return true
        }
    }

    var canGoNext: Bool {
        switch currentMode {
        case .paginated:
            return currentColumn + 1 < totalColumns || currentSpineIndex + 1 < spineMap.count
        case .scroll:
            return true
        }
    }

    var canGoPreviousChapter: Bool {
        currentSpineIndex > 0
    }

    var canGoNextChapter: Bool {
        currentSpineIndex + 1 < spineMap.count
    }

    var pageProgress: ReaderPageProgress {
        let percent = bookState?.totalReadPercent ?? 0.0
        return ReaderPageProgress(
            mode: currentMode,
            currentColumn: currentColumn,
            totalColumns: totalColumns,
            currentSpineIndex: currentSpineIndex,
            totalSpineCount: spineMap.count,
            totalPercent: percent
        )
    }

    func loadNextSpineItem() {
        guard currentSpineIndex + 1 < spineMap.count else { return }
        savePaginatedProgress()
        loadSpineItem(index: currentSpineIndex + 1, restorePosition: .start)
    }

    func loadPreviousSpineItem() {
        guard currentSpineIndex > 0 else { return }
        savePaginatedProgress()
        loadSpineItem(index: currentSpineIndex - 1, restorePosition: .end)
    }

    func savePaginatedProgress(completion: (() -> Void)? = nil) {
        guard currentMode == .paginated, let engine = paginationEngine else {
            completion?()
            return
        }
        engine.queryProgress { [weak self] result in
            guard let self, let (fraction, col, total) = result else {
                completion?()
                return
            }
            self.currentColumn = col
            self.totalColumns = total
            guard let ref = self.spineMap.ref(atGlobalIndex: self.currentSpineIndex) else {
                completion?()
                return
            }
            let calibreID = self.spineMap.workIDs[ref.workIndex]
            var state = self.bookState(for: calibreID)
            state.lastSpineIndex = ref.localIndex
            state.lastScrollOffset = fraction

            // Paginated mode loads one spine item at a time, so unlike scroll
            // mode (which measures scrollY against the whole merged
            // document's scrollHeight — see injectScrollTracker's
            // globalPercent) there is no single scrollable container spanning
            // the whole book to read a true percentage from. `fraction` here
            // is only ever progress within the current spine item, so it
            // cannot be written into totalReadPercent directly (that was the
            // bug — every spine reported 0-100% independently). Approximate
            // whole-book position by treating every spine item as equal
            // weight: (spines fully before this one, plus how far through
            // this one) / (total spines in this work). This ignores relative
            // spine length (a one-paragraph spine counts the same as a
            // twenty-page one), so it's an estimate, not exact — acceptable
            // per product decision, since exact weighting would require
            // caching a length metric (e.g. character count) per spine item,
            // which nothing currently computes or stores.
            state.totalReadPercent = self.estimatedWholeBookPercent(globalIndex: self.currentSpineIndex, fraction: fraction)
            self.bookStates[calibreID] = state
            self.markWorkDirty(calibreID)
            self.onReadingProgressChanged?()
            completion?()
        }
    }

    /// In scroll mode it fires an evaluateJavaScript call.
    func saveCurrentPositionSync(completion: @escaping () -> Void) {
        if currentMode == .paginated {
            savePaginatedProgress(completion: completion)
        } else {
            let js = """
            (function() {
                \(Self.spineFractionJS)
                var targetY = window.scrollY + 20;
                var spine = ambrosiaSpineFraction(targetY);
                var bestSection = spine.element || document.querySelector('section[data-spine-index="' + spine.spineIndex + '"]');
                var workRoot = ambrosiaWorkRootFor(bestSection || document.body);
                var indexObj = (window.ambrosiaAnnotationEngine && window.ambrosiaAnnotationEngine.buildTextIndex)
                    ? window.ambrosiaAnnotationEngine.buildTextIndex(workRoot)
                    : null;
                var allNodes = indexObj ? indexObj.nodes : null;
                var allOffsets = indexObj ? indexObj.offsets : null;
                var cumulative = indexObj ? indexObj.length : 0;
                if (!allNodes) {
                    allNodes = [];
                    allOffsets = [];
                    var walker = document.createTreeWalker(workRoot, NodeFilter.SHOW_TEXT, null);
                    var node;
                    while ((node = walker.nextNode()) !== null) {
                        if (node.length === 0) continue;
                        allNodes.push(node);
                        allOffsets.push(cumulative);
                        cumulative += node.length;
                    }
                }
                var nodes = [];
                var cumStarts = [];
                if (bestSection && workRoot !== bestSection) {
                    for (var si = 0; si < allNodes.length; si++) {
                        if (bestSection.contains(allNodes[si])) {
                            nodes.push(allNodes[si]);
                            cumStarts.push(allOffsets[si]);
                        }
                    }
                }
                if (nodes.length === 0) {
                    nodes = allNodes;
                    cumStarts = allOffsets;
                }
                if (nodes.length === 0) {
                    return { spineIndex: spine.spineIndex, fraction: spine.fraction, charOffset: 0 };
                }
                function nodeBottom(n) {
                    var r = document.createRange();
                    r.selectNodeContents(n);
                    var rect = r.getBoundingClientRect();
                    return rect.bottom + window.scrollY;
                }
                function offsetBottom(n, lo) {
                    var r = document.createRange();
                    var clamped = Math.max(0, Math.min(lo, n.length));
                    r.setStart(n, clamped);
                    r.setEnd(n, clamped);
                    var rect = r.getBoundingClientRect();
                    return rect.bottom + window.scrollY;
                }
                var nLo = 0, nHi = nodes.length - 1;
                while (nLo < nHi) {
                    var nMid = Math.floor((nLo + nHi) / 2);
                    if (nodeBottom(nodes[nMid]) < targetY) nLo = nMid + 1; else nHi = nMid;
                }
                var sectionOrigin = cumStarts.length > 0 ? cumStarts[0] : 0;
                var targetNode = nodes[nLo];
                var baseCum = cumStarts[nLo];
                if (nodeBottom(targetNode) < targetY) {
                    return {
                        spineIndex: spine.spineIndex,
                        fraction: spine.fraction,
                        charOffset: cumulative,
                        sectionCharOffset: Math.max(0, cumulative - sectionOrigin)
                    };
                }
                var lo = 0, hi = targetNode.length;
                while (lo < hi) {
                    var mid = Math.floor((lo + hi) / 2);
                    if (offsetBottom(targetNode, mid) < targetY) lo = mid + 1; else hi = mid;
                }
                return {
                    spineIndex: spine.spineIndex,
                    fraction: spine.fraction,
                    charOffset: baseCum + lo,
                    sectionCharOffset: Math.max(0, (baseCum - sectionOrigin) + lo)
                };
            })();
            """
            webView.evaluateJavaScript(js) { [weak self] result, _ in
                guard let self, let dict = result as? [String: Any] else {
                    completion(); return
                }
                let globalSpineIndex = dict["spineIndex"] as? Int ?? self.currentSpineIndex
                let fraction = Self.double(from: dict["fraction"]) ?? 0
                let charOffset = dict["charOffset"] as? Int ?? 0
                if let ref = self.spineMap.ref(atGlobalIndex: globalSpineIndex) {
                    self.currentSpineIndex = globalSpineIndex
                    let calibreID = self.spineMap.workIDs[ref.workIndex]
                    var state = self.bookState(for: calibreID)
                    state.lastSpineIndex      = ref.localIndex
                    state.lastScrollOffset    = min(max(fraction, 0), 1)
                    state.lastCharacterOffset = charOffset
                    self.bookStates[calibreID] = state
                    self.markWorkDirty(calibreID)
                }
                completion()
            }
        }
    }

    func saveCurrentPage() {
        savePaginatedProgress()
    }

    func ensureBookState() {
        let workIDs = target.workIDs
        Task {
            if let metaDB = await MainActor.run(body: { AppDelegate.shared?.session.metaDB }) {
                let fetched = await metaDB.bookStates(for: workIDs)
                await MainActor.run {
                    for (cid, st) in fetched where self.bookStates[cid] == nil {
                        self.bookStates[cid] = st
                    }
                }
            }
        }
    }

    /// Writes spine/scroll progress into the correct work's own BookState,
    /// resolving `globalIndex` (series-wide) to that work's calibreID +
    /// local spine index via spineMap, and updates `currentSpineIndex` so
    /// `bookState` (and anything else keyed off "the active work") stays in
    /// sync with the position just reported. See Task 2c.
    /// Estimates whole-book read percent from a spine-local fraction using equal-weight spine indexing.
    func estimatedWholeBookPercent(globalIndex: Int, fraction: Double) -> Double {
        let clampedFraction = min(max(fraction, 0), 1)
        guard let ref = spineMap.ref(atGlobalIndex: globalIndex),
              let spineCount = spineMap.spineCount(forWorkIndex: ref.workIndex),
              spineCount > 0 else {
            return clampedFraction
        }
        let overallPercent = (Double(ref.localIndex) + clampedFraction) / Double(spineCount)
        return min(max(overallPercent, 0), 1)
    }

    func applySpineProgress(globalIndex: Int, fraction: Double, totalPercent: Double?) {
        guard let ref = spineMap.ref(atGlobalIndex: globalIndex) else { return }
        let previousCalibreID = readingHistoryCalibreID
        currentSpineIndex = globalIndex
        let calibreID = spineMap.workIDs[ref.workIndex]
        var state = bookState(for: calibreID)
        state.lastSpineIndex = ref.localIndex
        state.lastScrollOffset = min(max(fraction, 0), 1)
        if let totalPercent {
            state.totalReadPercent = min(max(totalPercent, 0), 1)
        }
        bookStates[calibreID] = state
        markWorkDirty(calibreID)
        if let previousCalibreID, previousCalibreID != calibreID {
            rolloverReadingHistory(to: calibreID, percentStart: state.totalReadPercent)
        }
    }

    func markWorkDirty(_ calibreID: Int) {
        dirtyWorkIDs.insert(calibreID)
        autoSaveDebouncer.schedule { [weak self] in
            self?.flushPosition()
        }
    }

    func startAutoSave() {
        saveTimer?.invalidate()
        saveTimer = nil
    }

    func flushPosition(final: Bool = false) {
        let idsToSave = dirtyWorkIDs
        guard !idsToSave.isEmpty else {
            if final {
                updateReadingHistory(final: true)
            }
            return
        }
        dirtyWorkIDs.removeAll()
        let statesToSave = idsToSave.compactMap { bookStates[$0] }
        guard !statesToSave.isEmpty else { return }
        let flushTaskID = UUID()
        let flushTask = Task { [weak self] in
            if let metaDB = await MainActor.run(body: { AppDelegate.shared?.session.metaDB }) {
                for state in statesToSave {
                    do {
                        try await metaDB.updateReadingPosition(
                            calibreID: state.calibreID,
                            spineIndex: state.lastSpineIndex,
                            characterOffset: state.lastCharacterOffset,
                            scrollOffset: state.lastScrollOffset,
                            readPercent: state.totalReadPercent
                        )
                    } catch {
                        try? await metaDB.logError(
                            subsystem: "Reader",
                            operation: "updateReadingPosition",
                            message: error.localizedDescription,
                            calibreID: state.calibreID
                        )
                    }
                }
            }
            _ = await MainActor.run {
                self?.pendingFlushTasks.removeValue(forKey: flushTaskID)
            }
        }
        pendingFlushTasks[flushTaskID] = flushTask
        updateReadingHistory(final: final)
        for state in statesToSave {
            NotificationCenter.default.post(
                name: .bookStateDidChange,
                object: nil,
                userInfo: ["calibreID": state.calibreID, "totalReadPercent": state.totalReadPercent]
            )
        }
        onReadingProgressChanged?()
    }

    /// Awaits persistence of any dirty reading positions and closes out the
    /// active reading history session (used during clean app termination).
    func flushPositionAndWait() async {
        let idsToSave = dirtyWorkIDs
        dirtyWorkIDs.removeAll()
        let statesToSave = idsToSave.compactMap { bookStates[$0] }
        let metaDB = AppDelegate.shared?.session.metaDB
        if let metaDB {
            for state in statesToSave {
                do {
                    try await metaDB.updateReadingPosition(
                        calibreID: state.calibreID,
                        spineIndex: state.lastSpineIndex,
                        characterOffset: state.lastCharacterOffset,
                        scrollOffset: state.lastScrollOffset,
                        readPercent: state.totalReadPercent
                    )
                } catch {
                    try? await metaDB.logError(
                        subsystem: "Reader",
                        operation: "updateReadingPosition",
                        message: error.localizedDescription,
                        calibreID: state.calibreID
                    )
                }
            }
        }
        if let sessionID = readingHistorySessionID, let metaDB {
            let cid = readingHistoryCalibreID ?? activeCalibreID
            let percentEnd = bookStates[cid].map { min(max($0.totalReadPercent, 0), 1) }
            readingHistorySessionID = nil
            readingHistoryCalibreID = nil
            try? await metaDB.updateReadingSession(
                id: sessionID,
                calibreID: cid,
                percentEnd: percentEnd,
                options: .init(maxSingleJumpFraction: 0.35, finalize: true)
            )
        }
        // Await any in-flight flush tasks dispatched earlier (for example by viewWillDisappear
        // right before app termination) so their DB writes complete before quitting.
        let inFlightTasks = Array(pendingFlushTasks.values)
        for task in inFlightTasks {
            await task.value
        }
    }

    func startReadingHistoryIfNeeded() {
        guard readingHistorySessionID == nil else { return }
        let calibreID = activeCalibreID
        readingHistoryCalibreID = calibreID
        let percentStart = bookState.map { min(max($0.totalReadPercent, 0), 1) }
        Task {
            do {
                guard let metaDB = await MainActor.run(body: { AppDelegate.shared?.session.metaDB }) else { return }
                try await metaDB.closeZombieReadingSessions(calibreID: calibreID)
                let id = try await metaDB.startReadingSession(calibreID: calibreID, percentStart: percentStart)
                let adopted = await MainActor.run { [weak self] () -> Bool in
                    guard let self,
                          self.readingHistoryCalibreID == calibreID,
                          self.view.window != nil else {
                        return false
                    }
                    self.readingHistorySessionID = id
                    return true
                }
                if !adopted {
                    try? await metaDB.updateReadingSession(
                        id: id,
                        calibreID: calibreID,
                        percentEnd: percentStart ?? 0
                    )
                }
            } catch {
                #if DEBUG
                print("[ReadingHistory] Start failed: \(error)")
                #endif
            }
        }
    }

    func rolloverReadingHistory(to newCalibreID: Int, percentStart: Double) {
        let oldSessionID = readingHistorySessionID
        let oldCalibreID = readingHistoryCalibreID
        let oldPercent = oldCalibreID.flatMap { bookStates[$0]?.totalReadPercent } ?? 0
        readingHistorySessionID = nil
        readingHistoryCalibreID = newCalibreID
        Task {
            guard let metaDB = await MainActor.run(body: { AppDelegate.shared?.session.metaDB }) else { return }
            if let oldSessionID, let oldCalibreID {
                try? await metaDB.updateReadingSession(
                    id: oldSessionID,
                    calibreID: oldCalibreID,
                    percentEnd: min(max(oldPercent, 0), 1),
                    options: .init(maxSingleJumpFraction: 0.35, finalize: true)
                )
            }
            try? await metaDB.closeZombieReadingSessions(calibreID: newCalibreID)
            if let newID = try? await metaDB.startReadingSession(
                calibreID: newCalibreID,
                percentStart: min(max(percentStart, 0), 1)
            ) {
                await MainActor.run {
                    if self.readingHistoryCalibreID == newCalibreID {
                        self.readingHistorySessionID = newID
                    }
                }
            }
        }
    }

    func updateReadingHistory(final: Bool = false) {
        guard let sessionID = readingHistorySessionID,
              let calibreID = readingHistoryCalibreID ?? bookState?.calibreID,
              let state = bookStates[calibreID] ?? bookState else { return }
        let percent = min(max(state.totalReadPercent, 0), 1)
        Task {
            do {
                let dependencies = await MainActor.run {
                    (
                        metaDB: AppDelegate.shared?.session.metaDB,
                        collectionStore: AppDelegate.shared?.session.collectionStore
                    )
                }
                guard let metaDB = dependencies.metaDB else { return }
                try await metaDB.updateReadingSession(
                    id: sessionID,
                    calibreID: calibreID,
                    percentEnd: percent,
                    options: .init(maxSingleJumpFraction: 0.35, finalize: final)
                )
                var collectionChanged = false
                if percent >= 1.0 {
                    if try await dependencies.collectionStore?.syncAutomatedCollection(
                        collectionID: SystemCollectionID.finished,
                        calibreID: calibreID,
                        shouldBeMember: true
                    ) == true { collectionChanged = true }
                    if try await dependencies.collectionStore?.syncAutomatedCollection(
                        collectionID: SystemCollectionID.inProgress,
                        calibreID: calibreID,
                        shouldBeMember: false
                    ) == true { collectionChanged = true }
                } else if percent > 0 {
                    if try await dependencies.collectionStore?.syncAutomatedCollection(
                        collectionID: SystemCollectionID.inProgress,
                        calibreID: calibreID,
                        shouldBeMember: true
                    ) == true { collectionChanged = true }
                }
                if collectionChanged {
                    await MainActor.run {
                        AppDelegate.shared?.session.bumpCollectionVersion()
                    }
                }
            } catch {
                #if DEBUG
                print("[ReadingHistory] \(final ? "Final update" : "Update") failed: \(error)")
                #endif
            }
        }
    }
}
