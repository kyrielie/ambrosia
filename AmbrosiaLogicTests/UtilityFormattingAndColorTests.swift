// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import AppKit
import SwiftUI
import XCTest

final class UtilityFormattingAndColorTests: XCTestCase {

    func testWordCountCompactFormattingAcrossScales() {
        XCTAssertEqual(WordCountFormatting.compact(0), "0")
        XCTAssertEqual(WordCountFormatting.compact(850), "850")
        XCTAssertEqual(WordCountFormatting.compact(999), "999")
        XCTAssertEqual(WordCountFormatting.compact(1_000), "1.0k")
        XCTAssertEqual(WordCountFormatting.compact(12_340), "12.3k")
        XCTAssertEqual(WordCountFormatting.compact(1_000_000), "1.00M")
        XCTAssertEqual(WordCountFormatting.compact(1_250_000), "1.25M")
    }

    func testWordCountLabelMatchesCompactWithSuffix() {
        XCTAssertEqual(WordCountFormatting.label(850), "850 words")
        XCTAssertEqual(WordCountFormatting.label(12_340), "12.3k words")
        XCTAssertEqual(WordCountFormatting.label(1_250_000), "1.25M words")
    }

    func testNSColorSRGBHexRoundsInsteadOfTruncating() {
        let nearWhite = NSColor(srgbRed: 0.999, green: 0.999, blue: 0.999, alpha: 1.0)
        XCTAssertEqual(nearWhite.sRGBHexString, "#FFFFFF")

        let midTone = NSColor(srgbRed: 127.6 / 255.0, green: 0.0, blue: 255.0 / 255.0, alpha: 1.0)
        XCTAssertEqual(midTone.sRGBHexString, "#8000FF")
    }

    func testColorHexParsingAndRoundTrip() {
        XCTAssertEqual(Color(hex: "#FFFFFF")?.hexString, "#FFFFFF")
        XCTAssertEqual(Color(hex: " #abc ")?.hexString, "#AABBCC")
        XCTAssertEqual(Color(hex: "2F6690")?.hexString, "#2F6690")
        XCTAssertNil(Color(hex: ""))
        XCTAssertNil(Color(hex: "#12345"))
        XCTAssertNil(Color(hex: "#GGGGGG"))
    }

    func testWidgetHexSupportsThreeAndSixDigitsAndFallsBackToBlackOnInvalid() {
        XCTAssertEqual(Color(widgetHex: "#2F6690").hexString, "#2F6690")
        XCTAssertEqual(Color(widgetHex: "#F80").hexString, "#FF8800")
        XCTAssertEqual(Color(widgetHex: "not-a-color").hexString, "#000000")
        XCTAssertEqual(Color(widgetHex: "#12345").hexString, "#000000")
    }
}
