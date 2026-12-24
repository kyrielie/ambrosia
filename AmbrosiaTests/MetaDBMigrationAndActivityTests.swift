// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SQLite
import XCTest
@testable import Ambrosia

final class MetaDBMigrationAndActivityTests: XCTestCase {
    private var tempDir: URL!
    private var metaDB: AmbrosiaMetaDB!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-db-overhaul-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        metaDB = try AmbrosiaMetaDB(libraryURL: tempDir)
    }

    override func tearDownWithError() throws {
        metaDB = nil
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testLegacyV1SchemaMigratesToUnifiedActivityAndDropsBookOpens() throws {
        let legacyURL = tempDir.appendingPathComponent("legacy_v1.db")
        let conn = try Connection(legacyURL.path)

        try conn.execute("""
        CREATE TABLE reading_history (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            calibre_id INTEGER NOT NULL,
            session_start TEXT NOT NULL,
            session_end TEXT NOT NULL,
            words_read INTEGER,
            percent_start REAL,
            percent_end REAL
        );
        CREATE TABLE book_opens (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            calibre_id INTEGER NOT NULL,
            opened_at TEXT NOT NULL
        );
        INSERT INTO reading_history (calibre_id, session_start, session_end, words_read, percent_start, percent_end)
        VALUES (101, '2026-06-01T10:00:00Z', '2026-06-01T10:30:00Z', 4200, 0.1, 0.5);
        INSERT INTO book_opens (calibre_id, opened_at)
        VALUES (101, '2026-06-01T10:00:00Z');
        """)

        try AmbrosiaMetaDB.runMigrations(db: conn)
        // Re-running must be idempotent.
        try AmbrosiaMetaDB.runMigrations(db: conn)

        let bookOpensExists = try conn.scalar(
            "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'book_opens'"
        ) as? Int64 ?? -1
        XCTAssertEqual(bookOpensExists, 0)

        let activityEventsExists = try conn.scalar(
            "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'activity_events'"
        ) as? Int64 ?? 0
        XCTAssertEqual(activityEventsExists, 1)

        var migratedRows = 0
        for row in try conn.prepare(
            "SELECT calibre_id, session_start, session_end, last_active_at, words_read FROM reading_history"
        ) {
            migratedRows += 1
            XCTAssertEqual(row[0] as? Int64, 101)
            let startEpoch = row[1] as? Double ?? 0
            let endEpoch = row[2] as? Double ?? 0
            let lastActiveEpoch = row[3] as? Double ?? 0
            XCTAssertGreaterThan(startEpoch, 1_700_000_000)
            XCTAssertEqual(endEpoch - startEpoch, 1800, accuracy: 1.0)
            XCTAssertEqual(lastActiveEpoch, endEpoch, accuracy: 0.01)
            XCTAssertEqual(row[4] as? Int64, 4200)
        }
        XCTAssertEqual(migratedRows, 1)
    }

    func testCloseZombieReadingSessionsUsesLastActiveAtAndFallsBackToOneSecond() async throws {
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        let heartbeat = start.addingTimeInterval(120)

        let heartbeatID = try await metaDB.startReadingSession(calibreID: 201, percentStart: 0.1, startedAt: start)
        try await metaDB.run(
            "UPDATE reading_history SET last_active_at = ? WHERE id = ?",
            [heartbeat.timeIntervalSince1970, heartbeatID]
        )

        let bareID = try await metaDB.startReadingSession(calibreID: 202, percentStart: 0.2, startedAt: start)

        try await metaDB.closeZombieReadingSessions(calibreID: 201)
        try await metaDB.closeZombieReadingSessions(calibreID: 202)

        let hbEnd = try await metaDB.scalar(
            "SELECT session_end FROM reading_history WHERE id = ?",
            [heartbeatID]
        ) as? Double ?? 0
        XCTAssertEqual(hbEnd, heartbeat.timeIntervalSince1970, accuracy: 0.01)

        let bareEnd = try await metaDB.scalar(
            "SELECT session_end FROM reading_history WHERE id = ?",
            [bareID]
        ) as? Double ?? 0
        XCTAssertEqual(bareEnd, start.timeIntervalSince1970 + 1.0, accuracy: 0.01)
    }

    func testIncrementalWordsDeltaIgnoresTOCJumpsAndBackwardRereads() async throws {
        XCTAssertEqual(
            AmbrosiaMetaDB.incrementalWordsDelta(
                previousPercent: 0.10,
                currentPercent: 0.14,
                bookWordCount: 10_000,
                maxSingleJumpFraction: 0.35
            ),
            400
        )
        XCTAssertEqual(
            AmbrosiaMetaDB.incrementalWordsDelta(
                previousPercent: 0.50,
                currentPercent: 0.20,
                bookWordCount: 10_000,
                maxSingleJumpFraction: 0.35
            ),
            0
        )
        XCTAssertEqual(
            AmbrosiaMetaDB.incrementalWordsDelta(
                previousPercent: 0.10,
                currentPercent: 0.85,
                bookWordCount: 10_000,
                maxSingleJumpFraction: 0.35
            ),
            0
        )

        try await metaDB.run(
            "INSERT INTO book_index (calibre_id, title, word_count, indexed_at) VALUES (?, ?, ?, ?)",
            [301, "Long Fic", 10_000, "2026-01-01T00:00:00Z"]
        )
        let sessionID = try await metaDB.startReadingSession(calibreID: 301, percentStart: 0.10)
        try await metaDB.updateReadingSession(
            id: sessionID,
            calibreID: 301,
            percentEnd: 0.20,
            options: .init(maxSingleJumpFraction: 0.35)
        )
        // Backward re-read should preserve earned words.
        try await metaDB.updateReadingSession(
            id: sessionID,
            calibreID: 301,
            percentEnd: 0.05,
            options: .init(maxSingleJumpFraction: 0.35)
        )
        // Discontinuous TOC jump should not inflate words.
        try await metaDB.updateReadingSession(
            id: sessionID,
            calibreID: 301,
            percentEnd: 0.85,
            options: .init(maxSingleJumpFraction: 0.35)
        )

        let totalWords = try await metaDB.scalar(
            "SELECT words_read FROM reading_history WHERE id = ?",
            [sessionID]
        ) as? Int64
        XCTAssertEqual(totalWords, 1000)
    }

    func testActivityEventsKeysetPaginationReturnsExactNonOverlappingPages() async throws {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        var insertedIDs: [Int64] = []
        for idx in 0..<15 {
            // Tie timestamps on idx 5 and 6 to verify (occurred_at DESC, id DESC) ordering.
            let offset = Double(idx == 6 ? 5 : idx)
            let eventID = try await metaDB.recordActivityEvent(
                kind: idx.isMultiple(of: 2) ? .search : .collectionAdd,
                occurredAt: base.addingTimeInterval(offset),
                calibreID: idx.isMultiple(of: 2) ? nil : (100 + idx),
                entityID: "e-\(idx)",
                payloadJSON: "{\"idx\":\(idx)}"
            )
            insertedIDs.append(eventID)
        }

        var collected: [Int64] = []
        var cursorDate: Date?
        var cursorID: Int64?
        while true {
            let page = try await metaDB.fetchActivityEvents(
                beforeOccurredAt: cursorDate,
                beforeID: cursorID,
                limit: 5
            )
            if page.isEmpty { break }
            collected.append(contentsOf: page.map(\.id))
            cursorDate = page.last?.occurredAt
            cursorID = page.last?.id
        }

        XCTAssertEqual(collected.count, 15)
        XCTAssertEqual(Set(collected).count, 15)
        XCTAssertEqual(Set(collected), Set(insertedIDs))
    }

    func testClearActivityAndReadingHistoryPreserveCriticalTables() async throws {
        try await metaDB.updateReadingPosition(
            calibreID: 401,
            spineIndex: 2,
            characterOffset: 0,
            scrollOffset: 0.5,
            readPercent: 0.42
        )
        _ = try await metaDB.startReadingSession(calibreID: 401, percentStart: 0.1)
        _ = try await metaDB.recordActivityEvent(
            kind: .search,
            payloadJSON: "{\"searchText\":\"slow burn\"}"
        )
        _ = try await metaDB.recordActivityEvent(
            kind: .session,
            calibreID: 401,
            entityID: "1",
            payloadJSON: "{\"words\":500}"
        )

        try await metaDB.clearActivityAndSearchHistory()
        let countsAfterActivityClear = try await metaDB.activityEventCounts()
        XCTAssertTrue(countsAfterActivityClear.isEmpty)
        let historyAfterActivityClear = try await metaDB.recentReadingHistory(limit: 10)
        XCTAssertEqual(historyAfterActivityClear.count, 1)

        try await metaDB.clearReadingHistory()
        let historyAfterReadingClear = try await metaDB.recentReadingHistory(limit: 10)
        XCTAssertTrue(historyAfterReadingClear.isEmpty)

        // Critical book_state must remain untouched.
        let preservedState = await metaDB.bookState(for: 401)
        XCTAssertEqual(preservedState.totalReadPercent, 0.42, accuracy: 0.001)
    }

    func testDeleteActivityEventRemovesOnlyTargetRow() async throws {
        _ = try await metaDB.startReadingSession(calibreID: 501, percentStart: 0.2)
        let firstID = try await metaDB.recordActivityEvent(
            kind: .search,
            payloadJSON: "{\"searchText\":\"first query\"}"
        )
        let secondID = try await metaDB.recordActivityEvent(
            kind: .search,
            payloadJSON: "{\"searchText\":\"second query\"}"
        )

        try await metaDB.deleteActivityEvent(id: firstID)

        let remaining = try await metaDB.fetchActivityEvents(kinds: [.search], limit: 10)
        XCTAssertEqual(remaining.map(\.id), [secondID])
        let history = try await metaDB.recentReadingHistory(limit: 10)
        XCTAssertEqual(history.count, 1)
    }

    func testVisibilityInputsRevisionPersistsAcrossReopenAndTagSeedSync() async throws {
        let initialRev = await metaDB.visibilityInputsRevision
        _ = try await metaDB.addVisibilityRule(
            ruleType: .block,
            field: .tag,
            value: "Angst",
            matchMode: .exact
        )
        let afterRuleRev = await metaDB.visibilityInputsRevision
        XCTAssertGreaterThan(afterRuleRev, initialRev)

        let reopened = try AmbrosiaMetaDB(libraryURL: tempDir)
        let persistedRev = await reopened.visibilityInputsRevision
        XCTAssertEqual(persistedRev, afterRuleRev)

        _ = try await reopened.syncTagCanonicalMapIfNeeded(seedURL: nil, explicitIdentity: "off")
        let afterSeedRev = await reopened.visibilityInputsRevision
        XCTAssertGreaterThan(afterSeedRev, persistedRev)
    }

    func testUpdateReadingSessionFinalizeRespectsMaxSingleJumpFraction() async throws {
        try await metaDB.run(
            "INSERT INTO book_index (calibre_id, title, word_count, indexed_at) VALUES (?, ?, ?, ?)",
            [303, "Jump Guard Book", 10_000, "2026-06-01T00:00:00Z"]
        )
        let sessionID = try await metaDB.startReadingSession(calibreID: 303, percentStart: 0.05)
        try await metaDB.updateReadingSession(
            id: sessionID,
            calibreID: 303,
            percentEnd: 0.95,
            options: .init(maxSingleJumpFraction: 0.35, finalize: true)
        )
        let wordsRead = try await metaDB.scalar(
            "SELECT words_read FROM reading_history WHERE id = ?",
            [sessionID]
        ) as? Int64 ?? -1
        XCTAssertEqual(wordsRead, 0)
    }

    func testAO3RatingsReturnsOnlyStoredRatings() async throws {
        try await metaDB.run(
            """
            INSERT INTO ao3_metadata (calibre_id, rating, extracted_at)
            VALUES (401, 'Teen And Up Audiences', '2026-06-01T00:00:00Z'),
                   (402, NULL, '2026-06-01T00:00:00Z')
            """
        )
        let ratings = try await metaDB.ao3Ratings(for: [401, 402, 403])
        XCTAssertEqual(ratings, [401: "Teen And Up Audiences"])
    }
}
