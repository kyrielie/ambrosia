import Foundation
import Testing
@testable import AmbrosiaShared

@Suite("AmbrosiaShared Utilities")
struct SharedUtilitiesTests {

    @Test("NormalizedSeriesName collapses whitespace and folds case")
    func normalizedSeriesName() {
        #expect(NormalizedSeriesName.key("  The   Long   Road  ") == "the long road")
        #expect(NormalizedSeriesName.key("Series\tOne\nPart") == "series one part")
        #expect(NormalizedSeriesName.key("") == "")
    }

    @Test("WordCountFormatting formats compact, short, label, and kudos strings")
    func wordCountFormatting() {
        #expect(WordCountFormatting.compact(850) == "850")
        #expect(WordCountFormatting.compact(12_340) == "12.3k")
        #expect(WordCountFormatting.compact(1_250_000) == "1.25M")
        #expect(WordCountFormatting.label(850) == "850 words")
        #expect(WordCountFormatting.short(12_340) == "12k")
        #expect(WordCountFormatting.shortLabel(1_250_000) == "1.2M words")
        #expect(WordCountFormatting.kudosLabel(999) == "999 kudos")
        #expect(WordCountFormatting.kudosLabel(1_250) == "1.2k kudos")
    }

    @Test("ReadingGoalCalculator sums words, clamps negative intervals, and groups by month")
    func readingGoalCalculator() {
        #expect(ReadingGoalCalculator.totalWords(from: [1_000, nil, 2_500]) == 3_500)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let hours = ReadingGoalCalculator.totalActiveHours(from: [
            (start: t0, end: t0.addingTimeInterval(3_600)),
            (start: t0.addingTimeInterval(100), end: t0) // reversed interval clamped to 0
        ])
        #expect(abs(hours - 1.0) < 0.0001)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let jan = calendar.date(from: DateComponents(year: 2026, month: 1, day: 15)) ?? t0
        let mar = calendar.date(from: DateComponents(year: 2026, month: 3, day: 10)) ?? t0
        let prevYear = calendar.date(from: DateComponents(year: 2025, month: 1, day: 15)) ?? t0

        let breakdown = ReadingGoalCalculator.monthlyWordBreakdown(
            entries: [(jan, 4_000), (jan, 1_500), (mar, 2_000), (prevYear, 9_000)],
            year: 2026,
            calendar: calendar
        )
        #expect(breakdown == [1: 5_500, 3: 2_000])
    }

    @Test("VectorMath l2Normalize handles empty, zero, and unit-length outputs")
    func vectorMath() {
        #expect(VectorMath.l2Normalize([]).isEmpty)
        #expect(VectorMath.l2Normalize([0, 0, 0]) == [0, 0, 0])

        let normalized = VectorMath.l2Normalize([3, 4])
        #expect(normalized.count == 2)
        #expect(abs(normalized[0] - 0.6) < 0.0001)
        #expect(abs(normalized[1] - 0.8) < 0.0001)
    }

    @Test("HexColorParser parses 3-digit and 6-digit hex and rejects malformed inputs")
    func hexColorParser() {
        let short = HexColorParser.rgb(from: "#F0A")
        #expect(short != nil)
        if let short {
            #expect(abs(short.r - 1.0) < 0.001)
            #expect(abs(short.g - 0.0) < 0.001)
            #expect(abs(short.b - (170.0 / 255.0)) < 0.001)
        }
        #expect(HexColorParser.rgb(from: "00FF00")?.g == 1.0)
        #expect(HexColorParser.rgb(from: "#12345") == nil)
        #expect(HexColorParser.rgb(from: "GGGGGG") == nil)
    }

    @Test("TypoDistance computes OSA edits, transpositions, and prefix matches")
    func typoDistance() {
        #expect(TypoDistance.maxDistance(forQueryLength: 3) == 0)
        #expect(TypoDistance.maxDistance(forQueryLength: 5) == 1)
        #expect(TypoDistance.maxDistance(forQueryLength: 8) == 2)

        #expect(TypoDistance.distance("angst", "angst") == 0)
        #expect(TypoDistance.distance("angts", "angst", maxDistance: 2) == 1)
        #expect(TypoDistance.distance("abcdef", "zzzzzz", maxDistance: 2) == 3)
        #expect(TypoDistance.prefixDistance(query: "enemise", candidate: "enemies to lovers", maxDistance: 2) == 1)
        #expect(TypoDistance.prefixDistance(query: "ang", candidate: "angst", maxDistance: 2) == 0)
    }
}
