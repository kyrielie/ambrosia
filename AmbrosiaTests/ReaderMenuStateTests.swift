import XCTest
@testable import Ambrosia

@MainActor
final class ReaderMenuStateTests: XCTestCase {

    func testDefaultStateAndUpdates() {
        let state = ReaderMenuState()
        XCTAssertFalse(state.isReaderFocused)
        XCTAssertFalse(state.canGoPreviousPage)
        XCTAssertFalse(state.canGoNextPage)
        XCTAssertFalse(state.canGoPreviousChapter)
        XCTAssertFalse(state.canGoNextChapter)
        XCTAssertFalse(state.isCurrentWorkLiked)
        XCTAssertFalse(state.isCurrentWorkInReadLater)
        XCTAssertFalse(state.isSeriesReader)
        XCTAssertEqual(state.seriesLikeState, .none)
        XCTAssertEqual(state.seriesReadLaterState, .none)
        XCTAssertEqual(state.libraryViewMode, .list)

        state.isReaderFocused = true
        state.isSeriesReader = true
        state.seriesLikeState = .partial
        state.libraryViewMode = .email

        XCTAssertTrue(state.isReaderFocused)
        XCTAssertTrue(state.isSeriesReader)
        XCTAssertEqual(state.seriesLikeState, .partial)
        XCTAssertEqual(state.libraryViewMode, .email)
    }

    func testReaderSearchExcerptDistinctMatchesAndRangeAfterWhitespaceNormalization() {
        let text = "First paragraph has   many   words before the target alpha here and more words after. "
            + String(repeating: "Filler sentence in between. ", count: 6)
            + "Second occurrence has different context around alpha in the later section."

        let ns = text as NSString
        let firstRange = ns.range(of: "alpha")
        let secondRange = ns.range(
            of: "alpha",
            options: [],
            range: NSRange(location: NSMaxRange(firstRange), length: ns.length - NSMaxRange(firstRange))
        )

        let ex1 = ReaderSearchExcerpt.make(text: text, matchRange: firstRange)
        let ex2 = ReaderSearchExcerpt.make(text: text, matchRange: secondRange)

        XCTAssertNotEqual(ex1.excerpt, ex2.excerpt)
        XCTAssertEqual((ex1.excerpt as NSString).substring(with: ex1.matchRangeInExcerpt), "alpha")
        XCTAssertEqual((ex2.excerpt as NSString).substring(with: ex2.matchRangeInExcerpt), "alpha")
    }
}
