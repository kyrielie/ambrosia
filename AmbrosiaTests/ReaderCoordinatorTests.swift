// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import XCTest
@testable import Ambrosia

@MainActor
private final class FakeReaderSurfacePort: ReaderSurfaceCommandPort {
    var evaluatedScripts: [String] = []
    var scrolledAnchors: [String] = []
    var scrolledFractions: [Double] = []
    var navigatedOffsets: [Int] = []

    func evaluateScript(_ script: String) {
        evaluatedScripts.append(script)
    }

    func scrollToAnchor(_ fragment: String) {
        scrolledAnchors.append(fragment)
    }

    func scrollToFraction(_ fraction: Double) {
        scrolledFractions.append(fraction)
    }

    func navigateToOffset(_ offset: Int) {
        navigatedOffsets.append(offset)
    }
}

@MainActor
final class ReaderCoordinatorTests: XCTestCase {

    private func makeBook(id: Int, title: String) -> CalibreBook {
        CalibreBook(
            id: id,
            title: title,
            relativePath: "Author/\(title) (\(id))",
            authors: ["Author"]
        )
    }

    func testApplySpineProgressClampsValuesTracksDirtyAndDetectsRollover() {
        let book1 = makeBook(id: 10, title: "Part One")
        let book2 = makeBook(id: 20, title: "Part Two")
        let state = ReaderSessionState()
        state.document.spineMap = SeriesSpineMap(workIDs: [10, 20], spineCounts: [2, 3])
        state.persistence.readingHistoryCalibreID = 10

        let coordinator = ReaderCoordinator(
            target: .singleBook(book1),
            book: book1,
            state: state,
            hostContext: .detached,
            taskSlots: NamedTaskSlotRegistry()
        )

        let result = coordinator.applySpineProgress(globalIndex: 3, fraction: 1.4, totalPercent: 0.65)
        XCTAssertEqual(result?.calibreID, 20)
        XCTAssertEqual(result?.needsHistoryRollover, true)
        XCTAssertEqual(coordinator.activeCalibreID, 20)
        XCTAssertEqual(state.persistence.bookStates[20]?.lastSpineIndex, 1)
        XCTAssertEqual(state.persistence.bookStates[20]?.lastScrollOffset, 1.0)
        XCTAssertEqual(state.persistence.bookStates[20]?.totalReadPercent, 0.65)

        let drained = coordinator.drainDirtyBookStates()
        XCTAssertEqual(drained.map(\.calibreID), [20])
        XCTAssertTrue(coordinator.drainDirtyBookStates().isEmpty)
        _ = book2
    }

    func testDispatchInternalLinkRoutesThroughFakeSurfacePortInScrollAndPaginatedModes() {
        let book = makeBook(id: 1, title: "Standalone")
        let state = ReaderSessionState()
        let port = FakeReaderSurfacePort()
        let coordinator = ReaderCoordinator(
            target: .singleBook(book),
            book: book,
            state: state,
            hostContext: .detached,
            taskSlots: NamedTaskSlotRegistry()
        )
        coordinator.surfacePort = port

        state.currentMode = .scroll
        let scrollDisposition = coordinator.dispatchInternalLink(targetIndex: 2, fragment: "note-1") { idx, frag in
            "jump(\(idx),\(frag ?? ""))"
        }
        XCTAssertEqual(scrollDisposition, .handledInSurface)
        XCTAssertEqual(port.evaluatedScripts, ["jump(2,note-1)"])

        state.currentMode = .paginated
        state.currentSpineIndex = 2
        let sameSpineDisposition = coordinator.dispatchInternalLink(targetIndex: 2, fragment: "sec-4")
        XCTAssertEqual(sameSpineDisposition, .handledInSurface)
        XCTAssertEqual(port.scrolledAnchors, ["sec-4"])

        let crossSpineDisposition = coordinator.dispatchInternalLink(targetIndex: 5, fragment: "ch-5")
        XCTAssertEqual(crossSpineDisposition, .loadSpine(index: 5, fragment: "ch-5"))
        XCTAssertEqual(state.viewport.pendingLinkFragment, "ch-5")
    }
}
