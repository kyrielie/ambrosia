// SPDX-License-Identifier: GPL-3.0-only
import CoreGraphics
import XCTest
@testable import Ambrosia

final class Phase2HIGLayoutTests: XCTestCase {

    // MARK: - U5-01: Storage footprint stacked bar width invariant

    func test_storageBarSegmentWidths_neverExceedsContainerWidth() {
        let totalWidth: CGFloat = 480
        let spacing: CGFloat = 2
        // Realistic library: 99.6% EPUBs + 5 tiny database/index segments
        let proportions = [0.996, 0.002, 0.0005, 0.0005, 0.0005, 0.0005]

        let widths = DataTab.storageBarSegmentWidths(
            proportions: proportions,
            totalWidth: totalWidth,
            spacing: spacing,
            minSegmentWidth: 4
        )

        XCTAssertEqual(widths.count, 6)
        let totalOccupied = widths.reduce(0, +) + spacing * CGFloat(widths.count - 1)
        XCTAssertLessThanOrEqual(totalOccupied, totalWidth + 0.001)
        XCTAssertTrue(widths.allSatisfy { $0 > 0 })
    }

    func test_storageBarSegmentWidths_handlesZeroAndNarrowWidthsSafely() {
        XCTAssertTrue(DataTab.storageBarSegmentWidths(proportions: [0, 0, 0], totalWidth: 400).isEmpty)
        XCTAssertTrue(DataTab.storageBarSegmentWidths(proportions: [1.0], totalWidth: 0).isEmpty)

        // Very narrow container where 6 segments * 4pt + 10pt spacing > container width
        let narrowWidth: CGFloat = 20
        let widths = DataTab.storageBarSegmentWidths(
            proportions: [0.5, 0.1, 0.1, 0.1, 0.1, 0.1],
            totalWidth: narrowWidth,
            spacing: 2,
            minSegmentWidth: 4
        )
        let totalOccupied = widths.reduce(0, +) + 2 * CGFloat(widths.count - 1)
        XCTAssertLessThanOrEqual(totalOccupied, narrowWidth + 0.001)
    }
}
