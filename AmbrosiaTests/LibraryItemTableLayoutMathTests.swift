// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class LibraryItemTableLayoutMathTests: XCTestCase {

    func testQuantizedWidthPrefersPositiveColumnWidthAndFloors() {
        XCTAssertEqual(
            LibraryItemTableLayoutMath.quantizedWidth(columnWidth: 512.8, contentWidth: 528.0),
            512
        )
    }

    func testQuantizedWidthFallsBackToContentWidthAndClampsToMinimum() {
        XCTAssertEqual(
            LibraryItemTableLayoutMath.quantizedWidth(columnWidth: 0, contentWidth: 420.9),
            420
        )
        XCTAssertEqual(
            LibraryItemTableLayoutMath.quantizedWidth(columnWidth: 120, contentWidth: 150),
            LibraryItemTableLayoutMath.minimumWidth
        )
        XCTAssertEqual(
            LibraryItemTableLayoutMath.quantizedWidth(columnWidth: .nan, contentWidth: 0),
            LibraryItemTableLayoutMath.minimumWidth
        )
    }

    func testShouldInvalidateHeightsDetectsAnyWidthDelta() {
        XCTAssertFalse(LibraryItemTableLayoutMath.shouldInvalidateHeights(previousWidth: 640, newWidth: 640))
        XCTAssertTrue(LibraryItemTableLayoutMath.shouldInvalidateHeights(previousWidth: 640, newWidth: 520))
        XCTAssertTrue(LibraryItemTableLayoutMath.shouldInvalidateHeights(previousWidth: 0, newWidth: 640))
    }
}
