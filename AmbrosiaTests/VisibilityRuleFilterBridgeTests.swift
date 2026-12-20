// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class VisibilityRuleFilterBridgeTests: XCTestCase {

    func testConvertMapsSupportedFieldsAndOperators() {
        var expression = FilterExpression()
        expression.groups = [
            FilterGroup(rules: [
                FilterRule(field: .tag, op: .equals, value: "Major Character Death"),
                FilterRule(field: .authorName, op: .contains, value: "JaneDoe"),
                FilterRule(field: .series, op: .equals, value: "Dark AU"),
                FilterRule(field: .rating, op: .equals, value: "Explicit"),
                FilterRule(field: .warning, op: .equals, value: "Graphic Depictions Of Violence"),
                FilterRule(field: .firstRelationship, op: .equals, value: "A/B"),
                FilterRule(field: .title, op: .contains, value: "podfic")
            ])
        ]

        let result = VisibilityRuleFilterBridge.convert(expression)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.drafts.count, 7)
        XCTAssertEqual(result.drafts[0], .init(field: .tag, value: "Major Character Death", matchMode: .exact))
        XCTAssertEqual(result.drafts[1], .init(field: .author, value: "JaneDoe", matchMode: .contains))
        XCTAssertEqual(result.drafts[2], .init(field: .series, value: "Dark AU", matchMode: .exact))
        XCTAssertEqual(result.drafts[3], .init(field: .rating, value: "Explicit", matchMode: .exact))
        XCTAssertEqual(result.drafts[4], .init(field: .warning, value: "Graphic Depictions Of Violence", matchMode: .exact))
        XCTAssertEqual(result.drafts[5], .init(field: .tag, value: "A/B", matchMode: .exact))
        XCTAssertEqual(result.drafts[6], .init(field: .title, value: "podfic", matchMode: .contains))
    }

    func testConvertSkipsNegatedAndUnsupportedFieldsAndDeduplicates() {
        var expression = FilterExpression()
        expression.groups = [
            FilterGroup(rules: [
                FilterRule(field: .tag, op: .equals, value: "Angst"),
                FilterRule(field: .tag, op: .equals, value: "angst"),
                FilterRule(field: .tag, op: .notEquals, value: "Fluff"),
                FilterRule(field: .wordCountGT, op: .equals, value: "50000"),
                FilterRule(field: .rating, op: .ratingAtMost, value: "Mature")
            ])
        ]

        let result = VisibilityRuleFilterBridge.convert(expression)
        XCTAssertEqual(result.drafts.count, 1)
        XCTAssertEqual(result.drafts.first, .init(field: .tag, value: "Angst", matchMode: .exact))
        XCTAssertEqual(result.skippedCount, 3)
    }

    func testStandardVocabulariesMatchCanonicalAO3Enums() {
        XCTAssertEqual(VisibilityRuleFilterBridge.standardRatings, AO3Rating.allCases.map(\.rawValue))
        XCTAssertEqual(VisibilityRuleFilterBridge.standardWarnings, AO3Warning.allCases.map(\.rawValue))
        XCTAssertTrue(VisibilityRuleFilterBridge.standardWarnings.contains(AO3Warning.chooseNotTo.rawValue))
        XCTAssertEqual(AO3FacetField.fandom.tagRole, .fandom)
        XCTAssertEqual(AO3FacetField.relationship.tagRole, .relationship)
        XCTAssertNil(AO3FacetField.author.tagRole)
    }
}
