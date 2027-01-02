// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

@MainActor
final class ReaderSessionStateTests: XCTestCase {

    func testDefaultsAndTopLevelForwardersRoundTrip() {
        let state = ReaderSessionState()
        XCTAssertEqual(state.currentMode, .scroll)
        XCTAssertEqual(state.currentColumn, 0)
        XCTAssertEqual(state.totalColumns, 1)
        XCTAssertEqual(state.currentSpineIndex, 0)
        XCTAssertFalse(state.isLayoutReady)
        XCTAssertFalse(state.document.isTornDown)

        state.currentMode = .paginated
        state.currentColumn = 4
        state.totalColumns = 12
        state.currentHTML = "<html><body>hello</body></html>"
        state.currentSpineIndex = 3
        state.isLayoutReady = true

        XCTAssertEqual(state.viewport.currentMode, .paginated)
        XCTAssertEqual(state.viewport.currentColumn, 4)
        XCTAssertEqual(state.viewport.totalColumns, 12)
        XCTAssertEqual(state.viewport.currentHTML, "<html><body>hello</body></html>")
        XCTAssertEqual(state.viewport.currentSpineIndex, 3)
        XCTAssertTrue(state.viewport.isLayoutReady)
    }

    func testResetForTeardownClearsHeavyStateAndMarksTornDown() {
        let state = ReaderSessionState()
        state.currentHTML = "<html>cached</html>"
        state.find.spinePlainTextCache["0"] = "chapter text"
        state.highlights.lastInjectedSignature = ["sig-1"]
        state.highlights.hasInjectedForCurrentLoad = true
        state.persistence.bookStates[42] = BookState(calibreID: 42)

        state.resetForTeardown()

        XCTAssertTrue(state.document.isTornDown)
        XCTAssertEqual(state.currentHTML, "")
        XCTAssertTrue(state.find.spinePlainTextCache.isEmpty)
        XCTAssertTrue(state.highlights.lastInjectedSignature.isEmpty)
        XCTAssertFalse(state.highlights.hasInjectedForCurrentLoad)
        XCTAssertTrue(state.persistence.bookStates.isEmpty)
        XCTAssertNil(state.document.cachedGlobalTOC)
    }
}
