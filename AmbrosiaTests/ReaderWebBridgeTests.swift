import WebKit
import XCTest
@testable import Ambrosia

@MainActor
final class ReaderWebBridgeTests: XCTestCase {

    func testAdvanceGenerationInvalidatesPriorGeneration() {
        let bridge = ReaderWebBridge()
        let initial = bridge.generation
        XCTAssertTrue(bridge.isValid(generation: initial))

        let next = bridge.advanceGeneration()
        XCTAssertEqual(next, initial &+ 1)
        XCTAssertFalse(bridge.isValid(generation: initial))
        XCTAssertTrue(bridge.isValid(generation: next))
    }

    func testTearDownInvalidatesCurrentAndFutureChecks() {
        let bridge = ReaderWebBridge()
        let current = bridge.generation
        bridge.tearDown()

        XCTAssertTrue(bridge.isTornDown)
        XCTAssertFalse(bridge.isValid(generation: current))
        XCTAssertFalse(bridge.isValid(generation: bridge.generation))
    }

    func testEphemeralReturnsStableInstancePerWebView() {
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let first = ReaderWebBridge.ephemeral(for: webView)
        let second = ReaderWebBridge.ephemeral(for: webView)
        XCTAssertTrue(first === second)
    }

    func testHasUserScriptDetectsAndCachesMarker() {
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(
            WKUserScript(
                source: "window.__ambrosiaTestMarker = true;",
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        let webView = WKWebView(frame: .zero, configuration: config)
        let bridge = ReaderWebBridge(webView: webView)

        XCTAssertTrue(bridge.hasUserScript(containing: "__ambrosiaTestMarker"))
        XCTAssertTrue(bridge.hasUserScript(containing: "__ambrosiaTestMarker"))
        XCTAssertFalse(bridge.hasUserScript(containing: "__ambrosiaMissingMarker"))
    }
}
