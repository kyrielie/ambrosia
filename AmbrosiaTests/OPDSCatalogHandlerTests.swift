import Foundation
import XCTest
@testable import Ambrosia

final class OPDSCatalogHandlerTests: XCTestCase {

    func testFormattedSummaryFrontLoadsAO3Stats() {
        let book = CalibreBook(
            id: 7,
            title: "Starlight",
            wordCount: 45000,
            relativePath: "Author/Starlight (7)",
            authors: ["Author X"],
            tags: ["Teen And Up Audiences"],
            comment: "<p>A quiet tale.</p>"
        )
        let summary = OPDSFeedBuilder.formattedSummary(book: book, ao3: nil)
        XCTAssertTrue(summary.contains("45,000 words"))
        XCTAssertTrue(summary.contains("Teen And Up Audiences"))
        XCTAssertTrue(summary.contains("A quiet tale."))
    }

    func testAcquisitionFeedEmitsRawEPUBLinkAndPagination() {
        let book = CalibreBook(
            id: 99,
            title: "Signal",
            wordCount: 15000,
            relativePath: "Author/Signal (99)",
            authors: ["Author Y"]
        )
        let xml = OPDSFeedBuilder.acquisitionFeed(.init(
            id: "urn:ambrosia:opds:all",
            title: "All Books",
            selfURL: "http://192.168.1.5:8765/opds/all",
            nextURL: "http://192.168.1.5:8765/opds/all?page=2",
            baseURL: "http://192.168.1.5:8765",
            pairs: [(book: book, ao3: nil, seriesEntries: [])],
            libraryRoot: nil
        ))
        XCTAssertTrue(xml.contains("rel=\"http://opds-spec.org/acquisition\""))
        XCTAssertTrue(xml.contains("http://192.168.1.5:8765/opds/book/99.epub"))
        XCTAssertTrue(xml.contains("type=\"application/epub+zip\""))
        XCTAssertTrue(xml.contains("rel=\"next\""))
        XCTAssertTrue(xml.contains("page=2"))
    }

    func testOpenSearchDescriptionTemplate() {
        let xml = OPDSFeedBuilder.openSearchDescription(baseURL: "http://192.168.1.5:8765")
        XCTAssertTrue(xml.contains("<OpenSearchDescription"))
        XCTAssertTrue(xml.contains("http://192.168.1.5:8765/opds/search?q={searchTerms}"))
    }
}
