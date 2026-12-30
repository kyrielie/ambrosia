import Foundation
import WebKit

/// Typed, lifecycle-aware bridge around `WKWebView.evaluateJavaScript` that
/// enforces teardown and render-generation guards in a single place.
@MainActor
final class ReaderWebBridge {
    private weak var webView: WKWebView?
    private(set) var isTornDown: Bool = false
    private(set) var generation: UInt64 = 0

    init(webView: WKWebView? = nil) {
        self.webView = webView
    }

    func attach(_ webView: WKWebView) {
        self.webView = webView
    }

    @discardableResult
    func advanceGeneration() -> UInt64 {
        generation &+= 1
        return generation
    }

    func tearDown() {
        isTornDown = true
        generation &+= 1
        webView = nil
    }

    func isValid(generation expected: UInt64) -> Bool {
        !isTornDown && generation == expected
    }

    /// Evaluates JavaScript and invokes `completion` only if the bridge has not
    /// been torn down and `generation` still matches `expectedGeneration`.
    func evaluate(
        _ script: String,
        expectedGeneration: UInt64? = nil,
        completion: (@MainActor (Any?, Error?) -> Void)? = nil
    ) {
        guard !isTornDown, let webView else { return }
        let capturedGen = expectedGeneration ?? generation
        webView.evaluateJavaScript(script) { [weak self] result, error in
            guard let self, self.isValid(generation: capturedGen) else { return }
            completion?(result, error)
        }
    }

    /// Encodes a typed payload as JSON and invokes a named JS function with it.
    func callFunction<Payload: Encodable>(
        _ functionName: String,
        payload: Payload,
        expectedGeneration: UInt64? = nil,
        completion: (@MainActor (Any?, Error?) -> Void)? = nil
    ) {
        guard !isTornDown,
              let data = try? JSONEncoder().encode(payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let script = "(function(){ return (typeof \(functionName) === 'function') ? \(functionName)(\(json)) : null; })();"
        evaluate(script, expectedGeneration: expectedGeneration, completion: completion)
    }
}
