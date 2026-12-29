// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class AO3LinkParserTests: XCTestCase {

    func testParsesWorkAndChapterLinks() throws {
        let workURL = try XCTUnwrap(URL(string: "https://archiveofourown.org/works/123456"))
        XCTAssertEqual(AO3LinkParser.parse(workURL), .work(id: "123456", chapterID: nil))

        let chapterURL = try XCTUnwrap(URL(string: "http://archiveofourown.org/works/123456/chapters/789012#workskin"))
        XCTAssertEqual(AO3LinkParser.parse(chapterURL), .work(id: "123456", chapterID: "789012"))

        let collectionWorkURL = try XCTUnwrap(URL(string: "https://ao3.org/collections/fest2026/works/555111"))
        XCTAssertEqual(AO3LinkParser.parse(collectionWorkURL), .work(id: "555111", chapterID: nil))
    }

    func testSkipsCommentLinksSoTheyOpenInBrowser() throws {
        let commentURL = try XCTUnwrap(URL(string: "https://archiveofourown.org/works/123456?show_comments=true#comments"))
        XCTAssertNil(AO3LinkParser.parse(commentURL))
    }

    func testParsesAndDecodesAO3TagLinks() throws {
        let tagURL = try XCTUnwrap(URL(string: "https://archiveofourown.org/tags/Character%20A*s*Character%20B/works"))
        XCTAssertEqual(AO3LinkParser.parse(tagURL), .tag(name: "Character A/Character B"))

        let complexTag = "Hurt/Comfort & Fluff. Wait? #1"
        let builtURL = try XCTUnwrap(AO3LinkParser.tagURL(for: complexTag))
        XCTAssertEqual(AO3LinkParser.parse(builtURL), .tag(name: complexTag))
    }

    func testParsesSeriesAuthorAndCollectionLinks() throws {
        let seriesURL = try XCTUnwrap(URL(string: "https://archiveofourown.org/series/998877"))
        XCTAssertEqual(AO3LinkParser.parse(seriesURL), .series(id: "998877"))

        let authorURL = try XCTUnwrap(URL(string: "https://archiveofourown.org/users/JaneDoe/works"))
        XCTAssertEqual(AO3LinkParser.parse(authorURL), .author(name: "JaneDoe"))

        let pseudURL = try XCTUnwrap(URL(string: "https://archiveofourown.org/users/JaneDoe/pseuds/AltPseud/works"))
        XCTAssertEqual(AO3LinkParser.parse(pseudURL), .author(name: "AltPseud"))

        let collectionURL = try XCTUnwrap(URL(string: "https://archiveofourown.org/collections/BestOf2026"))
        XCTAssertEqual(AO3LinkParser.parse(collectionURL), .collection(name: "BestOf2026"))
    }

    func testIgnoresNonAO3Hosts() throws {
        let externalURL = try XCTUnwrap(URL(string: "https://example.com/works/123456"))
        XCTAssertNil(AO3LinkParser.parse(externalURL))
    }

    func testSkipsCommentPathsAndFragments() throws {
        let pathComments = try XCTUnwrap(URL(string: "https://archiveofourown.org/works/123456/comments"))
        XCTAssertNil(AO3LinkParser.parse(pathComments))

        let chapterComments = try XCTUnwrap(URL(string: "https://archiveofourown.org/works/123456/chapters/789/comments"))
        XCTAssertNil(AO3LinkParser.parse(chapterComments))

        let addCommentFragment = try XCTUnwrap(URL(string: "https://archiveofourown.org/works/123456#add_comment"))
        XCTAssertNil(AO3LinkParser.parse(addCommentFragment))

        let specificComment = try XCTUnwrap(URL(string: "https://archiveofourown.org/works/123456#comment_999111"))
        XCTAssertNil(AO3LinkParser.parse(specificComment))
    }

    func testParsesNavigateBookmarksAndCanonicalBuilders() throws {
        let navigateURL = try XCTUnwrap(URL(string: "https://archiveofourown.org/works/445566/navigate"))
        XCTAssertEqual(AO3LinkParser.parse(navigateURL), .work(id: "445566", chapterID: nil))

        let tagBookmarks = try XCTUnwrap(URL(string: "https://archive.transformativeworks.org/tags/Slow%20Burn/bookmarks"))
        XCTAssertEqual(AO3LinkParser.parse(tagBookmarks), .tag(name: "Slow Burn"))

        let builtWork = try XCTUnwrap(AO3LinkParser.workURL(id: "123456", chapterID: "789012"))
        XCTAssertEqual(builtWork.absoluteString, "https://archiveofourown.org/works/123456/chapters/789012")

        let builtSeries = try XCTUnwrap(AO3LinkParser.seriesURL(id: "998877"))
        XCTAssertEqual(builtSeries.absoluteString, "https://archiveofourown.org/series/998877")
    }

    func testPreferredLocalCalibreIDRespectsCurrentWorkAndDuplicateLosers() {
        let workIDMap: [Int: String] = [
            10: "111",
            20: "222",
            30: "222"
        ]
        // Clicking "Read on AO3" on the currently open work returns nil (open externally)
        XCTAssertNil(AO3LinkParser.preferredLocalCalibreID(
            forWorkID: "111",
            currentCalibreID: 10,
            workIDMap: workIDMap,
            duplicateLosers: []
        ))

        // Prefers non-duplicate loser (30) when 20 is marked as duplicate loser
        XCTAssertEqual(AO3LinkParser.preferredLocalCalibreID(
            forWorkID: "222",
            currentCalibreID: 10,
            workIDMap: workIDMap,
            duplicateLosers: [20]
        ), 30)

        // Unowned work returns nil
        XCTAssertNil(AO3LinkParser.preferredLocalCalibreID(
            forWorkID: "999",
            currentCalibreID: 10,
            workIDMap: workIDMap,
            duplicateLosers: []
        ))
    }

    func testRecognizesAO3ServerIPsAndRejectsEmptyTags() throws {
        for ip in ["104.153.64.122", "208.85.241.152", "208.85.241.157"] {
            let url = try XCTUnwrap(URL(string: "https://\(ip)/works/123456"))
            XCTAssertTrue(AO3LinkParser.isAO3URL(url))
            XCTAssertEqual(AO3LinkParser.parse(url), .work(id: "123456", chapterID: nil))
        }
        XCTAssertNil(AO3LinkParser.tagURL(for: ""))
        XCTAssertNil(AO3LinkParser.tagURL(for: "   \n\t  "))
    }
}
