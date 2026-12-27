import XCTest
@testable import Ambrosia

final class Pass7WidgetsAndNetworkingTests: XCTestCase {

    func testWidgetLoopbackRejectsCrossOriginBadHostWrongContentTypeAndOversizedBody() {
        // Valid request
        XCTAssertNil(WidgetLoopbackServer.validateActionRequest(
            origin: nil,
            host: "127.0.0.1:41927",
            contentType: "application/json; charset=utf-8",
            bodyCount: 128,
            listenPort: 41927
        ))

        // Browser Origin header rejected
        XCTAssertEqual(WidgetLoopbackServer.validateActionRequest(
            origin: "https://evil.example",
            host: "127.0.0.1:41927",
            contentType: "application/json",
            bodyCount: 64,
            listenPort: 41927
        )?.code, 403)

        // Non-loopback Host rejected
        XCTAssertEqual(WidgetLoopbackServer.validateActionRequest(
            origin: nil,
            host: "attacker.local:41927",
            contentType: "application/json",
            bodyCount: 64,
            listenPort: 41927
        )?.code, 403)

        // Non-JSON Content-Type rejected
        XCTAssertEqual(WidgetLoopbackServer.validateActionRequest(
            origin: nil,
            host: "localhost:41927",
            contentType: "text/plain",
            bodyCount: 64,
            listenPort: 41927
        )?.code, 415)

        // Oversized body rejected
        XCTAssertEqual(WidgetLoopbackServer.validateActionRequest(
            origin: nil,
            host: "127.0.0.1:41927",
            contentType: "application/json",
            bodyCount: WidgetLoopbackServer.maxActionBodyBytes + 1,
            listenPort: 41927
        )?.code, 413)
    }

    func testWidgetLoopbackGenerationGuardPreventsStaleClear() async {
        let server = WidgetLoopbackServer(port: 41927, snapshotDataProvider: { nil })
        let newerPayload = Data("{\"version\":2}".utf8)

        await server.updateCachedPayload(newerPayload, generation: 5)
        // Stale clear from generation 4 must be ignored
        await server.updateCachedPayload(nil, generation: 4)
        let afterStaleClear = await server.latestPayload()
        XCTAssertEqual(afterStaleClear, newerPayload)

        // Generation 5 or newer clear is applied
        await server.updateCachedPayload(nil, generation: 6)
        let afterFreshClear = await server.latestPayload()
        XCTAssertNil(afterFreshClear)
    }

    func testSharedStringUtilitiesNilIfEmptyAndFirstRegexCapture() {
        XCTAssertNil("   \n\t ".nilIfEmpty)
        XCTAssertEqual("  hello  ".nilIfEmpty, "hello")
        XCTAssertEqual(
            String.firstRegexCapture(in: "https://archiveofourown.org/works/123456", pattern: #"/works/([0-9]+)"#),
            "123456"
        )
        XCTAssertNil(String.firstRegexCapture(in: "no match", pattern: #"/works/([0-9]+)"#))
        XCTAssertNil(String.firstRegexCapture(in: "bad regex", pattern: "[unclosed"))
    }

    func testWidgetLoopbackRejectsMissingHostAndOversizedContentLength() {
        // Missing Host header must be rejected on both GET and POST paths
        XCTAssertEqual(
            WidgetLoopbackServer.validateLoopbackHeaders(origin: nil, host: nil, listenPort: 41927)?.code,
            403
        )
        XCTAssertEqual(
            WidgetLoopbackServer.validateActionRequest(
                origin: nil,
                host: nil,
                contentType: "application/json",
                bodyCount: 32,
                listenPort: 41927
            )?.code,
            403
        )
        // Cross-origin GET snapshot must be rejected
        XCTAssertEqual(
            WidgetLoopbackServer.validateLoopbackHeaders(
                origin: "https://attacker.example",
                host: "127.0.0.1:41927",
                listenPort: 41927
            )?.code,
            403
        )
        // Valid loopback GET snapshot passes
        XCTAssertNil(
            WidgetLoopbackServer.validateLoopbackHeaders(
                origin: nil,
                host: "127.0.0.1:41927",
                listenPort: 41927
            )
        )
        // Content-Length pre-check rejects payloads exceeding maxActionBodyBytes before body buffering
        XCTAssertEqual(
            WidgetLoopbackServer.validateActionContentLength("\(WidgetLoopbackServer.maxActionBodyBytes + 1)")?.code,
            413
        )
        XCTAssertNil(
            WidgetLoopbackServer.validateActionContentLength("\(WidgetLoopbackServer.maxActionBodyBytes)")
        )
    }

    func testLocalFeedServerDecodesPercentEncodedCollectionIDs() {
        let parsedJSON = LocalFeedServer.parseCollectionFeedPath("/feed/collection/My%20Reading%20List.json")
        XCTAssertEqual(parsedJSON?.collectionID, "My Reading List")
        XCTAssertEqual(parsedJSON?.format, .json)

        let parsedRSS = LocalFeedServer.parseCollectionFeedPath("/feed/collection/Sci%2FFi%20Favs.xml")
        XCTAssertEqual(parsedRSS?.collectionID, "Sci/Fi Favs")
        XCTAssertEqual(parsedRSS?.format, .rss)

        XCTAssertNil(LocalFeedServer.parseCollectionFeedPath("/feed/collection/.json"))
    }
}
