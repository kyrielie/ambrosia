import AmbrosiaShared
import WebKit

/// Narrow surface protocol exposing the state and WebView access that reader
/// coordinators (progress, search, annotations, panels, document loading) need
/// without coupling them to the full `ReaderViewController` type.
@MainActor
protocol ReaderWebSurface: AnyObject {
    var target: ReadingTarget { get }
    var book: CalibreBook { get }
    var hostContext: ReaderHostContext { get }
    var activeCalibreID: Int { get }
    var activeBook: CalibreBook { get }

    var currentMode: ReadingMode { get set }
    var currentSpineIndex: Int { get set }
    var currentColumn: Int { get set }
    var totalColumns: Int { get set }
    var isLayoutReady: Bool { get set }
    var isTornDown: Bool { get }

    var webBridge: ReaderWebBridge { get }
    var sessionState: ReaderSessionState { get }
    var spineMap: SeriesSpineMap { get }
    var parser: EPUBParser? { get }
    var readerWebView: WKWebView? { get }

    func bookState(for calibreID: Int) -> BookState
}

extension ReaderViewController: ReaderWebSurface {
    var readerWebView: WKWebView? { webView }
}
