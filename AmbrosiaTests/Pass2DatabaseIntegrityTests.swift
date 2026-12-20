// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import SQLite
@testable import Ambrosia

final class Pass2DatabaseIntegrityTests: XCTestCase {

    func testHasAppliedMigrationThrowsOnMissingTable() throws {
        let db = try Connection(.inMemory)
        XCTAssertThrowsError(try AmbrosiaMetaDB.hasAppliedMigration("v2_unified_activity_and_sessions", db: db))
    }

    func testRemoveBooksFromFTSIfPresentDeletesMatchingRows() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia_pass2_fts_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ftsURL = tempDir.appendingPathComponent("full-text-search.db")
        let conn = try Connection(ftsURL.path)
        try CalibreTokenizerRegistration.register(on: conn)
        try conn.execute("""
        CREATE TABLE books_text (
            id INTEGER PRIMARY KEY,
            book INTEGER NOT NULL,
            format TEXT NOT NULL,
            searchable_text TEXT NOT NULL
        );
        INSERT INTO books_text (book, format, searchable_text) VALUES (10, 'EPUB', 'alpha');
        INSERT INTO books_text (book, format, searchable_text) VALUES (20, 'EPUB', 'beta');
        """)

        CalibreTrashManager.removeBooksFromFTSIfPresent(rootURL: tempDir, bookIDs: [10])

        let remaining = try conn.scalar("SELECT COUNT(*) FROM books_text WHERE book = 10") as? Int64
        let kept = try conn.scalar("SELECT COUNT(*) FROM books_text WHERE book = 20") as? Int64
        XCTAssertEqual(remaining, 0)
        XCTAssertEqual(kept, 1)
    }
}
