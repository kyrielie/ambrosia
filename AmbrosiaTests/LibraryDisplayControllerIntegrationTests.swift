import XCTest
@testable import Ambrosia

@MainActor
final class LibraryDisplayControllerIntegrationTests: XCTestCase {

    private var libraryRoot: URL!
    private var session: LibrarySession!
    private var toolbarState: LibraryToolbarState!
    private var controller: LibraryDisplayController!
    private var savedShowSkippedCollection: Bool!
    private var savedGroupBySeries: Bool!
    private var savedGroupBySeriesDefault: Any?
    private var savedHideBlockedBooks: Bool!
    private var savedKeepInteractedWorksVisible: Bool!

    override func setUpWithError() throws {
        savedShowSkippedCollection = ReaderPreferences.shared.showSkippedCollection
        savedGroupBySeries = ReaderPreferences.shared.groupBySeries
        savedGroupBySeriesDefault = ReaderPreferences.shared.userDefaults.object(forKey: "groupBySeries")
        savedHideBlockedBooks = ReaderPreferences.shared.hideBlockedBooks
        savedKeepInteractedWorksVisible = ReaderPreferences.shared.keepInteractedWorksVisible

        libraryRoot = try CalibreTestFixture.makeTempLibraryRoot()
        session = LibrarySession()
        toolbarState = LibraryToolbarState()
        toolbarState.groupBySeries = false
        controller = LibraryDisplayController(session: session, toolbarState: toolbarState)
    }

    override func tearDownWithError() throws {
        controller = nil
        toolbarState = nil
        session?.close()
        session = nil
        if let libraryRoot {
            try? FileManager.default.removeItem(at: libraryRoot)
        }
        libraryRoot = nil
        ReaderPreferences.shared.showSkippedCollection = savedShowSkippedCollection
        ReaderPreferences.shared.groupBySeries = savedGroupBySeries
        ReaderPreferences.shared.hideBlockedBooks = savedHideBlockedBooks
        ReaderPreferences.shared.keepInteractedWorksVisible = savedKeepInteractedWorksVisible
        if let savedGroupBySeriesDefault {
            ReaderPreferences.shared.userDefaults.set(savedGroupBySeriesDefault, forKey: "groupBySeries")
        } else {
            ReaderPreferences.shared.userDefaults.removeObject(forKey: "groupBySeries")
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 5.0,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Timed out waiting for condition")
    }

    func testLoadPageNextAndPreviousPage() async throws {
        await session.open(url: libraryRoot)
        _ = controller.scheduleLoadPage()
        try await waitUntil { !self.controller.isLoading && !self.controller.items.isEmpty }

        let page0IDs = controller.items.map(\.id)
        XCTAssertFalse(page0IDs.isEmpty)
        XCTAssertEqual(controller.offsetState.currentPage, 0)

        XCTAssertTrue(controller.hasNextPage)
        controller.nextPage()
        try await waitUntil {
            !self.controller.isLoading && self.controller.offsetState.currentPage == 1 && !self.controller.items.isEmpty
        }
        let page1IDs = controller.items.map(\.id)
        XCTAssertFalse(page1IDs.isEmpty)
        XCTAssertNotEqual(page0IDs, page1IDs)

        controller.previousPage()
        try await waitUntil {
            !self.controller.isLoading && self.controller.offsetState.currentPage == 0 && self.controller.items.map(\.id) == page0IDs
        }
        XCTAssertEqual(controller.items.map(\.id), page0IDs)
    }

    func testApplyAndClearFilterUpdatesItemsAndTotalCount() async throws {
        await session.open(url: libraryRoot)
        _ = controller.scheduleLoadPage()
        try await waitUntil { !self.controller.isLoading && !self.controller.items.isEmpty }

        let fullCount = controller.items.count
        let firstTitle = try XCTUnwrap(controller.books.first?.title)

        controller.addOrReplaceRule(FilterRule(field: .title, op: .equals, value: firstTitle))
        try await waitUntil {
            !self.controller.isLoading && self.toolbarState.activeFilterResult?.totalCount != nil
        }

        let filteredCount = try XCTUnwrap(toolbarState.activeFilterResult?.totalCount)
        XCTAssertLessThan(filteredCount, fullCount)
        XCTAssertTrue(controller.books.contains { $0.title == firstTitle })

        let ruleID = try XCTUnwrap(toolbarState.filterExpression.groups.first?.rules.first?.id)
        controller.removeRule(id: ruleID)
        try await waitUntil {
            !self.controller.isLoading && self.toolbarState.activeFilterResult == nil && self.controller.items.count == fullCount
        }
        XCTAssertEqual(controller.items.count, fullCount)
    }

    func testTogglingHideBlockedBooksAndKeepInteractedReloadsActivePage() async throws {
        await session.open(url: libraryRoot)
        let library = try XCTUnwrap(session.library)
        let metaDB = try XCTUnwrap(session.metaDB)

        controller.scheduleLoadPage()
        try await waitUntil { !self.controller.isLoading && !self.controller.items.isEmpty }

        let targetBook = try XCTUnwrap(controller.books.first)
        var ao3Record = AO3MetadataRecord(
            storyURL: nil, workID: "888001", authors: [], kudosCount: nil, wordCount: nil,
            chapterCurrent: nil, chapterTotal: nil, isComplete: true, language: nil,
            publishedDate: nil, updatedDate: nil, fandoms: [], relationships: [],
            characters: [], additionalTags: [], categories: [], ao3Collections: [],
            series: [], rating: nil, warnings: [], extractedAt: "", isRestricted: nil
        )
        ao3Record.workID = "888001"
        try await metaDB.writeAO3Metadata(ao3Record, calibreID: targetBook.id)
        _ = try await metaDB.addVisibilityRule(ruleType: .block, field: .workID, value: "888001")

        ReaderPreferences.shared.hideBlockedBooks = true
        ReaderPreferences.shared.keepInteractedWorksVisible = true
        await session.refreshVisibilityRules()

        try await waitUntil {
            !self.controller.isLoading && !self.controller.books.contains { $0.id == targetBook.id }
        }
        XCTAssertFalse(controller.books.contains { $0.id == targetBook.id })

        // Flip hideBlockedBooks = false without manually calling scheduleLoadPage()
        ReaderPreferences.shared.hideBlockedBooks = false
        try await waitUntil {
            !self.controller.isLoading && self.controller.books.contains { $0.id == targetBook.id }
        }
        XCTAssertTrue(controller.books.contains { $0.id == targetBook.id })

        // Like the blocked book, re-enable hideBlockedBooks = true, then flip keepInteractedWorksVisible true -> false
        try await session.collectionStore?.setLiked(calibreIDs: [targetBook.id], liked: true)
        await session.refreshCollectionSnapshots()
        ReaderPreferences.shared.hideBlockedBooks = true
        await session.refreshVisibilityRules()
        try await waitUntil {
            !self.controller.isLoading && self.controller.books.contains { $0.id == targetBook.id }
        }

        ReaderPreferences.shared.keepInteractedWorksVisible = false
        try await waitUntil {
            !self.controller.isLoading && !self.controller.books.contains { $0.id == targetBook.id }
        }
        XCTAssertFalse(controller.books.contains { $0.id == targetBook.id })

        // Verify GroupAwareCountCacheKey differs when visibilitySignature differs on hideBlockedBooks
        var visHidden = LibraryVisibilityPolicy.allowAll
        visHidden.hideBlockedBooks = true
        let visShown = LibraryVisibilityPolicy.allowAll
        let key1 = GroupAwareCountCacheKey(
            querySignature: "", filterSignature: "", tagExpansionsDigest: "",
            visibilityVersion: 1, visibilitySignature: visHidden.cacheSignature
        )
        let key2 = GroupAwareCountCacheKey(
            querySignature: "", filterSignature: "", tagExpansionsDigest: "",
            visibilityVersion: 1, visibilitySignature: visShown.cacheSignature
        )
        XCTAssertNotEqual(key1, key2)
        _ = library
    }
}
