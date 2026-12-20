// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class ChapterNotesSpacingTests: XCTestCase {

    @MainActor
    func testReaderCSSIncludesNestedBlockquoteAndParagraphResetsForChapterNotes() {
        let css = ReaderPreferences.shared.css(paginated: false)
        XCTAssertTrue(css.contains(".notes blockquote"))
        XCTAssertTrue(css.contains(".chapter-notes blockquote"))
        XCTAssertTrue(css.contains(".notes p:last-child"))
        XCTAssertTrue(css.contains("div.meta + div.userstuff"))
        XCTAssertTrue(css.contains(".userstuff + .endnotes"))
    }

    func testHideStandardAfterwordPrunesEmptyAfterwordAndOrphanedHR() {
        let xhtml = """
        <html><body>
        <div class="userstuff"><p>Chapter text.</p></div>
        <div id="afterword">
            <hr/>
            <h2>Afterword</h2>
            <p>Please drop by the Archive and comment to let the creator know if you enjoyed their work!</p>
            <hr/>
        </div>
        </body></html>
        """
        let rendered = EPUBParser.sanitise(
            xhtml,
            userCSS: "",
            spineIndex: 1,
            isFirstSpineItem: false,
            hideStandardAO3Afterword: true
        )
        XCTAssertTrue(rendered.contains("Chapter text."))
        XCTAssertFalse(rendered.contains("id=\"afterword\""))
        XCTAssertFalse(rendered.contains("<hr"))
    }

    func testHideStandardAfterwordPreservesAuthorEndNotes() {
        let xhtml = """
        <html><body>
        <div class="userstuff"><p>Chapter text.</p></div>
        <div id="afterword">
            <hr/>
            <h2>Afterword</h2>
            <p>End Notes</p>
            <blockquote class="userstuff"><p>Thanks for reading!</p></blockquote>
            <p>Please drop by the Archive and comment to let the creator know if you enjoyed their work!</p>
            <hr/>
        </div>
        </body></html>
        """
        let rendered = EPUBParser.sanitise(
            xhtml,
            userCSS: "",
            spineIndex: 1,
            isFirstSpineItem: false,
            hideStandardAO3Afterword: true
        )
        XCTAssertTrue(rendered.contains("Thanks for reading!"))
        XCTAssertTrue(rendered.contains("ambrosia-afterword-endnotes-heading"))
        XCTAssertFalse(rendered.contains("Please drop by the Archive"))
    }
}
