// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaQuery
import Foundation
import Testing

@Suite("AmbrosiaQueryLogic")
struct AmbrosiaQueryLogicTests {

    @Test("SearchTerm parses exact, regex, and contains syntax cleanly")
    func searchTermParsing() {
        #expect(SearchTerm.parse(prefixValue: "=Exact Match") == SearchTerm(mode: .exact, value: "Exact Match"))
        #expect(SearchTerm.parse(prefixValue: "~^foo.*bar$") == SearchTerm(mode: .regex, value: "^foo.*bar$"))
        #expect(SearchTerm.parse(prefixValue: "\"Slow Burn\"") == SearchTerm(mode: .contains, value: "Slow Burn"))
    }

    @Test("SearchQuery builds FilterRules with tag and status rules")
    func searchQueryToFilterRules() async {
        let query = SearchQueryParser.parse("status:complete")
        let rules = await query.asFilterRules()
        #expect(rules.contains { $0.field == .status })

        let tagQuery = SearchQueryParser.parse("tag:Mature")
        let tagRules = await tagQuery.asFilterRules()
        #expect(tagRules.contains { $0.value == "Mature" })
    }
}
