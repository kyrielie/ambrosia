import CoreML
import SQLite3
import XCTest
@testable import Ambrosia

final class P0SafetyAndDeadlockTests: XCTestCase {

    func testPassageDatabaseSearchWithLargeBookRestrictionDoesNotUAF() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PassageRestrictionTest_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("ambrosia_semantic_passages.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let schema = """
        CREATE TABLE index_metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE indexed_books (book_id INTEGER PRIMARY KEY, file_size INTEGER, mtime INTEGER, chunk_count INTEGER, indexed_at INTEGER);
        CREATE TABLE passage_chunks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            book_id INTEGER NOT NULL,
            spine_index INTEGER NOT NULL,
            chunk_index INTEGER NOT NULL,
            start_offset INTEGER NOT NULL,
            end_offset INTEGER NOT NULL,
            anchor_phrase TEXT NOT NULL
        );
        CREATE TABLE passage_vectors (
            chunk_id INTEGER PRIMARY KEY,
            vector BLOB NOT NULL
        );
        INSERT INTO index_metadata (key, value) VALUES ('dimension', '4');
        INSERT INTO index_metadata (key, value) VALUES ('model_id', 'test-model');
        INSERT INTO passage_chunks (id, book_id, spine_index, chunk_index, start_offset, end_offset, anchor_phrase)
        VALUES (1, 1500, 0, 0, 0, 42, 'sample anchor');
        """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)

        var vecStmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(db, "INSERT INTO passage_vectors (chunk_id, vector) VALUES (1, ?);", -1, &vecStmt, nil),
            SQLITE_OK
        )
        let halfs: [Float16] = [1.0, 0.0, 0.0, 0.0]
        halfs.withUnsafeBytes { rawBuf in
            _ = sqlite3_bind_blob(vecStmt, 1, rawBuf.baseAddress, Int32(rawBuf.count), nil)
            XCTAssertEqual(sqlite3_step(vecStmt), SQLITE_DONE)
        }
        sqlite3_finalize(vecStmt)
        sqlite3_close_v2(db)

        guard let passageDB = PassageDatabase(databaseURL: dbURL) else {
            XCTFail("Failed to open PassageDatabase")
            return
        }

        let matches = try await passageDB.search(
            queryVector: [1.0, 0.0, 0.0, 0.0],
            topK: 10,
            minSimilarity: 0.5,
            restrictBookIDs: Set(1...2000)
        )
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first?.calibreID, 1500)
    }

    func testCalibreCLIBridgeRunProcessHandlesLargeStdoutWithoutDeadlock() async throws {
        let pythonURL = URL(fileURLWithPath: "/usr/bin/python3")
        guard FileManager.default.isExecutableFile(atPath: pythonURL.path) else {
            throw XCTSkip("/usr/bin/python3 not available")
        }
        let result = try await CalibreCLIBridge.runProcess(
            executableURL: pythonURL,
            arguments: ["-c", "import sys; sys.stdout.write('x' * 200000); sys.stderr.write('e' * 70000)"]
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout.count, 200_000)
        XCTAssertEqual(result.stderr.count, 70_000)
    }

    func testCalibreCLIBridgeRunProcessSupportsCancellation() async throws {
        let sleepURL = URL(fileURLWithPath: "/bin/sleep")
        let task = Task {
            try await CalibreCLIBridge.runProcess(executableURL: sleepURL, arguments: ["10"])
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }
    }

    func testPassageQueryEmbedderHandlesFloat16Float32AndDoubleMultiArrays() throws {
        let expectedRaw: [Float] = [3.0, 4.0, 0.0, 0.0]
        let expectedNorm: [Float] = [0.6, 0.8, 0.0, 0.0]

        let f32 = try MLMultiArray(shape: [4], dataType: .float32)
        let f16 = try MLMultiArray(shape: [4], dataType: .float16)
        let f64 = try MLMultiArray(shape: [4], dataType: .double)

        for idx in 0..<4 {
            f32[idx] = NSNumber(value: expectedRaw[idx])
            f16[idx] = NSNumber(value: expectedRaw[idx])
            f64[idx] = NSNumber(value: Double(expectedRaw[idx]))
        }

        let res32 = PassageQueryEmbedder.extractNormalizedFloats(from: f32, targetDimension: 4)
        let res16 = PassageQueryEmbedder.extractNormalizedFloats(from: f16, targetDimension: 4)
        let res64 = PassageQueryEmbedder.extractNormalizedFloats(from: f64, targetDimension: 4)

        for idx in 0..<4 {
            XCTAssertEqual(res32[idx], expectedNorm[idx], accuracy: 1e-4)
            XCTAssertEqual(res16[idx], expectedNorm[idx], accuracy: 1e-3)
            XCTAssertEqual(res64[idx], expectedNorm[idx], accuracy: 1e-4)
        }
    }
}
