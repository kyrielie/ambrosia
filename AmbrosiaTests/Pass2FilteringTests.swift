// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

@MainActor
final class Pass2FilteringTests: XCTestCase {

    func testHydratePreservesRatingAtMostAndNonExactTagOps() {
        var expr = FilterExpression()
        expr.groups = [
            FilterGroup(rules: [
                FilterRule(field: .rating, op: .ratingAtMost, value: AO3Rating.teenAndUp.rawValue),
                FilterRule(field: .tag, op: .contains, value: "time loop"),
                FilterRule(field: .tag, op: .equals, value: "Angst")
            ], conjunction: .and)
        ]

        let state = AO3FilterPopupState(capturedDigest: "test")
        state.hydrate(from: expr) { _ in [.freeform] }

        XCTAssertNil(state.includedRating)
        XCTAssertTrue(state.includedFreeforms.contains("Angst"))
        XCTAssertEqual(state.passthroughRules.count, 2)

        let rebuilt = state.buildExpression()
        let allRules = rebuilt.groups.flatMap(\.rules)
        XCTAssertTrue(allRules.contains(where: { $0.field == .rating && $0.op == .ratingAtMost && $0.value == AO3Rating.teenAndUp.rawValue }))
        XCTAssertTrue(allRules.contains(where: { $0.field == .tag && $0.op == .contains && $0.value == "time loop" }))
    }

    func testHydratePreservesOrGroupConjunction() {
        var expr = FilterExpression()
        expr.groups = [
            FilterGroup(rules: [
                FilterRule(field: .tag, op: .equals, value: "Fluff"),
                FilterRule(field: .tag, op: .equals, value: "Humor")
            ], conjunction: .or)
        ]
        expr.groupConjunction = .and

        let state = AO3FilterPopupState(capturedDigest: "test")
        state.hydrate(from: expr) { _ in [.freeform] }

        XCTAssertEqual(state.passthroughGroups.count, 1)
        XCTAssertEqual(state.passthroughGroups.first?.conjunction, .or)

        let rebuilt = state.buildExpression()
        XCTAssertTrue(rebuilt.groups.contains(where: { $0.conjunction == .or && $0.rules.count == 2 }))
    }
}
