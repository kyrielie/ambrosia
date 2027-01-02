// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import CoreGraphics
import Foundation
import Observation

/// Observable reader session state shared across `ReaderViewController` extensions
/// and coordinators. Groups non-AppKit state by responsibility so teardown and
/// unit tests can reset or inspect reader state deterministically.
@MainActor
@Observable
final class ReaderSessionState {

    struct Document {
        var workParsers: [EPUBParser] = []
        var workImageBaseURLs: [URL] = []
        var workAO3Records: [AO3MetadataRecord?] = []
        var spineMap = SeriesSpineMap(workIDs: [], spineCounts: [])
        var cachedGlobalTOC: [TOCPanelEntry]?
        var ao3Record: AO3MetadataRecord?
        var isReaderContentReady: Bool = false
        var didPaginatedSpineLoadForCurrentLoad: Bool = false
        var isTornDown: Bool = false
    }

    struct Viewport {
        var currentMode: ReadingMode = .scroll
        var currentColumn: Int = 0
        var totalColumns: Int = 1
        var currentHTML: String = ""
        var currentSpineIndex: Int = 0
        var isLayoutReady: Bool = false
        var pendingSpineLoad: (index: Int, restorePosition: RestorePosition)?
        var pendingRestorePosition: RestorePosition = .start
        var pendingLinkFragment: String?
        var lastPaginatedViewportSize: CGSize?
        var lastCosmeticGeometryKey: String?
        var builtCSSRuleGate: ReaderPreferences.CSSRuleGate?
    }

    struct Find {
        var searchText: String = ""
        var matchCurrent: Int = 0
        var matchTotal: Int = 0
        var countToken: Int = 0
        var pendingSearchTerm: String?
        var pendingSearchOffset: Int?
        var spinePlainTextCache: [String: String] = [:]
    }

    struct Persistence {
        var dirtyWorkIDs: Set<Int> = []
        var readingHistorySessionID: Int64?
        var readingHistoryCalibreID: Int?
        var bookStates: [Int: BookState] = [:]
    }

    struct Highlights {
        var lastInjectedSignature: [String] = []
        var hasInjectedForCurrentLoad: Bool = false
    }

    var document = Document()
    var viewport = Viewport()
    var find = Find()
    var persistence = Persistence()
    var highlights = Highlights()

    // MARK: - Top-level Viewport Forwarders

    var currentMode: ReadingMode {
        get { viewport.currentMode }
        set { viewport.currentMode = newValue }
    }

    var currentColumn: Int {
        get { viewport.currentColumn }
        set { viewport.currentColumn = newValue }
    }

    var totalColumns: Int {
        get { viewport.totalColumns }
        set { viewport.totalColumns = newValue }
    }

    var currentHTML: String {
        get { viewport.currentHTML }
        set { viewport.currentHTML = newValue }
    }

    var currentSpineIndex: Int {
        get { viewport.currentSpineIndex }
        set { viewport.currentSpineIndex = newValue }
    }

    var isLayoutReady: Bool {
        get { viewport.isLayoutReady }
        set { viewport.isLayoutReady = newValue }
    }

    var pendingSpineLoad: (index: Int, restorePosition: RestorePosition)? {
        get { viewport.pendingSpineLoad }
        set { viewport.pendingSpineLoad = newValue }
    }

    var pendingRestorePosition: RestorePosition {
        get { viewport.pendingRestorePosition }
        set { viewport.pendingRestorePosition = newValue }
    }

    // MARK: - Lifecycle Resets

    /// Releases heavy cached document/search/book-state data during WebView teardown.
    func resetForTeardown() {
        document.isTornDown = true
        document.cachedGlobalTOC = nil
        document.workParsers.removeAll()
        viewport.currentHTML = ""
        find.spinePlainTextCache.removeAll()
        persistence.bookStates.removeAll()
        highlights.lastInjectedSignature.removeAll()
        highlights.hasInjectedForCurrentLoad = false
    }
}
