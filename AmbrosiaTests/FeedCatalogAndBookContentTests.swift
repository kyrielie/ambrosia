import Foundation
import XCTest
@testable import Ambrosia

final class FeedCatalogAndBookContentTests: XCTestCase {

    func testFeedBodyModeParsing() {
        XCTAssertEqual(FeedBodyMode.parse(nil), .full)
        XCTAssertEqual(FeedBodyMode.parse(""), .full)
        XCTAssertEqual(FeedBodyMode.parse("full"), .full)
        XCTAssertEqual(FeedBodyMode.parse("summary"), .summary)
        XCTAssertEqual(FeedBodyMode.parse(" SUMMARY "), .summary)
    }

    func testHTMLSanitizerPreservesSemanticsAndStripsBloat() {
        let input = """
        <style>p { font-size: 9px; }</style>
        <script>alert('x')</script>
        <p class="indent" style="text-align:justify">Hello <em>world</em> and <strong>friends</strong>.</p>
        <img src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUg==" alt="cover"/>
        <hr/>
        <blockquote id="q1"><p>Second paragraph.</p></blockquote>
        """
        let cleaned = FeedHTMLSanitizer.stripBloat(input)

        XCTAssertFalse(cleaned.contains("<style>"))
        XCTAssertFalse(cleaned.contains("<script>"))
        XCTAssertFalse(cleaned.contains("data:image/png"))
        XCTAssertFalse(cleaned.contains("style="))
        XCTAssertFalse(cleaned.contains("class="))
        XCTAssertFalse(cleaned.contains("id="))
        XCTAssertTrue(cleaned.contains("<p>Hello <em>world</em> and <strong>friends</strong>.</p>"))
        XCTAssertTrue(
            cleaned.contains("<hr>") || cleaned.contains("<hr/>") || cleaned.contains("<hr />"),
            "Unexpected cleaned HTML: \(cleaned)"
        )
        XCTAssertTrue(cleaned.contains("<blockquote><p>Second paragraph.</p></blockquote>"))
    }

    func testContentFingerprintDeterministic() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fileURL = tmpDir.appendingPathComponent("sample.epub")
        try Data("hello-epub".utf8).write(to: fileURL)

        let fp1 = FeedContentFingerprint.compute(for: fileURL)
        let fp2 = FeedContentFingerprint.compute(for: fileURL)
        XCTAssertNotNil(fp1)
        XCTAssertEqual(fp1, fp2)
        XCTAssertTrue(fp1?.hasPrefix("v1:") == true)
        XCTAssertTrue(fp1?.hasSuffix(":10") == true)
    }

    func testJSONFeedBuilderV3SummaryItem() {
        let book = CalibreBook(
            id: 42,
            title: "Test Story",
            wordCount: 12000,
            kudos: 300,
            relativePath: "Author A/Test Story (42)",
            authors: ["Author A"],
            tags: ["Teen And Up Audiences", "Angst"],
            comment: "<p>Summary text</p>"
        )
        let item = JSONFeedBuilder.buildJSONFeedItem(
            book: book,
            ao3: nil,
            seriesEntries: [],
            contentHTML: nil,
            contentURL: "http://192.168.1.10:8765/book/42.html",
            contentHash: "v1:1700000000:54321"
        )

        XCTAssertEqual(item.id, "ambrosia-book-42")
        XCTAssertNil(item.contentHTML)
        XCTAssertEqual(item.url, "http://192.168.1.10:8765/book/42.html")
        XCTAssertNil(item.externalURL)
        XCTAssertEqual(item.ambrosiaExtension?.ambrosiaVersion, 3)
        XCTAssertEqual(item.ambrosiaExtension?.calibreID, 42)
        XCTAssertEqual(item.ambrosiaExtension?.contentURL, "http://192.168.1.10:8765/book/42.html")
        XCTAssertEqual(item.ambrosiaExtension?.contentHash, "v1:1700000000:54321")
    }
}
