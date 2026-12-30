import AmbrosiaShared
import Foundation
import FlyingFox
import FlyingSocks
import os

/// Lightweight HTTP server bound strictly to `127.0.0.1:41927` so sandboxed
/// WidgetKit extensions can fetch `widget_snapshot.json` and trigger whitelisted
/// Like / Read Later toggles over loopback without App Group TCC prompts.
actor WidgetLoopbackServer {
    static let shared = WidgetLoopbackServer()
    static let port: UInt16 = 41927
    static let maxActionBodyBytes = 4096

    typealias ActionHandler = @Sendable (WidgetLoopbackActionRequest) async -> Data?

    private let logger = Logger(subsystem: "com.kyrielie.ambrosia", category: "widget-loopback")
    private let listenPort: UInt16
    private let snapshotDataProvider: @Sendable () -> Data?
    private var actionHandler: ActionHandler?
    private var cachedPayload: Data?
    private var payloadGeneration: UInt64 = 0
    private var httpServer: HTTPServer?
    private var serverTask: Task<Void, Never>?
    private var isListeningConfirmed = false
    private(set) var lastBindError: String?

    var isRunning: Bool {
        serverTask != nil && httpServer != nil
    }

    /// Validates loopback `Origin` and `Host` headers against cross-origin browser requests
    /// and DNS rebinding. Missing or non-loopback `Host` headers are rejected with 403.
    static func validateLoopbackHeaders(
        origin: String?,
        host: String?,
        listenPort: UInt16 = WidgetLoopbackServer.port
    ) -> HTTPStatusCode? {
        if let origin, !origin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .forbidden
        }
        guard let host else {
            return .forbidden
        }
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowedHosts: Set<String> = [
            "127.0.0.1:\(listenPort)",
            "localhost:\(listenPort)",
            "127.0.0.1",
            "localhost"
        ]
        if !allowedHosts.contains(normalizedHost) {
            return .forbidden
        }
        return nil
    }

    /// Rejects declared `Content-Length` headers exceeding `maxActionBodyBytes` before reading body data.
    static func validateActionContentLength(_ contentLengthHeader: String?) -> HTTPStatusCode? {
        guard let raw = contentLengthHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return HTTPStatusCode(411, phrase: "Length Required")
        }
        guard let declaredBytes = Int(raw), declaredBytes >= 0 else {
            return .badRequest
        }
        if declaredBytes > maxActionBodyBytes {
            return HTTPStatusCode(413, phrase: "Payload Too Large")
        }
        return nil
    }

    /// Validates `POST /widget-action` headers and payload size against cross-origin
    /// browser requests, missing/non-loopback `Host` headers, non-JSON content types, and oversized bodies.
    /// Returns `nil` when valid, or the HTTP error status code to return.
    static func validateActionRequest(
        origin: String?,
        host: String?,
        contentType: String?,
        bodyCount: Int,
        listenPort: UInt16 = WidgetLoopbackServer.port
    ) -> HTTPStatusCode? {
        if let rejected = validateLoopbackHeaders(origin: origin, host: host, listenPort: listenPort) {
            return rejected
        }
        let normalizedContentType = contentType?
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalizedContentType != "application/json" {
            return HTTPStatusCode(415, phrase: "Unsupported Media Type")
        }
        if bodyCount > maxActionBodyBytes {
            return HTTPStatusCode(413, phrase: "Payload Too Large")
        }
        return nil
    }

    init(
        port: UInt16 = WidgetLoopbackServer.port,
        snapshotDataProvider: (@Sendable () -> Data?)? = nil,
        actionHandler: ActionHandler? = nil
    ) {
        self.listenPort = port
        self.snapshotDataProvider = snapshotDataProvider ?? {
            guard let url = WidgetAppGroup.appSupportSnapshotURL else { return nil }
            return try? Data(contentsOf: url)
        }
        self.actionHandler = actionHandler
    }

    func setActionHandler(_ handler: ActionHandler?) {
        self.actionHandler = handler
    }

    func start() {
        guard serverTask == nil else { return }
        guard let address = try? sockaddr_in.inet(ip4: "127.0.0.1", port: listenPort) else {
            logger.error("WidgetLoopbackServer could not create IPv4 address for port \(self.listenPort, privacy: .public)")
            return
        }

        let server = HTTPServer(address: address)
        let port = listenPort
        httpServer = server

        serverTask = Task(priority: .utility) { [weak self] in
            await server.appendRoute("GET /widget-snapshot.json") { [weak self] request in
                if let rejectedStatus = Self.validateLoopbackHeaders(
                    origin: request.headers[HTTPHeader("Origin")],
                    host: request.headers[HTTPHeader("Host")],
                    listenPort: port
                ) {
                    return HTTPResponse(
                        statusCode: rejectedStatus,
                        headers: [HTTPHeader("Cache-Control"): "no-store"]
                    )
                }
                guard let json = await self?.currentPayload() else {
                    return HTTPResponse(
                        statusCode: .notFound,
                        headers: [HTTPHeader("Cache-Control"): "no-store"]
                    )
                }
                return HTTPResponse(
                    statusCode: .ok,
                    headers: [
                        .contentType: "application/json",
                        HTTPHeader("Cache-Control"): "no-store"
                    ],
                    body: json
                )
            }
            await server.appendRoute("POST /widget-action") { [weak self] request in
                guard let self else {
                    return HTTPResponse(
                        statusCode: .serviceUnavailable,
                        headers: [HTTPHeader("Cache-Control"): "no-store"]
                    )
                }
                if let rejectedStatus = Self.validateLoopbackHeaders(
                    origin: request.headers[HTTPHeader("Origin")],
                    host: request.headers[HTTPHeader("Host")],
                    listenPort: port
                ) ?? Self.validateActionContentLength(request.headers[HTTPHeader("Content-Length")]) {
                    return HTTPResponse(
                        statusCode: rejectedStatus,
                        headers: [HTTPHeader("Cache-Control"): "no-store"]
                    )
                }
                if let preBodyReject = Self.validateActionRequest(
                    origin: request.headers[HTTPHeader("Origin")],
                    host: request.headers[HTTPHeader("Host")],
                    contentType: request.headers[.contentType],
                    bodyCount: 0,
                    listenPort: port
                ) {
                    return HTTPResponse(
                        statusCode: preBodyReject,
                        headers: [HTTPHeader("Cache-Control"): "no-store"]
                    )
                }
                let body = (try? await request.bodyData) ?? Data()
                if let rejectedStatus = Self.validateActionRequest(
                    origin: request.headers[HTTPHeader("Origin")],
                    host: request.headers[HTTPHeader("Host")],
                    contentType: request.headers[.contentType],
                    bodyCount: body.count,
                    listenPort: port
                ) {
                    return HTTPResponse(
                        statusCode: rejectedStatus,
                        headers: [HTTPHeader("Cache-Control"): "no-store"]
                    )
                }
                guard let actionRequest = try? JSONDecoder().decode(WidgetLoopbackActionRequest.self, from: body) else {
                    return HTTPResponse(
                        statusCode: .badRequest,
                        headers: [HTTPHeader("Cache-Control"): "no-store"]
                    )
                }
                guard let updatedPayload = await self.handleAction(actionRequest) else {
                    return HTTPResponse(
                        statusCode: .serviceUnavailable,
                        headers: [HTTPHeader("Cache-Control"): "no-store"]
                    )
                }
                return HTTPResponse(
                    statusCode: .ok,
                    headers: [
                        .contentType: "application/json",
                        HTTPHeader("Cache-Control"): "no-store"
                    ],
                    body: updatedPayload
                )
            }
            do {
                self?.logger.info("WidgetLoopbackServer starting on 127.0.0.1:\(port, privacy: .public)")
                try await server.run()
            } catch is CancellationError {
                self?.logger.info("WidgetLoopbackServer stopped on 127.0.0.1:\(port, privacy: .public)")
            } catch {
                let errorDesc = String(describing: error)
                self?.logger.error("WidgetLoopbackServer failed on port \(port, privacy: .public): \(errorDesc, privacy: .public)")
                await self?.recordBindError(errorDesc)
            }
            await self?.clearServerIfCurrent(server)
        }
    }

    @discardableResult
    func waitUntilListening(timeout: TimeInterval = 3.0) async -> Bool {
        if isListeningConfirmed, httpServer != nil {
            return true
        }
        if httpServer == nil {
            start()
        }
        guard let server = httpServer else { return false }
        do {
            try await server.waitUntilListening(timeout: timeout)
            isListeningConfirmed = true
            lastBindError = nil
            logger.info("WidgetLoopbackServer listening on 127.0.0.1:\(self.listenPort, privacy: .public)")
            return true
        } catch {
            let errorDesc = String(describing: error)
            lastBindError = errorDesc
            logger.warning("WidgetLoopbackServer waitUntilListening timed out/failed: \(errorDesc, privacy: .public)")
            stop()
            return false
        }
    }

    func updateCachedPayload(_ data: Data?, generation: UInt64? = nil) {
        if let generation {
            guard generation >= payloadGeneration else { return }
            payloadGeneration = generation
        } else {
            payloadGeneration += 1
        }
        cachedPayload = data
    }

    private func recordBindError(_ description: String) {
        lastBindError = description
    }

    func latestPayload() -> Data? {
        currentPayload()
    }

    private func handleAction(_ request: WidgetLoopbackActionRequest) async -> Data? {
        guard let handler = actionHandler else { return nil }
        let generationBefore = payloadGeneration
        guard let updated = await handler(request) else { return nil }
        if payloadGeneration == generationBefore {
            payloadGeneration += 1
            cachedPayload = updated
        }
        return updated
    }

    private func currentPayload() -> Data? {
        cachedPayload ?? snapshotDataProvider()
    }

    func stop() {
        serverTask?.cancel()
        serverTask = nil
        httpServer = nil
        isListeningConfirmed = false
    }

    private func clearServerIfCurrent(_ server: HTTPServer) {
        if httpServer === server {
            httpServer = nil
            serverTask = nil
            isListeningConfirmed = false
        }
    }
}
