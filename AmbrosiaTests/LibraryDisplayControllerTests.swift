import XCTest
@testable import Ambrosia

@MainActor
final class LibraryDisplayControllerTests: XCTestCase {

    private var libraryURL: URL!
    private var session: LibrarySession!
    private var toolbarState: LibraryToolbarState!
    private var controller: LibraryDisplayController!
    private var savedShowSkippedCollection: Bool!
    private var savedGroupBySeries: Bool!
    private var savedGroupBySeriesDefault: Any?

    override func setUpWithError() throws {
        savedShowSkippedCollection = ReaderPreferences.shared.showSkippedCollection
        savedGroupBySeries = ReaderPreferences.shared.groupBySeries
        savedGroupBySeriesDefault = ReaderPreferences.shared.userDefaults.object(forKey: "groupBySeries")
        libraryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DisplayControllerTests-\(UUID().uuidString)")
        session = LibrarySession()
        toolbarState = LibraryToolbarState()
        controller = LibraryDisplayController(session: session, toolbarState: toolbarState)
    }

    override func tearDownWithError() throws {
        controller = nil
        toolbarState = nil
        session = nil
        libraryURL = nil
        ReaderPreferences.shared.showSkippedCollection = savedShowSkippedCollection
        ReaderPreferences.shared.groupBySeries = savedGroupBySeries
        if let savedGroupBySeriesDefault {
            ReaderPreferences.shared.userDefaults.set(savedGroupBySeriesDefault, forKey: "groupBySeries")
        } else {
            ReaderPreferences.shared.userDefaults.removeObject(forKey: "groupBySeries")
        }
    }

    func testInitialState() {
        XCTAssertTrue(controller.items.isEmpty)
        XCTAssertTrue(controller.books.isEmpty)
        XCTAssertEqual(controller.offsetState.currentPage, 0)
        XCTAssertFalse(controller.hasNextPage)
        XCTAssertFalse(controller.hasPreviousPage)
        XCTAssertNil(controller.selectedItemID)
        XCTAssertNil(controller.selectedBook)
        XCTAssertFalse(controller.isLoading)
        XCTAssertFalse(controller.didFinishFirstLoad)
    }

    func testPinnedCollectionMembershipKeepsItsCapturedValues() {
        session.collectionMembershipByName = ["Custom": [1]]
        session.explicitLikedIDs = [2]
        session.effectiveLikedIDs = [2]
        session.effectiveReadLaterIDs = [3]
        let pinned = session.pinnableCollectionMembership()

        session.collectionMembershipByName["Custom"] = [4]
        session.effectiveLikedIDs = [5]
        session.effectiveReadLaterIDs = [6]

        XCTAssertEqual(pinned["Custom"], [1])
        XCTAssertEqual(pinned["Liked"], [2])
        XCTAssertEqual(pinned["Read Later"], [3])
    }

    func testSelectionResolution() {
        let book1 = CalibreBook(
            id: 1,
            title: "First Book",
            series: nil,
            seriesIndex: nil,
            wordCount: 5000,
            kudos: 100,
            publishedDate: nil,
            publisher: nil,
            relativePath: "Author A/First Book (1)",
            authors: ["Author A"],
            tags: ["Fiction"],
            comment: nil
        )
        let item1 = LibraryItem.book(book1)

        // Inject selection when not in items
        controller.selectedItemID = item1.id
        XCTAssertNil(controller.selectedBook)
    }

    func testPageOffsetBounds() {
        XCTAssertEqual(controller.offsetState.currentPage, 0)
        XCTAssertFalse(controller.hasPreviousPage)

        // previousPage at 0 is a no-op
        controller.previousPage()
        XCTAssertEqual(controller.offsetState.currentPage, 0)
        XCTAssertFalse(controller.hasPreviousPage)
    }

    func testVisibilityPolicyDerivation() {
        toolbarState.groupBySeries = true
        ReaderPreferences.shared.showSkippedCollection = true

        let policy = controller.currentVisibilityPolicy
        XCTAssertTrue(policy.shouldGroupSeriesRows)
        XCTAssertTrue(policy.showSkippedCollection)
    }

    func testFilterRuleAddOrReplace() {
        let rule1 = FilterRule(field: .authorName, op: .equals, value: "Jane Austen")
        controller.addOrReplaceRule(rule1)

        XCTAssertTrue(toolbarState.filterExpression.hasCompleteRules)
        let rules = toolbarState.filterExpression.groups.flatMap(\.rules)
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules.first?.value, "Jane Austen")

        // Replace with new author
        let rule2 = FilterRule(field: .authorName, op: .equals, value: "Mary Shelley")
        controller.addOrReplaceRule(rule2)

        let updatedRules = toolbarState.filterExpression.groups.flatMap(\.rules)
        XCTAssertEqual(updatedRules.count, 1)
        XCTAssertEqual(updatedRules.first?.value, "Mary Shelley")
    }

    func testActiveFullTextPhraseExtraction() {
        toolbarState.searchText = "plain search"
        XCTAssertNil(controller.activeFullTextPhrase)

        toolbarState.searchText = "fulltext:exact phrase"
        XCTAssertEqual(controller.activeFullTextPhrase, "exact phrase")
    }

    func testBookStateDidChangeNotificationUpdatesBookStates() async {
        XCTAssertNil(controller.bookStates[42])

        NotificationCenter.default.post(
            name: .bookStateDidChange,
            object: nil,
            userInfo: ["calibreID": 42, "totalReadPercent": 0.0]
        )

        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(controller.bookStates[42]?.totalReadPercent, 0.0)

        NotificationCenter.default.post(
            name: .bookStateDidChange,
            object: nil,
            userInfo: ["calibreID": 42, "totalReadPercent": 0.45]
        )

        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(controller.bookStates[42]?.totalReadPercent, 0.45)
    }

    func testToolbarStateResetForNewLibraryRestoresIsAtDefaultView() {
        toolbarState.sortField = .wordCount
        toolbarState.ascending = false
        controller.addOrReplaceRule(FilterRule(field: .authorName, op: .equals, value: "Jane Austen"))
        XCTAssertFalse(toolbarState.isAtDefaultView)

        toolbarState.resetForNewLibrary()
        XCTAssertTrue(toolbarState.isAtDefaultView)
    }
}
