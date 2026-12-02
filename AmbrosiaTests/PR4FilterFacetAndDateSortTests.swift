import XCTest
@testable import Ambrosia

final class PR4FilterFacetAndDateSortTests: XCTestCase {

    private func permissiveVisibility() -> LibraryVisibilityPolicy {
        LibraryVisibilityPolicy(
            showSkippedCollection: true,
            shouldGroupSeriesRows: false,
            hideNonAO3PublisherBooks: false,
            hideAnthologyBooks: false,
            hideDuplicateBooks: false,
            skippedIDs: [],
            seriesOrMergedIDs: [],
            ao3PublisherIDs: [],
            anthologyIDs: [],
            duplicateLoserIDs: []
        )
    }

    func testLibraryFilterDebugDistinguishesAndVsOrAndScopedMatchModes() {
        let ruleA = FilterRule(field: .title, op: .contains, value: "Wolf")
        let ruleB = FilterRule(field: .tag, op: .equals, value: "Angst")

        var andExpr = FilterExpression()
        andExpr.groups = [FilterGroup(rules: [ruleA, ruleB], conjunction: .and)]

        var orExpr = FilterExpression()
        orExpr.groups = [FilterGroup(rules: [ruleA, ruleB], conjunction: .or)]

        XCTAssertNotEqual(
            LibraryFilterDebug.summary(expression: andExpr),
            LibraryFilterDebug.summary(expression: orExpr)
        )

        let exactQuery = SearchQueryParser.parse("tag:=Angst")
        let containsQuery = SearchQueryParser.parse("tag:Angst")
        XCTAssertNotEqual(
            LibraryFilterDebug.summary(query: exactQuery),
            LibraryFilterDebug.summary(query: containsQuery)
        )
        XCTAssertNotEqual(
            QueryDigestBuilder.digest(query: exactQuery),
            QueryDigestBuilder.digest(query: containsQuery)
        )
    }

    func testMixedPhaseOrGroupReturnsTrueUnion() async throws {
        let root = try CalibreTestFixture.makeTempLibraryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let metaDB = try AmbrosiaMetaDB(libraryURL: root)
        let library = try CalibreLibrary(root: root)
        let allIDs = await library.allCalibreIDs().sorted()
        guard allIDs.count >= 2 else {
            XCTFail("Expected at least 2 books in fixture")
            return
        }
        let b1 = allIDs[0]
        let b2 = allIDs[1]

        let builder = FilterBuilder(library: library, ftsLibrary: nil, metaDB: metaDB)
        var crossoverOrStatus = FilterExpression()
        crossoverOrStatus.groups = [
            FilterGroup(rules: [
                FilterRule(field: .crossover, op: .equals, value: "true"),
                FilterRule(field: .status, op: .equals, value: "Complete")
            ], conjunction: .or)
        ]
        let mixedResult = await builder.matchingIDs(
            expression: crossoverOrStatus,
            statusMap: [AO3CompletionStatus.complete: [b2]],
            crossoverMap: [b1]
        )
        XCTAssertEqual(Set(mixedResult.calibreIDs), Set([b1, b2]))

        // Mix SQL title rule + in-memory collection rule under .or
        let books = await library.booksForIDs([b1])
        let titleWord = books.first?.title.split(separator: " ").first.map(String.init) ?? ""
        var sqlOrCollection = FilterExpression()
        sqlOrCollection.groups = [
            FilterGroup(rules: [
                FilterRule(field: .title, op: .contains, value: titleWord),
                FilterRule(field: .collection, op: .equals, value: "CustomCol")
            ], conjunction: .or)
        ]
        let unionResult = await builder.matchingIDs(
            expression: sqlOrCollection,
            collectionMap: ["CustomCol": [b2]]
        )
        XCTAssertTrue(Set(unionResult.calibreIDs).isSuperset(of: [b1, b2]))
    }

    func testDateSortedPageOrdersGloballyAcrossPagesByAO3UpdatedDate() async throws {
        let root = try CalibreTestFixture.makeTempLibraryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let library = try CalibreLibrary(root: root)
        let allIDs = await library.allCalibreIDs().sorted()
        guard allIDs.count >= 4 else {
            XCTFail("Expected at least 4 books in fixture")
            return
        }
        let id1 = allIDs[0]
        let id2 = allIDs[1]
        let id3 = allIDs[2]
        let id4 = allIDs[3]

        await library.updateAO3MetaCaches(
            wordCounts: [:],
            kudos: [:],
            dates: [
                id1: (published: "2025-01-01", updated: "2025-04-01"),
                id2: (published: "2025-01-01", updated: "2025-03-01"),
                id3: (published: "2025-01-01", updated: "2025-02-01"),
                id4: (published: "2025-01-01", updated: "2025-01-01")
            ],
            crossoverIDs: [],
            workIDs: [:]
        )

        let emptyQuery = SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: [])
        let pq = CalibreLibrary.PageQuery(
            query: emptyQuery,
            filter: nil,
            restrictIDs: [id1, id2, id3, id4],
            visibility: permissiveVisibility(),
            filterTagExpansions: [:],
            visibilityVersion: 0,
            pinnedCollectionVersion: 0
        )

        let page1 = await library.dateSortedPage(offset: 0, limit: 2, field: SortField.updated, ascending: false, pq)
        let page2 = await library.dateSortedPage(offset: 2, limit: 2, field: SortField.updated, ascending: false, pq)

        XCTAssertEqual(page1.page.map(\.id), [id1, id2])
        XCTAssertTrue(page1.hasMore)
        XCTAssertEqual(page2.page.map(\.id), [id3, id4])
        XCTAssertFalse(page2.hasMore)
    }

    @MainActor
    func testAO3FilterFacetControllerIsolatesLibrariesAcrossOpen() async throws {
        let rootA = try CalibreTestFixture.makeTempLibraryRoot()
        let libA = try CalibreLibrary(root: rootA)
        let bookA = await libA.allCalibreIDs().sorted()[0]
        let metaA = try AmbrosiaMetaDB(libraryURL: rootA)
        try await metaA.insert(
            AO3MetadataRecord(
                storyURL: nil, workID: "1", authors: [], kudosCount: 5, wordCount: 15000,
                chapterCurrent: 1, chapterTotal: 1, isComplete: true, language: "English",
                publishedDate: "2025-01-01", updatedDate: "2025-01-01",
                fandoms: ["FandomA"], relationships: [], characters: [], additionalTags: [],
                categories: [], ao3Collections: [], series: [], rating: "General Audiences",
                warnings: [], extractedAt: "2025-01-01T00:00:00Z", isRestricted: nil
            ),
            calibreID: bookA
        )

        let rootB = try CalibreTestFixture.makeTempLibraryRoot()
        let libB = try CalibreLibrary(root: rootB)
        let bookB = await libB.allCalibreIDs().sorted()[0]
        let metaB = try AmbrosiaMetaDB(libraryURL: rootB)
        try await metaB.insert(
            AO3MetadataRecord(
                storyURL: nil, workID: "2", authors: [], kudosCount: 5, wordCount: 5000,
                chapterCurrent: 1, chapterTotal: 1, isComplete: true, language: "English",
                publishedDate: "2025-01-01", updatedDate: "2025-01-01",
                fandoms: ["FandomB"], relationships: [], characters: [], additionalTags: [],
                categories: [], ao3Collections: [], series: [], rating: "Explicit",
                warnings: [], extractedAt: "2025-01-01T00:00:00Z", isRestricted: nil
            ),
            calibreID: bookB
        )

        let session = LibrarySession()
        await session.open(url: rootA)
        let toolbarState = LibraryToolbarState()
        let state = AO3FilterPopupState(capturedDigest: "")
        if let openedLibA = session.library, let openedDbA = session.metaDB {
            let ctrlA = await AO3FilterFacetController.make(
                toolbarState: toolbarState, metaDB: openedDbA, library: openedLibA,
                ftsLibrary: nil, collectionStore: session.collectionStore, session: session
            )
            let facetsA = await ctrlA.topFacets(for: .fandom, state: state, limit: 10, visibilityVersion: 0)
            XCTAssertEqual(facetsA.map(\.name), ["FandomA"])
        }

        await session.open(url: rootB)
        if let openedLibB = session.library, let openedDbB = session.metaDB {
            let ctrlB = await AO3FilterFacetController.make(
                toolbarState: toolbarState, metaDB: openedDbB, library: openedLibB,
                ftsLibrary: nil, collectionStore: session.collectionStore, session: session
            )
            let facetsB = await ctrlB.topFacets(for: .fandom, state: state, limit: 10, visibilityVersion: 0)
            XCTAssertEqual(facetsB.map(\.name), ["FandomB"])
        }
        session.close()
        try? await Task.sleep(nanoseconds: 500_000_000)
        try? FileManager.default.removeItem(at: rootA)
        try? FileManager.default.removeItem(at: rootB)
    }
}
