import AmbrosiaShared
import XCTest

final class LogicSmokeTests: XCTestCase {
    func testTypoDistanceDamerauLevenshtein() {
        XCTAssertEqual(TypoDistance.distance("harry", "harri"), 1)
        XCTAssertEqual(TypoDistance.distance("ab", "ba"), 1)
        XCTAssertEqual(TypoDistance.prefixDistance(query: "draco", candidate: "draco malfoy"), 0)
    }

    func testNormalizedSeriesName() {
        XCTAssertEqual(NormalizedSeriesName.key("The  Series"), NormalizedSeriesName.key("the series"))
    }
}
