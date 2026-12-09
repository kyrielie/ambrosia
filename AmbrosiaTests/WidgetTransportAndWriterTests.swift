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
}
