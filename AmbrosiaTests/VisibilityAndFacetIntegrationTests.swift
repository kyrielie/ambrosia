import XCTest
@testable import Ambrosia

@MainActor
final class VisibilityAndFacetIntegrationTests: XCTestCase {

    private var libraryRoot: URL!
    private var session: LibrarySession!
    private var savedHideBlockedBooks: Bool!
    private var savedKeepInteractedWorksVisible: Bool!

    override func setUpWithError() throws {
        savedHideBlockedBooks = ReaderPreferences.shared.hideBlockedBooks
        savedKeepInteractedWorksVisible = ReaderPreferences.shared.keepInteractedWorksVisible
        libraryRoot = try CalibreTestFixture.makeTempLibraryRoot()
        session = LibrarySession()
    }

    override func tearDownWithError() throws {
        session?.close()
        session = nil
        if let libraryRoot {
            try? FileManager.default.removeItem(at: libraryRoot)
        }
        libraryRoot = nil
        ReaderPreferences.shared.hideBlockedBooks = savedHideBlockedBooks
        ReaderPreferences.shared.keepInteractedWorksVisible = savedKeepInteractedWorksVisible
    }

    func testRecomputeBlockedIDsMatchesRuleEngineAndRespectsProtection() async throws {
        await session.open(url: libraryRoot)
        let library = try XCTUnwrap(session.library)
        let metaDB = try XCTUnwrap(session.metaDB)

        let allBooks = try await library.fetchAllMatchingBooks(
            ids: nil,
            query: SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: []),
            sort: .title,
            ascending: true
        )
        XCTAssertGreaterThanOrEqual(allBooks.count, 4)

        let workTarget = allBooks[0]
        let allIDs = allBooks.map(\.id)
        let authorsByID = try await library.authorsInternal(for: allIDs)
        let tagsByID = try await library.tagsInternal(for: allIDs)

        let authorTarget = try XCTUnwrap(allBooks.first { !(authorsByID[$0.id]?.isEmpty ?? true) })
        let authorName = try XCTUnwrap(authorsByID[authorTarget.id]?.first)

        let tagTarget = try XCTUnwrap(allBooks.first { !(tagsByID[$0.id]?.isEmpty ?? true) })
        let tagName = try XCTUnwrap(tagsByID[tagTarget.id]?.first)

        let seriesTarget = try XCTUnwrap(allBooks.first { $0.series != nil && !($0.series?.isEmpty ?? true) })
        let seriesName = try XCTUnwrap(seriesTarget.series)

        // Insert explicit ao3_metadata with a synthetic workID for workTarget
        let ao3Record = AO3MetadataRecord(
            storyURL: nil,
            workID: "999001",
            authors: [],
            kudosCount: nil,
            wordCount: nil,
            chapterCurrent: nil,
            chapterTotal: nil,
            isComplete: true,
            language: nil,
            publishedDate: nil,
            updatedDate: nil,
            fandoms: [],
            relationships: [],
            characters: [],
            additionalTags: [],
            categories: [],
            ao3Collections: [],
            series: [],
            rating: nil,
            warnings: [],
            extractedAt: "",
            isRestricted: nil
        )
        try await metaDB.writeAO3Metadata(ao3Record, calibreID: workTarget.id)

        ReaderPreferences.shared.hideBlockedBooks = true
        ReaderPreferences.shared.keepInteractedWorksVisible = false

        // 1. .workID rule in isolation
        let workRule = try await metaDB.addVisibilityRule(ruleType: .block, field: .workID, value: "999001")
        await session.refreshVisibilityRules()
        XCTAssertEqual(session.cachedBlockedIDs, [workTarget.id])
        try await metaDB.deleteVisibilityRule(id: workRule.id)

        // 2. .author rule in isolation
        let authorRule = try await metaDB.addVisibilityRule(ruleType: .block, field: .author, value: authorName)
        await session.refreshVisibilityRules()
        XCTAssertTrue(session.cachedBlockedIDs.contains(authorTarget.id))
        try await metaDB.deleteVisibilityRule(id: authorRule.id)

        // 3. .tag rule in isolation
        let tagRule = try await metaDB.addVisibilityRule(ruleType: .block, field: .tag, value: tagName)
        await session.refreshVisibilityRules()
        XCTAssertTrue(session.cachedBlockedIDs.contains(tagTarget.id))
        try await metaDB.deleteVisibilityRule(id: tagRule.id)

        // 4. .series rule in isolation (Calibre-only book.series fallback)
        let seriesRule = try await metaDB.addVisibilityRule(ruleType: .block, field: .series, value: seriesName)
        await session.refreshVisibilityRules()
        XCTAssertTrue(session.cachedBlockedIDs.contains(seriesTarget.id))
        try await metaDB.deleteVisibilityRule(id: seriesRule.id)

        // 5. keepInteractedWorksVisible protects liked / read-later works
        _ = try await metaDB.addVisibilityRule(ruleType: .block, field: .workID, value: "999001")
        try await session.collectionStore?.setLiked(calibreIDs: [workTarget.id], liked: true)
        ReaderPreferences.shared.keepInteractedWorksVisible = true
        await session.refreshCollectionSnapshots()
        await session.refreshVisibilityRules()

        XCTAssertFalse(session.cachedBlockedIDs.contains(workTarget.id))
    }

    func testAO3FilterFacetControllerExcludesBlockedBooksWhenUnconstrained() async throws {
        await session.open(url: libraryRoot)
        let library = try XCTUnwrap(session.library)
        let metaDB = try XCTUnwrap(session.metaDB)

        let allBooks = try await library.fetchAllMatchingBooks(
            ids: nil,
            query: SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: []),
            sort: .title,
            ascending: true
        )
        XCTAssertGreaterThanOrEqual(allBooks.count, 2)

        var recAllowed = AO3MetadataRecord(
            storyURL: nil, workID: "777001", authors: [], kudosCount: nil, wordCount: nil,
            chapterCurrent: nil, chapterTotal: nil, isComplete: true, language: nil,
            publishedDate: nil, updatedDate: nil, fandoms: ["AllowedFandom"], relationships: [],
            characters: [], additionalTags: [], categories: [], ao3Collections: [],
            series: [], rating: nil, warnings: [], extractedAt: "", isRestricted: nil
        )
        try await metaDB.writeAO3Metadata(recAllowed, calibreID: allBooks[0].id)
        try await metaDB.writeBookTags(recAllowed, calibreID: allBooks[0].id)

        recAllowed.workID = "777002"
        recAllowed.fandoms = ["BlockedFandom"]
        try await metaDB.writeAO3Metadata(recAllowed, calibreID: allBooks[1].id)
        try await metaDB.writeBookTags(recAllowed, calibreID: allBooks[1].id)

        _ = try await metaDB.addVisibilityRule(ruleType: .block, field: .tag, value: "BlockedFandom")
        ReaderPreferences.shared.hideBlockedBooks = true
        await session.refreshVisibilityRules()

        let toolbarState = LibraryToolbarState()
        let popupState = AO3FilterPopupState(capturedDigest: "")

        let ctrlHidden = await AO3FilterFacetController.make(
            toolbarState: toolbarState, metaDB: metaDB, library: library,
            ftsLibrary: nil, collectionStore: session.collectionStore, session: session
        )
        let facetsHidden = await ctrlHidden.topFacets(
            for: .fandom, state: popupState, limit: 20, visibilityVersion: session.visibilityVersion
        )
        XCTAssertTrue(facetsHidden.contains { $0.name == "AllowedFandom" })
        XCTAssertFalse(facetsHidden.contains { $0.name == "BlockedFandom" })

        ReaderPreferences.shared.hideBlockedBooks = false
        let ctrlShown = await AO3FilterFacetController.make(
            toolbarState: toolbarState, metaDB: metaDB, library: library,
            ftsLibrary: nil, collectionStore: session.collectionStore, session: session
        )
        let facetsShown = await ctrlShown.topFacets(
            for: .fandom, state: popupState, limit: 20, visibilityVersion: session.visibilityVersion
        )
        XCTAssertTrue(facetsShown.contains { $0.name == "AllowedFandom" })
        XCTAssertTrue(facetsShown.contains { $0.name == "BlockedFandom" })
    }
}
