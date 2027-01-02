// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaQuery
import Foundation
import Testing

@Suite("SearchQueryParser")
struct SearchQueryParserTests {

    @Test("parse handles empty and whitespace-only input")
    func emptyInput() {
        #expect(SearchQueryParser.parse("").isEmpty)
        #expect(SearchQueryParser.parse("   \t\n  ").isEmpty)
    }

    @Test("parse handles quoted phrases, field prefixes, and negated filters")
    func quotedAndNegatedTokens() {
        let query = SearchQueryParser.parse(
            #"title:"The Long Road" series:"Arc One" -author:Anon -tag:"Major Character Death""#
        )
        #expect(query.titleTerms == ["The Long Road"])
        #expect(query.seriesTerms == ["Arc One"])
        #expect(query.excludedAuthorTerms == ["Anon"])
        #expect(query.excludedTagTerms == ["Major Character Death"])
    }

    @Test("parse handles word count bounds and plain terms")
    func wordCountBoundsAndPlainTerms() {
        let query = SearchQueryParser.parse("words:>10000 words:<50000 coffee shop")
        #expect(query.wordCountGT == 10_000)
        #expect(query.wordCountLT == 50_000)
        #expect(query.plainTerms.contains("coffee"))
        #expect(query.plainTerms.contains("shop"))
    }

    @Test("removingFulltext strips fulltext clauses while preserving other tokens")
    func removingFulltextPreservesOtherFilters() {
        let cleaned = SearchQueryParser.removingFulltext(from: #"author:Jane fulltext:"rainy night" tag:Angst"#)
        #expect(!cleaned.contains("fulltext:"))
        #expect(!cleaned.contains("rainy night"))
        #expect(cleaned.contains("author:Jane"))
        #expect(cleaned.contains("tag:Angst"))
    }

    @Test("parsed SearchQuery feeds CalibreSearchSQLBuilder end-to-end")
    func parserToSQLBuilderRoundTrip() {
        let query = SearchQueryParser.parse(#"author:"Jane Doe" tag:"Slow Burn" -tag:Angst"#)
        let clause = CalibreSearchSQLBuilder.whereClause(for: query)
        #expect(clause.sql.contains("books_authors_link"))
        #expect(clause.sql.contains("books_tags_link"))
        #expect(clause.sql.contains("NOT IN"))
        #expect(!clause.bindings.isEmpty)
    }
}
