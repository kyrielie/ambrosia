import AmbrosiaShared
import XCTest
@testable import Ambrosia

final class ReadingGoalMathTests: XCTestCase {

    func testZeroTargetReturnsZeroProgressAndPercentage() {
        XCTAssertEqual(ReadingGoal.progress(booksRead: 5, target: 0), 0.0)
        XCTAssertEqual(ReadingGoal.percentage(booksRead: 5, target: 0), 0)
    }

    func testNegativeTargetReturnsZero() {
        XCTAssertEqual(ReadingGoal.progress(booksRead: 5, target: -10), 0.0)
        XCTAssertEqual(ReadingGoal.percentage(booksRead: 5, target: -10), 0)
    }

    func testPartialProgress() {
        let progress = ReadingGoal.progress(booksRead: 5, target: 10)
        XCTAssertEqual(progress, 0.5)
        XCTAssertEqual(ReadingGoal.percentage(booksRead: 5, target: 10), 50)
    }

    func testExceedingTargetClampsProgressToOneAndHundredPercent() {
        let progress = ReadingGoal.progress(booksRead: 15, target: 10)
        XCTAssertEqual(progress, 1.0)
        XCTAssertEqual(ReadingGoal.percentage(booksRead: 15, target: 10), 100)
    }

    func testNegativeBooksReadClampsToZero() {
        let progress = ReadingGoal.progress(booksRead: -2, target: 10)
        XCTAssertEqual(progress, 0.0)
        XCTAssertEqual(ReadingGoal.percentage(booksRead: -2, target: 10), 0)
    }

    func testReadingSpeedFiltersShortJumpsAndOutliers() {
        let samples: [(words: Int, durationSeconds: TimeInterval)] = [
            // Normal session: 5,000 words in 20 min = 15,000 w/h
            (words: 5_000, durationSeconds: 1_200),
            // Jump-to-end outlier: 100,000 words in 10s (ignored)
            (words: 100_000, durationSeconds: 10),
            // Implausible skim: 90,000 words in 30 min = 180,000 w/h (ignored)
            (words: 90_000, durationSeconds: 1_800),
            // Idle/tiny session: 10 words in 1 hour = 10 w/h (ignored)
            (words: 10, durationSeconds: 3_600)
        ]
        let wph = ReadingSpeedMath.wordsPerHour(from: samples)
        XCTAssertEqual(wph, 15_000, accuracy: 0.1)
    }

    func testReadingSpeedClampsAggregateBounds() {
        // 50,000 w/h passes session filter (<= 60,000) but clamps to aggregate max 45,000
        let fast = ReadingSpeedMath.wordsPerHour(from: [(words: 50_000, durationSeconds: 3_600)])
        XCTAssertEqual(fast, ReadingSpeedMath.maxAggregateWPH, accuracy: 0.1)

        // 4,000 w/h passes session filter (>= 3,000) but clamps to aggregate min 6,000
        let slow = ReadingSpeedMath.wordsPerHour(from: [(words: 4_000, durationSeconds: 3_600)])
        XCTAssertEqual(slow, ReadingSpeedMath.minAggregateWPH, accuracy: 0.1)

        // Empty or all-invalid returns 0
        XCTAssertEqual(ReadingSpeedMath.wordsPerHour(from: [(words: 500, durationSeconds: 15)]), 0)
    }

    func testStreakDaysHandlesTodayYesterdayAndGaps() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let today = cal.startOfDay(for: now)
        let yesterday = cal.date(byAdding: .day, value: -1, to: today) ?? today
        let twoDaysAgo = cal.date(byAdding: .day, value: -2, to: today) ?? today
        let fourDaysAgo = cal.date(byAdding: .day, value: -4, to: today) ?? today

        XCTAssertEqual(
            ReadingSpeedMath.streakDays(activeDays: [today, yesterday, twoDaysAgo, fourDaysAgo], calendar: cal, now: now),
            3
        )
        XCTAssertEqual(
            ReadingSpeedMath.streakDays(activeDays: [yesterday, twoDaysAgo], calendar: cal, now: now),
            2
        )
        XCTAssertEqual(
            ReadingSpeedMath.streakDays(activeDays: [twoDaysAgo], calendar: cal, now: now),
            0
        )
    }

    func testSnapshotMergerWeightsSpeedByActiveSeconds() {
        let libA = WidgetSnapshot(
            libraryHash: "a",
            libraryName: "A",
            theme: .defaultTheme,
            today: WidgetTodayStats(activeMinutes: 60, wordsRead: 20_000, currentStreakDays: 1, goalCompleted: 0, goalTarget: 0),
            currentlyReading: [],
            insights: WidgetInsightsSnapshot(
                wordsPerHour: 20_000,
                activeSeconds: 3_600,
                heatmapDays: [],
                topFandoms: [],
                topRelationships: [],
                monthlyWords: []
            ),
            sentences: [],
            readLaterPool: []
        )
        // Library B uses synthetic fallback (activeSeconds == 0) and should not dilute Library A
        let libB = WidgetSnapshot(
            libraryHash: "b",
            libraryName: "B",
            theme: .defaultTheme,
            today: WidgetTodayStats(activeMinutes: 0, wordsRead: 0, currentStreakDays: 0, goalCompleted: 0, goalTarget: 0),
            currentlyReading: [],
            insights: WidgetInsightsSnapshot(
                wordsPerHour: 15_000,
                activeSeconds: 0,
                heatmapDays: [],
                topFandoms: [],
                topRelationships: [],
                monthlyWords: []
            ),
            sentences: [],
            readLaterPool: []
        )

        let merged = WidgetSnapshotMerger.merge(snapshots: [libA, libB], theme: .defaultTheme)
        XCTAssertEqual(merged?.insights.wordsPerHour ?? 0, 20_000, accuracy: 0.1)
        XCTAssertEqual(merged?.insights.activeSeconds ?? 0, 3_600, accuracy: 0.1)
    }
}
