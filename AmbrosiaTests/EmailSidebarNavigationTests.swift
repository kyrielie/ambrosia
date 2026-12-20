// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class EmailSidebarNavigationTests: XCTestCase {

    func testShouldReloadRowStructureSkipsMetadataOnlyRefreshes() {
        let ids = ["book-1", "series-10", "book-2"]
        XCTAssertFalse(EmailSidebarNavigationLogic.shouldReloadRowStructure(oldIDs: ids, newIDs: ids))
        XCTAssertTrue(EmailSidebarNavigationLogic.shouldReloadRowStructure(
            oldIDs: ids,
            newIDs: ids + ["book-3"]
        ))
    }

    func testRestoredRowIndexPrefersExactItemIDOverPrimaryBookID() {
        let rows: [EmailSidebarNavigationLogic.RowIdentity] = [
            .init(itemID: "orphan-10-other", primaryBookID: 10),
            .init(itemID: "series-42", primaryBookID: 10),
            .init(itemID: "book-12", primaryBookID: 12)
        ]

        // Grouped series row must stay selected at index 1 even though index 0 shares primaryBookID == 10.
        let restored = EmailSidebarNavigationLogic.restoredRowIndex(
            forSelectedItemID: "series-42",
            fallbackPrimaryBookID: 10,
            in: rows
        )
        XCTAssertEqual(restored, 1)
    }

    func testRestoredRowIndexFallsBackToPrimaryBookIDWhenUngrouped() {
        let rows: [EmailSidebarNavigationLogic.RowIdentity] = [
            .init(itemID: "book-10", primaryBookID: 10),
            .init(itemID: "book-12", primaryBookID: 12)
        ]

        let restored = EmailSidebarNavigationLogic.restoredRowIndex(
            forSelectedItemID: "series-42",
            fallbackPrimaryBookID: 10,
            in: rows
        )
        XCTAssertEqual(restored, 0)
    }

    func testLoadMoreForSelectionTriggersWithinThresholdOfEnd() {
        XCTAssertFalse(EmailSidebarNavigationLogic.shouldTriggerLoadMoreForSelection(selectedRow: 10, totalCount: 25))
        XCTAssertFalse(EmailSidebarNavigationLogic.shouldTriggerLoadMoreForSelection(selectedRow: 19, totalCount: 25))
        XCTAssertTrue(EmailSidebarNavigationLogic.shouldTriggerLoadMoreForSelection(selectedRow: 20, totalCount: 25))
        XCTAssertTrue(EmailSidebarNavigationLogic.shouldTriggerLoadMoreForSelection(selectedRow: 24, totalCount: 25))
        XCTAssertFalse(EmailSidebarNavigationLogic.shouldTriggerLoadMoreForSelection(selectedRow: -1, totalCount: 25))
        XCTAssertFalse(EmailSidebarNavigationLogic.shouldTriggerLoadMoreForSelection(selectedRow: 0, totalCount: 0))
    }

    func testLoadMoreForScrollTriggersNearDocumentBottom() {
        XCTAssertFalse(EmailSidebarNavigationLogic.shouldTriggerLoadMoreForScroll(visibleMaxY: 500, documentHeight: 1000))
        XCTAssertTrue(EmailSidebarNavigationLogic.shouldTriggerLoadMoreForScroll(visibleMaxY: 850, documentHeight: 1000))
        XCTAssertTrue(EmailSidebarNavigationLogic.shouldTriggerLoadMoreForScroll(visibleMaxY: 1000, documentHeight: 1000))
        XCTAssertFalse(EmailSidebarNavigationLogic.shouldTriggerLoadMoreForScroll(visibleMaxY: 0, documentHeight: 0))
    }
}
