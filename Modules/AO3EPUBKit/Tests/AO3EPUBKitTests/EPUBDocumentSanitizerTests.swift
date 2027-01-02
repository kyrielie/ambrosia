// SPDX-License-Identifier: GPL-3.0-only
import AO3EPUBKit
import Foundation
import Testing

@Suite("EPUBDocumentSanitizer")
struct EPUBDocumentSanitizerTests {

    @Test("sanitise strips script tags, publisher styles, and inline style attributes while injecting user CSS")
    func sanitiseStripsActiveContentAndInjectsCSS() {
        let xhtml = """
        <!DOCTYPE html>
        <html>
        <head>
            <link rel="stylesheet" href="publisher.css" />
            <style>body { color: hotpink; }</style>
            <script>alert('xss')</script>
        </head>
        <body>
            <p style="font-size: 99px; color: red;" onclick="evil()">Chapter text</p>
        </body>
        </html>
        """

        let result = EPUBParser.sanitise(xhtml, userCSS: "body { font-size: 18px; }", spineIndex: 3)
        #expect(!result.contains("alert('xss')"))
        #expect(!result.contains("publisher.css"))
        #expect(!result.contains("hotpink"))
        #expect(!result.contains("font-size: 99px"))
        #expect(!result.contains("onclick"))
        #expect(result.contains("body { font-size: 18px; }"))
        #expect(result.contains("window.currentSpineIndex = 3;"))
        #expect(result.contains("Chapter text"))
    }

    @Test("extractBodyContent returns sanitized inner markup without document wrapper")
    func extractBodyContentStripsWrapper() {
        let xhtml = """
        <html>
        <head><style>.x { display: none; }</style></head>
        <body><div class="chapter"><p>First paragraph.</p><script>bad()</script></div></body>
        </html>
        """

        let body = EPUBParser.extractBodyContent(from: xhtml, isFirstSpineItem: false)
        #expect(body.contains("First paragraph."))
        #expect(!body.contains("bad()"))
        #expect(!body.contains("<html>"))
    }

    @Test("chapterCommentURL canonicalizes AO3 chapter links and rejects non-AO3 hosts")
    func chapterCommentURLNormalization() {
        let canonical = EPUBParser.chapterCommentURL(
            fromHref: "https://archiveofourown.org/works/12345/chapters/67890"
        )
        #expect(canonical == "https://archiveofourown.org/works/12345/chapters/67890?show_comments=true#comments")

        #expect(EPUBParser.chapterCommentURL(fromHref: "https://example.com/works/12345/chapters/67890") == nil)
        #expect(EPUBParser.chapterCommentURL(fromHref: "https://archiveofourown.org/works/12345") == nil)
        #expect(EPUBParser.chapterCommentURL(fromHref: nil) == nil)
    }

    @Test("stripAllTags removes HTML tags and preserves plain text")
    func stripAllTagsPreservesText() {
        let stripped = EPUBParser.stripAllTags(from: "<p>Hello <em>world</em> &amp; friends</p>")
        #expect(stripped.contains("Hello"))
        #expect(stripped.contains("world"))
        #expect(!stripped.contains("<p>"))
        #expect(!stripped.contains("<em>"))
    }
}
