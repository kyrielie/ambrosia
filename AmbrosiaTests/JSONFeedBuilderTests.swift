// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class JSONFeedBuilderTests: XCTestCase {

    func testBuildJSONFeedItemPopulatesFieldsAndAmbrosiaExtension() throws {
        let book = CalibreBook(
            id: 77,
            title: "Starlight & Static",
            series: "Signals",
            seriesIndex: 2.0,
            wordCount: 25_000,
            kudos: 310,
            publishedDate: Date(timeIntervalSince1970: 1_700_000_000),
            publisher: "Calibre",
            relativePath: "Writer/Starlight (77)",
            authors: ["SoloAuthor"],
            tags: ["Teen And Up Audiences", "F/F", "Slow Burn", "Slow Burn"],
            comment: "<p>A <b>summary</b> with HTML.</p>"
        )

        let ao3 = AO3MetadataRecord(
            storyURL: "https://archiveofourown.org/works/77777",
            workID: "77777",
            authors: [
                AO3AuthorEntry(
                    username: "SoloAuthor",
                    pseud: nil,
                    profileURL: "https://archiveofourown.org/users/SoloAuthor",
                    source: .byline
                )
            ],
            kudosCount: 420,
            wordCount: 25_500,
            chapterCurrent: 4,
            chapterTotal: 4,
            isComplete: true,
            language: "English",
            publishedDate: "2024-03-10",
            updatedDate: "2024-03-15",
            fandoms: ["Original Work", "Original Work"],
            relationships: ["A/B"],
            characters: ["A", "B"],
            additionalTags: ["Slow Burn", "Found Family"],
            categories: ["F/F"],
            ao3Collections: ["BestOf2024"],
            series: [AO3MetadataRecord.SeriesEntry(name: "Signals", index: 2, ao3ID: "9001")],
            rating: "Teen And Up Audiences",
            warnings: [],
            extractedAt: "2024-03-16T00:00:00Z"
        )

        let item = JSONFeedBuilder.buildJSONFeedItem(
            book: book,
            ao3: ao3,
            seriesEntries: [],
            contentHTML: "<p>Chapter text</p>"
        )

        XCTAssertEqual(item.id, "ambrosia-book-77")
        XCTAssertEqual(item.url, "https://archiveofourown.org/works/77777")
        XCTAssertEqual(item.title, "Starlight & Static")
        XCTAssertEqual(item.summary, "A summary with HTML.")
        XCTAssertEqual(item.contentHTML, "<p>Chapter text</p>")
        XCTAssertEqual(item.authors?.count, 1)
        XCTAssertEqual(item.authors?.first?.name, "SoloAuthor")
        XCTAssertEqual(item.authors?.first?.url, "https://archiveofourown.org/users/SoloAuthor")
        XCTAssertEqual(item.tags, ["Slow Burn", "Found Family"])

        let ext = try XCTUnwrap(item.ambrosiaExtension)
        XCTAssertEqual(ext.wordCount, 25_500)
        XCTAssertEqual(ext.chapterCurrent, 4)
        XCTAssertEqual(ext.chapterTotal, 4)
        XCTAssertEqual(ext.isComplete, true)
        XCTAssertEqual(ext.fandoms, ["Original Work"])
        XCTAssertEqual(ext.relationships, ["A/B"])
        XCTAssertEqual(ext.characters, ["A", "B"])
        XCTAssertEqual(ext.ao3WorkID, "77777")
        XCTAssertEqual(ext.ao3Language, "English")
        XCTAssertEqual(ext.collections, ["BestOf2024"])
        XCTAssertEqual(ext.kudos, 420)
        XCTAssertEqual(ext.series?.first?.name, "Signals")
        XCTAssertEqual(ext.series?.first?.ao3ID, "9001")
    }

    func testBuildJSONFeedItemHandlesMinimalBookWithoutAO3() {
        let book = CalibreBook(
            id: 5,
            title: "Plain Book",
            series: nil,
            seriesIndex: nil,
            wordCount: nil,
            kudos: nil,
            publishedDate: nil,
            publisher: nil,
            relativePath: "Anon/Plain (5)",
            authors: [],
            tags: [],
            comment: nil
        )

        let item = JSONFeedBuilder.buildJSONFeedItem(
            book: book,
            ao3: nil,
            seriesEntries: [],
            contentHTML: ""
        )

        XCTAssertEqual(item.id, "ambrosia-book-5")
        XCTAssertNil(item.url)
        XCTAssertNil(item.contentHTML)
        XCTAssertNil(item.summary)
        XCTAssertNil(item.datePublished)
        XCTAssertNil(item.authors)
        XCTAssertNil(item.tags)
    }

    func testBuildEmptyJSONFeedEncodesValidJSONFeed11WithoutEscapedSlashes() throws {
        let data = JSONFeedBuilder.buildEmptyJSONFeed(
            title: "Empty Shelf",
            feedDescription: "Nothing here yet",
            feedURL: "http://127.0.0.1:8765/feed/collection/empty.json"
        )
        let raw = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(raw.contains("https://jsonfeed.org/version/1.1"))
        XCTAssertFalse(raw.contains("\\/"), "URLs should not escape forward slashes")

        let decoded = try JSONDecoder().decode(JSONFeedDocument.self, from: data)
        XCTAssertEqual(decoded.version, "https://jsonfeed.org/version/1.1")
        XCTAssertEqual(decoded.title, "Empty Shelf")
        XCTAssertEqual(decoded.feedURL, "http://127.0.0.1:8765/feed/collection/empty.json")
        XCTAssertTrue(decoded.items.isEmpty)
    }
}
