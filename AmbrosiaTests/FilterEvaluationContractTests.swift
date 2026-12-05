import XCTest
@testable import Ambrosia

final class FilterEvaluationContractTests: XCTestCase {

    private var libraryRoot: URL!
    private var library: CalibreLibrary!
    private var metaDB: AmbrosiaMetaDB!

    override func setUpWithError() throws {
        libraryRoot = try CalibreTestFixture.makeTempLibraryRoot()
        library = try CalibreLibrary(root: libraryRoot)
        metaDB = try AmbrosiaMetaDB(libraryURL: libraryRoot)
    }

    override func tearDownWithError() throws {
        metaDB = nil
        library = nil
        if let libraryRoot {
            try? FileManager.default.removeItem(at: libraryRoot)
        }
        libraryRoot = nil
    }

    func testWordCountAndKudosLoneAndMixedRulesWithoutCustomColumns() async throws {
        // isSQLPageable must return false for numeric rules
        for field in [FilterField.wordCountGT, .wordCountLT, .kudosGT, .kudosLT] {
            var expr = FilterExpression()
            expr.groups = [FilterGroup(rules: [FilterRule(field: field, op: .equals, value: "100")], conjunction: .and)]
            XCTAssertFalse(expr.isSQLPageable, "\(field) must not be SQL-pageable")
        }

        let allBooks = try await library.fetchAllMatchingBooks(
            ids: nil,
            query: SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: []),
            sort: .title,
            ascending: true
        )
        XCTAssertGreaterThanOrEqual(allBooks.count, 3)

        let bookA = allBooks[0]
        let bookB = allBooks[1]
        let bookC = allBooks[2]

        // Lone wordCountGT with empty cache returns []
        var loneWC = FilterExpression()
        loneWC.groups = [FilterGroup(rules: [FilterRule(field: .wordCountGT, op: .equals, value: "5000")], conjunction: .and)]
        let builder = FilterBuilder(library: library, ftsLibrary: nil, metaDB: metaDB, tagExpansions: [:])
        let emptyWCResult = await builder.matchingIDs(expression: loneWC)
        XCTAssertTrue(emptyWCResult.calibreIDs.isEmpty)

        var recA = AO3MetadataRecord(
            storyURL: nil,
            workID: "1001",
            authors: [],
            kudosCount: 800,
            wordCount: 60_000,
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
        try await metaDB.writeAO3Metadata(recA, calibreID: bookA.id)

        var recB = recA
        recB.workID = "1002"
        recB.wordCount = 500
        recB.kudosCount = 100
        try await metaDB.writeAO3Metadata(recB, calibreID: bookB.id)

        // Non-AO3 bookC gets word_count via book_index
        try await metaDB.run(
            "INSERT OR REPLACE INTO book_index (calibre_id, word_count, title, indexed_at) VALUES (?, ?, ?, ?)",
            [Int64(bookC.id), Int64(15_000), bookC.title, Date().timeIntervalSince1970]
        )

        let wcMap = await metaDB.allAO3WordCounts()
        let kudosMap = await metaDB.allAO3Kudos()
        await library.updateAO3MetaCaches(
            wordCounts: wcMap,
            kudos: kudosMap,
            dates: [:],
            crossoverIDs: [],
            workIDs: [:]
        )

        // Lone wordCountGT > 5000 matches bookA and bookC
        let wcResult = await builder.matchingIDs(expression: loneWC)
        XCTAssertEqual(Set(wcResult.calibreIDs), [bookA.id, bookC.id])

        // Lone kudosGT > 500 matches bookA
        var loneKudos = FilterExpression()
        loneKudos.groups = [FilterGroup(rules: [FilterRule(field: .kudosGT, op: .equals, value: "500")], conjunction: .and)]
        let kudosResult = await builder.matchingIDs(expression: loneKudos)
        XCTAssertEqual(kudosResult.calibreIDs, [bookA.id])

        // AND group: title == bookC.title AND wordCountGT > 5000 -> [bookC.id]
        var andExpr = FilterExpression()
        andExpr.groups = [FilterGroup(rules: [
            FilterRule(field: .title, op: .equals, value: bookC.title),
            FilterRule(field: .wordCountGT, op: .equals, value: "5000")
        ], conjunction: .and)]
        let andResult = await builder.matchingIDs(expression: andExpr)
        XCTAssertEqual(andResult.calibreIDs, [bookC.id])

        // OR group: title == bookB.title OR wordCountGT > 5000 -> [bookA.id, bookB.id, bookC.id]
        var orExpr = FilterExpression()
        orExpr.groups = [FilterGroup(rules: [
            FilterRule(field: .title, op: .equals, value: bookB.title),
            FilterRule(field: .wordCountGT, op: .equals, value: "5000")
        ], conjunction: .or)]
        let orResult = await builder.matchingIDs(expression: orExpr)
        XCTAssertEqual(Set(orResult.calibreIDs), [bookA.id, bookB.id, bookC.id])
    }

    func testOrGroupWithWordCountAndKudosReturnsTrueUnion() async throws {
        let allBooks = try await library.fetchAllMatchingBooks(
            ids: nil,
            query: SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: []),
            sort: .title,
            ascending: true
        )
        XCTAssertGreaterThanOrEqual(allBooks.count, 3)

        let bookA = allBooks[0]
        let bookB = allBooks[1]
        let bookC = allBooks[2]

        await library.updateAO3MetaCaches(
            wordCounts: [bookA.id: 60_000, bookB.id: 500],
            kudos: [bookA.id: 800, bookB.id: 50],
            dates: [:],
            crossoverIDs: [],
            workIDs: [:]
        )

        let builder = FilterBuilder(library: library, ftsLibrary: nil, metaDB: metaDB, tagExpansions: [:])

        // [wordCountGT 50000 OR wordCountLT 1000] -> {bookA, bookB}
        var wcOrExpr = FilterExpression()
        wcOrExpr.groups = [FilterGroup(rules: [
            FilterRule(field: .wordCountGT, op: .equals, value: "50000"),
            FilterRule(field: .wordCountLT, op: .equals, value: "1000")
        ], conjunction: .or)]
        let wcOrResult = await builder.matchingIDs(expression: wcOrExpr)
        XCTAssertEqual(Set(wcOrResult.calibreIDs), [bookA.id, bookB.id])

        // [title equals bookC.title OR kudosGT 500] across FilterBuilder and FilterEvaluator
        var mixedOrExpr = FilterExpression()
        mixedOrExpr.groups = [FilterGroup(rules: [
            FilterRule(field: .title, op: .equals, value: bookC.title),
            FilterRule(field: .kudosGT, op: .equals, value: "500")
        ], conjunction: .or)]
        let mixedBuilderResult = await builder.matchingIDs(expression: mixedOrExpr)
        XCTAssertEqual(Set(mixedBuilderResult.calibreIDs), [bookA.id, bookC.id])

        let evaluator = FilterEvaluator(
            library: library,
            ftsLibrary: nil,
            metaDB: metaDB,
            collectionStore: nil
        )
        let evalOutput = await evaluator.evaluate(
            expression: mixedOrExpr,
            fulltextMap: [:]
        )
        XCTAssertEqual(Set(evalOutput?.result.calibreIDs ?? []), [bookA.id, bookC.id])

        // Two groups joined by groupConjunction = .or
        var twoGroupOr = FilterExpression()
        twoGroupOr.groupConjunction = .or
        twoGroupOr.groups = [
            FilterGroup(rules: [FilterRule(field: .wordCountGT, op: .equals, value: "50000")], conjunction: .and),
            FilterGroup(rules: [FilterRule(field: .title, op: .equals, value: bookC.title)], conjunction: .and)
        ]
        let twoGroupResult = await builder.matchingIDs(expression: twoGroupOr)
        XCTAssertEqual(Set(twoGroupResult.calibreIDs), [bookA.id, bookC.id])
    }

    func testFetchAllMatchingBooksWithKudosSortDoesNotFail() async throws {
        let books = try await library.fetchAllMatchingBooks(
            ids: nil,
            query: SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: []),
            sort: .kudos,
            ascending: false
        )
        XCTAssertFalse(books.isEmpty)
    }

    func testFilterResultReloadTokenEqualityAndDistinction() {
        let resA = FilterResult(calibreIDs: [1, 2, 3], totalCount: 3, isSQLBacked: false)
        let resB = FilterResult(calibreIDs: [1, 2, 3], totalCount: 99, isSQLBacked: false)
        XCTAssertEqual(resA.reloadToken, resB.reloadToken)

        let sql = FilterResult(calibreIDs: [1, 2, 3], totalCount: 3, isSQLBacked: true)
        XCTAssertNotEqual(resA.reloadToken, sql.reloadToken)

        let reordered = FilterResult(calibreIDs: [3, 2, 1], totalCount: 3, isSQLBacked: false)
        XCTAssertNotEqual(resA.reloadToken, reordered.reloadToken)

        let id1 = FilterResult(calibreIDs: [1], totalCount: 1, isSQLBacked: false)
        let id257 = FilterResult(calibreIDs: [257], totalCount: 1, isSQLBacked: false)
        XCTAssertNotEqual(id1.reloadToken, id257.reloadToken)
    }
}
