// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import Foundation
import XCTest

final class ReaderCSSGeneratorTests: XCTestCase {

    private func sampleStyle(
        fontFamily: String = "Georgia, serif",
        fontSize: Int = 18,
        lineHeight: Double = 1.6,
        paragraphSpacing: Double = 0.8,
        textAlignmentCSS: String = "left",
        usesCustomAlignment: Bool = false,
        usesAutoHyphens: Bool = false,
        paragraphIndent: Double? = nil,
        paddingH: Int = 40,
        paddingV: Int = 24,
        maxWidth: Int = 720,
        allowReaderLinkClicks: Bool = true,
        readerBackgroundColor: String = "#FAF7F2",
        readerTextColor: String = "#222222",
        colsPerScreen: Int = 1
    ) -> ReaderStyleSnapshot {
        ReaderStyleSnapshot(
            fontFamily: fontFamily,
            fontSize: fontSize,
            lineHeight: lineHeight,
            paragraphSpacing: paragraphSpacing,
            textAlignmentCSS: textAlignmentCSS,
            usesCustomAlignment: usesCustomAlignment,
            usesAutoHyphens: usesAutoHyphens,
            paragraphIndent: paragraphIndent,
            paddingH: paddingH,
            paddingV: paddingV,
            maxWidth: maxWidth,
            allowReaderLinkClicks: allowReaderLinkClicks,
            readerBackgroundColor: readerBackgroundColor,
            readerTextColor: readerTextColor,
            fallbackBackgroundColor: "#FFFFFF",
            fallbackTextColor: "#111111",
            prefaceBorderColor: "#CCCCCC",
            prefaceBackgroundColor: "#F5F5F5",
            prefaceLabelColor: "#555555",
            highlightYellow: "#FFCC00",
            highlightRed: "#FF3B30",
            highlightGreen: "#34C759",
            highlightBlue: "#007AFF",
            highlightPurple: "#AF52DE",
            highlightOpacity: "72%",
            colsPerScreen: colsPerScreen
        )
    }

    func testRuleGateReflectsCustomAlignmentAndIndent() {
        let defaults = sampleStyle()
        XCTAssertEqual(defaults.cssRuleGate, ReaderCSSRuleGate(customAlignment: false, customIndent: false))

        let custom = sampleStyle(usesCustomAlignment: true, paragraphIndent: 1.5)
        XCTAssertEqual(custom.cssRuleGate, ReaderCSSRuleGate(customAlignment: true, customIndent: true))
    }

    func testVariableDeclarationsEmitExpectedCustomProperties() {
        let style = sampleStyle(usesAutoHyphens: true, paragraphIndent: 2.25, allowReaderLinkClicks: false)
        let vars = ReaderCSSGenerator.variableDeclarations(for: style)

        XCTAssertTrue(vars.contains("--ambrosia-font-size: 18px;"))
        XCTAssertTrue(vars.contains("--ambrosia-hyphens: auto;"))
        XCTAssertTrue(vars.contains("--ambrosia-paragraph-indent: 2.25em;"))
        XCTAssertTrue(vars.contains("--ambrosia-link-pointer-events: none;"))
    }

    func testStylesheetPaginatedFlagControlsBodyPaddingAndOptionalRules() {
        let scrollCSS = ReaderCSSGenerator.stylesheet(for: sampleStyle(), paginated: false)
        XCTAssertTrue(scrollCSS.contains("padding: var(--ambrosia-padding-v) var(--ambrosia-padding-h);"))
        XCTAssertFalse(scrollCSS.contains("text-align: var(--ambrosia-text-align);"))
        XCTAssertFalse(scrollCSS.contains("text-indent: var(--ambrosia-paragraph-indent);"))

        let pagedCSS = ReaderCSSGenerator.stylesheet(
            for: sampleStyle(usesCustomAlignment: true, paragraphIndent: 1.5),
            paginated: true
        )
        XCTAssertTrue(pagedCSS.contains("padding: 0;"))
        XCTAssertTrue(pagedCSS.contains("text-align: var(--ambrosia-text-align);"))
        XCTAssertTrue(pagedCSS.contains("text-indent: var(--ambrosia-paragraph-indent);"))
    }

    func testPaginatedColumnCSSComputesColumnsAndSingleColumnCap() {
        let singleCapped = ReaderCSSGenerator.paginatedColumnCSS(
            for: sampleStyle(paddingH: 40, maxWidth: 600, colsPerScreen: 1),
            viewportWidth: 1000,
            viewportHeight: 700
        )
        XCTAssertTrue(singleCapped.contains("column-width: 1000px !important;"))
        XCTAssertTrue(singleCapped.contains("column-gap: 0px !important;"))
        XCTAssertTrue(singleCapped.contains("max-width: 680px !important; margin: 0 auto !important;"))

        let twoColOdd = ReaderCSSGenerator.paginatedColumnCSS(
            for: sampleStyle(paddingH: 40, maxWidth: 600, colsPerScreen: 2),
            viewportWidth: 801,
            viewportHeight: 600
        )
        XCTAssertTrue(twoColOdd.contains("column-width: 400px !important;"))
        XCTAssertTrue(twoColOdd.contains("column-gap: 1px !important;"))
        XCTAssertTrue(twoColOdd.contains("max-width: none !important; margin: 0 !important;"))
    }

    func testSanitizersRejectInjectedCSSCharactersAndInvalidColors() {
        XCTAssertEqual(ReaderCSSGenerator.sanitizedCSSColor("#a1b2c3", fallback: "#FFFFFF"), "#a1b2c3")
        XCTAssertEqual(ReaderCSSGenerator.sanitizedCSSColor("#a1b2c3ff", fallback: "#FFFFFF"), "#a1b2c3ff")
        XCTAssertEqual(ReaderCSSGenerator.sanitizedCSSColor("red; background: url(x)", fallback: "#FFFFFF"), "#FFFFFF")

        XCTAssertEqual(
            ReaderCSSGenerator.sanitizedCSSFontFamily("Georgia; } body { color: red"),
            "Georgia  body  color: red"
        )
        XCTAssertEqual(ReaderCSSGenerator.sanitizedCSSFontFamily("  ;{}\n "), "Georgia, serif")
    }
}
