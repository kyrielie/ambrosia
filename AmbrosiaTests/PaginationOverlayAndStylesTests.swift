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

    func testBaseStylesSuppressesEpubTypeNavAndLandmarks() async throws {
        guard let cssURL = Bundle.main.url(forResource: "BaseStyles", withExtension: "css") else {
            XCTFail("BaseStyles.css missing from main bundle")
            return
        }
        let baseCSS = try String(contentsOf: cssURL, encoding: .utf8)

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
}
