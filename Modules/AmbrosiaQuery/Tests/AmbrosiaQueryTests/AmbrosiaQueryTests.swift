// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaQuery
import Foundation
import Testing

@Suite("AmbrosiaQuery")
struct AmbrosiaQueryTests {

    @Test("QueryTagClassification routes ratings, warnings, categories, and regular tags")
    func tagClassificationRouting() {
        #expect(QueryTagClassification.classify("Mature") == .rating)
        #expect(QueryTagClassification.classify("Mature").filterField == .rating)
        #expect(QueryTagClassification.classify("Major Character Death") == .warning)
        #expect(QueryTagClassification.classify("Major Character Death").filterField == .warning)
        #expect(QueryTagClassification.classify("M/M") == .category)
        #expect(QueryTagClassification.classify("M/M").filterField == .category)
        #expect(QueryTagClassification.classify("Slow Burn") == .regular)
        #expect(QueryTagClassification.classify("Slow Burn").filterField == .tag)
    }

    @Test("SearchQueryParser parses tag, author, exclusion, and status tokens hostlessly")
    func parserMultiTokenHostless() {
        let query = SearchQueryParser.parse("tag:\"Slow Burn\" author:Jane -tag:Angst status:complete")
        #expect(query.tagTerms == ["Slow Burn"])
        #expect(query.authorTerms == ["Jane"])
        #expect(query.excludedTagTerms == ["Angst"])
        #expect(query.statusTerms == ["complete"])

        let ratingRule = SearchQueryParser.parse("tag:Explicit").toFilterRule()
        #expect(ratingRule?.field == .rating)
        #expect(ratingRule?.op == .ratingAtMost)
    }

    @Test("FilterExpression initializer preserves groups and completeness")
    func filterExpressionConstruction() {
        let rule = FilterRule(field: .collection, op: .equals, value: "Favorites")
        let expr = FilterExpression(groups: [FilterGroup(rules: [rule])], groupConjunction: .and)
        #expect(expr.groupConjunction == .and)
        #expect(expr.hasCompleteRules)
        #expect(!expr.isEmpty)
    }
}
