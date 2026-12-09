import Foundation
import XCTest
@testable import Ambrosia

final class WidgetQuoteExtractionTests: XCTestCase {
    @MainActor
    func testExtractSummaryQuoteStripsHTMLAndPrefix() {
        let html = "<p><strong>Summary:</strong> The rain fell over the harbor for three days. Nobody expected the lighthouse to answer back.</p>"
        let quote = WidgetSnapshotWriter.extractSummaryQuote(from: html, maxChars: 200)
        XCTAssertEqual(
            quote,
            "The rain fell over the harbor for three days. Nobody expected the lighthouse to answer back."
        )
    }

    @MainActor
    func testExtractSummaryQuoteClipsAtSentenceBoundary() {
        let longText = "First sentence is comfortably long enough to stand on its own right here. "
            + "Second sentence pushes the summary well past the character limit so it should be dropped cleanly."
        let quote = WidgetSnapshotWriter.extractSummaryQuote(from: longText, maxChars: 95)
        XCTAssertEqual(quote, "First sentence is comfortably long enough to stand on its own right here.")
    }

    @MainActor
    func testCleanPassageQuoteRejectsShortAndBoilerplateLines() {
        XCTAssertNil(WidgetSnapshotWriter.cleanPassageQuote("Too short."))
        XCTAssertNil(WidgetSnapshotWriter.cleanPassageQuote("Chapter 4: A long enough chapter heading that should still be skipped as boilerplate."))
        let validPassage = "She folded the letter twice and slipped it beneath the saucer "
            + "before the kettle finished boiling."
        XCTAssertNotNil(WidgetSnapshotWriter.cleanPassageQuote(validPassage))
    }
}
