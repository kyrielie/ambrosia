// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class Pass3ConcurrencyAndCacheTests: XCTestCase {

    func testRuleMatchCachePromotesOnHitAndTrimsByFraction() {
        let cache = RuleMatchCache(limit: 2)
        let keyA = RuleMatchKey(rule: FilterRule(field: .tag, op: .equals, value: "alpha"), tagExpansions: ["alpha": ["alpha"]])
        let keyB = RuleMatchKey(rule: FilterRule(field: .tag, op: .equals, value: "beta"), tagExpansions: ["beta": ["beta"]])
        let keyC = RuleMatchKey(rule: FilterRule(field: .tag, op: .equals, value: "gamma"), tagExpansions: ["gamma": ["gamma"]])

        cache.store([1, 2], for: keyA, revision: 1, isGlobal: true)
        cache.store([3, 4], for: keyB, revision: 1, isGlobal: true)
        // Promote keyA to MRU so keyB is evicted when keyC is inserted.
        XCTAssertEqual(cache.members(for: keyA, revision: 1), [1, 2])
        cache.store([5, 6], for: keyC, revision: 1, isGlobal: true)

        XCTAssertEqual(cache.members(for: keyA, revision: 1), [1, 2])
        XCTAssertNil(cache.members(for: keyB, revision: 1))
        XCTAssertEqual(cache.members(for: keyC, revision: 1), [5, 6])

        cache.trim(toFraction: 0.5)
        XCTAssertEqual(cache.count, 1)
    }

    func testRegexCachePromotesHitForLRUEviction() {
        let cache = RegexCache(capacity: 2)
        XCTAssertNotNil(cache.regex(for: "^alpha$"))
        XCTAssertNotNil(cache.regex(for: "^beta$"))
        // Touch alpha so beta becomes LRU.
        XCTAssertNotNil(cache.regex(for: "^alpha$"))
        XCTAssertNotNil(cache.regex(for: "^gamma$"))
        XCTAssertTrue(cache.matchesRegex(pattern: "^alpha$", in: "alpha"))
        XCTAssertTrue(cache.matchesRegex(pattern: "^gamma$", in: "gamma"))
    }
}
