// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Ambrosia

@Suite("ReaderSearchCoordinator")
struct ReaderSearchCoordinatorTests {

    @Test("countLiteralMatches is case- and diacritic-insensitive")
    func literalMatchCounting() {
        let text = "Cafe, café, and CAFE are all coffee shops."
        #expect(ReaderSearchCoordinator.countLiteralMatches(of: "cafe", in: text) == 3)
        #expect(ReaderSearchCoordinator.countLiteralMatches(of: "", in: text) == 0)
        #expect(ReaderSearchCoordinator.countLiteralMatches(of: "tea", in: text) == 0)
    }
}
