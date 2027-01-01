import SQLite3
import XCTest
@testable import Ambrosia

final class PR7MemoryAndCacheRegistryTests: XCTestCase {

    func testVectorStoreMmapReadAndOverflowBoundsCheck() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VectorStoreTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let binURL = dir.appendingPathComponent("semantic_vectors.bin")
        let matrix = EmbeddingMatrix(rows: 2, dimension: 4, values: [
            1.0, 0.0, 0.0, 0.0,
            0.0, 1.0, 0.0, 0.0
        ])
        try VectorStore.write(matrix, to: binURL)

        let loaded = VectorStore.read(from: binURL)
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.rows, 2)
        XCTAssertEqual(loaded?.dimension, 4)
        if let loaded {
            let scores = VectorStore.cosineSimilarities(matrix: loaded, query: [1.0, 0.0, 0.0, 0.0])
            XCTAssertEqual(scores.count, 2)
            XCTAssertEqual(scores[0], 1.0, accuracy: 1e-5)
            XCTAssertEqual(scores[1], 0.0, accuracy: 1e-5)
        }

        // Corrupt header with overflowing rows * dimension
        var corrupt = Data()
        for val in [UInt32(0x4C46_5631), UInt32.max, UInt32.max] {
            withUnsafeBytes(of: val) { corrupt.append(contentsOf: $0) }
        }
        let corruptURL = dir.appendingPathComponent("corrupt.bin")
        try corrupt.write(to: corruptURL)
        XCTAssertNil(VectorStore.read(from: corruptURL))
    }

    @MainActor
    func testCacheRegistryDispatchesWarningAndCriticalLevels() async {
        var received: [CacheRegistry.MemoryPressureLevel] = []
        let token = CacheRegistry.shared.register(name: "TestHandler") { level in
            received.append(level)
        }
        defer { CacheRegistry.shared.unregister(token) }

        await CacheRegistry.shared.handleMemoryPressure(.backgroundIdle)
        await CacheRegistry.shared.handleMemoryPressure(.warning)
        await CacheRegistry.shared.handleMemoryPressure(.critical)
        XCTAssertEqual(received, [.backgroundIdle, .warning, .critical])
    }

    @MainActor
    func testCacheRegistrySchedulesAndCancelsBackgroundIdleTrim() async {
        var received: [CacheRegistry.MemoryPressureLevel] = []
        let token = CacheRegistry.shared.register(name: "IdleTrimTestHandler") { level in
            received.append(level)
        }
        defer {
            CacheRegistry.shared.cancelBackgroundIdleTrim()
            CacheRegistry.shared.unregister(token)
        }

        CacheRegistry.shared.scheduleBackgroundIdleTrim(after: .milliseconds(40))
        XCTAssertTrue(CacheRegistry.shared.hasScheduledIdleTrim)
        CacheRegistry.shared.cancelBackgroundIdleTrim()
        XCTAssertFalse(CacheRegistry.shared.hasScheduledIdleTrim)
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(received.isEmpty)

        CacheRegistry.shared.scheduleBackgroundIdleTrim(after: .milliseconds(30))
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(received, [.backgroundIdle])
        XCTAssertFalse(CacheRegistry.shared.hasScheduledIdleTrim)
    }

    func testSuggestionStoreClearSnapshotsReleasesRetainedSnapshots() {
        let store = SuggestionStore()
        let gen0 = store.currentGeneration
        let snap = SuggestionSnapshot(originals: ["Angst"], frequencies: [10])
        XCTAssertTrue(store.publish(tags: snap, authors: snap, series: snap, generation: gen0))
        XCTAssertNotNil(store.tagSnapshot)
        XCTAssertNotNil(store.authorSnapshot)
        XCTAssertNotNil(store.seriesSnapshot)

        let gen1 = store.clearSnapshots()
        XCTAssertEqual(gen1, gen0 + 1)
        XCTAssertNil(store.tagSnapshot)
        XCTAssertNil(store.authorSnapshot)
        XCTAssertNil(store.seriesSnapshot)
        // Stale publish from prior generation must be dropped.
        XCTAssertFalse(store.publish(tags: snap, authors: snap, series: snap, generation: gen0))
        XCTAssertNil(store.tagSnapshot)
    }

    func testAO3TagSeedCloseCachedConnectionReopensCleanly() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AO3SeedCloseTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("ao3_tag_seeds.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let schema = """
            CREATE TABLE canonical_tags (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
            CREATE TABLE tag_synonyms (synonym TEXT NOT NULL, canonical_id INTEGER NOT NULL);
            CREATE TABLE tag_parent_links (child_id INTEGER NOT NULL, parent_id INTEGER NOT NULL);
            CREATE TABLE tag_subtag_sections (tag_id INTEGER NOT NULL, section TEXT NOT NULL);
            INSERT INTO canonical_tags (id, name) VALUES (1, 'Alternate Universe');
            INSERT INTO tag_synonyms (synonym, canonical_id) VALUES ('AU', 1);
            """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)
        sqlite3_close_v2(db)

        let suiteName = "com.ambrosia.test-seed-close-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let config = AO3TagSeedDatabaseConfig(userDefaults: defaults)
        config.databasePath = dbURL.path
        config.isEnabled = true

        XCTAssertEqual(config.canonicalTag(for: "au"), "Alternate Universe")
        config.closeCachedConnection()
        XCTAssertEqual(config.canonicalTag(for: "au"), "Alternate Universe")
    }

    @MainActor
    func testLibrarySessionLazyFTSAndIdleDetachPreservesAvailability() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LazyFTSTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let session = LibrarySession()
        session.activePath = dir.path
        XCTAssertFalse(session.hasFulltextIndex)
        XCTAssertNil(session.ftsLibrary)

        let ftsURL = dir.appendingPathComponent("full-text-search.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(ftsURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let schema = "CREATE TABLE books_text (id INTEGER PRIMARY KEY, book INTEGER, format TEXT, searchable_text TEXT);"
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)
        sqlite3_close_v2(db)

        session.hasFulltextIndexOnDisk = true
        XCTAssertTrue(session.hasFulltextIndex)
        XCTAssertNil(session.ftsLibrary)

        let loaded = session.ensureFTSLibraryLoaded()
        XCTAssertNotNil(loaded)
        XCTAssertNotNil(session.ftsLibrary)

        await session.detachFTSLibrary(preserveAvailabilityFlag: true)
        XCTAssertNil(session.ftsLibrary)
        XCTAssertTrue(session.hasFulltextIndex)
    }

    @MainActor
    func testDocumentationWindowControllerReleasesSharedOnClose() {
        let session = LibrarySession()
        DocumentationWindowController.show(session: session)
        let controller = DocumentationWindowController.existingShared
        XCTAssertNotNil(controller)
        controller?.window?.close()
        XCTAssertNil(DocumentationWindowController.existingShared)
    }

    func testPassageDatabaseCloseAndMetaDBTrimCaches() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PassageCloseTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let metaDB = try AmbrosiaMetaDB(libraryURL: dir)
        await metaDB.trimCaches(aggressive: false)
        await metaDB.trimCaches(aggressive: true)

        let dbURL = dir.appendingPathComponent("ambrosia_semantic_passages.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        XCTAssertEqual(
            sqlite3_exec(db, "CREATE TABLE index_metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL);", nil, nil, nil),
            SQLITE_OK
        )
        sqlite3_close_v2(db)

        let passageDB = try XCTUnwrap(PassageDatabase(databaseURL: dbURL))
        await passageDB.shrinkMemory()
        await passageDB.close()
        let isLoaded = await passageDB.isLoaded
        XCTAssertFalse(isLoaded)
        try FileManager.default.removeItem(at: dbURL)
    }

    func testCompactAO3DatePairPackAndUnpack() {
        XCTAssertEqual(CalibreLibrary.CompactAO3DatePair.pack(nil), 0)
        XCTAssertNil(CalibreLibrary.CompactAO3DatePair.unpack(0))

        let packed = CalibreLibrary.CompactAO3DatePair.pack("2024-03-15")
        XCTAssertEqual(packed, 20240315)
        XCTAssertEqual(CalibreLibrary.CompactAO3DatePair.unpack(20240315), "2024-03-15")

        XCTAssertNil(CalibreLibrary.CompactAO3DatePair.pack("2024-03-15T12:00:00Z"))
        XCTAssertNil(CalibreLibrary.CompactAO3DatePair.pack("2024-13-01"))
        XCTAssertNil(CalibreLibrary.CompactAO3DatePair.pack("not-a-date"))
    }

    func testCalibreLibraryCompactAO3DateAndWorkIDStorage() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CompactAO3CacheTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try CalibreLibraryCreator.createEmptyLibrary(at: dir, overwrite: true)
        let library = try CalibreLibrary(root: dir)

        await library.updateAO3MetaCaches(
            wordCounts: [1: 5000, 2: 12000],
            kudos: [1: 42],
            dates: [
                1: (published: "2023-07-04", updated: "2024-01-20"),
                2: (published: "2024-05-01T10:30:00Z", updated: nil)
            ],
            crossoverIDs: [1],
            workIDs: [
                1: "12345678",
                2: "12345678",
                3: "custom-non-numeric-id"
            ]
        )

        let compactDateCount = await library.ao3CompactDateCache.count
        let overflowDateCount = await library.ao3DateOverflowCache.count
        XCTAssertEqual(compactDateCount, 1)
        XCTAssertEqual(overflowDateCount, 1)

        let resolvedDates = await library.ao3Dates(ids: [1, 2, 999])
        XCTAssertEqual(resolvedDates[1]?.published, "2023-07-04")
        XCTAssertEqual(resolvedDates[1]?.updated, "2024-01-20")
        XCTAssertEqual(resolvedDates[2]?.published, "2024-05-01T10:30:00Z")
        XCTAssertNil(resolvedDates[2]?.updated)
        XCTAssertNil(resolvedDates[999])

        let numericWorkCount = await library.ao3NumericWorkIDCache.count
        let overflowWorkCount = await library.ao3WorkIDOverflowCache.count
        XCTAssertEqual(numericWorkCount, 2)
        XCTAssertEqual(overflowWorkCount, 1)

        let numericMatches = await library.ao3WorkIDEntries(matching: "12345678")
        XCTAssertEqual(numericMatches, [1: "12345678", 2: "12345678"])

        let overflowMatches = await library.ao3WorkIDEntries(matching: "custom-non-numeric-id")
        XCTAssertEqual(overflowMatches, [3: "custom-non-numeric-id"])
    }

    func testSuggestionSnapshotFlatFoldedHashLookupAndEmptyIndexForRolelessSnapshots() {
        let authorSnapshot = SuggestionSnapshot(
            originals: ["Jane Austen", "Mary Shelley"],
            frequencies: [12, 8]
        )
        XCTAssertEqual(authorSnapshot.foldedHashEntryCount, 0)
        XCTAssertEqual(authorSnapshot.tagRoles(for: "Jane Austen"), [])

        let combinedMask = AO3TagRole.character.bitMask | AO3TagRole.freeform.bitMask
        let tagSnapshot = SuggestionSnapshot(
            originals: ["Angst", "angst", "Sherlock Holmes", "Untyped Tag"],
            frequencies: [100, 5, 80, 3],
            primaryRoles: [.freeform, .fandom, .character, .unknown],
            roleMasks: [AO3TagRole.freeform.bitMask, AO3TagRole.fandom.bitMask, combinedMask, 0]
        )
        // Untyped Tag has unknown primary role and zero mask, so only 3 entries are indexed.
        XCTAssertEqual(tagSnapshot.foldedHashEntryCount, 3)
        XCTAssertEqual(tagSnapshot.tagRoles(for: "ANGST"), [.freeform, .fandom])
        XCTAssertEqual(tagSnapshot.tagRoles(for: "sherlock holmes"), [.character, .freeform])
        XCTAssertEqual(tagSnapshot.tagRoles(for: "Untyped Tag"), [])
        XCTAssertEqual(tagSnapshot.tagRoles(for: "Missing Tag"), [])
    }

    func testCalibreLibraryIdleTrimEvictsAO3CachesAndResetsFlagOnReload() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AO3IdleEvictTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try CalibreLibraryCreator.createEmptyLibrary(at: dir, overwrite: true)
        let library = try CalibreLibrary(root: dir)

        await library.updateAO3MetaCaches(
            wordCounts: [1: 4000],
            kudos: [1: 25],
            dates: [1: (published: "2024-01-01", updated: "2024-02-01")],
            crossoverIDs: [1],
            workIDs: [1: "99999"]
        )
        let initiallyEvicted = await library.ao3MetaCachesEvicted
        XCTAssertFalse(initiallyEvicted)

        await library.trimCaches(level: .backgroundIdle)

        let evictedAfterIdle = await library.ao3MetaCachesEvicted
        let wordCount = await library.ao3WordCountCache.count
        let dateCount = await library.ao3CompactDateCache.count
        let workCount = await library.ao3NumericWorkIDCache.count
        let crossoverCount = await library.crossoverIDCache.count
        XCTAssertTrue(evictedAfterIdle)
        XCTAssertEqual(wordCount, 0)
        XCTAssertEqual(dateCount, 0)
        XCTAssertEqual(workCount, 0)
        XCTAssertEqual(crossoverCount, 0)

        await library.updateAO3MetaCaches(
            wordCounts: [1: 4000],
            kudos: [1: 25],
            dates: [1: (published: "2024-01-01", updated: "2024-02-01")],
            crossoverIDs: [1],
            workIDs: [1: "99999"]
        )
        let evictedAfterReload = await library.ao3MetaCachesEvicted
        XCTAssertFalse(evictedAfterReload)
    }

    func testStaticUtilityCachesClearCleanly() {
        _ = String.firstRegexCapture(in: "work-12345", pattern: "work-([0-9]+)")
        String.clearRegexCache()
        XCTAssertEqual(String.firstRegexCapture(in: "work-12345", pattern: "work-([0-9]+)"), "12345")
        BadgeColorTable.clearCache()
    }
}
