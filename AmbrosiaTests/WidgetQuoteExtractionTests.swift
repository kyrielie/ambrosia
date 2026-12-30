import AmbrosiaShared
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

    func testDeterministicSampleShufflesSmallAndLargePoolsUniformly() {
        let smallIDs = Array(1...80)
        let sampledSmall = WidgetSelectionMath.deterministicSample(ids: smallIDs, limit: 120, seed: 20261221)
        XCTAssertEqual(sampledSmall.count, 80)
        XCTAssertNotEqual(sampledSmall, smallIDs, "Small pools must still be shuffled instead of staying in Calibre import order")

        let largeIDs = Array(1...1000)
        let sampledLarge = WidgetSelectionMath.deterministicSample(ids: largeIDs, limit: 50, seed: 20261221)
        XCTAssertEqual(sampledLarge.count, 50)
        let highIDCount = sampledLarge.filter { $0 > 500 }.count
        XCTAssertGreaterThan(highIDCount, 10, "Sample should span the full ID range rather than clustering on low IDs")
    }

    @MainActor
    func testDiversifyByAuthorCapsDominantAuthorAndBackfillsSingleAuthorPool() {
        struct MockWork {
            let id: Int
            let author: String
        }
        var mixed: [MockWork] = (1...40).map { MockWork(id: $0, author: "Prolific Author") }
        mixed += (41...70).map { MockWork(id: $0, author: "Author \($0)") }

        let diversified = WidgetSnapshotWriter.diversifyByAuthor(mixed, limit: 20, maxPerAuthor: 2) { $0.author }
        XCTAssertEqual(diversified.count, 20)
        let prolificCount = diversified.filter { $0.author == "Prolific Author" }.count
        XCTAssertEqual(prolificCount, 2, "Primary pass should cap a single author when other authors are available")

        let singleAuthor = (1...15).map { MockWork(id: $0, author: "Solo Author") }
        let backfilled = WidgetSnapshotWriter.diversifyByAuthor(singleAuthor, limit: 10, maxPerAuthor: 2) { $0.author }
        XCTAssertEqual(backfilled.count, 10, "Backfill should still fill up to limit when the pool only contains one author")
    }

    func testManualRefreshNonceProducesFreshSampledPool() {
        let ids = Array(1...300)
        let baseSeed = 20261221
        let sampleA = WidgetSelectionMath.deterministicSample(ids: ids, limit: 50, seed: baseSeed)
        let sampleB = WidgetSelectionMath.deterministicSample(ids: ids, limit: 50, seed: baseSeed &+ 7_919)
        XCTAssertNotEqual(sampleA, sampleB, "Bumping manual refresh nonce must draw a new set of books")
    }
}
