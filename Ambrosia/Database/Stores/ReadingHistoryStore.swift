// SPDX-License-Identifier: GPL-3.0-only
import Foundation

protocol ReadingHistoryStoring: Sendable {
    func bookState(for calibreID: Int) async -> BookState
    func markBookOpened(calibreID: Int, date: Date) async throws
    func addReadingTime(calibreID: Int, seconds: TimeInterval) async throws
    func currentReadingGoal() async -> ReadingGoal?
    func completedBooksCount(start: Date, end: Date, threshold: Double) async throws -> Int
}

/// Focused facade over `AmbrosiaMetaDB` for book state, reading sessions, and reading goals.
struct ReadingHistoryStore: ReadingHistoryStoring, Sendable {
    let metaDB: AmbrosiaMetaDB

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
        await metaDB.currentReadingGoal()
    }

    func saveReadingGoal(targetBooksCount: Int, periodStart: Date, periodEnd: Date) async throws {
        try await metaDB.saveReadingGoal(targetBooksCount: targetBooksCount, periodStart: periodStart, periodEnd: periodEnd)
    }

    func deleteReadingGoal(id: Int64) async throws {
        try await metaDB.deleteReadingGoal(id: id)
    }

    func completedBooksCount(start: Date, end: Date, threshold: Double = 0.98) async throws -> Int {
        try await metaDB.completedBooksCount(start: start, end: end, threshold: threshold)
    }

    func readingStatsInsights(start: Date?, end: Date?) async throws -> ReadingStatsInsights {
        try await metaDB.readingStatsInsights(start: start, end: end)
    }

    func recentReadingHistory(limit: Int = 200) async throws -> [ReadingHistoryEntry] {
        try await metaDB.recentReadingHistory(limit: limit)
    }

    func clearReadingHistory() async throws {
        try await metaDB.clearReadingHistory()
    }

    func transferBookState(fromLoserID loserID: Int, toWinnerID winnerID: Int) async throws {
        try await metaDB.transferBookState(fromLoserID: loserID, toWinnerID: winnerID)
    }
}

extension AmbrosiaMetaDB {
    nonisolated var readingHistoryStore: ReadingHistoryStore { ReadingHistoryStore(metaDB: self) }
}
