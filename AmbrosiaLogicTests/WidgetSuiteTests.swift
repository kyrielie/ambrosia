import SwiftUI
import XCTest

final class WidgetSuiteTests: XCTestCase {
    // MARK: - 1. WidgetSnapshot Serialization & Backward Compatibility

    func testPlaceholderRoundTrip() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(WidgetSnapshot.placeholder)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WidgetSnapshot.self, from: data)
        XCTAssertEqual(decoded, WidgetSnapshot.placeholder)
    }

    func testMinimalV1JSONDefaults() throws {
        let json = Data("""
        {
          "schemaVersion": 1,
          "generatedAt": "2026-12-08T12:00:00Z",
          "libraryHash": "abc123",
          "libraryName": "TestLib",
          "theme": {
            "appAppearance": "system",
            "accentPrimaryHex": "#112233",
            "accentSecondaryHex": "#445566",
            "surfaceLightHex": "#FFFFFF",
            "surfaceDarkHex": "#1C1C1E",
            "readerBgLightHex": "#FFFFFF",
            "readerBgDarkHex": "#1C1C1E",
            "readerFgLightHex": "#000000",
            "readerFgDarkHex": "#FFFFFF",
            "readerFontFamily": "Georgia",
            "readerTextAlignment": "left",
            "highlightColors": {
              "yellow": "#FFFF00",
              "orange": "#FFA500",
              "pink": "#FFC0CB",
              "green": "#00FF00",
              "blue": "#0000FF",
              "purple": "#800080"
            },
            "romanticBarHex": "#EC4899",
            "platonicBarHex": "#3B82F6"
          },
          "today": {
            "activeMinutes": 10,
            "wordsRead": 1000,
            "currentStreakDays": 1,
            "goalBooksCompleted": 0,
            "goalBooksTarget": 12
          },
          "currentlyReading": [
            {
              "id": 1,
              "libraryHash": "abc123",
              "title": "Sample",
              "author": "Author",
              "wordCount": 5000,
              "readPercent": 25,
              "lastOffset": 100,
              "fandom": null,
              "relationship": null,
              "seriesName": null,
              "seriesIndex": null
            }
          ],
          "insights": {
            "heatmapDays": [],
            "topFandoms": [],
            "topRelationships": [],
            "monthlyWords": []
          },
          "sentences": [],
          "readLaterPool": [],
          "nextInSeries": null
        }""".utf8)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snap = try decoder.decode(WidgetSnapshot.self, from: json)

        XCTAssertEqual(snap.theme.defaultWidgetStyle, .modern)
        XCTAssertEqual(snap.theme.vibrantPaletteKey, "default")
        let item = try XCTUnwrap(snap.currentlyReading.first)
        XCTAssertEqual(item.rating, "NR")
        XCTAssertEqual(item.category, "Gen")
        XCTAssertFalse(item.hasArchiveWarning)
        XCTAssertTrue(item.isComplete)
        XCTAssertEqual(item.tags, [])
    }

    // MARK: - 2. WidgetSelectionMath & ReadLaterLengthBucket

    func testIndexedPosition() {
        XCTAssertNil(WidgetSelectionMath.indexedPosition(count: 0, seed: 5, cursor: 2))
        XCTAssertEqual(WidgetSelectionMath.indexedPosition(count: 5, seed: 3, cursor: 4), 2)

        for seed in [-100, -1, 0, 7] {
            for cursor in [-50, -1, 0, 13] {
                let pos = WidgetSelectionMath.indexedPosition(count: 5, seed: seed, cursor: cursor)
                XCTAssertNotNil(pos)
                if let pos {
                    XCTAssertTrue((0..<5).contains(pos))
                }
            }
        }""".utf8)
    }

    func testDailySeed() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        let morning = try XCTUnwrap(cal.date(from: DateComponents(year: 2024, month: 6, day: 15, hour: 0, minute: 1)))
        let night = try XCTUnwrap(cal.date(from: DateComponents(year: 2024, month: 6, day: 15, hour: 23, minute: 59)))
        XCTAssertEqual(
            WidgetSelectionMath.dailySeed(for: morning, calendar: cal),
            WidgetSelectionMath.dailySeed(for: night, calendar: cal)
        )

        let dec31 = try XCTUnwrap(cal.date(from: DateComponents(year: 2024, month: 12, day: 31, hour: 12)))
        let jan1 = try XCTUnwrap(cal.date(from: DateComponents(year: 2025, month: 1, day: 1, hour: 12)))
        XCTAssertNotEqual(
            WidgetSelectionMath.dailySeed(for: dec31, calendar: cal),
            WidgetSelectionMath.dailySeed(for: jan1, calendar: cal)
        )
    }

    func testReadLaterLengthBucketBoundaries() {
        XCTAssertTrue(ReadLaterLengthBucket.any.matches(wordCount: 0))
        XCTAssertFalse(ReadLaterLengthBucket.quick.matches(wordCount: 0))
        XCTAssertTrue(ReadLaterLengthBucket.quick.matches(wordCount: 1))
        XCTAssertTrue(ReadLaterLengthBucket.quick.matches(wordCount: 9_999))
        XCTAssertFalse(ReadLaterLengthBucket.quick.matches(wordCount: 10_000))

        XCTAssertFalse(ReadLaterLengthBucket.evening.matches(wordCount: 9_999))
        XCTAssertTrue(ReadLaterLengthBucket.evening.matches(wordCount: 10_000))
        XCTAssertTrue(ReadLaterLengthBucket.evening.matches(wordCount: 40_000))
        XCTAssertFalse(ReadLaterLengthBucket.evening.matches(wordCount: 40_001))

        XCTAssertFalse(ReadLaterLengthBucket.longfic.matches(wordCount: 40_000))
        XCTAssertTrue(ReadLaterLengthBucket.longfic.matches(wordCount: 40_001))
    }

    // MARK: - 3. WidgetStylePalette Invariants

    func testPaletteRenderingModeAndContrastInvariants() {
        let theme = WidgetSnapshot.placeholder.theme
        for style in WidgetStyle.allCases {
            for colorScheme in [ColorScheme.light, .dark] {
                for mode in [WidgetRenderModeKind.fullColor, .accented, .vibrant] {
                    let palette = WidgetStylePalette.resolve(
                        style: style,
                        colorScheme: colorScheme,
                        renderMode: mode,
                        theme: theme
                    )
                    if mode != .fullColor {
                        XCTAssertFalse(palette.isOpaqueCanvas, "\(style) \(colorScheme) \(mode)")
                        XCTAssertFalse(palette.usesMaterialCanvas, "\(style) \(colorScheme) \(mode)")
                        XCTAssertTrue(palette.canvasGradientHexes.isEmpty, "\(style) \(colorScheme) \(mode)")
                        XCTAssertLessThan(palette.progressTrackOpacity, 1.0, "\(style) \(colorScheme) \(mode)")
                    }
                    if style == .glassy && colorScheme == .light {
                        XCTAssertNotEqual(palette.progressTrackHex.uppercased(), "#FFFFFF")
                    }
                }
            }
        }
    }

    func testVibrantGradientsAllKeysValidHex() {
        let keys = [
            "default", "rosePine", "sepia", "forest", "slate", "berry",
            "ocean", "sunset", "lavender", "moss", "coral", "midnight", "amber"
        ]
        for key in keys {
            for isDark in [false, true] {
                let colors = WidgetStylePalette.vibrantGradient(for: key, isDark: isDark)
                XCTAssertEqual(colors.count, 3, "key=\(key) isDark=\(isDark)")
                for hex in colors {
                    XCTAssertTrue(hex.hasPrefix("#") && hex.count == 7, "Invalid hex \(hex)")
                }
            }
        }
    }

    func testWidgetStyleOptionResolved() {
        XCTAssertEqual(WidgetStyleOption.appDefault.resolved(defaultStyle: .ao3), .ao3)
        XCTAssertEqual(WidgetStyleOption.glassy.resolved(defaultStyle: .ao3), .glassy)
    }

    // MARK: - 4. Deep-Link URLs

    func testDeepLinkURLFormatting() {
        let work = WidgetWorkItem(
            calibreID: 42,
            libraryHash: "h1",
            title: "T",
            author: "A",
            primaryFandom: "Fandom",
            wordCount: 100,
            readPercent: 10,
            lastOpenedDate: nil
        )
        XCTAssertEqual(work.deepLinkURL?.absoluteString, "ambrosia://book/h1/42")

        let annotatedSentence = WidgetSentenceItem(
            id: "s1",
            calibreID: 42,
            libraryHash: "h1",
            title: "T",
            author: "A",
            sentence: "Hello world",
            highlightStartUTF16: 0,
            highlightLengthUTF16: 5,
            colorKey: "yellow",
            annotationID: "ann-9",
            offsetUTF16: 10
        )
        XCTAssertEqual(annotatedSentence.deepLinkURL?.absoluteString, "ambrosia://book/h1/42?annotation=ann-9")

        let unannotatedSentence = WidgetSentenceItem(
            id: "s2",
            calibreID: 42,
            libraryHash: "h1",
            title: "T",
            author: "A",
            sentence: "Hello world",
            highlightStartUTF16: 0,
            highlightLengthUTF16: 5,
            colorKey: "yellow",
            annotationID: nil,
            offsetUTF16: 77
        )
        XCTAssertEqual(unannotatedSentence.deepLinkURL?.absoluteString, "ambrosia://book/h1/42?offset=77")
    }
}
