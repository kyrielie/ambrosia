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

        await CacheRegistry.shared.handleMemoryPressure(.warning)
        await CacheRegistry.shared.handleMemoryPressure(.critical)
        XCTAssertEqual(received, [.warning, .critical])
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
}
