import Foundation

/// Single-pass JavaScript annotation engine injected into `WKWebView` (and testable via `JavaScriptCore`).
/// Handles full-spine text indexing, W3C `quotePrefix`/`quoteSuffix` self-healing anchoring
/// (for both ranged highlights and 0-length point bookmarks), non-destructive text edits,
/// and longest-first `data-overlap="underline"` `<mark>` wrapping in one batched call.
enum AnnotationEngineJS {
    static var script: String { ReaderScriptBundle.annotationEngine }
}
