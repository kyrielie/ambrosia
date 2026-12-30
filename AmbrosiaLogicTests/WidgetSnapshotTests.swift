// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import XCTest

final class WidgetSnapshotTests: XCTestCase {

    func testSnapshotRoundTripJSON() throws {
        let original = WidgetSnapshot.placeholder
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(original)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WidgetSnapshot.self, from: data)

        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.theme.defaultWidgetStyle, .modern)
        XCTAssertEqual(decoded.currentlyReading.first?.rating, "T")
    }

    func testThemeSnapshotDecodesLegacyPayloadWithoutStyleFields() throws {
        let legacyJSON = """
        {
          "surfaceLightHex": "#FFFFFF",
          "surfaceDarkHex": "#1C1C1E",
          "accentPrimaryHex": "#2F6690",
          "accentSecondaryHex": "#7EC8E3",
          "romanticBarHex": "#EC4899",
          "platonicBarHex": "#3B82F6",
          "readerBgLightHex": "#FFFDF6",
          "readerBgDarkHex": "#242426",
          "readerFgLightHex": "#1A1A1A",
          "readerFgDarkHex": "#E8E0D4",
          "readerFontFamily": "Iowan Old Style",
          "readerTextAlignment": "left",
          "highlightColors": {"yellow": "#FFCC00"}
        }
        """
        let data = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(WidgetThemeSnapshot.self, from: data)
        XCTAssertEqual(decoded.defaultWidgetStyle, .modern)
        XCTAssertEqual(decoded.vibrantPaletteKey, "default")
        XCTAssertEqual(decoded.rotationCadence, .daily)
        XCTAssertEqual(decoded.sentencePaperStyle, .matchReader)
        XCTAssertEqual(decoded.sentenceFontStyle, .matchReader)
        XCTAssertEqual(decoded.sentenceAlignment, .matchReader)
        XCTAssertEqual(decoded.sentenceTextSize, .standard)
    }

    func testReadLaterLengthBuckets() {
        XCTAssertTrue(ReadLaterLengthBucket.any.matches(wordCount: 500))
        XCTAssertTrue(ReadLaterLengthBucket.quick.matches(wordCount: 9_999))
        XCTAssertFalse(ReadLaterLengthBucket.quick.matches(wordCount: 10_000))
        XCTAssertTrue(ReadLaterLengthBucket.evening.matches(wordCount: 10_000))
        XCTAssertTrue(ReadLaterLengthBucket.evening.matches(wordCount: 40_000))
        XCTAssertFalse(ReadLaterLengthBucket.evening.matches(wordCount: 40_001))
        XCTAssertTrue(ReadLaterLengthBucket.longfic.matches(wordCount: 40_001))
    }

    func testWidgetSelectionMathWrapAround() {
        XCTAssertNil(WidgetSelectionMath.indexedPosition(count: 0, seed: 10, cursor: 0))
        let first = WidgetSelectionMath.indexedPosition(count: 5, seed: 10, cursor: 0)
        let wrapped = WidgetSelectionMath.indexedPosition(count: 5, seed: 10, cursor: 5)
        XCTAssertEqual(first, 0)
        XCTAssertEqual(wrapped, 0)
        XCTAssertEqual(WidgetSelectionMath.indexedPosition(count: 5, seed: 12, cursor: 4), 1)
    }

    func testWithThemePreservesDataAndUpdatesStyleAndRotation() {
        let base = WidgetSnapshot.placeholder
        let customTheme = WidgetThemeSnapshot(
            surfaceLightHex: "#FFFFFF",
            surfaceDarkHex: "#1C1C1E",
            accentPrimaryHex: "#990000",
            accentSecondaryHex: "#5998D6",
            romanticBarHex: "#EC4899",
            platonicBarHex: "#3B82F6",
            readerBgLightHex: "#FFFDF6",
            readerBgDarkHex: "#242426",
            readerFgLightHex: "#1A1A1A",
            readerFgDarkHex: "#E8E0D4",
            readerFontFamily: "Palatino",
            readerTextAlignment: "center",
            highlightColors: ["yellow": "#FFCC00"],
            defaultWidgetStyle: .ao3,
            vibrantPaletteKey: "crimson",
            rotationCadence: .every4Hours,
            sentencePaperStyle: .sepia,
            sentenceFontStyle: .georgia,
            sentenceAlignment: .center,
            sentenceTextSize: .large
        )

        let updated = WidgetSnapshotMerger.withTheme(base, theme: customTheme, generatedAt: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(updated.theme, customTheme)
        XCTAssertEqual(updated.currentlyReading, base.currentlyReading)
        XCTAssertEqual(updated.sentences, base.sentences)
        XCTAssertEqual(updated.readLaterPool, base.readLaterPool)
        XCTAssertEqual(updated.insights, base.insights)
        XCTAssertEqual(updated.today, base.today)
    }

    func testSnapshotMergerWeightedWordsPerHour() throws {
        let fastSnap = WidgetSnapshot(
            libraryHash: "libA",
            libraryName: "A",
            theme: .defaultTheme,
            today: WidgetTodayStats(activeMinutes: 60, wordsRead: 20_000, currentStreakDays: 2, goalCompleted: 1, goalTarget: 10),
            currentlyReading: [],
            insights: WidgetInsightsSnapshot(
                wordsPerHour: 20_000,
                activeSeconds: 3_600,
                heatmapDays: [],
                topFandoms: [],
                topRelationships: [],
                monthlyWords: []
            ),
            sentences: [],
            readLaterPool: []
        )
        let slowSnap = WidgetSnapshot(
            libraryHash: "libB",
            libraryName: "B",
            theme: .defaultTheme,
            today: WidgetTodayStats(activeMinutes: 180, wordsRead: 30_000, currentStreakDays: 4, goalCompleted: 2, goalTarget: 10),
            currentlyReading: [],
            insights: WidgetInsightsSnapshot(
                wordsPerHour: 10_000,
                activeSeconds: 10_800,
                heatmapDays: [],
                topFandoms: [],
                topRelationships: [],
                monthlyWords: []
            ),
            sentences: [],
            readLaterPool: []
        )

        let merged = try XCTUnwrap(WidgetSnapshotMerger.merge(snapshots: [fastSnap, slowSnap], theme: .defaultTheme))
        // Weighted average: (20000 * 3600 + 10000 * 10800) / 14400 = 12500
        XCTAssertEqual(merged.insights.wordsPerHour, 12_500, accuracy: 0.01)
        XCTAssertEqual(merged.insights.activeSeconds, 14_400, accuracy: 0.01)
    }
}
