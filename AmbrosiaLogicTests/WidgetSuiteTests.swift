import AmbrosiaShared
import SwiftUI
import XCTest

final class WidgetSuiteTests: XCTestCase {
    // MARK: - 1. WidgetSnapshot Serialization & Backward Compatibility

    func testPlaceholderRoundTrip() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(WidgetSnapshot.placeholder)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WidgetSnapshot.self, from: data)
        XCTAssertEqual(decoded, WidgetSnapshot.placeholder)
    }

    func testMinimalV1JSONDefaults() throws {
        let json = Data("""
        {
          "schemaVersion": 1,
          "generatedAt": "2026-12-08T12:00:00Z",
          "libraryHash": "abc123",
          "libraryName": "TestLib",
          "theme": {
            "accentPrimaryHex": "#112233",
            "accentSecondaryHex": "#445566",
            "surfaceLightHex": "#FFFFFF",
            "surfaceDarkHex": "#1C1C1E",
            "readerBgLightHex": "#FFFFFF",
            "readerBgDarkHex": "#1C1C1E",
            "readerFgLightHex": "#000000",
            "readerFgDarkHex": "#FFFFFF",
            "readerFontFamily": "Georgia",
            "readerTextAlignment": "left",
            "highlightColors": {
              "yellow": "#FFFF00",
              "orange": "#FFA500",
              "pink": "#FFC0CB",
              "green": "#00FF00",
              "blue": "#0000FF",
              "purple": "#800080"
            },
            "romanticBarHex": "#EC4899",
            "platonicBarHex": "#3B82F6"
          },
          "today": {
            "activeMinutes": 10,
            "wordsRead": 1000,
            "currentStreakDays": 1,
            "goalCompleted": 0,
            "goalTarget": 12
          },
          "currentlyReading": [
            {
              "calibreID": 1,
              "libraryHash": "abc123",
              "title": "Sample",
              "author": "Author",
              "primaryFandom": "Original Work",
              "wordCount": 5000,
              "readPercent": 25
            }
          ],
          "insights": {
            "wordsPerHour": 12000,
            "heatmapDays": [],
            "topFandoms": [],
            "topRelationships": [],
            "monthlyWords": []
          },
          "sentences": [],
          "readLaterPool": [],
          "nextInSeries": []
        }
        """.utf8)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snap = try decoder.decode(WidgetSnapshot.self, from: json)

        XCTAssertEqual(snap.theme.defaultWidgetStyle, .modern)
        XCTAssertEqual(snap.theme.vibrantPaletteKey, "default")
        XCTAssertEqual(snap.theme.highlightColorsDark, snap.theme.highlightColors)
        XCTAssertTrue(snap.theme.badgeStyleIsTinted)
        XCTAssertEqual(snap.theme.badgePillStyleRaw, 2)
        XCTAssertEqual(snap.theme.rotationCadence, .daily)
        XCTAssertEqual(snap.theme.sentencePaperStyle, .matchReader)
        XCTAssertEqual(snap.theme.sentenceFontStyle, .matchReader)
        XCTAssertEqual(snap.theme.sentenceAlignment, .matchReader)
        XCTAssertEqual(snap.theme.sentenceTextSize, .standard)
        let item = try XCTUnwrap(snap.currentlyReading.first)
        XCTAssertEqual(item.calibreID, 1)
        XCTAssertEqual(item.primaryFandom, "Original Work")
        XCTAssertNil(item.lastOpenedDate)
        XCTAssertEqual(item.rating, "NR")
        XCTAssertEqual(item.category, "Gen")
        XCTAssertFalse(item.hasArchiveWarning)
        XCTAssertTrue(item.isComplete)
        XCTAssertEqual(item.tags, [])
    }

    // MARK: - 2. WidgetSelectionMath & ReadLaterLengthBucket

    func testIndexedPosition() {
        XCTAssertNil(WidgetSelectionMath.indexedPosition(count: 0, seed: 5, cursor: 2))
        XCTAssertEqual(WidgetSelectionMath.indexedPosition(count: 5, seed: 3, cursor: 4), 2)

        for seed in [-100, -1, 0, 7] {
            for cursor in [-50, -1, 0, 13] {
                let pos = WidgetSelectionMath.indexedPosition(count: 5, seed: seed, cursor: cursor)
                XCTAssertNotNil(pos)
                if let pos {
                    XCTAssertTrue((0..<5).contains(pos))
                }
            }
        }
    }

    func testDailySeed() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        let morning = try XCTUnwrap(cal.date(from: DateComponents(year: 2024, month: 6, day: 15, hour: 0, minute: 1)))
        let night = try XCTUnwrap(cal.date(from: DateComponents(year: 2024, month: 6, day: 15, hour: 23, minute: 59)))
        XCTAssertEqual(
            WidgetSelectionMath.dailySeed(for: morning, calendar: cal),
            WidgetSelectionMath.dailySeed(for: night, calendar: cal)
        )

        let dec31 = try XCTUnwrap(cal.date(from: DateComponents(year: 2024, month: 12, day: 31, hour: 12)))
        let jan1 = try XCTUnwrap(cal.date(from: DateComponents(year: 2025, month: 1, day: 1, hour: 12)))
        XCTAssertNotEqual(
            WidgetSelectionMath.dailySeed(for: dec31, calendar: cal),
            WidgetSelectionMath.dailySeed(for: jan1, calendar: cal)
        )
    }

    func testReadLaterLengthBucketBoundaries() {
        XCTAssertTrue(ReadLaterLengthBucket.any.matches(wordCount: 0))
        XCTAssertFalse(ReadLaterLengthBucket.quick.matches(wordCount: 0))
        XCTAssertTrue(ReadLaterLengthBucket.quick.matches(wordCount: 1))
        XCTAssertTrue(ReadLaterLengthBucket.quick.matches(wordCount: 9_999))
        XCTAssertFalse(ReadLaterLengthBucket.quick.matches(wordCount: 10_000))

        XCTAssertFalse(ReadLaterLengthBucket.evening.matches(wordCount: 9_999))
        XCTAssertTrue(ReadLaterLengthBucket.evening.matches(wordCount: 10_000))
        XCTAssertTrue(ReadLaterLengthBucket.evening.matches(wordCount: 40_000))
        XCTAssertFalse(ReadLaterLengthBucket.evening.matches(wordCount: 40_001))

        XCTAssertFalse(ReadLaterLengthBucket.longfic.matches(wordCount: 40_000))
        XCTAssertTrue(ReadLaterLengthBucket.longfic.matches(wordCount: 40_001))
    }

    // MARK: - 3. WidgetStylePalette Invariants

    func testPaletteRenderingModeAndContrastInvariants() {
        let theme = WidgetSnapshot.placeholder.theme
        for style in WidgetStyle.allCases {
            for colorScheme in [ColorScheme.light, .dark] {
                for mode in [WidgetRenderModeKind.fullColor, .accented, .vibrant] {
                    let palette = WidgetStylePalette.resolve(
                        style: style,
                        colorScheme: colorScheme,
                        renderMode: mode,
                        theme: theme
                    )
                    if mode != .fullColor {
                        XCTAssertFalse(palette.isOpaqueCanvas, "\(style) \(colorScheme) \(mode)")
                        XCTAssertFalse(palette.usesMaterialCanvas, "\(style) \(colorScheme) \(mode)")
                        XCTAssertTrue(palette.canvasGradientHexes.isEmpty, "\(style) \(colorScheme) \(mode)")
                        XCTAssertLessThan(palette.progressTrackOpacity, 1.0, "\(style) \(colorScheme) \(mode)")
                    }
                    if style == .glassy && colorScheme == .light {
                        XCTAssertNotEqual(palette.progressTrackHex.uppercased(), "#FFFFFF")
                    }
                }
            }
        }
    }

    func testVibrantGradientsAllKeysValidHex() {
        let keys = [
            "default", "rosePine", "sepia", "forest", "slate", "berry",
            "ocean", "sunset", "lavender", "moss", "coral", "midnight", "amber"
        ]
        for key in keys {
            for isDark in [false, true] {
                let colors = WidgetStylePalette.vibrantGradient(for: key, isDark: isDark)
                XCTAssertEqual(colors.count, 3, "key=\(key) isDark=\(isDark)")
                for hex in colors {
                    XCTAssertTrue(hex.hasPrefix("#") && hex.count == 7, "Invalid hex \(hex)")
                }
            }
        }
    }

    func testWidgetStyleOptionResolved() {
        XCTAssertEqual(WidgetStyleOption.appDefault.resolved(defaultStyle: .ao3), .ao3)
        XCTAssertEqual(WidgetStyleOption.glassy.resolved(defaultStyle: .ao3), .glassy)
    }

    // MARK: - 4. Deep-Link URLs

    func testDeepLinkURLFormatting() {
        let work = WidgetWorkItem(
            calibreID: 42,
            libraryHash: "h1",
            title: "T",
            author: "A",
            primaryFandom: "Fandom",
            wordCount: 100,
            readPercent: 10,
            lastOpenedDate: nil
        )
        XCTAssertEqual(work.deepLinkURL?.absoluteString, "ambrosia://book/h1/42")

        let annotatedSentence = WidgetSentenceItem(
            id: "s1",
            calibreID: 42,
            libraryHash: "h1",
            title: "T",
            author: "A",
            sentence: "Hello world",
            highlightStartUTF16: 0,
            highlightLengthUTF16: 5,
            colorKey: "yellow",
            annotationID: "ann-9",
            offsetUTF16: 10
        )
        XCTAssertEqual(annotatedSentence.deepLinkURL?.absoluteString, "ambrosia://book/h1/42?annotation=ann-9")

        let unannotatedSentence = WidgetSentenceItem(
            id: "s2",
            calibreID: 42,
            libraryHash: "h1",
            title: "T",
            author: "A",
            sentence: "Hello world",
            highlightStartUTF16: 0,
            highlightLengthUTF16: 5,
            colorKey: "yellow",
            annotationID: nil,
            offsetUTF16: 77
        )
        XCTAssertEqual(unannotatedSentence.deepLinkURL?.absoluteString, "ambrosia://book/h1/42?offset=77")
    }

    // MARK: - 5. WidgetSnapshotStore Private Cache Persistence

    func testPrivateCacheCreatesMissingParentDirectory() throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-widget-cache-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let nestedCacheURL = baseDir
            .appendingPathComponent("Library/Caches", isDirectory: true)
            .appendingPathComponent("widget_snapshot.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: nestedCacheURL.deletingLastPathComponent().path))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(WidgetSnapshot.placeholder)

        try WidgetSnapshotStore.writePrivateCache(data, to: nestedCacheURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedCacheURL.path))

        let loaded = WidgetSnapshotStore.load(privateCacheURL: nestedCacheURL, groupSnapshotURL: nil)
        XCTAssertEqual(loaded, WidgetSnapshot.placeholder)
    }

    // MARK: - 6. CSS Font Stack Resolution & Monochrome Ink

    func testCSSFontStackResolution() {
        XCTAssertEqual(
            WidgetStylePalette.resolveReaderFont(from: "\"Iowan Old Style\", Georgia, serif"),
            .custom("Iowan Old Style")
        )
        XCTAssertEqual(
            WidgetStylePalette.resolveReaderFont(from: "'Palatino', serif"),
            .custom("Palatino")
        )
        XCTAssertEqual(
            WidgetStylePalette.resolveReaderFont(from: "serif"),
            .system(.serif)
        )
        XCTAssertEqual(
            WidgetStylePalette.resolveReaderFont(from: "-apple-system, sans-serif"),
            .system(.default)
        )
        XCTAssertEqual(
            WidgetStylePalette.resolveReaderFont(from: "monospace"),
            .system(.monospaced)
        )
        XCTAssertEqual(
            WidgetStylePalette.resolveReaderFont(from: "   "),
            .system(.serif)
        )
    }

    func testMonochromeRenderModeUsesAdaptiveReaderInk() {
        let theme = WidgetSnapshot.placeholder.theme
        let fullColorPalette = WidgetStylePalette.resolve(
            style: .modern,
            colorScheme: .light,
            renderMode: .fullColor,
            theme: theme
        )
        XCTAssertFalse(fullColorPalette.usesAdaptiveReaderInk)

        for mode in [WidgetRenderModeKind.accented, .vibrant] {
            let palette = WidgetStylePalette.resolve(
                style: .modern,
                colorScheme: .light,
                renderMode: mode,
                theme: theme
            )
            XCTAssertTrue(palette.usesAdaptiveReaderInk, "Non-full-color mode \(mode) must use adaptive ink")
        }
    }

    // MARK: - 7. Multi-Library Merger & Freeform Tag Deep Links

    func testSnapshotMergerRoundRobinAndStatsSummation() throws {
        let workA1 = WidgetWorkItem(
            calibreID: 1,
            libraryHash: "libA",
            title: "A1",
            author: "Auth",
            primaryFandom: "F1",
            wordCount: 5000,
            readPercent: 10,
            lastOpenedDate: Date(timeIntervalSince1970: 100)
        )
        let workA2 = WidgetWorkItem(
            calibreID: 2,
            libraryHash: "libA",
            title: "A2",
            author: "Auth",
            primaryFandom: "F1",
            wordCount: 6000,
            readPercent: 20,
            lastOpenedDate: nil
        )
        let workB1 = WidgetWorkItem(
            calibreID: 1,
            libraryHash: "libB",
            title: "B1",
            author: "Auth",
            primaryFandom: "F2",
            wordCount: 7000,
            readPercent: 30,
            lastOpenedDate: Date(timeIntervalSince1970: 500)
        )

        let snapA = WidgetSnapshot(
            libraryHash: "libA",
            libraryName: "Library A",
            theme: .defaultTheme,
            today: WidgetTodayStats(activeMinutes: 15, wordsRead: 2000, currentStreakDays: 3, goalCompleted: 2, goalTarget: 10),
            currentlyReading: [workA1],
            insights: WidgetInsightsSnapshot(
                wordsPerHour: 10000,
                heatmapDays: [WidgetHeatmapDay(dateISO: "2026-12-09", words: 2000, level: 2)],
                topFandoms: [WidgetFandomStat(name: "F1", words: 2000, works: 1)],
                topRelationships: [],
                monthlyWords: [WidgetMonthlyStat(monthIndex: 12, label: "D", words: 2000)]
            ),
            sentences: [],
            readLaterPool: [workA1, workA2],
            freeformTags: [WidgetTagItem(tag: "Slow Burn", workCount: 5, libraryHash: "libA")]
        )

        let snapB = WidgetSnapshot(
            libraryHash: "libB",
            libraryName: "Library B",
            theme: .defaultTheme,
            today: WidgetTodayStats(activeMinutes: 25, wordsRead: 3000, currentStreakDays: 7, goalCompleted: 4, goalTarget: 20),
            currentlyReading: [workB1],
            insights: WidgetInsightsSnapshot(
                wordsPerHour: 14000,
                heatmapDays: [WidgetHeatmapDay(dateISO: "2026-12-09", words: 3000, level: 3)],
                topFandoms: [WidgetFandomStat(name: "F2", words: 3000, works: 1)],
                topRelationships: [],
                monthlyWords: [WidgetMonthlyStat(monthIndex: 12, label: "D", words: 3000)]
            ),
            sentences: [],
            readLaterPool: [workB1],
            freeformTags: [WidgetTagItem(tag: "Mutual Pining", workCount: 2, libraryHash: "libB")]
        )

        let merged = try XCTUnwrap(WidgetSnapshotMerger.merge(snapshots: [snapB, snapA], theme: .defaultTheme))
        XCTAssertEqual(merged.libraryHash, "all")
        XCTAssertEqual(merged.today.activeMinutes, 40)
        XCTAssertEqual(merged.today.wordsRead, 5000)
        XCTAssertEqual(merged.today.currentStreakDays, 7)
        XCTAssertEqual(merged.currentlyReading.first?.id, workB1.id, "Most recently opened book across libraries should be first")
        XCTAssertEqual(merged.readLaterPool.map(\.title), ["A1", "B1", "A2"], "Round-robin interleave should alternate libraries")
        XCTAssertEqual(merged.insights.heatmapDays.first?.words, 5000)
        XCTAssertEqual(merged.insights.monthlyWords.first?.words, 5000)
        XCTAssertEqual(merged.freeformTags.count, 2)
    }

    func testFreeformTagDeepLinkURL() {
        let item = WidgetTagItem(tag: "Mutual Pining", workCount: 14, libraryHash: "abc123")
        XCTAssertEqual(item.deepLinkURL?.absoluteString, "ambrosia://search?library=abc123&tag=Mutual%20Pining")
    }

    // MARK: - 8. Rotation Cadence & DST-Safe Timeline Schedule

    func testBucketedSeedAcrossCadences() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        let t01 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 1, minute: 30)))
        let t03 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 3, minute: 45)))
        let t04 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 4, minute: 0)))
        let t12 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12, minute: 0)))
        let nextDay = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 6, day: 16, hour: 1, minute: 30)))

        XCTAssertEqual(WidgetSelectionMath.bucketedSeed(for: t01, cadence: .manualOnly, calendar: cal), 0)
        XCTAssertEqual(WidgetSelectionMath.bucketedSeed(for: nextDay, cadence: .manualOnly, calendar: cal), 0)

        XCTAssertEqual(
            WidgetSelectionMath.bucketedSeed(for: t01, cadence: .daily, calendar: cal),
            WidgetSelectionMath.dailySeed(for: t01, calendar: cal)
        )
        XCTAssertEqual(
            WidgetSelectionMath.bucketedSeed(for: t01, cadence: .daily, calendar: cal),
            WidgetSelectionMath.bucketedSeed(for: t12, cadence: .daily, calendar: cal)
        )

        XCTAssertEqual(
            WidgetSelectionMath.bucketedSeed(for: t01, cadence: .every4Hours, calendar: cal),
            WidgetSelectionMath.bucketedSeed(for: t03, cadence: .every4Hours, calendar: cal)
        )
        XCTAssertNotEqual(
            WidgetSelectionMath.bucketedSeed(for: t03, cadence: .every4Hours, calendar: cal),
            WidgetSelectionMath.bucketedSeed(for: t04, cadence: .every4Hours, calendar: cal)
        )

        XCTAssertEqual(
            WidgetSelectionMath.bucketedSeed(for: t01, cadence: .every12Hours, calendar: cal),
            WidgetSelectionMath.bucketedSeed(for: t04, cadence: .every12Hours, calendar: cal)
        )
        XCTAssertNotEqual(
            WidgetSelectionMath.bucketedSeed(for: t04, cadence: .every12Hours, calendar: cal),
            WidgetSelectionMath.bucketedSeed(for: t12, cadence: .every12Hours, calendar: cal)
        )

        XCTAssertNotEqual(
            WidgetSelectionMath.bucketedSeed(for: t01, cadence: .hourly, calendar: cal),
            WidgetSelectionMath.bucketedSeed(for: t03, cadence: .hourly, calendar: cal)
        )
    }

    func testTimelineSchedulePrepopulatesSubDailyAndIsDSTSafe() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))

        // Spring-forward day in America/New_York (2026-03-08 has 23 hours).
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 0, minute: 30)))

        let daily = WidgetSelectionMath.timelineSchedule(from: now, cadence: .daily, calendar: cal)
        XCTAssertEqual(daily.entryDates, [now])
        XCTAssertEqual(cal.component(.day, from: daily.reloadAfter), 9)
        XCTAssertEqual(cal.component(.hour, from: daily.reloadAfter), 0)

        let manual = WidgetSelectionMath.timelineSchedule(from: now, cadence: .manualOnly, calendar: cal)
        XCTAssertEqual(manual.entryDates, [now])
        XCTAssertEqual(manual.reloadAfter, daily.reloadAfter)

        let every4 = WidgetSelectionMath.timelineSchedule(from: now, cadence: .every4Hours, calendar: cal)
        XCTAssertEqual(every4.entryDates.count, 7) // now + 6 boundaries
        XCTAssertGreaterThan(every4.reloadAfter, every4.entryDates.last ?? .distantPast)
        for idx in 1..<every4.entryDates.count {
            XCTAssertGreaterThan(every4.entryDates[idx], every4.entryDates[idx - 1])
        }

        let hourly = WidgetSelectionMath.timelineSchedule(from: now, cadence: .hourly, calendar: cal)
        XCTAssertEqual(hourly.entryDates.count, 25) // now + 24 boundaries
        XCTAssertGreaterThan(hourly.reloadAfter, hourly.entryDates.last ?? .distantPast)
        for idx in 1..<hourly.entryDates.count {
            XCTAssertGreaterThan(hourly.entryDates[idx], hourly.entryDates[idx - 1])
        }
    }

    func testTagAndRandomBookCursorKeysAreUnlinkedAcrossFamiliesAndSlots() {
        let tagSmall = WidgetAppGroup.tagCursorKey(family: "small", slot: 1)
        let tagMedium = WidgetAppGroup.tagCursorKey(family: "medium", slot: 1)
        let tagMediumSlot2 = WidgetAppGroup.tagCursorKey(family: "medium", slot: 2)
        XCTAssertNotEqual(tagSmall, tagMedium)
        XCTAssertNotEqual(tagMedium, tagMediumSlot2)
        XCTAssertEqual(tagSmall, "widget.tagCursor.small")
        XCTAssertEqual(tagMedium, "widget.tagCursor.medium")
        XCTAssertEqual(tagMediumSlot2, "widget.tagCursor.medium.slot2")

        let bookSmall = WidgetAppGroup.randomBookCursorKey(family: "small", slot: 1)
        let bookMedium = WidgetAppGroup.randomBookCursorKey(family: "medium", slot: 1)
        let bookLarge = WidgetAppGroup.randomBookCursorKey(family: "large", slot: 1)
        let bookLargeSlot2 = WidgetAppGroup.randomBookCursorKey(family: "large", slot: 2)
        XCTAssertEqual(Set([bookSmall, bookMedium, bookLarge, bookLargeSlot2]).count, 4)

        let baseSeed = 42
        let seedSmall = WidgetSelectionMath.saltedSeed(baseSeed: baseSeed, salt: tagSmall)
        let seedMedium = WidgetSelectionMath.saltedSeed(baseSeed: baseSeed, salt: tagMedium)
        XCTAssertNotEqual(seedSmall, seedMedium)
    }

    func testWidgetWorkItemDecodesLegacyJSONWithoutNewMetadataFields() throws {
        let legacyJSON = """
        {
          "calibreID": 7,
          "libraryHash": "abc123",
          "title": "Legacy Work",
          "author": "Author",
          "primaryFandom": "Fandom",
          "wordCount": 12000,
          "readPercent": 25
        }
        """
        let data = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(WidgetWorkItem.self, from: data)
        XCTAssertEqual(decoded.calibreID, 7)
        XCTAssertNil(decoded.summary)
        XCTAssertNil(decoded.chapterText)
        XCTAssertNil(decoded.updatedDateText)
        XCTAssertFalse(decoded.isLiked)
        XCTAssertFalse(decoded.isInReadLater)
    }

    func testDeterministicSampleIsStableWithinDayAndRotatesAcrossDays() {
        let ids = Array(1...500)
        let first = WidgetSelectionMath.deterministicSample(ids: ids, limit: 240, seed: 740_123)
        let second = WidgetSelectionMath.deterministicSample(ids: ids.reversed(), limit: 240, seed: 740_123)
        let nextDay = WidgetSelectionMath.deterministicSample(ids: ids, limit: 240, seed: 740_124)

        XCTAssertEqual(first.count, 240)
        XCTAssertEqual(first, second)
        XCTAssertNotEqual(first, nextDay)
    }

    func testSelectStableItemResistsUnrelatedPoolMutation() {
        let pool = (1...50).map { "item-\($0)" }
        let seed = WidgetSelectionMath.saltedSeed(baseSeed: 740_123, salt: "widget.randomBookCursor.medium.slot1")
        let picked = WidgetSelectionMath.selectStableItem(from: pool, seed: seed, cursor: 0, key: { $0 })
        XCTAssertNotNil(picked)

        let unrelated = pool.first { $0 != picked }
        let mutated = pool.filter { $0 != unrelated }
        XCTAssertEqual(mutated.count, pool.count - 1)
        let repicked = WidgetSelectionMath.selectStableItem(from: mutated, seed: seed, cursor: 0, key: { $0 })
        XCTAssertEqual(picked, repicked)

        let nextPicked = WidgetSelectionMath.selectStableItem(from: pool, seed: seed, cursor: 1, key: { $0 })
        XCTAssertNotEqual(picked, nextPicked)
    }
}
