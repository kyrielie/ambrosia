// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import XCTest
@testable import Ambrosia

@MainActor
final class WidgetSettingsViewModelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        WidgetPreferences.sentencePaperStyle = .sepia
        WidgetPreferences.sentenceFontStyle = .georgia
        WidgetPreferences.sentenceAlignment = .center
        WidgetPreferences.tagMaxWorkCount = 10
    }

    func testQuoteFormatModeInfer() {
        XCTAssertEqual(
            WidgetQuoteFormatMode.infer(paper: .widgetStyle, font: .sansSerif, alignment: .leading),
            .matchWidget
        )
        XCTAssertEqual(
            WidgetQuoteFormatMode.infer(paper: .matchReader, font: .matchReader, alignment: .matchReader),
            .matchReader
        )
        XCTAssertEqual(
            WidgetQuoteFormatMode.infer(paper: .sepia, font: .georgia, alignment: .center),
            .custom
        )
    }

    func testBookPoolPresetMatch() {
        XCTAssertEqual(WidgetBookPoolPreset.match(WidgetPreferences.readLaterPreset()), .readLater)
        XCTAssertEqual(WidgetBookPoolPreset.match(WidgetPreferences.entireLibraryPreset()), .entireLibrary)
        XCTAssertEqual(WidgetBookPoolPreset.match(FilterExpression()), .entireLibrary)
        XCTAssertEqual(WidgetBookPoolPreset.match(WidgetPreferences.likedPreset()), .liked)
        XCTAssertEqual(WidgetBookPoolPreset.match(WidgetPreferences.completeOnlyPreset()), .completeOnly)
    }

    func testQuoteFormatModeBatchesStyleUpdatesIntoSingleRefresh() {
        var styleRefreshKinds: [[String]?] = []
        let model = WidgetSettingsViewModel(
            onForceRefresh: {},
            onStyleRefresh: { kinds in styleRefreshKinds.append(kinds) }
        )
        XCTAssertEqual(model.quoteFormatMode, .custom)

        model.quoteFormatMode = .matchReader
        XCTAssertEqual(model.sentencePaperStyle, .matchReader)
        XCTAssertEqual(model.sentenceFontStyle, .matchReader)
        XCTAssertEqual(model.sentenceAlignment, .matchReader)
        XCTAssertEqual(styleRefreshKinds.count, 1)
        XCTAssertEqual(styleRefreshKinds.first.flatMap { $0 }, [WidgetKindID.plainSentence])

        model.quoteFormatMode = .matchWidget
        XCTAssertEqual(model.sentencePaperStyle, .widgetStyle)
        XCTAssertEqual(model.sentenceFontStyle, .sansSerif)
        XCTAssertEqual(model.sentenceAlignment, .leading)
        XCTAssertEqual(styleRefreshKinds.count, 2)
    }

    func testTagMaxWorkCountClampsToValidBounds() {
        var forceRefreshCount = 0
        let model = WidgetSettingsViewModel(
            onForceRefresh: { forceRefreshCount += 1 },
            onStyleRefresh: { _ in }
        )

        model.tagMaxWorkCount = 0
        XCTAssertEqual(model.tagMaxWorkCount, 2)
        XCTAssertEqual(WidgetPreferences.tagMaxWorkCount, 2)
        XCTAssertEqual(forceRefreshCount, 1)

        model.tagMaxWorkCount = 50_000
        XCTAssertEqual(model.tagMaxWorkCount, 9_999)
        XCTAssertEqual(WidgetPreferences.tagMaxWorkCount, 9_999)
        XCTAssertEqual(forceRefreshCount, 2)
    }
}
