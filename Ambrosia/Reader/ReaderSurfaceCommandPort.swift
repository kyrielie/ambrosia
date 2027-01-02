// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure-Swift command port isolating `ReaderCoordinator` from `WKWebView` and AppKit.
/// Production code backs this with `WebViewSurfaceCommandPort` (routing through
/// `ReaderWebBridge` per `docs/reader.md` Invariant 8); unit tests supply a fake port.
@MainActor
protocol ReaderSurfaceCommandPort: AnyObject {
    func evaluateScript(_ script: String)
    func scrollToAnchor(_ fragment: String)
    func scrollToFraction(_ fraction: Double)
    func navigateToOffset(_ offset: Int)
}
