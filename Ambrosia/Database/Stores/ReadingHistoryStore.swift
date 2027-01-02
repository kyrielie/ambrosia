// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

protocol ReadingHistoryStoring: Sendable {
    func bookState(for calibreID: Int) async -> BookState
    func markBookOpened(calibreID: Int, date: Date) async throws
    func addReadingTime(calibreID: Int, seconds: TimeInterval) async throws
    func currentReadingGoal() async -> ReadingGoal?
    func completedBooksCount(start: Date, end: Date, threshold: Double) async throws -> Int
}

/// Owns `book_state`, `reading_history`, and `reading_goals` SQL queries
/// previously embedded in `AmbrosiaMetaDB+BookStateAndHistory.swift`.
///
/// Pure read queries (`completedBooksCount`, `readingStatsInsights`,
/// `recentReadingHistory`, `currentReadingGoal`) execute concurrently on
/// `AmbrosiaMetaDBReader` (WAL mode).
struct ReadingHistoryStore: ReadingHistoryStoring, Sendable {
    let metaDB: AmbrosiaMetaDB

    struct ReadingSessionUpdateOptions: Sendable {
        var maxSingleJumpFraction: Double?
        var finalize: Bool

        init(maxSingleJumpFraction: Double? = nil, finalize: Bool = false) {
            self.maxSingleJumpFraction = maxSingleJumpFraction
            self.finalize = finalize
        }
    }

    // MARK: - Async Store API

    func bookState(for calibreID: Int) async -> BookState {
        await metaDB.bookState(for: calibreID)
    }

    func bookStates(for calibreIDs: [Int]) async -> [Int: BookState] {
        await metaDB.bookStates(for: calibreIDs)
    }

    func markBookOpened(calibreID: Int, date: Date = Date()) async throws {
        try await metaDB.markBookOpened(calibreID: calibreID, date: date)
    }

    func addReadingTime(calibreID: Int, seconds: TimeInterval) async throws {
        try await metaDB.addReadingTime(calibreID: calibreID, seconds: seconds)
    }

    func currentReadingGoal() async -> ReadingGoal? {
        await metaDB.reader.withConnection { readDB in
            Self.currentReadingGoal(on: readDB)
        }
    }

    func saveReadingGoal(targetBooksCount: Int, periodStart: Date, periodEnd: Date) async throws {
        try await metaDB.saveReadingGoal(targetBooksCount: targetBooksCount, periodStart: periodStart, periodEnd: periodEnd)
    }

    func deleteReadingGoal(id: Int64) async throws {
        try await metaDB.deleteReadingGoal(id: id)
    }

    func completedBooksCount(start: Date, end: Date, threshold: Double = 0.98) async throws -> Int {
        try await metaDB.reader.withConnection { readDB in
            try Self.completedBooksCount(on: readDB, start: start, end: end, threshold: threshold)
        }
    }

    func readingStatsInsights(start: Date?, end: Date?) async throws -> ReadingStatsInsights {
        try await metaDB.reader.withConnection { readDB in
            try Self.readingStatsInsights(on: readDB, start: start, end: end)
        }
    }

    func recentReadingHistory(limit: Int = 200) async throws -> [ReadingHistoryEntry] {
        try await metaDB.reader.withConnection { readDB in
            try Self.recentReadingHistory(on: readDB, limit: limit)
        }
    }

    func clearReadingHistory() async throws {
        try await metaDB.clearReadingHistory()
    }

    func transferBookState(fromLoserID loserID: Int, toWinnerID winnerID: Int) async throws {
        try await metaDB.transferBookState(fromLoserID: loserID, toWinnerID: winnerID)
    }

    func closeZombieReadingSessions(calibreID: Int, endedAt: Date = Date()) async throws {
        try await metaDB.closeZombieReadingSessions(calibreID: calibreID, endedAt: endedAt)
    }

    func startReadingSession(calibreID: Int, percentStart: Double?, startedAt: Date = Date()) async throws -> Int64 {
        try await metaDB.startReadingSession(calibreID: calibreID, percentStart: percentStart, startedAt: startedAt)
    }

    func updateReadingSession(
        id: Int64,
        calibreID: Int,
        percentEnd: Double?,
        endedAt: Date = Date(),
        options: ReadingSessionUpdateOptions = ReadingSessionUpdateOptions()
    ) async throws {
        try await metaDB.updateReadingSession(
            id: id,
            calibreID: calibreID,
            percentEnd: percentEnd,
            endedAt: endedAt,
            options: options
        )
    }

    func updateReadingPosition(
        calibreID: Int,
        spineIndex: Int,
        characterOffset: Int,
        scrollOffset: Double,
        readPercent: Double
    ) async throws {
        try await metaDB.updateReadingPosition(
            calibreID: calibreID,
            spineIndex: spineIndex,
            characterOffset: characterOffset,
            scrollOffset: scrollOffset,
            readPercent: readPercent
        )
    }

    // MARK: - Reading Session SQL (Connection-level)

    static func incrementalWordsDelta(
        previousPercent: Double,
        currentPercent: Double,
        bookWordCount: Int,
        maxSingleJumpFraction: Double? = nil
    ) -> Int {
        guard bookWordCount > 0 else { return 0 }
        let delta = currentPercent - previousPercent
        guard delta > 0 else { return 0 }
        if let maxJump = maxSingleJumpFraction, delta > maxJump {
            return 0
        }
        return Int((delta * Double(bookWordCount)).rounded(.down))
    }

    static func closeZombieReadingSessions(on conn: Connection, calibreID: Int) throws {
        try conn.run(
            """
            UPDATE reading_history
            SET session_end = CASE
                WHEN last_active_at > session_start THEN last_active_at
                ELSE session_start + 1.0
            END
            WHERE calibre_id = ? AND session_end = session_start
            """,
            [calibreID]
        )
    }

    static func startReadingSession(
        on conn: Connection,
        calibreID: Int,
        percentStart: Double?,
        startedAt: Date = Date()
    ) throws -> Int64 {
        let nowEpoch = startedAt.timeIntervalSince1970
        try conn.run(
            """
            INSERT INTO reading_history
            (calibre_id, session_start, session_end, last_active_at, words_read, percent_start, percent_end)
            VALUES (?, ?, ?, ?, 0, ?, ?)
            """,
            [calibreID, nowEpoch, nowEpoch, nowEpoch, percentStart, percentStart]
        )
        return conn.lastInsertRowid
    }

    static func updateReadingSession(
        on conn: Connection,
        id: Int64,
        calibreID: Int,
        percentEnd: Double?,
        endedAt: Date = Date(),
        options: ReadingSessionUpdateOptions = ReadingSessionUpdateOptions()
    ) throws {
        let endEpoch = endedAt.timeIntervalSince1970
        var wordsDelta = 0
        var sessionStartEpoch = endEpoch
        var existingWords = 0
        var percentStartValue: Double?

        let row = try conn.prepareRows(
            """
            SELECT rh.percent_end, COALESCE(am.word_count, bi.word_count),
                   rh.session_start, rh.words_read, rh.percent_start
            FROM reading_history rh
            LEFT JOIN ao3_metadata am ON am.calibre_id = rh.calibre_id
            LEFT JOIN book_index bi ON bi.calibre_id = rh.calibre_id
            WHERE rh.id = ? AND rh.calibre_id = ?
            """,
            [id, calibreID]
        ).first

        if let row {
            sessionStartEpoch = row.double(at: 2) ?? endEpoch
            existingWords = row.int(at: 3) ?? 0
            percentStartValue = row.double(at: 4)
            if let percentEnd {
                let previousPercent = row.double(at: 0) ?? percentStartValue ?? percentEnd
                if let wordCount = row.int(at: 1), wordCount > 0 {
                    wordsDelta = Self.incrementalWordsDelta(
                        previousPercent: previousPercent,
                        currentPercent: percentEnd,
                        bookWordCount: wordCount,
                        maxSingleJumpFraction: options.maxSingleJumpFraction
                    )
                }
            }
        }

        try conn.run(
            """
            UPDATE reading_history
            SET session_end = ?,
                last_active_at = ?,
                percent_end = COALESCE(?, percent_end),
                words_read = words_read + ?
            WHERE id = ? AND calibre_id = ?
            """,
            [endEpoch, endEpoch, percentEnd, wordsDelta, id, calibreID]
        )

        if options.finalize || wordsDelta > 0 {
            let payload: [String: Any] = [
                "session_start": sessionStartEpoch,
                "session_end": endEpoch,
                "words_read": existingWords + wordsDelta,
                "percent_start": percentStartValue ?? 0.0,
                "percent_end": percentEnd ?? percentStartValue ?? 0.0
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
               let json = String(data: data, encoding: .utf8) {
                try ActivityEventStore.upsertSessionActivityEvent(
                    sessionID: id,
                    occurredAt: Date(timeIntervalSince1970: sessionStartEpoch),
                    calibreID: calibreID,
                    payloadJSON: json,
                    on: conn
                )
            }
        }
    }

    static func completedBooksCount(
        on conn: Connection,
        start: Date,
        end: Date,
        threshold: Double = 0.98
    ) throws -> Int {
        let iso = ISO8601DateFormatter()
        let startString = iso.string(from: start)
        let endString = iso.string(from: end)
        let startEpoch = start.timeIntervalSince1970
        let endEpoch = end.timeIntervalSince1970
        let finishedID = SystemCollectionID.finished
        let count = try conn.scalar(
            """
            SELECT COUNT(DISTINCT calibre_id) FROM (
                SELECT calibre_id
                FROM reading_history
                WHERE session_end >= ?
                  AND session_end <= ?
                  AND percent_end >= ?
                UNION
                SELECT calibre_id
                FROM collection_members
                WHERE collection_id = ?
                  AND julianday(added_at) >= julianday(?)
                  AND julianday(added_at) <= julianday(?)
                UNION
                SELECT calibre_id
                FROM book_state
                WHERE total_read_percent >= ?
                  AND updated_at >= ?
                  AND updated_at <= ?
            )
            """,
            [startEpoch, endEpoch, threshold, finishedID, startString, endString, threshold, startEpoch, endEpoch]
        )
        if let value = count as? Int64 { return Int(value) }
        if let value = count as? Int { return value }
        return 0
    }

    static func readingStatsInsights(
        on conn: Connection,
        start: Date?,
        end: Date?
    ) throws -> ReadingStatsInsights {
        let decoder = JSONDecoder()

        var sql = """
        SELECT rh.calibre_id, rh.words_read, rh.session_start, rh.session_end,
               am.fandoms_json, am.relationships_json, am.additional_tags_json
        FROM reading_history rh
        LEFT JOIN ao3_metadata am ON am.calibre_id = rh.calibre_id
        """
        var bindings: [Binding?] = []
        if let start, let end {
            sql += " WHERE rh.session_start >= ? AND rh.session_end <= ?"
            bindings.append(start.timeIntervalSince1970)
            bindings.append(end.timeIntervalSince1970)
        } else if let start {
            sql += " WHERE rh.session_start >= ?"
            bindings.append(start.timeIntervalSince1970)
        } else if let end {
            sql += " WHERE rh.session_end <= ?"
            bindings.append(end.timeIntervalSince1970)
        }

        let rows = try conn.prepareRows(sql, bindings)

        var totalWords = 0
        var totalActiveSeconds = 0.0
        var speedSamples: [(words: Int, durationSeconds: TimeInterval)] = []
        var activeCalibreIDs = Set<Int>()

        var fandomWords: [String: Int] = [:]
        var fandomWorks: [String: Set<Int>] = [:]
        var relWords: [String: Int] = [:]
        var relWorks: [String: Set<Int>] = [:]
        var tagWords: [String: Int] = [:]
        var tagWorks: [String: Set<Int>] = [:]
        var decodedByBook: [Int: (fandoms: [String], rels: [String], tags: [String])] = [:]

        for row in rows {
            guard let calibreID = row.int(at: 0) else { continue }
            activeCalibreIDs.insert(calibreID)
            let words = row.int(at: 1) ?? 0
            totalWords += words

            if let startEpoch = row.double(at: 2),
               let endEpoch = row.double(at: 3) {
                let duration = max(0, endEpoch - startEpoch)
                totalActiveSeconds += min(duration, ReadingSpeedMath.maxSessionSeconds)
                speedSamples.append((words: words, durationSeconds: duration))
            }

            let cached = decodedByBook[calibreID] ?? {
                let decoded = (
                    fandoms: AmbrosiaMetaDB.decodeStrings(from: row[metaSafe: 4] as? String, decoder: decoder),
                    rels: AmbrosiaMetaDB.decodeStrings(from: row[metaSafe: 5] as? String, decoder: decoder),
                    tags: AmbrosiaMetaDB.decodeStrings(from: row[metaSafe: 6] as? String, decoder: decoder)
                )
                decodedByBook[calibreID] = decoded
                return decoded
            }()

            for fandom in cached.fandoms where !fandom.isEmpty {
                fandomWords[fandom, default: 0] += words
                fandomWorks[fandom, default: []].insert(calibreID)
            }
            for rel in cached.rels where !rel.isEmpty {
                relWords[rel, default: 0] += words
                relWorks[rel, default: []].insert(calibreID)
            }
            for tag in cached.tags where !tag.isEmpty {
                tagWords[tag, default: 0] += words
                tagWorks[tag, default: []].insert(calibreID)
            }
        }

        let wph = ReadingSpeedMath.wordsPerHour(from: speedSamples)

        let topFandoms = fandomWords
            .map { FandomInsight(name: $0.key, words: $0.value, works: fandomWorks[$0.key]?.count ?? 0) }
            .sorted { $0.words != $1.words ? $0.words > $1.words : $0.works > $1.works }

        let topRelationships = relWords
            .map {
                RelationshipInsight(
                    name: $0.key,
                    words: $0.value,
                    works: relWorks[$0.key]?.count ?? 0,
                    isRomantic: $0.key.contains("/")
                )
            }
            .sorted { $0.words != $1.words ? $0.words > $1.words : $0.works > $1.works }

        let topTags = tagWords
            .map { TagInsight(name: $0.key, words: $0.value, works: tagWorks[$0.key]?.count ?? 0) }
            .sorted { $0.words != $1.words ? $0.words > $1.words : $0.works > $1.works }

        return ReadingStatsInsights(
            topFandoms: Array(topFandoms.prefix(10)),
            topRelationships: Array(topRelationships.prefix(10)),
            topTags: Array(topTags.prefix(15)),
            totalWords: totalWords,
            totalWorks: activeCalibreIDs.count,
            wordsPerHour: wph,
            activeSeconds: totalActiveSeconds
        )
    }

    static func recentReadingHistory(on conn: Connection, limit: Int = 200) throws -> [ReadingHistoryEntry] {
        let rows = try conn.prepareRows(
            """
            SELECT rh.id, rh.calibre_id, rh.session_start, rh.session_end,
                   rh.words_read, rh.percent_start, rh.percent_end,
                   am.fandoms_json, am.category_json
            FROM reading_history rh
            LEFT JOIN ao3_metadata am ON am.calibre_id = rh.calibre_id
            ORDER BY rh.session_start DESC, rh.id DESC
            LIMIT ?
            """,
            [limit]
        )
        let decoder = JSONDecoder()

        return rows.compactMap { row in
            guard let id = row.int64(at: 0),
                  let calibreID = row.int(at: 1),
                  let startEpoch = row.double(at: 2),
                  let endEpoch = row.double(at: 3) else { return nil }
            let start = Date(timeIntervalSince1970: startEpoch)
            let end = Date(timeIntervalSince1970: endEpoch)
            return ReadingHistoryEntry(
                id: id,
                calibreID: calibreID,
                sessionStart: start,
                sessionEnd: end,
                wordsRead: row.int(at: 4),
                percentStart: row.double(at: 5),
                percentEnd: row.double(at: 6),
                fandoms: AmbrosiaMetaDB.decodeStrings(from: row.binding(at: 7), decoder: decoder),
                categories: AmbrosiaMetaDB.decodeStrings(from: row.binding(at: 8), decoder: decoder)
            )
        }
    }

    // MARK: - Book State SQL (Connection-level)

    static func fetchBookState(on conn: Connection, for calibreID: Int) -> BookState? {
        let sql = """
        SELECT calibre_id, last_opened_date, total_read_percent, total_reading_time_seconds,
               last_spine_index, last_character_offset, last_scroll_offset, elo_score, elo_match_count
        FROM book_state WHERE calibre_id = ?
        """
        guard let row = (try? conn.prepareRows(sql, [Int64(calibreID) as Binding?]))?.first else {
            return nil
        }
        return makeBookState(from: row)
    }

    static func fetchBookStatesBatch(on conn: Connection, for calibreIDs: [Int]) -> [Int: BookState] {
        var result: [Int: BookState] = [:]
        let chunkSize = 500
        for chunk in stride(from: 0, to: calibreIDs.count, by: chunkSize) {
            let slice = Array(calibreIDs[chunk..<min(chunk + chunkSize, calibreIDs.count)])
            let placeholders = slice.map { _ in "?" }.joined(separator: ",")
            let query = """
            SELECT calibre_id, last_opened_date, total_read_percent, total_reading_time_seconds,
                   last_spine_index, last_character_offset, last_scroll_offset, elo_score, elo_match_count
            FROM book_state WHERE calibre_id IN (\(placeholders))
            """
            let bindings: [Binding?] = slice.map { Int64($0) as Binding? }
            do {
                for row in try conn.prepareRows(query, bindings) {
                    if let state = makeBookState(from: row) {
                        result[state.calibreID] = state
                    }
                }
            } catch {
                #if DEBUG
                AmbrosiaLog.debug("[ReadingHistoryStore] Failed to batch fetch book states: \(error)")
                #endif
            }
        }
        return result
    }

    static func makeBookState(from row: [Binding?]) -> BookState? {
        guard let cid = row[0] as? Int64 else { return nil }
        let opened = row[1] as? Double ?? 0.0
        let percent = row[2] as? Double ?? 0.0
        let readingTime = row[3] as? Double ?? 0.0
        let spineIndex = row[4] as? Int64 ?? 0
        let charOffset = row[5] as? Int64 ?? 0
        let scrollOffset = row[6] as? Double ?? 0.0
        let eloScore = row[7] as? Double ?? 1000.0
        let eloMatches = row[8] as? Int64 ?? 0

        return BookState(
            calibreID: Int(cid),
            lastOpenedDate: Date(timeIntervalSince1970: opened),
            totalReadPercent: percent,
            totalReadingTimeSeconds: readingTime,
            lastSpineIndex: Int(spineIndex),
            lastCharacterOffset: Int(charOffset),
            lastScrollOffset: scrollOffset,
            eloScore: eloScore,
            eloMatchCount: Int(eloMatches)
        )
    }

    // swiftlint:disable:next function_parameter_count
    static func updateReadingPosition(
        on conn: Connection,
        calibreID: Int,
        spineIndex: Int,
        characterOffset: Int,
        scrollOffset: Double,
        readPercent: Double
    ) throws {
        let stmt = """
        INSERT INTO book_state (
            calibre_id, last_spine_index, last_character_offset, last_scroll_offset,
            total_read_percent, last_opened_date, updated_at
        ) VALUES (?, ?, ?, ?, ?, strftime('%s', 'now'), strftime('%s', 'now'))
        ON CONFLICT(calibre_id) DO UPDATE SET
            last_spine_index = excluded.last_spine_index,
            last_character_offset = excluded.last_character_offset,
            last_scroll_offset = excluded.last_scroll_offset,
            total_read_percent = MAX(book_state.total_read_percent, excluded.total_read_percent),
            last_opened_date = excluded.last_opened_date,
            updated_at = excluded.updated_at;
        """
        try conn.run(stmt, calibreID, spineIndex, characterOffset, scrollOffset, readPercent)
    }

    static func markBookOpened(on conn: Connection, calibreID: Int, date: Date = Date()) throws {
        let stmt = """
        INSERT INTO book_state (calibre_id, last_opened_date, updated_at)
        VALUES (?, ?, strftime('%s', 'now'))
        ON CONFLICT(calibre_id) DO UPDATE SET
            last_opened_date = excluded.last_opened_date;
        """
        try conn.run(stmt, calibreID, date.timeIntervalSince1970)
    }

    static func addReadingTime(on conn: Connection, calibreID: Int, seconds: TimeInterval) throws {
        let stmt = """
        INSERT INTO book_state (calibre_id, total_reading_time_seconds, updated_at)
        VALUES (?, ?, strftime('%s', 'now'))
        ON CONFLICT(calibre_id) DO UPDATE SET
            total_reading_time_seconds = book_state.total_reading_time_seconds + excluded.total_reading_time_seconds,
            updated_at = excluded.updated_at;
        """
        try conn.run(stmt, calibreID, seconds)
    }

    static func markBookRead(on conn: Connection, calibreID: Int, date: Date = Date()) throws {
        let ts = Int64(date.timeIntervalSince1970)
        let stmt = """
        INSERT INTO book_state (calibre_id, total_read_percent, updated_at)
        VALUES (?, 1.0, ?)
        ON CONFLICT(calibre_id) DO UPDATE SET
            total_read_percent = 1.0,
            updated_at = excluded.updated_at;
        """
        try conn.run(stmt, calibreID, ts)
    }

    static func resetReadingProgress(on conn: Connection, calibreID: Int) throws {
        let stmt = """
        INSERT INTO book_state (
            calibre_id, total_read_percent, last_spine_index, last_character_offset,
            last_scroll_offset, last_opened_date, total_reading_time_seconds, updated_at
        ) VALUES (?, 0.0, 0, 0, 0.0, 0, 0.0, strftime('%s', 'now'))
        ON CONFLICT(calibre_id) DO UPDATE SET
            total_read_percent = 0.0,
            last_spine_index = 0,
            last_character_offset = 0,
            last_scroll_offset = 0.0,
            last_opened_date = 0,
            total_reading_time_seconds = 0.0,
            updated_at = strftime('%s', 'now');
        """
        try conn.run(stmt, calibreID)
    }

    static func markBooksRead(on conn: Connection, calibreIDs: [Int], date: Date = Date()) throws {
        guard !calibreIDs.isEmpty else { return }
        let ts = Int64(date.timeIntervalSince1970)
        let stmt = """
        INSERT INTO book_state (calibre_id, total_read_percent, updated_at)
        VALUES (?, 1.0, ?)
        ON CONFLICT(calibre_id) DO UPDATE SET
            total_read_percent = 1.0,
            updated_at = excluded.updated_at;
        """
        try conn.transaction {
            for calibreID in calibreIDs {
                try conn.run(stmt, calibreID, ts)
            }
        }
    }

    static func resetReadingProgress(on conn: Connection, calibreIDs: [Int]) throws {
        guard !calibreIDs.isEmpty else { return }
        let stmt = """
        INSERT INTO book_state (
            calibre_id, total_read_percent, last_spine_index, last_character_offset,
            last_scroll_offset, last_opened_date, total_reading_time_seconds, updated_at
        ) VALUES (?, 0.0, 0, 0, 0.0, 0, 0.0, strftime('%s', 'now'))
        ON CONFLICT(calibre_id) DO UPDATE SET
            total_read_percent = 0.0,
            last_spine_index = 0,
            last_character_offset = 0,
            last_scroll_offset = 0.0,
            last_opened_date = 0,
            total_reading_time_seconds = 0.0,
            updated_at = strftime('%s', 'now');
        """
        try conn.transaction {
            for calibreID in calibreIDs {
                try conn.run(stmt, calibreID)
            }
        }
    }

    static func transferBookState(on conn: Connection, fromLoserID loserID: Int, toWinnerID winnerID: Int) throws {
        guard loserID != winnerID else { return }
        let iso = ISO8601DateFormatter()
        try conn.transaction {
            let loserState = Self.fetchBookState(on: conn, for: loserID)
            let winnerState = Self.fetchBookState(on: conn, for: winnerID)

            if let loserState {
                let combinedReadingTime = loserState.totalReadingTimeSeconds + (winnerState?.totalReadingTimeSeconds ?? 0)
                let winnerPercent = winnerState?.totalReadPercent ?? 0.0
                let loserPercent = loserState.totalReadPercent
                let maxPercent = max(winnerPercent, loserPercent)

                let preferredPosition: (spine: Int, char: Int, scroll: Double) = {
                    if loserPercent > winnerPercent {
                        return (loserState.lastSpineIndex, loserState.lastCharacterOffset, loserState.lastScrollOffset)
                    } else if let winner = winnerState {
                        return (winner.lastSpineIndex, winner.lastCharacterOffset, winner.lastScrollOffset)
                    } else {
                        return (loserState.lastSpineIndex, loserState.lastCharacterOffset, loserState.lastScrollOffset)
                    }
                }()

                let latestOpenedDate = max(
                    loserState.lastOpenedDate.timeIntervalSince1970,
                    winnerState?.lastOpenedDate.timeIntervalSince1970 ?? 0
                )
                let eloScore = (winnerState != nil && (winnerState?.eloMatchCount ?? 0) > 0)
                    ? (winnerState?.eloScore ?? 1000.0)
                    : loserState.eloScore
                let eloMatches = (winnerState != nil && (winnerState?.eloMatchCount ?? 0) > 0)
                    ? (winnerState?.eloMatchCount ?? 0)
                    : loserState.eloMatchCount

                let upsertWinner = """
                INSERT INTO book_state (
                    calibre_id, last_spine_index, last_character_offset, last_scroll_offset,
                    total_read_percent, last_opened_date, total_reading_time_seconds,
                    elo_score, elo_match_count, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, strftime('%s', 'now'))
                ON CONFLICT(calibre_id) DO UPDATE SET
                    last_spine_index = excluded.last_spine_index,
                    last_character_offset = excluded.last_character_offset,
                    last_scroll_offset = excluded.last_scroll_offset,
                    total_read_percent = excluded.total_read_percent,
                    last_opened_date = excluded.last_opened_date,
                    total_reading_time_seconds = excluded.total_reading_time_seconds,
                    elo_score = excluded.elo_score,
                    elo_match_count = excluded.elo_match_count,
                    updated_at = excluded.updated_at;
                """
                try conn.run(
                    upsertWinner,
                    winnerID,
                    preferredPosition.spine,
                    preferredPosition.char,
                    preferredPosition.scroll,
                    maxPercent,
                    latestOpenedDate,
                    combinedReadingTime,
                    eloScore,
                    eloMatches
                )
            }

            try conn.run("UPDATE annotations SET calibre_id = ?, needs_reanchor = 1 WHERE calibre_id = ?", winnerID, loserID)
            try conn.run("UPDATE reading_history SET calibre_id = ? WHERE calibre_id = ?", winnerID, loserID)
            try conn.run("UPDATE activity_events SET calibre_id = ? WHERE calibre_id = ?", winnerID, loserID)

            let copyMemberships = """
            INSERT OR IGNORE INTO collection_members (collection_id, calibre_id, added_at)
            SELECT collection_id, ?, added_at
            FROM collection_members
            WHERE calibre_id = ?
              AND collection_id NOT IN (?, ?, ?, ?, ?, ?)
            """
            try conn.run(
                copyMemberships,
                winnerID,
                loserID,
                SystemCollectionID.skipped,
                SystemCollectionID.seriesOrMerged,
                SystemCollectionID.failedExtraction,
                SystemCollectionID.inProgress,
                SystemCollectionID.finished,
                SystemCollectionID.hasAnnotations
            )
            try conn.run("DELETE FROM collection_members WHERE calibre_id = ?", loserID)

            let mergedPercent = max(winnerState?.totalReadPercent ?? 0.0, loserState?.totalReadPercent ?? 0.0)
            let nowISO = iso.string(from: Date())
            if mergedPercent >= 1.0 {
                try conn.run(
                    "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                    [SystemCollectionID.finished, winnerID, nowISO]
                )
                try conn.run(
                    "DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                    [SystemCollectionID.inProgress, winnerID]
                )
            } else if mergedPercent > 0 {
                try conn.run(
                    "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                    [SystemCollectionID.inProgress, winnerID, nowISO]
                )
                try conn.run(
                    "DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                    [SystemCollectionID.finished, winnerID]
                )
            }

            try conn.run("DELETE FROM series_collection_exclusions WHERE calibre_id = ?", loserID)

            let winnerAnnCount = (try conn.scalar("SELECT COUNT(*) FROM annotations WHERE calibre_id = ?", winnerID)) as? Int64 ?? 0
            if winnerAnnCount > 0 {
                try conn.run(
                    "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                    [SystemCollectionID.hasAnnotations, winnerID, iso.string(from: Date())]
                )
            }

            try conn.run("DELETE FROM book_state WHERE calibre_id = ?", loserID)
        }
    }

    // MARK: - Reading Goals SQL (Connection-level)

    static func currentReadingGoal(on conn: Connection) -> ReadingGoal? {
        let now = Date().timeIntervalSince1970
        let query = """
        SELECT id, target_books_count, period_start, period_end
        FROM reading_goals WHERE ? BETWEEN period_start AND period_end
        ORDER BY period_end DESC LIMIT 1
        """
        if let row = (try? conn.prepareRows(query, [now as Binding?]))?.first {
            return makeReadingGoal(from: row)
        }
        let latestQuery = """
        SELECT id, target_books_count, period_start, period_end
        FROM reading_goals ORDER BY period_end DESC LIMIT 1
        """
        if let row = (try? conn.prepareRows(latestQuery))?.first {
            return makeReadingGoal(from: row)
        }
        return nil
    }

    static func makeReadingGoal(from row: [Binding?]) -> ReadingGoal? {
        guard let id = row[0] as? Int64,
              let target = row[1] as? Int64 else { return nil }
        let start = row[2] as? Double ?? 0.0
        let end = row[3] as? Double ?? 0.0
        return ReadingGoal(
            id: id,
            targetBooksCount: Int(target),
            periodStart: Date(timeIntervalSince1970: start),
            periodEnd: Date(timeIntervalSince1970: end)
        )
    }

    static func saveReadingGoal(
        on conn: Connection,
        targetBooksCount: Int,
        periodStart: Date,
        periodEnd: Date
    ) throws {
        let stmt = """
        INSERT INTO reading_goals (target_books_count, period_start, period_end, created_at)
        VALUES (?, ?, ?, strftime('%s', 'now'));
        """
        try conn.run(stmt, targetBooksCount, periodStart.timeIntervalSince1970, periodEnd.timeIntervalSince1970)
    }

    static func deleteReadingGoal(on conn: Connection, id: Int64) throws {
        try conn.run("DELETE FROM reading_goals WHERE id = ?", id)
    }
}

extension AmbrosiaMetaDB {
    nonisolated var readingHistoryStore: ReadingHistoryStore { ReadingHistoryStore(metaDB: self) }
}
