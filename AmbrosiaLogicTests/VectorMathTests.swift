// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import XCTest

final class VectorMathTests: XCTestCase {

    func testEmptyVectorReturnsEmpty() {
        XCTAssertEqual(VectorMath.l2Normalize([]), [])
    }

    func testZeroVectorReturnsZeroVector() {
        XCTAssertEqual(VectorMath.l2Normalize([0, 0, 0]), [0, 0, 0])
    }

    func testUnitNormalizationProducesUnitLength() {
        let normalized = VectorMath.l2Normalize([3, 4])
        XCTAssertEqual(normalized.count, 2)
        XCTAssertEqual(normalized[0], 0.6, accuracy: 1e-5)
        XCTAssertEqual(normalized[1], 0.8, accuracy: 1e-5)
    }

    func testNegativeComponentsPreserveDirection() {
        let normalized = VectorMath.l2Normalize([-6, 8])
        XCTAssertEqual(normalized[0], -0.6, accuracy: 1e-5)
        XCTAssertEqual(normalized[1], 0.8, accuracy: 1e-5)
    }
}
