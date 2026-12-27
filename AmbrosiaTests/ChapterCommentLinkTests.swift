import Foundation
import XCTest
@testable import Ambrosia

final class ChapterCommentLinkTests: XCTestCase {

    func testChapterCommentURLNormalizesAO3ChapterHref() {
        let normalized = EPUBParser.chapterCommentURL(
            fromHref: "https://www.archiveofourown.org/works/123456/chapters/987654#workskin"
        )
        XCTAssertEqual(
            normalized,
            "https://archiveofourown.org/works/123456/chapters/987654?show_comments=true#comments"
        )
        XCTAssertNil(EPUBParser.chapterCommentURL(fromHref: "https://example.com/works/123456/chapters/987654"))
        XCTAssertNil(EPUBParser.chapterCommentURL(fromHref: "https://archiveofourown.org/works/123456"))
    }

    func testInjectsChapterCommentBoxWhenEnabledAndOmitsWhenDisabled() {
        let chapterXHTML = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <body>
        <h2><a href="https://archiveofourown.org/works/555/chapters/777">Chapter 3</a></h2>
        <p>Body paragraph.</p>
        </body>
        </html>
        """

        let enabledBody = EPUBParser.extractBodyContent(
            from: chapterXHTML,
            isFirstSpineItem: false,
            showChapterCommentLinks: true
        )
        XCTAssertTrue(enabledBody.contains("ao3-chapter-comment-box"))
        XCTAssertTrue(enabledBody.contains("https://archiveofourown.org/works/555/chapters/777?show_comments=true#comments"))
        XCTAssertTrue(enabledBody.contains("Leave a comment on Chapter 3"))

        let disabledBody = EPUBParser.extractBodyContent(
            from: chapterXHTML,
            isFirstSpineItem: false,
            showChapterCommentLinks: false
        )
        XCTAssertFalse(disabledBody.contains("ao3-chapter-comment-box"))
    }

    func testSkipsPrefaceAndChaptersWithoutAO3ChapterLink() {
        let noLinkXHTML = """
        <html xmlns="http://www.w3.org/1999/xhtml">
        <body><h2>Chapter 1</h2><p>Plain chapter.</p></body>
        </html>
        """
        let body = EPUBParser.extractBodyContent(
            from: noLinkXHTML,
            isFirstSpineItem: false,
            showChapterCommentLinks: true
        )
        XCTAssertFalse(body.contains("ao3-chapter-comment-box"))
    }

    func testAO3HostAllowlistIncludesDownloadHost() {
        XCTAssertTrue(AO3LinkParser.isAO3Host("download.archiveofourown.org"))
        XCTAssertTrue(AO3LinkParser.isAO3Host("www.archiveofourown.gay"))
    }
}
