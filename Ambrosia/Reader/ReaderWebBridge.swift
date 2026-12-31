import Foundation
import ObjectiveC
import WebKit

/// Typed, lifecycle-aware bridge around `WKWebView.evaluateJavaScript` that
/// enforces teardown and render-generation guards in a single place.
@MainActor
final class ReaderWebBridge {
    private nonisolated(unsafe) static var ephemeralBridgeAssocKey: UInt8 = 0
    private nonisolated(unsafe) static var userScriptCacheAssocKey: UInt8 = 0

    private weak var webView: WKWebView?
    private(set) var isTornDown: Bool = false
    private(set) var generation: UInt64 = 0

    init(webView: WKWebView? = nil) {
        self.webView = webView
    }

    /// Returns a bridge associated with `webView` for its lifetime, used by
    /// compatibility wrappers and tests that pass a bare `WKWebView`.
    static func ephemeral(for webView: WKWebView) -> ReaderWebBridge {
        if let existing = objc_getAssociatedObject(webView, &ephemeralBridgeAssocKey) as? ReaderWebBridge {
            return existing
        }
        let bridge = ReaderWebBridge(webView: webView)
        objc_setAssociatedObject(webView, &ephemeralBridgeAssocKey, bridge, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return bridge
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

    /// Checks whether the attached `WKWebView` already has a `WKUserScript`
    /// containing `marker`, caching positive hits per `WKUserContentController`.
    func hasUserScript(containing marker: String) -> Bool {
        guard let controller = webView?.configuration.userContentController else { return false }
        if let cache = objc_getAssociatedObject(controller, &Self.userScriptCacheAssocKey) as? NSMutableSet,
           cache.contains(marker) {
            return true
        }
        let found = controller.userScripts.contains { $0.source.contains(marker) }
        if found {
            let cache: NSMutableSet
            if let existing = objc_getAssociatedObject(controller, &Self.userScriptCacheAssocKey) as? NSMutableSet {
                cache = existing
            } else {
                cache = NSMutableSet()
                objc_setAssociatedObject(controller, &Self.userScriptCacheAssocKey, cache, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
            cache.add(marker)
        }
        return found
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
