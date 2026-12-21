import XCTest
@testable import Ambrosia

final class Pass8BlocklistResponsivenessAndSortTests: XCTestCase {

    func testFacetSortOrderIncludesAllFourOrdersAndSQLClauses() {
        XCTAssertEqual(
            FacetSortOrder.allCases,
            [.mostCommon, .leastCommon, .alphabetical, .reverseAlphabetical]
        )
        XCTAssertEqual(FacetSortOrder.mostCommon.displayName, "Most Common")
        XCTAssertEqual(FacetSortOrder.leastCommon.displayName, "Least Common")
        XCTAssertEqual(FacetSortOrder.alphabetical.displayName, "A to Z")
        XCTAssertEqual(FacetSortOrder.reverseAlphabetical.displayName, "Z to A")

        XCTAssertEqual(FacetSortOrder.mostCommon.sqlOrderClause, "cnt DESC, name COLLATE NOCASE ASC")
        XCTAssertEqual(FacetSortOrder.leastCommon.sqlOrderClause, "cnt ASC, name COLLATE NOCASE ASC")
        XCTAssertEqual(FacetSortOrder.alphabetical.sqlOrderClause, "name COLLATE NOCASE ASC, cnt DESC")
        XCTAssertEqual(FacetSortOrder.reverseAlphabetical.sqlOrderClause, "name COLLATE NOCASE DESC, cnt DESC")
    }
}
