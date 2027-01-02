import AppKit
import WebKit
import SwiftUI
import Combine

extension ReaderViewController {
    // MARK: - Scroll mode: position save/restore

    static var spineFractionJS: String { ReaderScriptBundle.scrollTracker }

    func restoreScrollPosition() {
        let (globalIndex, fraction) = resumeSpinePosition()
        guard globalIndex >= 0 else { return }
        webBridge.evaluate(ReaderProgressTracker.restoreScrollPositionScript(
            globalIndex: globalIndex,
            fraction: fraction
        ))
    }

    func injectScrollTracker() {
        webBridge.evaluate(ReaderProgressTracker.scrollTrackerInjectionScript(
            spineFractionJS: Self.spineFractionJS
        ))
    }

    // MARK: - Paginated mode: position restore

    func performPendingAnnotationJumpIfNeeded() {
        guard let annotation = pendingAnnotationJump,
              currentMode == .paginated,
              annotationBelongsToCurrentSpineItem(annotation) else { return }

        pendingAnnotationJump = nil
        webBridge.evaluate(ReaderSearchCoordinator.paginatedAnnotationJumpScript(
            offset: annotation.startChar
        ))
        savePaginatedProgress()
    }

    func annotationBelongsToCurrentSpineItem(_ annotation: Annotation) -> Bool {
        annotationCoordinator.annotationBelongsToSpineItem(
            annotation,
            currentSpineIndex: currentSpineIndex,
            spineMap: spineMap,
            workParsers: workParsers
        )
    }

    static func normalizedSpineHref(_ href: String) -> String {
        ReaderProgressTracker.normalizedSpineHref(href)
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
        annotationCoordinator.applyBatchRenderReport(
            report,
            spineHref: spineHref,
            metaDB: hostContext.metaDB
        )
        onAnnotationsChanged?(annotations)
        refreshSidebarIfVisible()
    }

    func scrollPageVertically(multiplier: CGFloat) {
        let distance = max(80, view.bounds.height * abs(multiplier))
        let direction = multiplier < 0 ? -distance : distance
        let js = "window.scrollBy({ top: \(Int(direction)), left: 0, behavior: 'smooth' });"
        webBridge.evaluate(js)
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
                webBridge.evaluate(ReaderProgressTracker.scrollToChapterScript(spineIndex: nextIndex))
            }
        }
    }

    func goToPreviousChapter() {
        if currentMode == .paginated {
            loadPreviousSpineItem()
        } else {
            let prevIndex = max(0, currentSpineIndex - 1)
            webBridge.evaluate(ReaderProgressTracker.scrollToChapterScript(spineIndex: prevIndex))
        }
    }

    var canGoPrevious: Bool {
        ReaderProgressTracker.canGoPrevious(
            mode: currentMode,
            currentColumn: currentColumn,
            currentSpineIndex: currentSpineIndex
        )
    }

    var canGoNext: Bool {
        ReaderProgressTracker.canGoNext(
            mode: currentMode,
            currentColumn: currentColumn,
            totalColumns: totalColumns,
            currentSpineIndex: currentSpineIndex,
            totalSpineCount: spineMap.count
        )
    }

    var canGoPreviousChapter: Bool {
        currentSpineIndex > 0
    }

    var canGoNextChapter: Bool {
        currentSpineIndex + 1 < spineMap.count
    }

    var pageProgress: ReaderPageProgress {
        ReaderProgressTracker.makePageProgress(
            mode: currentMode,
            currentColumn: currentColumn,
            totalColumns: totalColumns,
            currentSpineIndex: currentSpineIndex,
            totalSpineCount: spineMap.count,
            totalReadPercent: bookState?.totalReadPercent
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
            let js = ReaderProgressTracker.saveScrollPositionScript(spineFractionJS: Self.spineFractionJS)
            webBridge.evaluate(js) { [weak self] result, _ in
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
            if let metaDB = await MainActor.run(body: { self.hostContext.metaDB }) {
                let fetched = await metaDB.readingHistoryStore.bookStates(for: workIDs)
                await MainActor.run {
                    for (cid, st) in fetched where self.bookStates[cid] == nil {
                        self.bookStates[cid] = st
                    }
                }
            }
        }
    }

    func estimatedWholeBookPercent(globalIndex: Int, fraction: Double) -> Double {
        ReaderProgressTracker.estimatedWholeBookPercent(
            globalIndex: globalIndex,
            fraction: fraction,
            spineMap: spineMap
        )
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
            if let metaDB = await MainActor.run(body: { self?.hostContext.metaDB }) {
                await ReaderProgressTracker.persistReadingPositions(statesToSave, metaDB: metaDB)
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

    func flushPositionAndWait() async {
        let idsToSave = dirtyWorkIDs
        dirtyWorkIDs.removeAll()
        let statesToSave = idsToSave.compactMap { bookStates[$0] }
        let metaDB = hostContext.metaDB
        if let metaDB {
            await ReaderProgressTracker.persistReadingPositions(statesToSave, metaDB: metaDB)
        }
        if let sessionID = readingHistorySessionID, let metaDB {
            let cid = readingHistoryCalibreID ?? activeCalibreID
            let percentEnd = bookStates[cid].map { min(max($0.totalReadPercent, 0), 1) }
            readingHistorySessionID = nil
            readingHistoryCalibreID = nil
            try? await metaDB.readingHistoryStore.updateReadingSession(
                id: sessionID,
                calibreID: cid,
                percentEnd: percentEnd,
                options: .init(maxSingleJumpFraction: 0.35, finalize: true)
            )
        }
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
                guard let metaDB = await MainActor.run(body: { self.hostContext.metaDB }) else { return }
                try await metaDB.readingHistoryStore.closeZombieReadingSessions(calibreID: calibreID)
                let id = try await metaDB.readingHistoryStore.startReadingSession(calibreID: calibreID, percentStart: percentStart)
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
                    try? await metaDB.readingHistoryStore.updateReadingSession(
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
            guard let metaDB = await MainActor.run(body: { self.hostContext.metaDB }) else { return }
            if let oldSessionID, let oldCalibreID {
                try? await metaDB.readingHistoryStore.updateReadingSession(
                    id: oldSessionID,
                    calibreID: oldCalibreID,
                    percentEnd: min(max(oldPercent, 0), 1),
                    options: .init(maxSingleJumpFraction: 0.35, finalize: true)
                )
            }
            try? await metaDB.readingHistoryStore.closeZombieReadingSessions(calibreID: newCalibreID)
            if let newID = try? await metaDB.readingHistoryStore.startReadingSession(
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
                        metaDB: self.hostContext.metaDB,
                        collectionStore: self.hostContext.collectionStore
                    )
                }
                guard let metaDB = dependencies.metaDB else { return }
                try await metaDB.readingHistoryStore.updateReadingSession(
                    id: sessionID,
                    calibreID: calibreID,
                    percentEnd: percent,
                    options: .init(maxSingleJumpFraction: 0.35, finalize: final)
                )
                let collectionChanged = try await ReaderProgressTracker.syncReadingCollections(
                    percent: percent,
                    calibreID: calibreID,
                    collectionStore: dependencies.collectionStore
                )
                if collectionChanged {
                    await MainActor.run {
                        self.hostContext.session?.bumpCollectionVersion()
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
