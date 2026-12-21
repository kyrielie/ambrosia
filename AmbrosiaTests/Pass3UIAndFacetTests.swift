// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class Pass3UIAndFacetTests: XCTestCase {

    func testFacetSortFieldDefaultOrdersAndDirectionToggle() {
        XCTAssertEqual(FacetSortField.count.defaultOrder, .mostCommon)
        XCTAssertEqual(FacetSortField.name.defaultOrder, .alphabetical)

        XCTAssertEqual(FacetSortOrder.mostCommon.field, .count)
        XCTAssertFalse(FacetSortOrder.mostCommon.isAscending)
        XCTAssertEqual(FacetSortOrder.mostCommon.toggledDirection(), .leastCommon)
        XCTAssertTrue(FacetSortOrder.leastCommon.isAscending)
        XCTAssertEqual(FacetSortOrder.leastCommon.toggledDirection(), .mostCommon)

        XCTAssertEqual(FacetSortOrder.alphabetical.field, .name)
        XCTAssertTrue(FacetSortOrder.alphabetical.isAscending)
        XCTAssertEqual(FacetSortOrder.alphabetical.toggledDirection(), .reverseAlphabetical)
        XCTAssertFalse(FacetSortOrder.reverseAlphabetical.isAscending)
        XCTAssertEqual(FacetSortOrder.reverseAlphabetical.toggledDirection(), .alphabetical)
    }
}
