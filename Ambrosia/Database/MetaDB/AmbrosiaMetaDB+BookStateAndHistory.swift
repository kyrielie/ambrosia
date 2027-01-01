import Foundation
@preconcurrency import SQLite

extension AmbrosiaMetaDB {
    typealias ReadingSessionUpdateOptions = ReadingHistoryStore.ReadingSessionUpdateOptions

    // MARK: - Reading session write path

    public static func incrementalWordsDelta(
        previousPercent: Double,
        currentPercent: Double,
        bookWordCount: Int,
        maxSingleJumpFraction: Double? = nil
    ) -> Int {
        ReadingHistoryStore.incrementalWordsDelta(
            previousPercent: previousPercent,
            currentPercent: currentPercent,
            bookWordCount: bookWordCount,
            maxSingleJumpFraction: maxSingleJumpFraction
        )
    }

    func closeZombieReadingSessions(calibreID: Int, endedAt: Date = Date()) throws {
        _ = endedAt
        try ReadingHistoryStore.closeZombieReadingSessions(on: db, calibreID: calibreID)
    }

    func startReadingSession(calibreID: Int, percentStart: Double?, startedAt: Date = Date()) throws -> Int64 {
        try ReadingHistoryStore.startReadingSession(
            on: db,
            calibreID: calibreID,
            percentStart: percentStart,
            startedAt: startedAt
        )
    }

    func updateReadingSession(
        id: Int64,
        calibreID: Int,
        percentEnd: Double?,
        endedAt: Date = Date(),
        options: ReadingSessionUpdateOptions = ReadingSessionUpdateOptions()
    ) throws {
        try ReadingHistoryStore.updateReadingSession(
            on: db,
            id: id,
            calibreID: calibreID,
            percentEnd: percentEnd,
            endedAt: endedAt,
            options: options
        )
    }

    public func completedBooksCount(start: Date, end: Date, threshold: Double = 0.98) throws -> Int {
        try ReadingHistoryStore.completedBooksCount(on: db, start: start, end: end, threshold: threshold)
    }

    public func readingStatsInsights(start: Date?, end: Date?) throws -> ReadingStatsInsights {
        try ReadingHistoryStore.readingStatsInsights(on: db, start: start, end: end)
    }

    func recentReadingHistory(limit: Int = 200) throws -> [ReadingHistoryEntry] {
        try ReadingHistoryStore.recentReadingHistory(on: db, limit: limit)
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
        ReadingHistoryStore.fetchBookState(on: connection ?? db, for: calibreID)
    }

    func fetchBookStatesBatch(for calibreIDs: [Int]) -> [Int: BookState] {
        ReadingHistoryStore.fetchBookStatesBatch(on: db, for: calibreIDs)
    }

    func makeBookState(from row: Statement.Element) -> BookState? {
        ReadingHistoryStore.makeBookState(from: row)
    }

    public func updateReadingPosition(
        calibreID: Int,
        spineIndex: Int,
        characterOffset: Int,
        scrollOffset: Double,
        readPercent: Double
    ) throws {
        try ReadingHistoryStore.updateReadingPosition(
            on: db,
            calibreID: calibreID,
            spineIndex: spineIndex,
            characterOffset: characterOffset,
            scrollOffset: scrollOffset,
            readPercent: readPercent
        )
        bookStateCache.removeValue(forKey: calibreID)
    }

    public func markBookOpened(calibreID: Int, date: Date = Date()) throws {
        try ReadingHistoryStore.markBookOpened(on: db, calibreID: calibreID, date: date)
        bookStateCache.removeValue(forKey: calibreID)
    }

    public func addReadingTime(calibreID: Int, seconds: TimeInterval) throws {
        try ReadingHistoryStore.addReadingTime(on: db, calibreID: calibreID, seconds: seconds)
        bookStateCache.removeValue(forKey: calibreID)
    }

    public func markBookRead(calibreID: Int, date: Date = Date()) throws {
        try ReadingHistoryStore.markBookRead(on: db, calibreID: calibreID, date: date)
        bookStateCache.removeValue(forKey: calibreID)
    }

    public func resetReadingProgress(calibreID: Int) throws {
        try ReadingHistoryStore.resetReadingProgress(on: db, calibreID: calibreID)
        bookStateCache.removeValue(forKey: calibreID)
    }

    public func markBooksRead(calibreIDs: [Int], date: Date = Date()) throws {
        try ReadingHistoryStore.markBooksRead(on: db, calibreIDs: calibreIDs, date: date)
        for calibreID in calibreIDs {
            bookStateCache.removeValue(forKey: calibreID)
        }
    }

    public func resetReadingProgress(calibreIDs: [Int]) throws {
        try ReadingHistoryStore.resetReadingProgress(on: db, calibreIDs: calibreIDs)
        for calibreID in calibreIDs {
            bookStateCache.removeValue(forKey: calibreID)
        }
    }

    // MARK: - Duplicate Book State Migration

    public func transferBookState(fromLoserID loserID: Int, toWinnerID winnerID: Int) throws {
        try ReadingHistoryStore.transferBookState(on: db, fromLoserID: loserID, toWinnerID: winnerID)
        bookStateCache.removeValue(forKey: loserID)
        bookStateCache.removeValue(forKey: winnerID)
    }

    // MARK: - Reading Goals

    public nonisolated func currentReadingGoal() async -> ReadingGoal? {
        await readingHistoryStore.currentReadingGoal()
    }

    static func makeReadingGoal(from row: Statement.Element) -> ReadingGoal? {
        ReadingHistoryStore.makeReadingGoal(from: row)
    }

    public func saveReadingGoal(targetBooksCount: Int, periodStart: Date, periodEnd: Date) throws {
        try ReadingHistoryStore.saveReadingGoal(
            on: db,
            targetBooksCount: targetBooksCount,
            periodStart: periodStart,
            periodEnd: periodEnd
        )
        notifyMutation(.readingGoalDidChange)
    }

    public func deleteReadingGoal(id: Int64) throws {
        try ReadingHistoryStore.deleteReadingGoal(on: db, id: id)
        notifyMutation(.readingGoalDidChange)
    }

    public func completedBooksCount(from start: Date, to end: Date) -> Int {
        (try? completedBooksCount(start: start, end: end)) ?? 0
    }
}
