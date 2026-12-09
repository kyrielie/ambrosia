import CryptoKit
import Foundation
import SQLite

extension AmbrosiaMetaDB {
    // MARK: - Reading session write path (incomplete — no callers)
    //
    // These three methods manage `reading_history` and `book_opens` row lifecycle.
    // The schema and query logic are complete. The call sites in `ReaderWindowController`
    // have not been wired up. See "Not Yet Built" in docs/not-yet-built.md.
    // Do not delete; do not treat as live code.

    func closeZombieReadingSessions(calibreID: Int, endedAt: Date = Date()) throws {
        _ = endedAt
        try run(
            """
            UPDATE reading_history
            SET session_end = strftime('%Y-%m-%dT%H:%M:%SZ', session_start, '+1 second')
            WHERE calibre_id = ? AND session_end = session_start
            """,
            [calibreID]
        )
    }

    func startReadingSession(calibreID: Int, percentStart: Double?, startedAt: Date = Date()) throws -> Int64 {
        let now = isoFormatter.string(from: startedAt)
        try transaction {
            try run("INSERT INTO book_opens (calibre_id, opened_at) VALUES (?, ?)", [calibreID, now])
            try run(
                """
                INSERT INTO reading_history
                (calibre_id, session_start, session_end, words_read, percent_start, percent_end)
                VALUES (?, ?, ?, NULL, ?, ?)
                """,
                [calibreID, now, now, percentStart, percentStart]
            )
        }
        return db.lastInsertRowid
    }

    func updateReadingSession(id: Int64, calibreID: Int, percentEnd: Double?, endedAt: Date = Date()) throws {
        let end = isoFormatter.string(from: endedAt)
        var wordsRead: Int?
        if let percentEnd {
            let row = try db.prepare(
                """
                SELECT rh.percent_start, COALESCE(am.word_count, bi.word_count)
                FROM reading_history rh
                LEFT JOIN ao3_metadata am ON am.calibre_id = rh.calibre_id
                LEFT JOIN book_index bi ON bi.calibre_id = rh.calibre_id
                WHERE rh.id = ? AND rh.calibre_id = ?
                """,
                [id, calibreID]
            ).map({ $0 }).first
            let percentStart = row?.double(at: 0) ?? percentEnd
            if let wordCount = row?.int(at: 1), wordCount > 0 {
                wordsRead = max(0, Int((percentEnd - percentStart) * Double(wordCount)))
            }
        }

        try run(
            """
            UPDATE reading_history
            SET session_end = ?, percent_end = ?, words_read = ?
            WHERE id = ? AND calibre_id = ?
            """,
            [end, percentEnd, wordsRead, id, calibreID]
        )
    }

    public func completedBooksCount(start: Date, end: Date, threshold: Double = 0.98) throws -> Int {
        let iso = isoFormatter
        let startString = iso.string(from: start)
        let endString = iso.string(from: end)
        let startEpoch = start.timeIntervalSince1970
        let endEpoch = end.timeIntervalSince1970
        let finishedID = SystemCollectionID.finished
        let count = try scalar(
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
                  AND added_at >= ?
                  AND added_at <= ?
                UNION
                SELECT calibre_id
                FROM book_state
                WHERE total_read_percent >= ?
                  AND updated_at >= ?
                  AND updated_at <= ?
            )
            """,
            [startString, endString, threshold, finishedID, startString, endString, threshold, startEpoch, endEpoch]
        )
        if let value = count as? Int64 { return Int(value) }
        if let value = count as? Int { return value }
        return 0
    }

    public func readingStatsInsights(start: Date?, end: Date?) throws -> ReadingStatsInsights {
        let iso = isoFormatter
        let decoder = JSONDecoder()

        func decodeStrings(_ string: String?) -> [String] {
            guard let string, let data = string.data(using: .utf8) else { return [] }
            return (try? decoder.decode([String].self, from: data)) ?? []
        }

        var sql = """
        SELECT rh.calibre_id, rh.words_read, rh.session_start, rh.session_end,
               am.fandoms_json, am.relationships_json, am.additional_tags_json
        FROM reading_history rh
        LEFT JOIN ao3_metadata am ON am.calibre_id = rh.calibre_id
        """
        var bindings: [Binding?] = []
        if let start, let end {
            sql += " WHERE rh.session_start >= ? AND rh.session_end <= ?"
            bindings.append(iso.string(from: start))
            bindings.append(iso.string(from: end))
        } else if let start {
            sql += " WHERE rh.session_start >= ?"
            bindings.append(iso.string(from: start))
        } else if let end {
            sql += " WHERE rh.session_end <= ?"
            bindings.append(iso.string(from: end))
        }

        let rows = try prepare(sql, bindings)

        var totalWords = 0
        var totalActiveSeconds = 0.0
        var activeCalibreIDs = Set<Int>()

        var fandomWords: [String: Int] = [:]
        var fandomWorks: [String: Set<Int>] = [:]

        var relWords: [String: Int] = [:]
        var relWorks: [String: Set<Int>] = [:]

        var tagWords: [String: Int] = [:]
        var tagWorks: [String: Set<Int>] = [:]

        for row in rows {
            guard let calibreID = row.int(at: 0) else { continue }
            activeCalibreIDs.insert(calibreID)
            let words = row.int(at: 1) ?? 0
            totalWords += words

            if let sStr = row[metaSafe: 2] as? String,
               let eStr = row[metaSafe: 3] as? String,
               let sDate = iso.date(from: sStr),
               let eDate = iso.date(from: eStr) {
                let duration = max(0, eDate.timeIntervalSince(sDate))
                totalActiveSeconds += min(duration, 14400.0)
            }

            let fandoms = decodeStrings(row[metaSafe: 4] as? String)
            for fandom in fandoms where !fandom.isEmpty {
                fandomWords[fandom, default: 0] += words
                fandomWorks[fandom, default: []].insert(calibreID)
            }

            let rels = decodeStrings(row[metaSafe: 5] as? String)
            for rel in rels where !rel.isEmpty {
                relWords[rel, default: 0] += words
                relWorks[rel, default: []].insert(calibreID)
            }

            let tags = decodeStrings(row[metaSafe: 6] as? String)
            for tag in tags where !tag.isEmpty {
                tagWords[tag, default: 0] += words
                tagWorks[tag, default: []].insert(calibreID)
            }
        }

        let hours = totalActiveSeconds / 3600.0
        let wph = hours > 0 ? Double(totalWords) / hours : 0.0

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

    func recentReadingHistory(limit: Int = 200) throws -> [ReadingHistoryEntry] {
        let rows = try prepare(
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
        let iso = isoFormatter
        let decoder = JSONDecoder()
        func decodeStrings(_ value: Binding?) -> [String] {
            guard let string = value as? String,
                  let data = string.data(using: .utf8) else { return [] }
            return (try? decoder.decode([String].self, from: data)) ?? []
        }
        return rows.compactMap { row in
            guard let id = row.int64(at: 0),
                  let calibreID = row.int(at: 1),
                  let startString = row[metaSafe: 2] as? String,
                  let endString = row[metaSafe: 3] as? String,
                  let start = iso.date(from: startString),
                  let end = iso.date(from: endString) else { return nil }
            return ReadingHistoryEntry(
                id: id,
                calibreID: calibreID,
                sessionStart: start,
                sessionEnd: end,
                wordsRead: row.int(at: 4),
                percentStart: row.double(at: 5),
                percentEnd: row.double(at: 6),
                fandoms: decodeStrings(row.binding(at: 7)),
                categories: decodeStrings(row.binding(at: 8))
            )
        }
    }
    // MARK: - Book State (Reading Progress & Position)

    public func bookState(for calibreID: Int) -> BookState {
        if let cached = bookStateCache[calibreID] { return cached }
        let state = fetchBookState(for: calibreID) ?? BookState(calibreID: calibreID)
        bookStateCache.set(state, for: calibreID)
        return state
    }

    public func bookStates(for calibreIDs: [Int]) -> [Int: BookState] {
        guard !calibreIDs.isEmpty else { return [:] }
        var result: [Int: BookState] = [:]
        var missingIDs: [Int] = []

        for id in calibreIDs {
            if let cached = bookStateCache[id] {
                result[id] = cached
            } else {
                missingIDs.append(id)
            }
        }

        if !missingIDs.isEmpty {
            let fetched = fetchBookStatesBatch(for: missingIDs)
            for id in missingIDs {
                let state = fetched[id] ?? BookState(calibreID: id)
                bookStateCache.set(state, for: id)
                result[id] = state
            }
        }

        return result
    }

    func fetchBookState(for calibreID: Int, on connection: Connection? = nil) -> BookState? {
        let targetDB = connection ?? readDB
        let sql = """
        SELECT calibre_id, last_opened_date, total_read_percent, total_reading_time_seconds,
               last_spine_index, last_character_offset, last_scroll_offset, elo_score, elo_match_count
        FROM book_state WHERE calibre_id = ?
        """
        guard let row = (try? targetDB.prepare(sql, [Int64(calibreID) as Binding?]).map({ $0 }))?.first else {
            return nil
        }
        return makeBookState(from: row)
    }

    func fetchBookStatesBatch(for calibreIDs: [Int]) -> [Int: BookState] {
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
                let rows = try readDB.prepare(query, bindings).map { $0 }
                for row in rows {
                    if let state = makeBookState(from: row) {
                        result[state.calibreID] = state
                    }
                }
            } catch {
                #if DEBUG
                print("[AmbrosiaMetaDB] Failed to batch fetch book states: \(error)")
                #endif
            }
        }
        return result
    }

    func makeBookState(from row: Statement.Element) -> BookState? {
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

    public func updateReadingPosition(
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
        try db.run(stmt, calibreID, spineIndex, characterOffset, scrollOffset, readPercent)
        bookStateCache.removeValue(forKey: calibreID)
    }

    public func markBookOpened(calibreID: Int, date: Date = Date()) throws {
        let stmt = """
        INSERT INTO book_state (calibre_id, last_opened_date, updated_at)
        VALUES (?, ?, strftime('%s', 'now'))
        ON CONFLICT(calibre_id) DO UPDATE SET
            last_opened_date = excluded.last_opened_date;
        """
        try db.run(stmt, calibreID, date.timeIntervalSince1970)
        bookStateCache.removeValue(forKey: calibreID)
    }

    public func addReadingTime(calibreID: Int, seconds: TimeInterval) throws {
        let stmt = """
        INSERT INTO book_state (calibre_id, total_reading_time_seconds, updated_at)
        VALUES (?, ?, strftime('%s', 'now'))
        ON CONFLICT(calibre_id) DO UPDATE SET
            total_reading_time_seconds = book_state.total_reading_time_seconds + excluded.total_reading_time_seconds,
            updated_at = excluded.updated_at;
        """
        try db.run(stmt, calibreID, seconds)
        bookStateCache.removeValue(forKey: calibreID)
    }

    public func markBookRead(calibreID: Int, date: Date = Date()) throws {
        let ts = Int64(date.timeIntervalSince1970)
        let stmt = """
        INSERT INTO book_state (calibre_id, total_read_percent, updated_at)
        VALUES (?, 1.0, ?)
        ON CONFLICT(calibre_id) DO UPDATE SET
            total_read_percent = 1.0,
            updated_at = excluded.updated_at;
        """
        try db.run(stmt, calibreID, ts)
        bookStateCache.removeValue(forKey: calibreID)
    }

    public func resetReadingProgress(calibreID: Int) throws {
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
        try db.run(stmt, calibreID)
        bookStateCache.removeValue(forKey: calibreID)
    }

    // MARK: - Duplicate Book State Migration

    /// Transfers all user data (reading progress, reading sessions, highlights,
    /// point annotations, and manual collection memberships) from a superseded
    /// duplicate work to the canonical winner.
    public func transferBookState(fromLoserID loserID: Int, toWinnerID winnerID: Int) throws {
        guard loserID != winnerID else { return }
        try db.transaction {
            let loserState = self.fetchBookState(for: loserID, on: db)
            let winnerState = self.fetchBookState(for: winnerID, on: db)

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
                try db.run(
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

            // Migrate annotations and flag for re-anchoring against winner EPUB
            try db.run("UPDATE annotations SET calibre_id = ?, needs_reanchor = 1 WHERE calibre_id = ?", winnerID, loserID)

            // Migrate reading history
            try db.run("UPDATE reading_history SET calibre_id = ? WHERE calibre_id = ?", winnerID, loserID)

            // Migrate book opens
            try db.run("UPDATE book_opens SET calibre_id = ? WHERE calibre_id = ?", winnerID, loserID)

            // Migrate user, liked, and readLater collection memberships; exclude automated/system collections
            let copyMemberships = """
            INSERT OR IGNORE INTO collection_members (collection_id, calibre_id, added_at)
            SELECT collection_id, ?, added_at
            FROM collection_members
            WHERE calibre_id = ?
              AND collection_id NOT IN (?, ?, ?, ?, ?, ?)
            """
            try db.run(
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
            try db.run("DELETE FROM collection_members WHERE calibre_id = ?", loserID)

            // Recompute Finished / In Progress for winner from merged maxPercent
            let mergedPercent = max(winnerState?.totalReadPercent ?? 0.0, loserState?.totalReadPercent ?? 0.0)
            let nowISO = isoFormatter.string(from: Date())
            if mergedPercent >= 1.0 {
                try db.run(
                    "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                    [SystemCollectionID.finished, winnerID, nowISO]
                )
                try db.run(
                    "DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                    [SystemCollectionID.inProgress, winnerID]
                )
            } else if mergedPercent > 0 {
                try db.run(
                    "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                    [SystemCollectionID.inProgress, winnerID, nowISO]
                )
                try db.run(
                    "DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                    [SystemCollectionID.finished, winnerID]
                )
            }

            // Drop loser's series exclusions without applying them onto a winner that wasn't excluded
            try db.run("DELETE FROM series_collection_exclusions WHERE calibre_id = ?", loserID)

            // Ensure Has Annotations reflects migrated annotations on winner
            let winnerAnnCount = (try db.scalar("SELECT COUNT(*) FROM annotations WHERE calibre_id = ?", winnerID)) as? Int64 ?? 0
            if winnerAnnCount > 0 {
                try db.run(
                    "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                    [SystemCollectionID.hasAnnotations, winnerID, isoFormatter.string(from: Date())]
                )
            }

            // Remove loser from book_state
            try db.run("DELETE FROM book_state WHERE calibre_id = ?", loserID)
        }

        bookStateCache.removeValue(forKey: loserID)
        bookStateCache.removeValue(forKey: winnerID)
    }

    // MARK: - Reading Goals

    public func currentReadingGoal() -> ReadingGoal? {
        let now = Date().timeIntervalSince1970
        let query = """
        SELECT id, target_books_count, period_start, period_end
        FROM reading_goals WHERE ? BETWEEN period_start AND period_end
        ORDER BY period_end DESC LIMIT 1
        """
        if let row = (try? readDB.prepare(query, [now as Binding?]).map({ $0 }))?.first {
            return makeReadingGoal(from: row)
        }
        let latestQuery = """
        SELECT id, target_books_count, period_start, period_end
        FROM reading_goals ORDER BY period_end DESC LIMIT 1
        """
        if let row = (try? readDB.prepare(latestQuery).map({ $0 }))?.first {
            return makeReadingGoal(from: row)
        }
        return nil
    }

    func makeReadingGoal(from row: Statement.Element) -> ReadingGoal? {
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

    public func saveReadingGoal(targetBooksCount: Int, periodStart: Date, periodEnd: Date) throws {
        let stmt = """
        INSERT INTO reading_goals (target_books_count, period_start, period_end, created_at)
        VALUES (?, ?, ?, strftime('%s', 'now'));
        """
        try db.run(stmt, targetBooksCount, periodStart.timeIntervalSince1970, periodEnd.timeIntervalSince1970)
        NotificationCenter.default.post(name: .readingGoalDidChange, object: nil)
    }

    public func deleteReadingGoal(id: Int64) throws {
        try db.run("DELETE FROM reading_goals WHERE id = ?", id)
        NotificationCenter.default.post(name: .readingGoalDidChange, object: nil)
    }

    public func completedBooksCount(from start: Date, to end: Date) -> Int {
        (try? completedBooksCount(start: start, end: end)) ?? 0
    }
}
