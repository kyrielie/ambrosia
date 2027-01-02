// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import Foundation

/// Pure-Swift L4 coordinator owning reader session state transitions, active-work
/// resolution across single books and series, spine progress clamping, dirty-state
/// draining, and internal link dispatch over `ReaderSurfaceCommandPort`.
@MainActor
final class ReaderCoordinator {

    struct SpineProgressResult: Equatable {
        let calibreID: Int
        let previousHistoryCalibreID: Int?
        let totalReadPercent: Double

        var needsHistoryRollover: Bool {
            if let previousHistoryCalibreID {
                return previousHistoryCalibreID != calibreID
            }
            return false
        }
    }

    enum InternalLinkDisposition: Equatable {
        case handledInSurface
        case loadSpine(index: Int, fragment: String?)
    }

    let target: ReadingTarget
    let book: CalibreBook
    let state: ReaderSessionState
    let hostContext: ReaderHostContext
    let taskSlots: NamedTaskSlotRegistry
    weak var surfacePort: (any ReaderSurfaceCommandPort)?

    init(
        target: ReadingTarget,
        book: CalibreBook,
        state: ReaderSessionState,
        hostContext: ReaderHostContext,
        taskSlots: NamedTaskSlotRegistry
    ) {
        self.target = target
        self.book = book
        self.state = state
        self.hostContext = hostContext
        self.taskSlots = taskSlots
    }

    /// The calibreID of whichever work currently owns `currentSpineIndex`.
    /// Falls back to the reading target's primary book before `spineMap` is populated.
    var activeCalibreID: Int {
        state.document.spineMap.workID(atGlobalIndex: state.currentSpineIndex) ?? book.id
    }

    var activeBook: CalibreBook {
        if case .series(let series) = target,
           let work = series.works.first(where: { $0.id == activeCalibreID }) {
            return work
        }
        return book
    }

    func bookState(for calibreID: Int) -> BookState {
        if let cached = state.persistence.bookStates[calibreID] {
            return cached
        }
        let fresh = BookState(calibreID: calibreID)
        state.persistence.bookStates[calibreID] = fresh
        return fresh
    }

    @discardableResult
    func applySpineProgress(
        globalIndex: Int,
        fraction: Double,
        totalPercent: Double?
    ) -> SpineProgressResult? {
        guard let ref = state.document.spineMap.ref(atGlobalIndex: globalIndex) else {
            return nil
        }
        let previousCalibreID = state.persistence.readingHistoryCalibreID
        state.currentSpineIndex = globalIndex
        let calibreID = state.document.spineMap.workIDs[ref.workIndex]
        var entry = bookState(for: calibreID)
        entry.lastSpineIndex = ref.localIndex
        entry.lastScrollOffset = min(max(fraction, 0), 1)
        if let totalPercent {
            entry.totalReadPercent = min(max(totalPercent, 0), 1)
        }
        state.persistence.bookStates[calibreID] = entry
        state.persistence.dirtyWorkIDs.insert(calibreID)
        return SpineProgressResult(
            calibreID: calibreID,
            previousHistoryCalibreID: previousCalibreID,
            totalReadPercent: entry.totalReadPercent
        )
    }

    func drainDirtyBookStates() -> [BookState] {
        let idsToSave = state.persistence.dirtyWorkIDs
        guard !idsToSave.isEmpty else { return [] }
        state.persistence.dirtyWorkIDs.removeAll()
        return idsToSave.compactMap { state.persistence.bookStates[$0] }
    }

    @discardableResult
    func dispatchInternalLink(
        targetIndex: Int,
        fragment: String?,
        scrollScriptBuilder: @MainActor (Int, String?) -> String = ReaderNavigationRouter.scrollModeJumpScript
    ) -> InternalLinkDisposition {
        switch state.currentMode {
        case .paginated:
            if targetIndex == state.currentSpineIndex {
                if let fragment {
                    surfacePort?.scrollToAnchor(fragment)
                }
                return .handledInSurface
            } else {
                state.viewport.pendingLinkFragment = fragment
                return .loadSpine(index: targetIndex, fragment: fragment)
            }
        case .scroll:
            let script = scrollScriptBuilder(targetIndex, fragment)
            surfacePort?.evaluateScript(script)
            return .handledInSurface
        }
    }
}
