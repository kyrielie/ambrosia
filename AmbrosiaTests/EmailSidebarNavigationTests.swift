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

    func testSteppedRowIndexClampsAndHandlesEmptyAndUnselectedStates() {
        XCTAssertNil(EmailSidebarNavigationLogic.steppedRowIndex(from: -1, delta: 1, totalCount: 0))
        XCTAssertEqual(EmailSidebarNavigationLogic.steppedRowIndex(from: -1, delta: 1, totalCount: 5), 0)
        XCTAssertEqual(EmailSidebarNavigationLogic.steppedRowIndex(from: -1, delta: -1, totalCount: 5), 4)
        XCTAssertEqual(EmailSidebarNavigationLogic.steppedRowIndex(from: 0, delta: -1, totalCount: 5), 0)
        XCTAssertEqual(EmailSidebarNavigationLogic.steppedRowIndex(from: 4, delta: 1, totalCount: 5), 4)
        XCTAssertEqual(EmailSidebarNavigationLogic.steppedRowIndex(from: 2, delta: 1, totalCount: 5), 3)
        XCTAssertEqual(EmailSidebarNavigationLogic.steppedRowIndex(from: 2, delta: -1, totalCount: 5), 1)
    }

    func testRowIndexContainingBookIDFindsStandaloneAndGroupedSeriesMember() {
        let b1 = CalibreBook(id: 1, title: "Standalone", relativePath: "a/1", authors: ["Author A"])
        let s1 = CalibreBook(id: 10, title: "Series Part 1", relativePath: "b/10", authors: ["Author B"])
        let s2 = CalibreBook(id: 11, title: "Series Part 2", relativePath: "b/11", authors: ["Author B"])
        let group = SeriesGroup(
            id: "series:my-series",
            seriesKey: "series:my-series",
            seriesName: "My Series",
            works: [s1, s2],
            allFandoms: [],
            allRelationships: [],
            allCharacters: [],
            allCategories: [],
            allWarnings: [],
            allRatings: [],
            allAdditionalTags: [],
            allTags: [],
            allAuthors: ["Author B"],
            allDescriptions: [],
            totalWordCount: 10000,
            chapterCurrentTotal: 2,
            chapterTotalTotal: 2,
            hasUnknownChapterTotal: false,
            earliestPublished: nil,
            latestUpdated: nil,
            workIndices: [1, 2],
            missingIndices: [],
            isComplete: true
        )
        let items: [Ambrosia.LibraryItem] = [.book(b1), .series(group)]

        XCTAssertEqual(EmailSidebarNavigationLogic.rowIndex(containingBookID: 1, in: items), 0)
        XCTAssertEqual(EmailSidebarNavigationLogic.rowIndex(containingBookID: 11, in: items), 1)
        XCTAssertNil(EmailSidebarNavigationLogic.rowIndex(containingBookID: 999, in: items))
    }
}
