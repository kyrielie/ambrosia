import XCTest
@testable import Ambrosia

final class AmbrosiaMetaDBP0FixTests: XCTestCase {

    private var tempDir: URL!
    private var metaDB: AmbrosiaMetaDB!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AmbrosiaMetaDBP0FixTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        metaDB = try AmbrosiaMetaDB(libraryURL: tempDir)
    }

    override func tearDown() async throws {
        metaDB = nil
        if let dir = tempDir {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDir = nil
        try await super.tearDown()
    }

    private func makeRecord(tag: String, seriesName: String? = nil, seriesIndex: Int = 1) -> AO3MetadataRecord {
        let series: [AO3MetadataRecord.SeriesEntry] = seriesName.map {
            [AO3MetadataRecord.SeriesEntry(name: $0, index: seriesIndex, ao3ID: "s-\($0)")]
        } ?? []
        return AO3MetadataRecord(
            storyURL: "https://archiveofourown.org/works/123",
            workID: "123",
            authors: [AO3AuthorEntry(username: "author1", pseud: nil, profileURL: nil, source: .byline)],
            kudosCount: 10,
            wordCount: 5000,
            chapterCurrent: 1,
            chapterTotal: 1,
            isComplete: true,
            language: "English",
            publishedDate: "2025-01-01",
            updatedDate: "2025-01-02",
            fandoms: ["Fandom A", "Fandom B"],
            relationships: ["A/B"],
            characters: ["Char A"],
            additionalTags: [tag],
            categories: ["Gen"],
            ao3Collections: [],
            series: series,
            rating: "Teen And Up Audiences",
            warnings: [],
            extractedAt: "2025-01-03T00:00:00Z",
            isRestricted: false
        )
    }

    func testInvalidateAndCleanupDeletedBooksClearTablesAndCaches() async throws {
        let rec1 = makeRecord(tag: "Angst", seriesName: "Series One", seriesIndex: 2)
        let rec2 = makeRecord(tag: "Fluff", seriesName: "Series Two", seriesIndex: 3)
        try await metaDB.insert(rec1, calibreID: 10)
        try await metaDB.insert(rec2, calibreID: 20)

        let ann = Annotation(
            spineIndex: 0,
            startChar: 0,
            endChar: 5,
            selectedText: "Hello",
            note: "Note",
            colorKey: .yellow
        )
        try await metaDB.insertAnnotation(ann, calibreID: 20)

        // Prime caches
        _ = try await metaDB.ao3Metadata(for: [10, 20])
        _ = try await metaDB.seriesEntries(for: [10, 20])

        try await metaDB.invalidateAO3Metadata(for: 10)
        let afterInvalidate = try await metaDB.ao3Metadata(for: [10, 20])
        XCTAssertNil(afterInvalidate[10])
        XCTAssertNotNil(afterInvalidate[20])
        let tagsAfterInvalidate = await metaDB.searchTags(query: "Angst", field: .freeform)
        XCTAssertTrue(tagsAfterInvalidate.isEmpty)

        try await metaDB.cleanupDeletedBooks(calibreIDs: [20])
        let afterCleanup = try await metaDB.ao3Metadata(for: [20])
        XCTAssertNil(afterCleanup[20])
        let annCount = await metaDB.annotationCount(for: 20)
        XCTAssertEqual(annCount, 0)
        let seriesAfterCleanup = try await metaDB.seriesEntries(for: [20])
        XCTAssertTrue(seriesAfterCleanup.isEmpty)
    }

    func testBatchFetchersHandleMoreThan999IDs() async throws {
        let rec = makeRecord(tag: "Hurt/Comfort", seriesName: "Big Series", seriesIndex: 2)
        try await metaDB.insert(rec, calibreID: 2500)

        let ids = Array(1...2500)
        let meta = try await metaDB.ao3Metadata(for: ids)
        XCTAssertNotNil(meta[2500])

        let series = try await metaDB.seriesEntries(for: ids)
        XCTAssertEqual(series.count, 1)

        let keys = (1...2500).map { "key_\($0)" } + [series[0].seriesKey]
        let byKeys = try await metaDB.seriesEntries(keys: keys)
        XCTAssertEqual(byKeys.count, 1)
    }

    func testClearAO3MetadataClearsBookTags() async throws {
        try await metaDB.insert(makeRecord(tag: "UniqueTagXYZ"), calibreID: 1)
        let before = await metaDB.searchTags(query: "UniqueTagXYZ", field: .freeform)
        XCTAssertEqual(before.first?.name, "UniqueTagXYZ")

        try await metaDB.clearAO3Metadata()
        let after = await metaDB.searchTags(query: "UniqueTagXYZ", field: .freeform)
        XCTAssertTrue(after.isEmpty)
    }

    func testMalformedJSONAndEmptyQuoteFTSDoNotCrash() async throws {
        try await metaDB.insert(makeRecord(tag: "ValidTag"), calibreID: 1)
        try await metaDB.run(
            "UPDATE ao3_metadata SET fandoms_json = '{bad json' WHERE calibre_id = 1"
        )

        let crossovers = await metaDB.allCrossoverBookIDs()
        XCTAssertTrue(crossovers.isEmpty)

        let facets = await metaDB.topFacetsUnconstrained(for: .fandom)
        XCTAssertTrue(facets.isEmpty)

        let quoteResults = try await metaDB.searchAnnotations(query: "\"\"")
        XCTAssertTrue(quoteResults.isEmpty)
    }
}
