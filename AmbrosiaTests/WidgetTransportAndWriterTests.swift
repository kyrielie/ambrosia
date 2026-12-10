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
        XCTAssertTrue(WidgetSnapshotWriter.badgeRoleHexes(for: .semantic, accent: .rosePine).isEmpty)
    }
}
