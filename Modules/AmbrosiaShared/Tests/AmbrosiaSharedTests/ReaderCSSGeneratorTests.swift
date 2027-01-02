import Foundation
import Testing
@testable import AmbrosiaShared

@Suite("ReaderCSSGenerator")
struct ReaderCSSGeneratorTests {

    private func makeSnapshot(
        fontFamily: String = "Georgia, serif",
        fontSize: Int = 18,
        usesCustomAlignment: Bool = false,
        paragraphIndent: Double? = nil,
        maxWidth: Int = 680,
        paddingH: Int = 40,
        paddingV: Int = 32,
        colsPerScreen: Int = 1
    ) -> ReaderStyleSnapshot {
        ReaderStyleSnapshot(
            fontFamily: fontFamily,
            fontSize: fontSize,
            lineHeight: 1.65,
            paragraphSpacing: 0.9,
            textAlignmentCSS: "justify",
            usesCustomAlignment: usesCustomAlignment,
            usesAutoHyphens: true,
            paragraphIndent: paragraphIndent,
            paddingH: paddingH,
            paddingV: paddingV,
            maxWidth: maxWidth,
            allowReaderLinkClicks: true,
            readerBackgroundColor: "#FAF8F5",
            readerTextColor: "#1E1E1E",
            fallbackBackgroundColor: "#FFFFFF",
            fallbackTextColor: "#000000",
            prefaceBorderColor: "#CCCCCC",
            prefaceBackgroundColor: "#F2EFE9",
            prefaceLabelColor: "#666666",
            highlightYellow: "#FFE066",
            highlightRed: "#FF8787",
            highlightGreen: "#8CE99A",
            highlightBlue: "#74C0FC",
            highlightPurple: "#D0BFFF",
            highlightOpacity: "0.4",
            colsPerScreen: colsPerScreen
        )
    }

    @Test("sanitizedCSSColor accepts 6-digit and 8-digit hex and falls back on injection")
    func sanitizedCSSColor() {
        #expect(ReaderCSSGenerator.sanitizedCSSColor(" #1a2B3c ", fallback: "#000000") == "#1a2B3c")
        #expect(ReaderCSSGenerator.sanitizedCSSColor("#112233AA", fallback: "#000000") == "#112233AA")
        #expect(ReaderCSSGenerator.sanitizedCSSColor("#FFF", fallback: "#000000") == "#000000")
        #expect(ReaderCSSGenerator.sanitizedCSSColor("red; body{display:none}", fallback: "#FFFFFF") == "#FFFFFF")
    }

    @Test("sanitizedCSSFontFamily strips CSS injection delimiters and falls back when empty")
    func sanitizedCSSFontFamily() {
        #expect(ReaderCSSGenerator.sanitizedCSSFontFamily("Palatino; } body { color: red }") == "Palatino  body  color: red")
        #expect(ReaderCSSGenerator.sanitizedCSSFontFamily(" ;{}<>\n ") == "Georgia, serif")
        #expect(ReaderCSSGenerator.sanitizedCSSFontFamily("Charter, Georgia, serif") == "Charter, Georgia, serif")
    }

    @Test("cssRuleGate reflects alignment and paragraph indent flags")
    func cssRuleGate() {
        let defaultGate = makeSnapshot().cssRuleGate
        #expect(defaultGate == ReaderCSSRuleGate(customAlignment: false, customIndent: false))

        let customGate = makeSnapshot(usesCustomAlignment: true, paragraphIndent: 1.5).cssRuleGate
        #expect(customGate == ReaderCSSRuleGate(customAlignment: true, customIndent: true))
    }

    @Test("paginatedColumnCSS computes single-column and multi-column geometry")
    func paginatedColumnCSS() {
        let single = makeSnapshot(maxWidth: 600, paddingH: 40, paddingV: 24, colsPerScreen: 1)
        let singleCSS = ReaderCSSGenerator.paginatedColumnCSS(
            for: single,
            viewportWidth: 1000,
            viewportHeight: 700
        )
        #expect(singleCSS.contains("column-width: 1000px !important;"))
        #expect(singleCSS.contains("column-gap: 0px !important;"))
        #expect(singleCSS.contains("max-width: 680px !important; margin: 0 auto !important;"))

        let twoCol = makeSnapshot(colsPerScreen: 2)
        let twoColCSS = ReaderCSSGenerator.paginatedColumnCSS(
            for: twoCol,
            viewportWidth: 1001,
            viewportHeight: 700
        )
        #expect(twoColCSS.contains("column-width: 500px !important;"))
        #expect(twoColCSS.contains("column-gap: 1px !important;"))
        #expect(twoColCSS.contains("max-width: none !important; margin: 0 !important;"))
    }

    @Test("stylesheet emits root variables and respects paginated vs scroll mode")
    func stylesheetModes() {
        let style = makeSnapshot(fontSize: 20)
        let vars = ReaderCSSGenerator.variableDeclarations(for: style)
        #expect(vars.contains("20px"))
        #expect(vars.contains("#FAF8F5"))

        let scrollCSS = ReaderCSSGenerator.stylesheet(for: style, paginated: false)
        let pagedCSS = ReaderCSSGenerator.stylesheet(for: style, paginated: true)
        #expect(!scrollCSS.isEmpty)
        #expect(!pagedCSS.isEmpty)
        #expect(scrollCSS.contains("Georgia, serif"))
    }
}
