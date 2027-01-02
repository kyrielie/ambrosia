// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Production `ReaderSurfaceCommandPort` adapter routing JS commands through
/// `ReaderWebBridge` (enforcing `docs/reader.md` Invariant 8) and `PaginationEngine`.
@MainActor
final class WebViewSurfaceCommandPort: ReaderSurfaceCommandPort {
    private let webBridge: ReaderWebBridge
    private weak var paginationEngine: PaginationEngine?

    init(webBridge: ReaderWebBridge, paginationEngine: PaginationEngine?) {
        self.webBridge = webBridge
        self.paginationEngine = paginationEngine
    }

    func updatePaginationEngine(_ engine: PaginationEngine?) {
        self.paginationEngine = engine
    }

    func evaluateScript(_ script: String) {
        webBridge.evaluate(script)
    }

    func scrollToAnchor(_ fragment: String) {
        paginationEngine?.scrollToAnchor(fragment)
    }

    func scrollToFraction(_ fraction: Double) {
        let clamped = min(max(fraction, 0), 1)
        webBridge.evaluate(
            "window.scrollTo(0, Math.round(Math.max(0, document.documentElement.scrollHeight - window.innerHeight) * \(clamped)));"
        )
    }

    func navigateToOffset(_ offset: Int) {
        let safeOffset = max(0, offset)
        webBridge.evaluate("window.ambrosiaNavigateToOffset && window.ambrosiaNavigateToOffset(\(safeOffset));")
    }
}
