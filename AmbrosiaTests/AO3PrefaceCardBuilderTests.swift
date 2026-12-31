// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class AO3PrefaceCardBuilderTests: XCTestCase {

    private func makeSampleRecord() -> AO3MetadataRecord {
        AO3MetadataRecord(
            storyURL: "https://archiveofourown.org/works/123456",
            workID: "123456",
            authors: [AO3AuthorEntry(username: "JaneDoe", pseud: nil, profileURL: nil, source: .byline)],
            kudosCount: 42,
            wordCount: 15000,
            chapterCurrent: 3,
            chapterTotal: 3,
            isComplete: true,
            language: "English",
            publishedDate: "2026-01-10",
            updatedDate: "2026-01-15",
            fandoms: ["Original Work"],
            relationships: ["A/B"],
            characters: ["A", "B"],
            additionalTags: ["Hurt/Comfort", "Slow Burn"],
            categories: ["F/F"],
            ao3Collections: ["Fest2026"],
            series: [AO3MetadataRecord.SeriesEntry(name: "Test Series", index: 1, ao3ID: "777")],
            rating: "Teen And Up Audiences",
            warnings: ["No Archive Warnings Apply"],
            extractedAt: "2026-01-16T00:00:00Z",
            isRestricted: false
        )
    }

    func testBuildPrefaceHTMLGeneratesCanonicalAO3CardWithClickableTagLinks() {
        let html = AO3PrefaceCardBuilder.buildPrefaceHTML(
            record: makeSampleRecord(),
            title: "My FanFicFare Story",
            summaryHTML: "<p>A cozy summary.</p>"
        )
        XCTAssertTrue(html.contains("id=\"preface\""))
        XCTAssertTrue(html.contains("ao3-preface-card"))
        XCTAssertTrue(html.contains("<dl class=\"tags\">"))
        XCTAssertTrue(html.contains("https://archiveofourown.org/tags/Hurt*s*Comfort/works"))
        XCTAssertTrue(html.contains("https://archiveofourown.org/series/777"))
        XCTAssertTrue(html.contains("https://archiveofourown.org/users/JaneDoe/works"))
    }

    func testSanitiseReplacesFanFicFareTitlePageWithAO3PrefaceCard() {
        let fffXHTML = """
        <html><head><title>My Story</title></head>
        <body class="fff_titlepage">
        <h1>My Story</h1>
        <table class="fff_table"><tr><td><b>Fandom:</b> Original Work</td></tr></table>
        </body></html>
        """
        let rendered = EPUBParser.sanitise(
            fffXHTML,
            userCSS: "",
            spineIndex: 0,
            isFirstSpineItem: true,
            ao3Order: .ao3Web,
            ao3Record: makeSampleRecord()
        )
        XCTAssertTrue(rendered.contains("id=\"preface\""))
        XCTAssertTrue(rendered.contains("ao3-preface-card"))
        XCTAssertTrue(rendered.contains("<dl class=\"tags\">"))
        XCTAssertFalse(rendered.contains("fff_table"))
    }

    func testExtractBodyContentNormalizesNectarTagsDL() {
        let nectarXHTML = """
        <html><body>
        <section id="preface"><dl class="tags-dl"><dt>Fandom:</dt><dd>Original Work</dd></dl></section>
        </body></html>
        """
        let rendered = EPUBParser.extractBodyContent(
            from: nectarXHTML,
            isFirstSpineItem: true,
            ao3Order: .ao3Web,
            ao3Record: nil as AO3MetadataRecord?
        )
        XCTAssertTrue(rendered.contains("ao3-preface-card"))
        XCTAssertTrue(rendered.contains("tags-dl tags"))
        XCTAssertTrue(rendered.contains("class=\"wide\""))
    }
}
