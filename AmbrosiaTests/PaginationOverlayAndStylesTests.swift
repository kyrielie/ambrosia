import WebKit
import XCTest
@testable import Ambrosia

@MainActor
final class PaginationOverlayAndStylesTests: XCTestCase {

    private final class NavigationWaiter: NSObject, WKNavigationDelegate {
        private var continuation: CheckedContinuation<Void, Never>?

        func load(_ html: String, in webView: WKWebView) async {
            await withCheckedContinuation { cont in
                self.continuation = cont
                webView.navigationDelegate = self
                webView.loadHTMLString(html, baseURL: nil)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume()
            continuation = nil
        }
    }

    func testHighlightAndGlowPassagePreserveDOMTextAcrossInlineElementsAndRapidJumps() async throws {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let waiter = NavigationWaiter()
        let html = """
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><meta charset="utf-8"/></head>
        <body>
            <p>First paragraph with <em>italicized words inside</em> and <strong>bold text</strong>
            that spans well past eighty characters to exercise multi-node ranges.</p>
            <p>Second paragraph with <a href="#note">an inline link</a> and additional narrative
            text for passage glow testing across element boundaries.</p>
        </body>
        </html>
        """
        await waiter.load(html, in: webView)
        _ = try await webView.evaluateJavaScript(PaginationJS.script)

        let baselineText = try await webView.evaluateJavaScript("document.body.textContent") as? String
        XCTAssertNotNil(baselineText)

        // Rapid consecutive highlight jumps across <em> boundary
        _ = try await webView.evaluateJavaScript("window.ambrosiaHighlight(10);")
        let overlayDuringFirst = try await webView.evaluateJavaScript(
            "document.getElementById('__ambrosia_highlight__') !== null"
        ) as? Bool
        XCTAssertEqual(overlayDuringFirst, true)

        _ = try await webView.evaluateJavaScript("window.ambrosiaHighlight(22);")
        let textAfterSecondHighlight = try await webView.evaluateJavaScript("document.body.textContent") as? String
        XCTAssertEqual(textAfterSecondHighlight, baselineText)

        // Passage glow across <a> boundary
        _ = try await webView.evaluateJavaScript("window.ambrosiaGlowPassage(140, 120, 'inline link');")
        let overlayCount = try await webView.evaluateJavaScript(
            "document.querySelectorAll('#__ambrosia_passage_glow__').length"
        ) as? Int
        XCTAssertEqual(overlayCount, 1)

        // Poll until the highlight fade removes #__ambrosia_highlight__ (up to 3s).
        let deadline = Date().addingTimeInterval(3.0)
        var highlightRemoved = false
        while Date() < deadline {
            if (try? await webView.evaluateJavaScript("document.getElementById('__ambrosia_highlight__') === null") as? Bool) == true {
                highlightRemoved = true
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        let finalText = try await webView.evaluateJavaScript("document.body.textContent") as? String
        XCTAssertEqual(finalText, baselineText)
        XCTAssertEqual(highlightRemoved, true)
    }

    func testReaderCSSSuppressesEpubTypeNavAndLandmarks() async throws {
        let baseCSS = ReaderPreferences.shared.css(paginated: false)

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let waiter = NavigationWaiter()
        let html = """
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head>
            <meta charset="utf-8"/>
            <style>\(baseCSS)</style>
        </head>
        <body>
            <nav id="toc-nav" epub:type="toc"><ol><li>Chapter 1</li></ol></nav>
            <nav id="landmarks-nav" epub:type="landmarks"><ol><li>Start</li></ol></nav>
            <p id="story-p">Visible story paragraph.</p>
        </body>
        </html>
        """
        await waiter.load(html, in: webView)

        let tocDisplay = try await webView.evaluateJavaScript(
            "getComputedStyle(document.getElementById('toc-nav')).display"
        ) as? String
        let landmarksDisplay = try await webView.evaluateJavaScript(
            "getComputedStyle(document.getElementById('landmarks-nav')).display"
        ) as? String
        let storyDisplay = try await webView.evaluateJavaScript(
            "getComputedStyle(document.getElementById('story-p')).display"
        ) as? String

        XCTAssertEqual(tocDisplay, "none")
        XCTAssertEqual(landmarksDisplay, "none")
        XCTAssertEqual(storyDisplay, "block")
    }

    func testPaginatedTerminalColumnScrollsWithoutShortfall() async throws {
        let suiteName = "com.ambrosia.test-pagination-\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Failed to create test UserDefaults suite")
        }
        defer { ud.removePersistentDomain(forName: suiteName) }

        let prefs = ReaderPreferences(userDefaults: ud)
        prefs.colsPerScreen = .one
        prefs.paddingH = 48
        prefs.paddingV = 24
        prefs.maxWidth = 2000

        let viewport = NSRect(x: 0, y: 0, width: 800, height: 600)
        let webView = WKWebView(frame: viewport)
        let waiter = NavigationWaiter()

        let paragraphs = (1...60).map { idx in
            "<p>Paragraph \(idx): Pagination regression verification text repeated across enough lines to span multiple full viewport columns cleanly.</p>"
        }.joined(separator: "\n")

        let colCSS = prefs.paginatedColumnCSS(viewportWidth: viewport.width, viewportHeight: viewport.height)
        let html = """
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head>
            <meta charset="utf-8"/>
            <style>\(prefs.css(paginated: true))</style>
            <style>\(colCSS)</style>
        </head>
        <body>\(paragraphs)</body>
        </html>
        """

        await waiter.load(html, in: webView)
        _ = try await webView.evaluateJavaScript(PaginationJS.script)
        _ = try await webView.evaluateJavaScript("window.ambrosiaSetup(1);")

        let total = try await webView.evaluateJavaScript("window.ambrosiaColumnCount()") as? Int ?? 0
        XCTAssertGreaterThanOrEqual(total, 3)

        let padLeft = try await webView.evaluateJavaScript("getComputedStyle(document.documentElement).paddingLeft") as? String
        let padRight = try await webView.evaluateJavaScript("getComputedStyle(document.documentElement).paddingRight") as? String
        XCTAssertEqual(padLeft, "0px")
        XCTAssertEqual(padRight, "0px")

        _ = try await webView.evaluateJavaScript("window.ambrosiaScrollToColumn(\(total - 1));")

        let scrollX = try await webView.evaluateJavaScript("window.scrollX") as? Double ?? -1
        let pitch = try await webView.evaluateJavaScript("window._colAndGap") as? Double ?? 0
        let currentCol = try await webView.evaluateJavaScript("window.ambrosiaCurrentColumn()") as? Int ?? -1
        let htmlTransform = try await webView.evaluateJavaScript("document.documentElement.style.transform") as? String

        XCTAssertEqual(currentCol, total - 1)
        XCTAssertEqual(scrollX, Double(total - 1) * pitch, accuracy: 1.0)
        XCTAssertEqual(htmlTransform, "")
    }

    func testPlainTextWithDOMTransformOptionsStripsPrefaceHeading() {
        let html = "<html><body><h2>Preface</h2><p>Opening summary text.</p></body></html>"
        let rawText = EPUBParser.plainText(fromXHTML: html)
        let transformedText = EPUBParser.plainText(
            fromXHTML: html,
            options: EPUBParser.DOMTransformOptions(isFirstSpineItem: true)
        )
        XCTAssertTrue(rawText.contains("Preface"))
        XCTAssertFalse(transformedText.contains("Preface"))
        XCTAssertTrue(transformedText.contains("Opening summary text."))
    }

    func testFallbackBodyTransformsStripNonASCIIIndentsAndPrefaceHeading() {
        let html = "<html><body><h2>Preface</h2><p>\u{00A0}\u{2003}\u{3000}Indented line</p></body></html>"
        let transformed = EPUBParser.applyFallbackBodyTransforms(
            html,
            isFirstSpineItem: true,
            removeParagraphIndents: true
        )
        XCTAssertFalse(transformed.contains("Preface"))
        XCTAssertTrue(transformed.contains("<p>Indented line</p>"))
    }

    func testScrollTrackerCachesSectionsAndReturnsElementInSpineFraction() async throws {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let waiter = NavigationWaiter()
        let html = """
        <!DOCTYPE html>
        <html>
        <head><meta charset="utf-8"/><style>section { min-height: 700px; }</style></head>
        <body>
            <section data-spine-index="0"><p>Chapter 1</p></section>
            <section data-spine-index="1"><p>Chapter 2</p></section>
        </body>
        </html>
        """
        await waiter.load(html, in: webView)
        _ = try await webView.evaluateJavaScript(ReaderScriptBundle.scrollTracker + "\nvoid 0;")

        let hasElement = try await webView.evaluateJavaScript("""
            (() => {
                const r = window.ambrosiaSpineFraction();
                return r && r.spineIndex === 0 && r.element && r.element.getAttribute('data-spine-index') === '0';
            })()
            """) as? Bool
        XCTAssertEqual(hasElement, true)

        // Append a new section, invalidate cache, and confirm cache refreshes cleanly.
        let invalidatedOK = try await webView.evaluateJavaScript("""
            (() => {
                const s = document.createElement('section');
                s.setAttribute('data-spine-index', '2');
                s.innerHTML = '<p>Chapter 3</p>';
                document.body.appendChild(s);
                window.ambrosiaInvalidateSectionCache();
                return window.ambrosiaSpineFraction() !== null;
            })()
            """) as? Bool
        XCTAssertEqual(invalidatedOK, true)
    }

    func testAnnotationEngineFiltersScriptsAndFindsNearestChapterTitle() async throws {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let waiter = NavigationWaiter()
        let html = """
        <!DOCTYPE html>
        <html>
        <head><meta charset="utf-8"/></head>
        <body>
            <section data-spine-index="0">
                <h2>Chapter One: Arrival</h2>
                <script>var hiddenScriptText = 'do not index';</script>
                <style>.hiddenStyle { color: red; }</style>
                <p id="target-p">Visible narrative text inside chapter one.</p>
            </section>
        </body>
        </html>
        """
        await waiter.load(html, in: webView)
        _ = try await webView.evaluateJavaScript(ReaderScriptBundle.annotationEngine)

        let indexedText = try await webView.evaluateJavaScript(
            "window.ambrosiaAnnotationEngine.buildTextIndex(document.body).fullText"
        ) as? String
        XCTAssertNotNil(indexedText)
        XCTAssertTrue(indexedText?.contains("Visible narrative text") == true)
        XCTAssertFalse(indexedText?.contains("do not index") == true)
        XCTAssertFalse(indexedText?.contains("hiddenStyle") == true)

        let nearestTitle = try await webView.evaluateJavaScript(
            "window.ambrosiaAnnotationEngine.findNearestChapterTitle(document.getElementById('target-p').firstChild)"
        ) as? String
        XCTAssertEqual(nearestTitle, "Chapter One: Arrival")
    }
}
