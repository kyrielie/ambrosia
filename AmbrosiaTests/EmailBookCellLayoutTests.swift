import AmbrosiaShared
import XCTest
import AppKit
@testable import Ambrosia

@MainActor
final class EmailBookCellLayoutTests: XCTestCase {

    func testBookStatsMatchLibraryRow() {
        let book = CalibreBook(
            id: 1,
            title: "Test Story",
            wordCount: 12000,
            relativePath: "Author/Test Story",
            authors: ["Author One"]
        )
        let meta = AO3MetadataRecord(
            storyURL: nil,
            workID: "123",
            authors: [],
            kudosCount: nil,
            wordCount: 15400,
            chapterCurrent: 3,
            chapterTotal: 5,
            isComplete: false,
            language: "English",
            publishedDate: "2024-01-10",
            updatedDate: "2024-02-15",
            fandoms: ["Fandom A"],
            relationships: [],
            characters: [],
            additionalTags: [],
            categories: [],
            ao3Collections: [],
            series: [],
            rating: nil,
            warnings: [],
            extractedAt: "2024-02-15T00:00:00Z"
        )

        let stats = EmailBookCellView.stats(for: .book(book), ao3Metadata: meta)
        XCTAssertEqual(stats.chapterText, "3/5 ch")
        XCTAssertFalse(stats.isComplete)
        XCTAssertEqual(stats.wordText, WordCountFormatting.label(15400))
        XCTAssertEqual(stats.publishedText, "2024-01-10")
        XCTAssertEqual(stats.normalizedUpdatedText, "2024-02-15")
    }

    func testSeriesStatsAndSeriesInfoText() {
        let books = [
            CalibreBook(id: 1, title: "Part 1", relativePath: "b1", authors: ["Author One"]),
            CalibreBook(id: 3, title: "Part 3", relativePath: "b3", authors: ["Author One"])
        ]
        let pubDate = Date(timeIntervalSince1970: 1_700_000_000)
        let updDate = Date(timeIntervalSince1970: 1_710_000_000)
        let series = SeriesGroup(
            id: "series:test",
            seriesKey: "series:test",
            seriesName: "Test Series",
            works: books,
            allFandoms: ["Fandom A"],
            allRelationships: [],
            allCharacters: [],
            allCategories: [],
            allWarnings: [],
            allRatings: [],
            allAdditionalTags: [],
            allTags: [],
            allAuthors: ["Author One"],
            allDescriptions: [],
            totalWordCount: 30000,
            chapterCurrentTotal: 6,
            chapterTotalTotal: 6,
            hasUnknownChapterTotal: false,
            earliestPublished: pubDate,
            latestUpdated: updDate,
            workIndices: [1, 3],
            missingIndices: [2],
            isComplete: true
        )

        let stats = EmailBookCellView.stats(for: .series(series), ao3Metadata: nil)
        XCTAssertEqual(stats.chapterText, "6/6 ch")
        XCTAssertTrue(stats.isComplete)
        XCTAssertEqual(stats.wordText, "30.0k words")
        XCTAssertEqual(stats.publishedText, SeriesListRow.formatDate(pubDate))
        XCTAssertEqual(stats.normalizedUpdatedText, SeriesListRow.formatDate(updDate))

        let info = EmailBookCellView.seriesInfoAttributedString(for: .series(series))?.string
        XCTAssertEqual(info, "2 works  ·  #1, #3")
    }

    func testBookSeriesInfoShownOnlyWhenInSeries() {
        let standalone = CalibreBook(id: 1, title: "Standalone", relativePath: "b1", authors: ["Author"])
        XCTAssertNil(EmailBookCellView.seriesInfoAttributedString(for: .book(standalone)))

        let inSeries = CalibreBook(
            id: 2,
            title: "Sequel",
            series: "Saga",
            seriesIndex: 2,
            relativePath: "b2",
            authors: ["Author"]
        )
        XCTAssertEqual(
            EmailBookCellView.seriesInfoAttributedString(for: .book(inSeries))?.string,
            "Saga #2"
        )
    }

    func testConfiguredCellHasNoWIPOrCompleteLabel() {
        let cell = EmailBookCellView(frame: NSRect(x: 0, y: 0, width: 280, height: 120))
        let book = CalibreBook(
            id: 1,
            title: "WIP Story",
            wordCount: 5000,
            relativePath: "b1",
            authors: ["Author One"]
        )
        let meta = AO3MetadataRecord(
            storyURL: nil,
            workID: "1",
            authors: [],
            kudosCount: nil,
            wordCount: 5000,
            chapterCurrent: 2,
            chapterTotal: nil,
            isComplete: false,
            language: "English",
            publishedDate: "2024-03-01",
            updatedDate: nil,
            fandoms: ["Fandom"],
            relationships: [],
            characters: [],
            additionalTags: [],
            categories: [],
            ao3Collections: [],
            series: [],
            rating: nil,
            warnings: [],
            extractedAt: "2024-03-01T00:00:00Z"
        )

        cell.configure(
            content: EmailBookCellView.RowContent(
                item: .book(book),
                readPercent: 0.5,
                ao3Metadata: meta,
                isLiked: false,
                isInReadLater: false,
                collectionPills: [],
                showCollectionPills: false,
                searchBadge: nil,
                likeState: nil,
                readLaterState: nil
            ),
            onToggleLiked: { _ in },
            onToggleReadLater: { _ in }
        )

        let labels = Self.allTextFields(in: cell).map(\.stringValue)
        XCTAssertFalse(labels.contains("WIP"))
        XCTAssertFalse(labels.contains("Complete"))
        XCTAssertTrue(labels.contains("2/? ch"))
        XCTAssertTrue(labels.contains(WordCountFormatting.label(5000)))
        XCTAssertTrue(labels.contains("Pub 2024-03-01"))
    }

    func testRowHeightAccountsForSeriesInfoAndPills() {
        let standalone = CalibreBook(id: 1, title: "S", wordCount: 1000, relativePath: "b1", authors: ["A"])
        let inSeries = CalibreBook(
            id: 2,
            title: "S2",
            series: "My Series",
            seriesIndex: 1,
            wordCount: 1000,
            relativePath: "b2",
            authors: ["A"]
        )

        let baseNoPills = EmailBookCellView.rowHeight(for: .book(standalone), ao3Metadata: nil, hasPills: false)
        let withPills = EmailBookCellView.rowHeight(for: .book(standalone), ao3Metadata: nil, hasPills: true)
        let withSeriesAndPills = EmailBookCellView.rowHeight(for: .book(inSeries), ao3Metadata: nil, hasPills: true)

        XCTAssertEqual(withPills - baseNoPills, 22)
        XCTAssertEqual(withSeriesAndPills - withPills, 18)
    }

    private static func allTextFields(in view: NSView) -> [NSTextField] {
        var result: [NSTextField] = []
        for subview in view.subviews {
            if let field = subview as? NSTextField {
                result.append(field)
            }
            result.append(contentsOf: allTextFields(in: subview))
        }
        return result
    }
}
