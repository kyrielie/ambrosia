import XCTest
@testable import Ambrosia

final class Pass5SearchFilterVisibilityTests: XCTestCase {

    func testSemanticSuggestionDoesNotFabricateFulltextRule() async {
        let suggestion = SearchSuggestion(kind: .semantic, value: "found family hurt comfort")
        XCTAssertNil(suggestion.kind.filterField)
        XCTAssertNil(suggestion.asFilterRule)
        let asyncRule = await FilterRuleFactory.rule(for: suggestion, metaDB: nil)
        XCTAssertNil(asyncRule)
        XCTAssertEqual(
            FilterRuleFactory.semanticQueryString(for: suggestion.value),
            "semantic:\"found family hurt comfort\""
        )
        XCTAssertEqual(
            FilterRuleFactory.semanticQueryString(for: "angst"),
            "semantic:angst"
        )
    }

    func testNegatedRegexAndWordRoundTripInAsFilterRules() async {
        let query = SearchQueryParser.parseMultiToken("-tag:~\"^Angst\" -author:\"Jane\" -title:~\"^Draft\"")
        let rules = await query.asFilterRules()

        XCTAssertEqual(rules.count, 3)
        XCTAssertEqual(rules[0].field, .tag)
        XCTAssertEqual(rules[0].op, .notMatchesRegex)
        XCTAssertEqual(rules[0].value, "^Angst")

        XCTAssertEqual(rules[1].field, .authorName)
        XCTAssertEqual(rules[1].op, .notEquals)
        XCTAssertEqual(rules[1].value, "Jane")

        XCTAssertEqual(rules[2].field, .title)
        XCTAssertEqual(rules[2].op, .notMatchesRegex)
        XCTAssertEqual(rules[2].value, "^Draft")
    }

    func testSingleTokenParserSupportsWarningCategoryAndQuotedSemantic() {
        let warningQuery = SearchQueryParser.parse("warning:=Major Character Death")
        XCTAssertEqual(warningQuery.tagTerms, ["Major Character Death"])
        XCTAssertEqual(warningQuery.scopedTagTerms.first?.mode, .exact)

        let categoryQuery = SearchQueryParser.parse("category:Gen")
        XCTAssertEqual(categoryQuery.tagTerms, ["Gen"])

        let semanticQuery = SearchQueryParser.parse("semantic:\"slow burn found family\"")
        XCTAssertEqual(semanticQuery.semanticPhrase, "slow burn found family")
    }

    func testVisibilityRuleEngineMatchesExpandedTagSynonyms() {
        let work = VisibilityRuleEngine.WorkInput(
            calibreID: 42,
            tags: ["Hurt/Comfort", "Emotional Hurt"],
            authors: ["Author A"],
            seriesNames: [],
            workID: "12345",
            rating: "Teen And Up Audiences",
            warnings: []
        )
        let rule = VisibilityRule(
            id: 1,
            ruleType: .block,
            field: .tag,
            value: "Hurt/Comfort Canonical",
            matchMode: .exact,
            createdAt: Date(),
            enabled: true
        )

        XCTAssertFalse(VisibilityRuleEngine.matches(rule, work: work))
        let expansions = ["Hurt/Comfort Canonical": ["Hurt/Comfort Canonical", "Hurt/Comfort"]]
        XCTAssertTrue(VisibilityRuleEngine.matches(rule, work: work, tagExpansions: expansions))

        let result = VisibilityRuleEngine.evaluateBlockedIDs(
            works: [work],
            rules: [rule],
            protectedIDs: [],
            keepInteractedWorksVisible: true,
            tagExpansions: expansions
        )
        XCTAssertEqual(result.blockedIDs, [42])
    }

    func testRegexValidationDetectsInvalidAndOverlongPatterns() {
        XCTAssertNil(RegexCache.validate(pattern: "^Angst.*$"))
        XCTAssertNotNil(RegexCache.validate(pattern: "[unclosed"))
        let tooLong = String(repeating: "a", count: RegexCache.maxPatternLength + 1)
        XCTAssertNotNil(RegexCache.validate(pattern: tooLong))

        let invalidRule = FilterRule(field: .tag, op: .matchesRegex, value: "[unclosed")
        XCTAssertNotNil(invalidRule.regexValidationError)

        let invalidQuery = SearchQueryParser.parseMultiToken("-tag:~\"[unclosed\"")
        XCTAssertEqual(invalidQuery.regexValidationErrors.count, 1)
    }
}
