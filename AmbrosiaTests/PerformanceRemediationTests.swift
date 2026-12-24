import SwiftUI
import XCTest
@testable import Ambrosia

final class PerformanceRemediationTests: XCTestCase {

    func testFirstRegexCaptureCachesAndMatchesRepeatedCalls() {
        let pattern = #"work_([0-9]+)"#
        XCTAssertEqual(String.firstRegexCapture(in: "https://example.org/work_42819", pattern: pattern), "42819")
        XCTAssertEqual(String.firstRegexCapture(in: "https://example.org/work_99", pattern: pattern), "99")
        XCTAssertNil(String.firstRegexCapture(in: "no match here", pattern: pattern))
        XCTAssertNil(String.firstRegexCapture(in: "anything", pattern: "[invalid"))
    }

    func testHTMLStripperPlainTextFastPath() {
        let plain = "  First paragraph\n\n\n\nSecond paragraph  "
        XCTAssertEqual(HTMLStripper.strip(plain), "First paragraph\n\nSecond paragraph")

        let simplePlain = "  Just a plain summary.  "
        XCTAssertEqual(HTMLStripper.strip(simplePlain), "Just a plain summary.")

        let markup = "<p>Hello &amp; welcome<br/>back.</p>"
        XCTAssertEqual(HTMLStripper.strip(markup), "Hello & welcome\nback.")
    }

    @MainActor
    func testWidgetSnapshotQuoteWhitespaceCollapse() {
        let summary = WidgetSnapshotWriter.extractSummaryQuote(
            from: "<p>Summary:   A    story   with\n\t  irregular   spacing   and enough text.</p>"
        )
        XCTAssertEqual(summary, "A story with irregular spacing and enough text.")

        let passage = WidgetSnapshotWriter.cleanPassageQuote(
            "   The   rain   fell   steadily   across\n\tthe   harbor   all   through   the   long   night.   "
        )
        XCTAssertEqual(passage, "The rain fell steadily across the harbor all through the long night.")
    }

    func testLibraryIndexManagerBatchPruneRemovesStaleTestEntries() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-perf-index-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manager = LibraryIndexManager.makeForTesting(directory: tempDir)
        let staleEntry = LibraryIndexEntry(
            hash: "stale-hash",
            lastKnownPath: "/tmp/ambrosia_test_library_1",
            displayName: "Stale Test",
            lastOpened: "2026-01-01T00:00:00Z",
            bookmarkData: nil,
            calibreUUID: nil
        )
        let keepEntry = LibraryIndexEntry(
            hash: "keep-hash",
            lastKnownPath: "/Users/reader/CalibreLibrary",
            displayName: "Main Library",
            lastOpened: "2026-01-02T00:00:00Z",
            bookmarkData: nil,
            calibreUUID: "uuid-keep"
        )
        let indexData = try JSONEncoder().encode([staleEntry, keepEntry])
        try indexData.write(to: tempDir.appendingPathComponent("index.json"))

        let staleDir = tempDir.appendingPathComponent("stale-hash", isDirectory: true)
        try FileManager.default.createDirectory(at: staleDir, withIntermediateDirectories: true)

        manager.pruneStaleTestLibraries(force: true)

        let remaining = manager.entries()
        XCTAssertEqual(remaining.map(\.hash), ["keep-hash"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleDir.path))
    }

    @MainActor
    func testThemePaletteStoreDerivedSurfaceMemoizationAndAtomicSeed() {
        let store = ThemePaletteStore()
        store.setSeed(hue: 210, tintStrength: 45, persist: false)
        XCTAssertEqual(store.seedHue, 210, accuracy: 0.001)
        XCTAssertEqual(store.tintStrength, 45, accuracy: 0.001)

        let firstLight = store.resolvedDerivedSurface(isDark: false)
        let secondLight = store.resolvedDerivedSurface(isDark: false)
        XCTAssertEqual(firstLight, secondLight)

        store.setSeed(hue: 45, tintStrength: 80, persist: false)
        let updatedLight = store.resolvedDerivedSurface(isDark: false)
        XCTAssertNotEqual(firstLight, updatedLight)
    }

    func testFTSOccurrenceExtractorIncrementalUTF16Offsets() throws {
        let prefix = "Start "
        let middle = "alpha beta gamma "
        let text = prefix + middle + "alpha end"
        let query = try XCTUnwrap(FTSQuery.make("alpha"))
        let result = FTSOccurrenceExtractor.extract(
            text: text,
            textRowID: 1,
            bookID: 10,
            format: "EPUB",
            query: query,
            maxSnippets: 5
        )
        XCTAssertEqual(result.totalOccurrences, 2)
        XCTAssertEqual(result.snippets.count, 2)
        XCTAssertEqual(result.snippets[0].charOffset, prefix.utf16.count)
        XCTAssertEqual(result.snippets[1].charOffset, (prefix + middle).utf16.count)
    }

    func testVectorStoreWriteAndReadRoundTrip() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-vec-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let matrix = EmbeddingMatrix(rows: 2, dimension: 3, values: [1, 0, 0, 0, 1, 0])
        try VectorStore.write(matrix, to: tempURL)
        let loaded = VectorStore.read(from: tempURL)
        XCTAssertEqual(loaded, matrix)
    }

    func testRegexCacheFastSlotAndCapacityEviction() {
        let cache = RegexCache(capacity: 2)
        let first = cache.regex(for: "^alpha$")
        let firstAgain = cache.regex(for: "^alpha$")
        XCTAssertNotNil(first)
        XCTAssertTrue(first === firstAgain)

        let second = cache.regex(for: "^beta$")
        XCTAssertNotNil(second)
        // Promote first to MRU when at capacity
        let firstPromoted = cache.regex(for: "^alpha$")
        XCTAssertTrue(first === firstPromoted)

        // Inserting a third pattern should evict "^beta$" while retaining "^alpha$"
        let third = cache.regex(for: "^gamma$")
        XCTAssertNotNil(third)
        let firstStillCached = cache.regex(for: "^alpha$")
        XCTAssertTrue(first === firstStillCached)
        XCTAssertTrue(cache.matchesRegex(pattern: "^gamma$", in: "GAMMA"))
    }

    @MainActor
    func testClearAllFiltersResetsFilterStateAndFulltext() {
        let session = LibrarySession()
        let toolbarState = LibraryToolbarState()
        let controller = LibraryDisplayController(session: session, toolbarState: toolbarState)

        var expr = FilterExpression()
        expr.groups[0].rules = [FilterRule(field: .tag, op: .equals, value: "angst")]
        toolbarState.filterExpression = expr
        toolbarState.activeFilterResult = FilterResult(calibreIDs: [1, 2], totalCount: 2)
        toolbarState.searchText = "fulltext:\"quiet storm\" fluff"
        toolbarState.pendingFullTextSearch = PendingFullTextSearch(token: UUID(), phrase: "quiet storm", source: .searchText)

        controller.clearAllFilters()

        XCTAssertFalse(toolbarState.filterExpression.hasCompleteRules)
        XCTAssertNil(toolbarState.activeFilterResult)
        XCTAssertNil(toolbarState.pendingFullTextSearch)
        XCTAssertNil(controller.filteredCount)
        XCTAssertNil(controller.visibleTotalCount)
        XCTAssertTrue(controller.cachedFilterTagExpansions.isEmpty)
        XCTAssertNil(controller.activeFullTextPhrase)
        XCTAssertEqual(toolbarState.searchText.trimmingCharacters(in: .whitespaces), "fluff")
    }

    func testBookInfoSummaryFormatterStripsHTMLAndDecodesEntities() {
        let raw = "<p>First &amp; second<br/>line &quot;quoted&quot;.</p><p>Third &nbsp; paragraph.</p>"
        let formatted = BookInfoSummaryFormatter.format(raw)
        XCTAssertEqual(formatted, "First & second\nline \"quoted\".\n\nThird   paragraph.")
    }

    func testEPUBArchivePoolHandlesMissingFileAndClearAll() {
        let pool = EPUBArchivePool()
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-missing-\(UUID().uuidString).epub")
        XCTAssertThrowsError(try pool.withArchive(for: missingURL) { _ in 42 })
        pool.removeAll()
    }

    @MainActor
    func testBookListRowEquatableIncludesLikedAndReadLaterColors() {
        let book = CalibreBook(id: 101, title: "Equatable Test", relativePath: "a/101", authors: ["Author"])
        let base = BookListRow(
            book: book,
            bookState: nil,
            ao3Metadata: nil,
            ao3ExtractionDiagnostic: nil,
            singletonSeriesWarnings: [],
            isLiked: true,
            hideFanworksTagPill: false,
            correctCalibreAmpEntities: false,
            onTagTap: { _, _ in },
            onAuthorTap: { _ in },
            onOpen: {},
            isInReadLater: true,
            onReadLaterToggle: {},
            onLikeToggle: {},
            onSkip: {},
            onMarkRead: {},
            onResetProgress: {},
            onCollectionChanged: {},
            activeCollectionID: nil,
            onRemoveFromCollection: { _ in },
            likedColor: .red,
            readLaterColor: .blue
        )
        let sameColors = BookListRow(
            book: book,
            bookState: nil,
            ao3Metadata: nil,
            ao3ExtractionDiagnostic: nil,
            singletonSeriesWarnings: [],
            isLiked: true,
            hideFanworksTagPill: false,
            correctCalibreAmpEntities: false,
            onTagTap: { _, _ in },
            onAuthorTap: { _ in },
            onOpen: {},
            isInReadLater: true,
            onReadLaterToggle: {},
            onLikeToggle: {},
            onSkip: {},
            onMarkRead: {},
            onResetProgress: {},
            onCollectionChanged: {},
            activeCollectionID: nil,
            onRemoveFromCollection: { _ in },
            likedColor: .red,
            readLaterColor: .blue
        )
        let differentLiked = BookListRow(
            book: book,
            bookState: nil,
            ao3Metadata: nil,
            ao3ExtractionDiagnostic: nil,
            singletonSeriesWarnings: [],
            isLiked: true,
            hideFanworksTagPill: false,
            correctCalibreAmpEntities: false,
            onTagTap: { _, _ in },
            onAuthorTap: { _ in },
            onOpen: {},
            isInReadLater: true,
            onReadLaterToggle: {},
            onLikeToggle: {},
            onSkip: {},
            onMarkRead: {},
            onResetProgress: {},
            onCollectionChanged: {},
            activeCollectionID: nil,
            onRemoveFromCollection: { _ in },
            likedColor: .pink,
            readLaterColor: .blue
        )
        XCTAssertEqual(base, sameColors)
        XCTAssertNotEqual(base, differentLiked)
    }

    func testTagPillHitMapResolvesFramesAndMisses() {
        let hitMap = TagPillHitMap()
        XCTAssertNil(hitMap.index(at: CGPoint(x: 10, y: 10)))

        hitMap.updateFrames([
            CGRect(x: 0, y: 0, width: 60, height: 18),
            CGRect(x: 64, y: 0, width: 80, height: 18),
            CGRect(x: 0, y: 22, width: 50, height: 18)
        ])
        XCTAssertEqual(hitMap.index(at: CGPoint(x: 15, y: 9)), 0)
        XCTAssertEqual(hitMap.index(at: CGPoint(x: 100, y: 9)), 1)
        XCTAssertEqual(hitMap.index(at: CGPoint(x: 20, y: 30)), 2)
        XCTAssertNil(hitMap.index(at: CGPoint(x: 62, y: 9)))
        XCTAssertNil(hitMap.index(at: CGPoint(x: 200, y: 200)))
    }

    @MainActor
    func testResultCardStyleReflectsSurfaceAndDarkMode() {
        let suiteName = "PerformanceRemediationTests.cardStyle.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create ephemeral UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ThemePaletteStore(userDefaults: defaults)
        let defaultLight = ResultCardStyle.current(store: store, isDark: false)
        store.seedHue = 210
        store.tintStrength = 55
        let customLight = ResultCardStyle.current(store: store, isDark: false)
        let customDark = ResultCardStyle.current(store: store, isDark: true)

        XCTAssertNotEqual(defaultLight, customLight)
        XCTAssertNotEqual(customLight, customDark)
    }

    func testVisibilityRuleBatchDeleteRemovesRequestedIDsOnly() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-vis-batch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let metaDB = try AmbrosiaMetaDB(libraryURL: tempDir)
        let r1 = try await metaDB.addVisibilityRule(ruleType: .block, field: .tag, value: "TagA", matchMode: .exact)
        let r2 = try await metaDB.addVisibilityRule(ruleType: .block, field: .tag, value: "TagB", matchMode: .exact)
        let r3 = try await metaDB.addVisibilityRule(ruleType: .allow, field: .author, value: "AuthorC", matchMode: .exact)

        try await metaDB.deleteVisibilityRules(ids: [r1.id, r2.id])
        let remaining = await metaDB.allVisibilityRules()
        XCTAssertEqual(remaining.map(\.id), [r3.id])
    }
}
