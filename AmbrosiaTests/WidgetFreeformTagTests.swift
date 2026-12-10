import Foundation
import XCTest
@testable import Ambrosia

final class WidgetFreeformTagTests: XCTestCase {
    @MainActor
    func testFilterFreeformTagsModesAndBlockedExclusion() {
        let raw: [(tag: String, count: Int)] = [
            ("Slow Burn", 12),
            ("Mutual Pining", 4),
            ("Author Was Sleep Deprived When Writing This", 1),
            ("Blocked Trope", 9),
            ("Fluff", 2)
        ]

        let popular = WidgetSnapshotWriter.filterFreeformTags(
            raw,
            mode: .popular,
            blockedTags: ["blocked trope"],
            libraryHash: "lib1"
        )
        XCTAssertEqual(popular.map(\.tag), ["Slow Burn", "Mutual Pining"])

        let deepCuts = WidgetSnapshotWriter.filterFreeformTags(
            raw,
            mode: .deepCuts,
            blockedTags: ["blocked trope"],
            libraryHash: "lib1"
        )
        XCTAssertEqual(deepCuts.map(\.tag), ["Author Was Sleep Deprived When Writing This", "Fluff"])

        let underFive = WidgetSnapshotWriter.filterFreeformTags(
            raw,
            mode: .customMaxWorks,
            blockedTags: ["blocked trope"],
            libraryHash: "lib1",
            customMaxWorks: 5
        )
        XCTAssertEqual(
            underFive.map(\.tag),
            ["Mutual Pining", "Author Was Sleep Deprived When Writing This", "Fluff"]
        )
    }

    @MainActor
    func testDeepLinkParsesTagSearchRoute() throws {
        let url = try XCTUnwrap(URL(string: "ambrosia://search?library=h1&tag=Mutual%20Pining"))
        let route = DeepLinkRouter.parse(url)
        XCTAssertEqual(route, .search(libraryHash: "h1", tag: "Mutual Pining"))
    }
}
