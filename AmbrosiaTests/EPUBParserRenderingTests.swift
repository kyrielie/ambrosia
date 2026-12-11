// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class EPUBParserRenderingTests: XCTestCase {

    func testSanitiseInjectsHeadWhenMissingAndStripsUnsafeSchemes() {
        let fragment = """
        <p>Hello <a href="https://example.org/story">safe link</a> and
        <a href="data:text/html,<script>alert(1)</script>">bad link</a></p>
        <img src="data:image/png;base64,iVBORw0KGgo=" alt="cover">
        """

        let result = EPUBParser.sanitise(fragment, userCSS: "p { line-height: 1.5; }", spineIndex: 2)

        XCTAssertTrue(result.contains("p { line-height: 1.5; }"))
        XCTAssertTrue(result.contains("window.currentSpineIndex = 2;"))
        XCTAssertTrue(result.contains("https://example.org/story"))
        XCTAssertTrue(result.contains("data:image/png;base64"))
        XCTAssertFalse(result.contains("data:text/html"))
    }

    func testExtractBodyContentCollapseSpacerParagraphsToggle() {
        let html = """
        <html><body>
        <p>First paragraph.</p>
        <p>&nbsp;</p>
        <p>Second paragraph.</p>
        </body></html>
        """

        let collapsed = EPUBParser.extractBodyContent(
            from: html,
            isFirstSpineItem: false,
            collapseSpacerParagraphs: true
        )
        let preserved = EPUBParser.extractBodyContent(
            from: html,
            isFirstSpineItem: false,
            collapseSpacerParagraphs: false
        )

        XCTAssertTrue(collapsed.contains("First paragraph."))
        XCTAssertTrue(collapsed.contains("Second paragraph."))
        XCTAssertNotEqual(collapsed, preserved)
    }

    func testSanitisePreservesContentWhenAfterwordToggleChanges() {
        let html = """
        <html><head><title>Afterword</title></head><body>
        <div id="afterword">
            <p>Please drop by the Archive and comment to let the creator know if you enjoyed their work!</p>
            <p>Author closing note stays visible.</p>
        </div>
        </body></html>
        """

        let hidden = EPUBParser.sanitise(
            html,
            userCSS: "",
            spineIndex: 1,
            hideStandardAO3Afterword: true
        )
        let shown = EPUBParser.sanitise(
            html,
            userCSS: "",
            spineIndex: 1,
            hideStandardAO3Afterword: false
        )

        XCTAssertTrue(hidden.contains("Author closing note stays visible."))
        XCTAssertTrue(shown.contains("Author closing note stays visible."))
        XCTAssertTrue(shown.contains("Please drop by the Archive"))
    }
}
