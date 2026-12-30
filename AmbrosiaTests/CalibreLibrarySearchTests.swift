import XCTest
import SQLite
@testable import Ambrosia

/// Coverage for `whereClause(for:)`, `_bookCount`, and the `*Suggestions`
/// functions (`Ambrosia/Database/CalibreLibrarySearch.swift`), against the
/// real bundled Calibre fixture (`CalibreTestFixture`).
///
/// Every count/ordering assertion below was independently verified against
/// the actual fixture data (50 real books) by running the equivalent SQL
/// directly, not guessed -- the fixture is real extracted library data, not
/// synthetic rows with round numbers, so hardcoded expectations here are
/// pinned to what the data actually contains as of this checkout.
///
/// This is also the regression test for the "dead outer join" correction in
/// the test plan: `CalibreLibrarySearch.swift` (141 lines, read in full)
/// contains no `LEFT JOIN` anywhere -- every tag/author/series condition
/// already routes through `MatchingSubqueryBuilder`'s `EXISTS`/`NOT EXISTS`
/// shape. `testBookCountTagAndAuthorCombinedWithAND` pins that current,
/// correct behavior.
///
/// The fixture (118 CREATE TABLE/INDEX statements, 3153 INSERTs) is built
/// once for the whole class via class-level setUp/tearDown rather than per
/// test -- rebuilding it per test (the previous approach) took ~1.7-2.3s
/// per test, ~29s for this suite alone, all of it fixture-load time rather
/// than time in the code under test. Every test here is read-only against
/// `library` (bookCount/*Suggestions never mutate rows), so sharing one
/// instance across the class is safe. `CalibreLibrary` is an `actor`, so
/// even if the suite were ever made parallelizable, access would still be
/// serialized.
final class CalibreLibrarySearchTests: XCTestCase {

    nonisolated(unsafe) private static var library: CalibreLibrary!
    nonisolated(unsafe) private static var libraryRoot: URL!

    // swiftlint:disable:next static_over_final_class
    override class func setUp() {
        do {
            libraryRoot = try CalibreTestFixture.makeTempLibraryRoot()
            library = try CalibreLibrary(root: libraryRoot)
            let snapshots = try SuggestionSnapshotBuilder.buildSnapshots(calibreRoot: libraryRoot)
            library.suggestionStore.publish(
                tags: snapshots.tags,
                authors: snapshots.authors,
                series: snapshots.series,
                generation: library.suggestionStore.currentGeneration
            )
        } catch {
            XCTFail("Failed to build shared fixture: \(error)")
        }
    }

    // swiftlint:disable:next static_over_final_class
    override class func tearDown() {
        if let libraryRoot {
            try? FileManager.default.removeItem(at: libraryRoot)
        }
        library = nil
        libraryRoot = nil
    }

    private var library: CalibreLibrary { Self.library }

    private func emptyQuery(
        tagTerms: [String] = [],
        authorTerms: [String] = [],
        titleTerms: [String] = [],
        seriesTerms: [String] = []
    ) -> SearchQuery {
        SearchQuery(tagTerms: tagTerms, authorTerms: authorTerms, titleTerms: titleTerms, seriesTerms: seriesTerms, plainTerms: [])
    }

    // MARK: - whereClause(for:) / _bookCount: ftsMatchedIDs

    func testFtsMatchedIDsPresentAndEmptyProducesZeroEqualsOne() async throws {
        var query = emptyQuery()
        query.ftsMatchedIDs = []
        let count = await library.bookCount(query: query)
        XCTAssertEqual(count, 0)
    }

    func testFtsMatchedIDsPresentAndNonemptyUsesINClause() async throws {
        var query = emptyQuery()
        query.ftsMatchedIDs = [78982] // astolat's "Preservation", verified present in the fixture
        let count = await library.bookCount(query: query)
        XCTAssertEqual(count, 1)
    }

    // MARK: - whereClause(for:) term kinds, via _bookCount

    func testBookCountTagTermRoutesThroughMatchingSubqueryBuilder() async throws {
        let query = emptyQuery(tagTerms: ["fluff"])
        let count = await library.bookCount(query: query)
        XCTAssertEqual(count, 9)
    }

    func testBookCountAuthorTermRoutesThroughMatchingSubqueryBuilder() async throws {
        let query = emptyQuery(authorTerms: ["astolat"])
        let count = await library.bookCount(query: query)
        XCTAssertEqual(count, 1)
    }

    func testBookCountTitleTermUsesPlainLike() async throws {
        let query = emptyQuery(titleTerms: ["winter"])
        let count = await library.bookCount(query: query)
        XCTAssertEqual(count, 1)
    }

    func testBookCountSeriesTermRoutesThroughMatchingSubqueryBuilder() async throws {
        let query = emptyQuery(seriesTerms: ["tumblr"])
        let count = await library.bookCount(query: query)
        XCTAssertEqual(count, 1)
    }

    /// Pins the joined clause using AND (`whereClause`'s
    /// `clauses.joined(separator: " AND ")`), and is the current-correct-
    /// behavior regression test noted in the class doc comment above.
    func testBookCountTagAndAuthorCombinedWithAND() async throws {
        let query = emptyQuery(tagTerms: ["explicit"], authorTerms: ["astolat"])
        let count = await library.bookCount(query: query)
        XCTAssertEqual(count, 1) // astolat's one fixture book is tagged Explicit
    }

    func testBookCountNoTermsReturnsAllBooks() async throws {
        let query = emptyQuery()
        let count = await library.bookCount(query: query)
        XCTAssertEqual(count, 50)
    }

    // MARK: - tagMatches
    func testTagSuggestionsPrefixMatchAndFreqOrdering() async throws {
        let suggestions = (await library.tagMatches(prefix: "ang", limit: 8)).map(\.value)
        XCTAssertEqual(suggestions, [
            "Angst",
            "Fluff and Angst",
            "Light Angst",
            "Mild Angst",
            "Stan Pines Angst",
            "Aang (Avatar)",
            "Aang & Katara & Sokka (Avatar)",
            "Aang & Katara (Avatar)"
        ])
    }

    func testTagSuggestionsEmptyPrefixReturnsEmpty() async throws {
        let suggestions = (await library.tagMatches(prefix: "", limit: 8)).map(\.value)
        XCTAssertEqual(suggestions, [])
    }

    func testRelationshipTagInvertedOrderMatches() async throws {
        let suggestions = (await library.tagMatches(prefix: "tony/loki", limit: 8)).map(\.value)
        XCTAssertTrue(suggestions.contains("Loki/Tony Stark"))
    }

    func testRelationshipTagInvertedOrderSecondMatches() async throws {
        let suggestions = (await library.tagMatches(prefix: "harry/draco", limit: 8)).map(\.value)
        XCTAssertTrue(suggestions.contains("Draco Malfoy/Harry Potter"))
    }

    func testRelationshipAmpersandMatches() async throws {
        let suggestions = (await library.tagMatches(prefix: "zuko & toph", limit: 8)).map(\.value)
        XCTAssertTrue(suggestions.contains("Toph Beifong & Zuko"))
    }

    func testRelationshipDiacriticMatches() async throws {
        let suggestions = (await library.tagMatches(prefix: "padme/anakin", limit: 8)).map(\.value)
        XCTAssertTrue(suggestions.contains("Padmé Amidala/Anakin Skywalker"))
    }

    func testTagTypoMatches() async throws {
        let suggestions = (await library.tagMatches(prefix: "angts", limit: 8)).map(\.value)
        XCTAssertTrue(suggestions.contains("Angst"))
    }

    func testRelationshipTypoMatches() async throws {
        let suggestions = (await library.tagMatches(prefix: "hurt/comfrt", limit: 8)).map(\.value)
        XCTAssertTrue(suggestions.contains("Hurt/Comfort"))
    }

    // MARK: - authorMatches

    func testAuthorSuggestionsPrefixMatch() async throws {
        let suggestions = (await library.authorMatches(prefix: "ast", limit: 8)).map(\.value)
        XCTAssertEqual(suggestions, ["astolat", "EwNasty (BogDing)"])
    }

    func testAuthorTypoMatches() async throws {
        let suggestions = (await library.authorMatches(prefix: "astlat", limit: 8)).map(\.value)
        XCTAssertTrue(suggestions.contains("astolat"))
    }

    func testAuthorSuggestionsEmptyPrefixReturnsEmpty() async throws {
        let suggestions = (await library.authorMatches(prefix: "", limit: 8)).map(\.value)
        XCTAssertEqual(suggestions, [])
    }

    // MARK: - titleSuggestions

    func testTitleSuggestionsPrefixMatchAndLimit() async throws {
        let suggestions = await library.titleSuggestions(prefix: "the", limit: 3)
        XCTAssertEqual(suggestions, [
            "100 Drabble Tumblr Challenge: F8 OF THE DRABBLES",
            "blood in the cut",
            "I wanna see the sun rising anywhere but here"
        ])
    }

    func testTitleSuggestionsEmptyPrefixReturnsEmpty() async throws {
        let suggestions = await library.titleSuggestions(prefix: "", limit: 8)
        XCTAssertEqual(suggestions, [])
    }

    func testLikeMetacharactersDoNotMatchEverything() async throws {
        let tagSuggestions = (await library.tagMatches(prefix: "_", limit: 8)).map(\.value)
        XCTAssertFalse(tagSuggestions.contains("Angst"))
        XCTAssertTrue(tagSuggestions.contains("Community: hc_bingo"))

        let authorSuggestions = (await library.authorMatches(prefix: "_", limit: 8)).map(\.value)
        XCTAssertFalse(authorSuggestions.contains("astolat"))
        XCTAssertTrue(authorSuggestions.contains("aenor_llelo"))

        let titleSuggestions = await library.titleSuggestions(prefix: "_", limit: 8)
        XCTAssertEqual(titleSuggestions, [])
    }

    // MARK: - seriesMatches

    func testSeriesSuggestionsPrefixMatch() async throws {
        let suggestions = (await library.seriesMatches(prefix: "the", limit: 8)).map(\.value)
        XCTAssertEqual(suggestions, [
            "The White Clouds, Flying",
            "The Breeding Grounds",
            "The Cloudeaters",
            "The Write Stuff",
            "These Are Not Actual Stories - Outlines Of Fanfics That I Will Never Write",
            "echo through the stars - Kenfetti Week 2025",
            "In the Lonely Hour"
        ])
    }

    func testSeriesTypoMatches() async throws {
        let suggestions = (await library.seriesMatches(prefix: "lonly", limit: 8)).map(\.value)
        XCTAssertTrue(suggestions.contains("In the Lonely Hour"))
    }

    func testSeriesSuggestionsEmptyPrefixReturnsEmpty() async throws {
        let suggestions = (await library.seriesMatches(prefix: "", limit: 8)).map(\.value)
        XCTAssertEqual(suggestions, [])
    }
}
