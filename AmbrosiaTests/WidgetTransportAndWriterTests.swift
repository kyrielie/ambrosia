import AmbrosiaShared
import AppKit
import Foundation
import XCTest
@testable import Ambrosia

final class WidgetTransportAndWriterTests: XCTestCase {
    func testLoopbackServerServesJSONWithNoStoreAndStopsCleanly() async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payload = try encoder.encode(WidgetSnapshot.placeholder)

        let port: UInt16 = 41929
        let server = WidgetLoopbackServer(port: port) { payload }
        let ready = await server.waitUntilListening(timeout: 3.0)
        XCTAssertTrue(ready, "Loopback server should bind IPv4 127.0.0.1:\(port)")

        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/widget-snapshot.json"))
        let (data, response) = try await URLSession.shared.data(from: url)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Cache-Control"), "no-store")

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WidgetSnapshot.self, from: data)
        XCTAssertEqual(decoded, WidgetSnapshot.placeholder)

        await server.stop()
        let runningAfterStop = await server.isRunning
        XCTAssertFalse(runningAfterStop)
    }

    func testLoopbackServerReturns404WhenSnapshotMissing() async throws {
        let port: UInt16 = 41930
        let server = WidgetLoopbackServer(port: port) { nil }
        let ready = await server.waitUntilListening(timeout: 3.0)
        XCTAssertTrue(ready)

        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/widget-snapshot.json"))
        let (_, response) = try await URLSession.shared.data(from: url)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 404)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Cache-Control"), "no-store")

        await server.stop()
    }

    @MainActor
    func testWriteSnapshotSkipsUnchangedUnlessForced() async {
        var reloadCount = 0
        let writer = WidgetSnapshotWriter(debounceNanoseconds: 50_000_000) { _ in
            reloadCount += 1
        }

        await writer.writeSnapshot(.placeholder, force: false)
        XCTAssertEqual(reloadCount, 1)

        await writer.writeSnapshot(.placeholder, force: false)
        XCTAssertEqual(reloadCount, 1, "Identical content hash should skip reload when force is false")

        await writer.writeSnapshot(.placeholder, force: true)
        XCTAssertEqual(reloadCount, 2, "Manual force refresh must trigger timeline reload even when hash matches")

        writer.clearSnapshot()
        XCTAssertEqual(reloadCount, 3, "Clearing snapshot on library close must trigger reload")

        await writer.writeSnapshot(.placeholder, force: false)
        XCTAssertEqual(reloadCount, 4, "After clearSnapshot resets lastContentHash, next write must reload")
    }

    @MainActor
    func testStyleOnlyRefreshReusesCachedSnapshotAndTargetsKinds() async {
        var recordedKinds: [[String]?] = []
        let writer = WidgetSnapshotWriter(
            debounceNanoseconds: 50_000_000,
            styleDebounceNanoseconds: 20_000_000
        ) { kinds in
            recordedKinds.append(kinds)
        }

        // Seed canonical snapshot in memory
        await writer.writeSnapshot(.placeholder, force: true)
        XCTAssertEqual(recordedKinds.count, 1)
        XCTAssertNil(recordedKinds[0])

        // Style-only refresh with targeted kind should work without a LibrarySession
        await writer.flushStyleOnly(affectedKinds: [WidgetKindID.plainSentence], force: true)
        XCTAssertEqual(recordedKinds.count, 2)
        XCTAssertEqual(recordedKinds[1], [WidgetKindID.plainSentence])

        // Non-forced identical style refresh should skip reload via hash check
        await writer.flushStyleOnly(affectedKinds: [WidgetKindID.plainSentence], force: false)
        XCTAssertEqual(recordedKinds.count, 2)

        // Coalesced scheduled style refresh should fire after short debounce
        writer.scheduleStyleRefresh(affectedKinds: [WidgetKindID.plainSentence])
        XCTAssertTrue(writer.hasPendingStyleWrite)
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertFalse(writer.hasPendingStyleWrite)
    }

    func testWidgetKindIDIncludesRandomBook() {
        XCTAssertEqual(WidgetKindID.randomBook, "com.kyrielie.ambrosia.widgets.random-book")
    }

    @MainActor
    func testBadgeRoleHexesAccentModeMatchesBadgeColorTable() {
        let hexes = WidgetSnapshotWriter.badgeRoleHexes(for: .accent, accent: .rosePine)
        let roles: [(String, AO3TagRole)] = [
            ("fandom", .fandom),
            ("relationship", .relationship),
            ("character", .character)
        ]
        for (key, role) in roles {
            let expectedColor = BadgeColorTable.colors(
                for: "", role: role, palette: .accent, accent: .rosePine
            ).nsForeground.usingColorSpace(.sRGB)
            XCTAssertNotNil(expectedColor)
            if let srgb = expectedColor {
                let expectedHex = String(
                    format: "#%02X%02X%02X",
                    Int((srgb.redComponent * 255.0).rounded()),
                    Int((srgb.greenComponent * 255.0).rounded()),
                    Int((srgb.blueComponent * 255.0).rounded())
                )
                XCTAssertEqual(hexes[key], expectedHex, "Mismatch for role \(key)")
            }
        }
        XCTAssertTrue(WidgetSnapshotWriter.badgeRoleHexes(for: .monochrome, accent: .rosePine).isEmpty)
        let semanticHexes = WidgetSnapshotWriter.badgeRoleHexes(for: .semantic, accent: .rosePine)
        XCTAssertFalse(semanticHexes.isEmpty, "Semantic palette must populate widget role hexes")
        XCTAssertNotNil(semanticHexes["fandom"])
        XCTAssertNotNil(semanticHexes["relationship"])
        XCTAssertNotNil(semanticHexes["character"])

        let warmSurface = OKLCHColorEngine.deriveSurface(hue: 45, tintStrength: 60, harmony: .matched, isDark: false)
        let coolSurface = OKLCHColorEngine.deriveSurface(hue: 220, tintStrength: 60, harmony: .matched, isDark: false)
        let warmAccentHexes = WidgetSnapshotWriter.badgeRoleHexes(
            for: .accent, accent: .default, surface: warmSurface, isDark: false, pillStyle: .tinted
        )
        let coolAccentHexes = WidgetSnapshotWriter.badgeRoleHexes(
            for: .accent, accent: .default, surface: coolSurface, isDark: false, pillStyle: .tinted
        )
        XCTAssertNotEqual(warmAccentHexes["fandom"], coolAccentHexes["fandom"])
    }

    @MainActor
    func testChangedWidgetKindsDiffsSectionsPrecisely() {
        let base = WidgetSnapshot.placeholder
        let sameReadingChanged = WidgetSnapshot(
            schemaVersion: base.schemaVersion,
            generatedAt: Date(),
            libraryHash: base.libraryHash,
            libraryName: base.libraryName,
            theme: base.theme,
            today: base.today,
            currentlyReading: [],
            insights: base.insights,
            sentences: base.sentences,
            readLaterPool: base.readLaterPool,
            nextInSeries: base.nextInSeries,
            freeformTags: base.freeformTags,
            anniversaryWorksByMonthDay: base.anniversaryWorksByMonthDay
        )
        XCTAssertEqual(
            WidgetSnapshotWriter.changedWidgetKinds(from: base, to: sameReadingChanged),
            [WidgetKindID.currentlyReading]
        )

        let tagsOnlyChanged = WidgetSnapshot(
            schemaVersion: base.schemaVersion,
            generatedAt: Date(),
            libraryHash: base.libraryHash,
            libraryName: base.libraryName,
            theme: base.theme,
            today: base.today,
            currentlyReading: base.currentlyReading,
            insights: base.insights,
            sentences: base.sentences,
            readLaterPool: base.readLaterPool,
            nextInSeries: base.nextInSeries,
            freeformTags: [WidgetTagItem(tag: "Slow Burn", workCount: 5, libraryHash: base.libraryHash)],
            anniversaryWorksByMonthDay: base.anniversaryWorksByMonthDay
        )
        XCTAssertEqual(
            WidgetSnapshotWriter.changedWidgetKinds(from: base, to: tagsOnlyChanged),
            [WidgetKindID.randomTag]
        )

        let poolOnlyChanged = WidgetSnapshot(
            schemaVersion: base.schemaVersion,
            generatedAt: Date(),
            libraryHash: base.libraryHash,
            libraryName: base.libraryName,
            theme: base.theme,
            today: base.today,
            currentlyReading: base.currentlyReading,
            insights: base.insights,
            sentences: base.sentences,
            readLaterPool: [],
            nextInSeries: base.nextInSeries,
            freeformTags: base.freeformTags,
            anniversaryWorksByMonthDay: base.anniversaryWorksByMonthDay
        )
        XCTAssertEqual(
            WidgetSnapshotWriter.changedWidgetKinds(from: base, to: poolOnlyChanged),
            [WidgetKindID.readLater, WidgetKindID.randomBook]
        )
    }

    func testLoopbackServerServesUpdatedInMemoryPayload() async throws {
        let initial = Data("{\"v\":1}".utf8)
        let updated = Data("{\"v\":2}".utf8)
        let port: UInt16 = 41931
        let server = WidgetLoopbackServer(port: port) { initial }
        let ready = await server.waitUntilListening(timeout: 3.0)
        XCTAssertTrue(ready)

        await server.updateCachedPayload(updated)
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/widget-snapshot.json"))
        let (data, response) = try await URLSession.shared.data(from: url)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(data, updated)
        await server.stop()
    }

    @MainActor
    func testScheduledWritePreservesReadLaterPoolWithoutSelfCancelling() async throws {
        let libraryRoot = try CalibreTestFixture.makeTempLibraryRoot()
        let session = LibrarySession()
        await session.open(url: libraryRoot)
        defer {
            try? FileManager.default.removeItem(at: libraryRoot)
        }

        let calibre = try XCTUnwrap(session.library)
        let excludedIDs = session.cachedBlockedIDs
            .union(session.cachedSkippedIDs)
            .union(session.cachedDuplicateLoserIDs)
            .union(session.cachedAnthologyIDs)
        let allIDs = await calibre.allBookIDs()
        let bookID = try XCTUnwrap(allIDs.first { !excludedIDs.contains($0) })

        let store = try XCTUnwrap(session.collectionStore)
        try await store.bulkAdd(calibreIDs: [bookID], to: SystemCollectionID.readLater)

        let savedFilter = WidgetPreferences.bookFilter
        let savedScope = WidgetPreferences.libraryScope
        let savedOnThisDay = WidgetPreferences.onThisDayOnly
        let savedCeiling = WidgetRatingCeilingPreference.current()
        defer {
            WidgetPreferences.bookFilter = savedFilter
            WidgetPreferences.libraryScope = savedScope
            WidgetPreferences.onThisDayOnly = savedOnThisDay
            WidgetRatingCeilingPreference.set(savedCeiling)
        }

        WidgetPreferences.bookFilter = WidgetPreferences.readLaterPreset()
        WidgetPreferences.onThisDayOnly = false
        WidgetRatingCeilingPreference.set(.explicit)
        if let hash = session.activeLibraryHash {
            WidgetPreferences.libraryScope = .specific(hash: hash)
        }

        let writer = WidgetSnapshotWriter(debounceNanoseconds: 25_000_000) { _ in }
        writer.scheduleWrite(session: session)

        let deadline = Date().addingTimeInterval(3.0)
        while (writer.hasPendingWrite || writer.lastWrittenSnapshot == nil) && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        let snapshot = try XCTUnwrap(writer.lastWrittenSnapshot)
        XCTAssertTrue(
            snapshot.readLaterPool.contains(where: { $0.calibreID == bookID }),
            "Debounced scheduleWrite must not self-cancel FilterEvaluator and wipe readLaterPool"
        )
        await session.closeAndDrain()
    }

    func testLoadWithLoopbackRefreshCachesOn200AndFallsBackOffline() async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payload = try encoder.encode(WidgetSnapshot.placeholder)

        let port: UInt16 = 41933
        let server = WidgetLoopbackServer(port: port) { payload }
        let ready = await server.waitUntilListening(timeout: 3.0)
        XCTAssertTrue(ready)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("widget-cache-test-\(UUID().uuidString)", isDirectory: true)
        let cacheURL = tempDir.appendingPathComponent("widget_snapshot.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let loopbackURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/widget-snapshot.json"))
        let online = await WidgetSnapshotStore.loadWithLoopbackRefresh(
            timeout: 2.0,
            loopbackURL: loopbackURL,
            cacheURL: cacheURL,
            groupSnapshotURL: nil
        )
        XCTAssertEqual(online?.libraryHash, WidgetSnapshot.placeholder.libraryHash)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheURL.path))

        await server.stop()

        let offline = await WidgetSnapshotStore.loadWithLoopbackRefresh(
            timeout: 0.5,
            loopbackURL: loopbackURL,
            cacheURL: cacheURL,
            groupSnapshotURL: nil
        )
        XCTAssertEqual(offline?.libraryHash, WidgetSnapshot.placeholder.libraryHash)
    }

    @MainActor
    func testApplyTagFilterReplacesExistingFilterAndClearsSearchText() {
        let toolbarState = LibraryToolbarState()
        toolbarState.searchText = "existing query"
        var oldExpr = FilterExpression()
        oldExpr.groups = [
            FilterGroup(
                rules: [FilterRule(field: .authorName, op: .equals, value: "Old Author")],
                conjunction: .and
            )
        ]
        toolbarState.filterExpression = oldExpr

        DeepLinkRouter.applyTagFilter("Slow Burn", to: toolbarState)

        XCTAssertEqual(toolbarState.searchText, "")
        XCTAssertNil(toolbarState.activeFilterResult)
        XCTAssertEqual(toolbarState.filterExpression.groups.count, 1)
        let rules = toolbarState.filterExpression.groups.flatMap(\.rules)
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules.first?.field, .tag)
        XCTAssertEqual(rules.first?.op, .equals)
        XCTAssertEqual(rules.first?.value, "Slow Burn")
    }

    @MainActor
    func testWriteSnapshotDiffsReloadedWidgetKindsUnlessForced() async {
        var recordedKinds: [[String]?] = []
        let writer = WidgetSnapshotWriter { kinds in
            recordedKinds.append(kinds)
        }

        let base = WidgetSnapshot.placeholder
        await writer.writeSnapshot(base, force: false)
        XCTAssertEqual(recordedKinds.count, 1)
        XCTAssertNil(recordedKinds[0])

        let readingOnly = WidgetSnapshot(
            schemaVersion: base.schemaVersion,
            generatedAt: Date(),
            libraryHash: base.libraryHash,
            libraryName: base.libraryName,
            theme: base.theme,
            today: base.today,
            currentlyReading: [],
            insights: base.insights,
            sentences: base.sentences,
            readLaterPool: base.readLaterPool,
            nextInSeries: base.nextInSeries,
            freeformTags: base.freeformTags,
            anniversaryWorksByMonthDay: base.anniversaryWorksByMonthDay
        )
        await writer.writeSnapshot(readingOnly, force: false)
        XCTAssertEqual(recordedKinds.count, 2)
        XCTAssertEqual(recordedKinds[1], [WidgetKindID.currentlyReading])

        let baseTheme = base.theme
        let ao3Theme = WidgetThemeSnapshot(
            surfaceLightHex: baseTheme.surfaceLightHex,
            surfaceDarkHex: baseTheme.surfaceDarkHex,
            accentPrimaryHex: baseTheme.accentPrimaryHex,
            accentSecondaryHex: baseTheme.accentSecondaryHex,
            romanticBarHex: baseTheme.romanticBarHex,
            platonicBarHex: baseTheme.platonicBarHex,
            readerBgLightHex: baseTheme.readerBgLightHex,
            readerBgDarkHex: baseTheme.readerBgDarkHex,
            readerFgLightHex: baseTheme.readerFgLightHex,
            readerFgDarkHex: baseTheme.readerFgDarkHex,
            readerFontFamily: baseTheme.readerFontFamily,
            readerTextAlignment: baseTheme.readerTextAlignment,
            highlightColors: baseTheme.highlightColors,
            highlightColorsDark: baseTheme.highlightColorsDark,
            defaultWidgetStyle: .ao3
        )
        let themeChanged = WidgetSnapshotMerger.withTheme(readingOnly, theme: ao3Theme)
        await writer.writeSnapshot(themeChanged, force: false)
        XCTAssertEqual(recordedKinds.count, 3)
        XCTAssertNil(recordedKinds[2])
    }

    func testLoopbackServerHandlesWidgetActionAndRejectsInvalidPayloads() async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let updatedPayload = try encoder.encode(WidgetSnapshot.placeholder)

        let port: UInt16 = 41931
        let server = WidgetLoopbackServer(
            port: port,
            snapshotDataProvider: { updatedPayload },
            actionHandler: { req in
                guard req.libraryHash == "lib1", req.calibreID == 42 else { return nil }
                return updatedPayload
            }
        )
        let ready = await server.waitUntilListening(timeout: 3.0)
        XCTAssertTrue(ready)

        let actionURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/widget-action"))
        let ok = await WidgetSnapshotStore.performWidgetAction(
            WidgetLoopbackActionRequest(action: .toggleLike, libraryHash: "lib1", calibreID: 42),
            timeout: 2.0,
            actionURL: actionURL,
            cacheURL: nil
        )
        XCTAssertTrue(ok)

        var badReq = URLRequest(url: actionURL)
        badReq.httpMethod = "POST"
        badReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        badReq.httpBody = Data("not-json".utf8)
        let (_, badResp) = try await URLSession.shared.data(for: badReq)
        let badHTTP = try XCTUnwrap(badResp as? HTTPURLResponse)
        XCTAssertEqual(badHTTP.statusCode, 400)

        let miss = await WidgetSnapshotStore.performWidgetAction(
            WidgetLoopbackActionRequest(action: .toggleReadLater, libraryHash: "other", calibreID: 99),
            timeout: 2.0,
            actionURL: actionURL,
            cacheURL: nil
        )
        XCTAssertFalse(miss)

        await server.stop()
    }

    func testSentenceFormattingDefaultsToWidgetStyle() {
        let suite = WidgetPreferences.userDefaults
        suite.removeObject(forKey: "widget.sentencePaperStyle")
        suite.removeObject(forKey: "widget.sentenceFontStyle")
        suite.removeObject(forKey: "widget.sentenceAlignment")

        XCTAssertEqual(WidgetPreferences.sentencePaperStyle, .widgetStyle)
        XCTAssertEqual(WidgetPreferences.sentenceFontStyle, .sansSerif)
        XCTAssertEqual(WidgetPreferences.sentenceAlignment, .leading)
    }

    func testWidgetLoopbackActionRequestEncodesAndDecodesDesiredState() throws {
        let explicit = WidgetLoopbackActionRequest(
            action: .toggleLike,
            libraryHash: "lib-1",
            calibreID: 77,
            desiredState: true
        )
        let data = try JSONEncoder().encode(explicit)
        let decoded = try JSONDecoder().decode(WidgetLoopbackActionRequest.self, from: data)
        XCTAssertEqual(decoded.desiredState, true)

        let legacyJSON = Data("{\"action\":\"toggleReadLater\",\"libraryHash\":\"lib-1\",\"calibreID\":77}".utf8)
        let legacyDecoded = try JSONDecoder().decode(WidgetLoopbackActionRequest.self, from: legacyJSON)
        XCTAssertNil(legacyDecoded.desiredState)
    }
}
