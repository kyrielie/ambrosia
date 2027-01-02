// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import WebKit

/// Decoded action emitted by `WKScriptMessageHandler` messages inside the reader web view.
enum ReaderScriptEvent: Equatable {
    case consoleLog(String)
    case positionUpdate(
        column: Int?,
        totalColumns: Int?,
        spineIndex: Int?,
        fraction: Double?,
        percent: Double?
    )
    case nextSpineItem
    case prevSpineItem
    case highlightAdded(Annotation, cursorX: CGFloat, cursorY: CGFloat)
    case highlightTapped(id: UUID, clientX: CGFloat, clientY: CGFloat)
    case ignored

    static func == (lhs: ReaderScriptEvent, rhs: ReaderScriptEvent) -> Bool {
        switch (lhs, rhs) {
        case (.consoleLog(let lhsText), .consoleLog(let rhsText)):
            return lhsText == rhsText
        case (
            .positionUpdate(let lCol, let lTotal, let lSpine, let lFrac, let lPct),
            .positionUpdate(let rCol, let rTotal, let rSpine, let rFrac, let rPct)
        ):
            return lCol == rCol && lTotal == rTotal && lSpine == rSpine && lFrac == rFrac && lPct == rPct
        case (.nextSpineItem, .nextSpineItem), (.prevSpineItem, .prevSpineItem), (.ignored, .ignored):
            return true
        case (
            .highlightAdded(let lhsAnn, let lhsX, let lhsY),
            .highlightAdded(let rhsAnn, let rhsX, let rhsY)
        ):
            return lhsAnn.id == rhsAnn.id && lhsX == rhsX && lhsY == rhsY
        case (
            .highlightTapped(let lhsID, let lhsX, let lhsY),
            .highlightTapped(let rhsID, let rhsX, let rhsY)
        ):
            return lhsID == rhsID && lhsX == rhsX && lhsY == rhsY
        default:
            return false
        }
    }
}

/// Pure navigation policy classification for link clicks inside the reader web view.
enum ReaderLinkPolicy: Equatable {
    case allow
    case cancel
    case internalLink(URL)
    case ao3Link(URL)
    case ambrosiaBook(Int)
    case externalOpen(URL)
}

/// Host callbacks invoked by `ReaderWebViewBridge` when WebKit navigation or JS events arrive.
@MainActor
struct ReaderWebViewBridgeCallbacks {
    var isTornDown: () -> Bool
    var onDidFinish: () -> Void
    var onNavigateInternalLink: (URL) -> Void
    var onRouteAO3Link: (URL) -> Void
    var onOpenAmbrosiaBookID: (Int) -> Void
    var onPositionUpdate: (Int?, Int?, Int?, Double?, Double?) -> Void
    var onNextSpineItem: () -> Void
    var onPrevSpineItem: () -> Void
    var onHighlightAdded: (Annotation, CGFloat, CGFloat) -> Void
    var onHighlightTapped: (UUID, CGFloat, CGFloat) -> Void
}

/// Isolates `WKNavigationDelegate` policy checks, `WKScriptMessageHandler` decoding,
/// and JS string escaping out of `ReaderViewController`.
@MainActor
enum ReaderWebViewBridge {

    /// Returns true only for safe non-link initial document loads (`about:blank` or
    /// the active work's extracted image base URL), rejecting redirects, forms, and external URLs.
    static func isAllowedNonLinkNavigation(
        type: WKNavigationType,
        url: URL?,
        allowedBaseURLs: [URL]
    ) -> Bool {
        guard type == .other else { return false }
        guard let url else { return true }
        if url.scheme?.lowercased() == "about" { return true }
        guard url.isFileURL else { return false }
        let targetPath = url.standardizedFileURL.path
        return allowedBaseURLs.contains { base in
            let basePath = base.standardizedFileURL.path
            return targetPath == basePath || targetPath.hasPrefix(basePath + "/")
        }
    }

    static func classifyLink(
        url: URL,
        allowLinkClicks: Bool,
        forceExternal: Bool,
        isAO3WorkURL: (URL) -> Bool = { AO3LinkParser.parse($0) != nil }
    ) -> ReaderLinkPolicy {
        guard allowLinkClicks else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" { return .allow }
        if scheme == "file" { return .internalLink(url) }
        if scheme == "http" || scheme == "https" {
            if !forceExternal, isAO3WorkURL(url) {
                return .ao3Link(url)
            }
            return .externalOpen(url)
        }
        if scheme == "ambrosia" {
            let host = url.host?.lowercased() ?? ""
            let firstSegment = url.pathComponents.dropFirst().first
            if host == "book", let rawID = firstSegment, let targetID = Int(rawID) {
                return .ambrosiaBook(targetID)
            }
            return .cancel
        }
        if scheme == "mailto" {
            return .externalOpen(url)
        }
        return .cancel
    }

    static func jsStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let json = String(data: data, encoding: .utf8)
        else { return "\"\"" }
        return String(json.dropFirst().dropLast())
    }

    static func parseScriptMessage(
        name: String,
        body: Any,
        decodeAnnotation: () -> Annotation? = { nil },
        decodeTap: () -> (id: String, locationX: CGFloat, locationY: CGFloat)? = { nil }
    ) -> ReaderScriptEvent {
        switch name {
        case "consoleLog":
            if let text = body as? String {
                return .consoleLog(text)
            }
            return .ignored

        case "positionUpdate":
            guard let raw = body as? String,
                  let data = raw.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return .ignored }
            let column = json["column"] as? Int
            let totalColumns = (json["totalColumns"] as? Int).map { max(1, $0) }
            let spineIndex = json["spineIndex"] as? Int
            let fraction = doubleValue(from: json["fraction"])
            let percent = doubleValue(from: json["percent"])
            return .positionUpdate(
                column: column,
                totalColumns: totalColumns,
                spineIndex: spineIndex,
                fraction: fraction,
                percent: percent
            )

        case "pageAction":
            guard let raw = body as? String,
                  let data = raw.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let action = dict["action"] as? String
            else { return .ignored }
            switch action {
            case "nextSpineItem": return .nextSpineItem
            case "prevSpineItem": return .prevSpineItem
            default: return .ignored
            }

        case "highlightAdded":
            guard let annotation = decodeAnnotation() else { return .ignored }
            var cursorX: CGFloat = 0
            var cursorY: CGFloat = 0
            if let raw = body as? String,
               let data = raw.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                cursorX = cgFloatValue(from: json["cursorX"])
                cursorY = cgFloatValue(from: json["cursorY"])
            }
            return .highlightAdded(annotation, cursorX: cursorX, cursorY: cursorY)

        case "highlightTapped":
            guard let tap = decodeTap(),
                  let uuid = UUID(uuidString: tap.id.inserting(dashes: true))
            else { return .ignored }
            return .highlightTapped(id: uuid, clientX: tap.locationX, clientY: tap.locationY)

        default:
            return .ignored
        }
    }

    static func handlePolicy(
        for navigationAction: WKNavigationAction,
        allowedBaseURLs: [URL],
        allowLinkClicks: Bool,
        callbacks: ReaderWebViewBridgeCallbacks,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard navigationAction.navigationType == .linkActivated else {
            let allowed = isAllowedNonLinkNavigation(
                type: navigationAction.navigationType,
                url: navigationAction.request.url,
                allowedBaseURLs: allowedBaseURLs
            )
            decisionHandler(allowed ? .allow : .cancel)
            return
        }

        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }

        let policy = classifyLink(
            url: url,
            allowLinkClicks: allowLinkClicks,
            forceExternal: navigationAction.modifierFlags.contains(.option)
        )
        switch policy {
        case .allow:
            decisionHandler(.allow)
        case .cancel:
            decisionHandler(.cancel)
        case .internalLink(let targetURL):
            callbacks.onNavigateInternalLink(targetURL)
            decisionHandler(.cancel)
        case .ao3Link(let targetURL):
            callbacks.onRouteAO3Link(targetURL)
            decisionHandler(.cancel)
        case .ambrosiaBook(let targetID):
            callbacks.onOpenAmbrosiaBookID(targetID)
            decisionHandler(.cancel)
        case .externalOpen(let targetURL):
            NSWorkspace.shared.open(targetURL)
            decisionHandler(.cancel)
        }
    }

    static func handleScriptMessage(
        _ message: WKScriptMessage,
        callbacks: ReaderWebViewBridgeCallbacks
    ) {
        let event = parseScriptMessage(
            name: message.name,
            body: message.body,
            decodeAnnotation: { HighlightBridge.decodeAnnotation(from: message) },
            decodeTap: {
                guard let tap = HighlightBridge.decodeTap(from: message) else { return nil }
                return (id: tap.id, locationX: tap.locationX, locationY: tap.locationY)
            }
        )
        switch event {
        case .consoleLog(let text):
            #if DEBUG
            AmbrosiaLog.debug("[JS] \(text)")
            #else
            _ = text
            #endif
        case .positionUpdate(let col, let total, let spineIndex, let fraction, let percent):
            callbacks.onPositionUpdate(col, total, spineIndex, fraction, percent)
        case .nextSpineItem:
            callbacks.onNextSpineItem()
        case .prevSpineItem:
            callbacks.onPrevSpineItem()
        case .highlightAdded(let annotation, let cursorX, let cursorY):
            callbacks.onHighlightAdded(annotation, cursorX, cursorY)
        case .highlightTapped(let uuid, let clientX, let clientY):
            callbacks.onHighlightTapped(uuid, clientX, clientY)
        case .ignored:
            break
        }
    }

    private static func doubleValue(from value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }

    private static func cgFloatValue(from value: Any?) -> CGFloat {
        guard let double = doubleValue(from: value) else { return 0 }
        return CGFloat(double)
    }
}

/// Concrete `WKNavigationDelegate` and `WKScriptMessageHandler` adapter owned by
/// `ReaderViewController`. Built once in `loadView()` to eliminate per-event callback
/// allocations and keep WebKit delegate conformances out of `ReaderViewController`.
@MainActor
final class ReaderWebViewDelegateProxy: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let callbacks: ReaderWebViewBridgeCallbacks
    private let allowedBaseURLs: () -> [URL]
    private let allowLinkClicks: () -> Bool
    private let onDidFail: (Error) -> Void

    init(
        callbacks: ReaderWebViewBridgeCallbacks,
        allowedBaseURLs: @escaping () -> [URL],
        allowLinkClicks: @escaping () -> Bool,
        onDidFail: @escaping (Error) -> Void = { _ in }
    ) {
        self.callbacks = callbacks
        self.allowedBaseURLs = allowedBaseURLs
        self.allowLinkClicks = allowLinkClicks
        self.onDidFail = onDidFail
        super.init()
    }

    static func shouldIgnoreNavigationFailure(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    func handleFailure(_ error: Error) {
        guard !callbacks.isTornDown(), !Self.shouldIgnoreNavigationFailure(error) else { return }
        onDidFail(error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !callbacks.isTornDown() else { return }
        callbacks.onDidFinish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleFailure(error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        handleFailure(error)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        ReaderWebViewBridge.handlePolicy(
            for: navigationAction,
            allowedBaseURLs: allowedBaseURLs(),
            allowLinkClicks: allowLinkClicks(),
            callbacks: callbacks,
            decisionHandler: decisionHandler
        )
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        ReaderWebViewBridge.handleScriptMessage(message, callbacks: callbacks)
    }
}
