// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaQuery
import Foundation
import Testing

@Suite("CalibreSQLBuilder")
struct CalibreSQLBuilderTests {

    @Test("escapeLikePattern escapes backslash, percent, and underscore")
    func escapeLikePatternEscapesWildcards() {
        #expect(SQLFragment.escapeLikePattern("100%_test\\path") == "100\\%\\_test\\\\path")
    }

    @Test("authorFragment generates correlated EXISTS and NOT EXISTS subqueries")
    func authorFragmentShapes() {
        let contains = CalibreFilterSQLBuilder.authorFragment(op: .contains, value: "Jane_Doe")
        #expect(contains?.sql.hasPrefix("EXISTS (") == true)
        #expect(contains?.args == [.text("%jane\\_doe%")])

        let excluded = CalibreFilterSQLBuilder.authorFragment(op: .notMatchesWord, value: "A+B")
        #expect(excluded?.sql.hasPrefix("NOT EXISTS (") == true)
        #expect(excluded?.args == [.text("(?i)\\bA\\+B\\b")])

        #expect(CalibreFilterSQLBuilder.authorFragment(op: .ratingAtMost, value: "Teen") == nil)
    }

    @Test("fuzzyTitleCondition caps trigrams per word and skips fuzzy above word limit")
    func fuzzyTitleTrigramCaps() {
        let longWord = CalibreSearchSQLBuilder.fuzzyTitleCondition(for: "extraordinarily")
        // 1 exact LIKE + 6 sampled trigrams = 7 parameters
        #expect(longWord.args.count == 7)
        #expect(longWord.args.first == .text("%extraordinarily%"))

        let manyWords = CalibreSearchSQLBuilder.fuzzyTitleCondition(for: "alpha bravo charlie delta echo foxtrot")
        // 6 words > fuzzyWordCountLimit (5) -> plain LIKE per word
        #expect(manyWords.args.count == 6)
        #expect(!manyWords.sql.contains(" OR "))
    }

    @Test("whereClause handles empty FTS match list, tag expansion, and exclusions")
    func whereClauseComposition() {
        let emptyFTS = SearchQuery(
            tagTerms: [],
            authorTerms: [],
            titleTerms: [],
            plainTerms: [],
            ftsMatchedIDs: []
        )
        let emptyFrag = CalibreSearchSQLBuilder.whereClause(for: emptyFTS)
        #expect(emptyFrag.sql == "0 = 1")
        #expect(emptyFrag.args.isEmpty)

        var parsed = SearchQueryParser.parse("tag:\"Slow Burn\" -author:Spammer -title:Draft")
        parsed.expandedTagTerms["Slow Burn"] = ["Slow Burn", "Mutual Pining"]
        let frag = CalibreSearchSQLBuilder.whereClause(for: parsed)
        #expect(frag.sql.contains("EXISTS (SELECT 1 FROM books_tags_link"))
        #expect(frag.sql.contains("NOT EXISTS ("))
        #expect(frag.sql.contains("LOWER(b.title) NOT LIKE ?"))
        #expect(frag.args.contains(.text("%slow burn%")))
        #expect(frag.args.contains(.text("%mutual pining%")))
        #expect(frag.args.contains(.text("%spammer%")))
        #expect(frag.args.contains(.text("%draft%")))
    }
}
