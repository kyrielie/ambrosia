// SPDX-License-Identifier: GPL-3.0-only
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
}
