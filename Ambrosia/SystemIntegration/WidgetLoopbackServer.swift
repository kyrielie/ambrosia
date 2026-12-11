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

    typealias ActionHandler = @Sendable (WidgetLoopbackActionRequest) async -> Data?

    private let logger = Logger(subsystem: "com.kyrielie.ambrosia", category: "widget-loopback")
    private let listenPort: UInt16
    private let snapshotDataProvider: @Sendable () -> Data?
    private var actionHandler: ActionHandler?
    private var cachedPayload: Data?
    private var httpServer: HTTPServer?
    private var serverTask: Task<Void, Never>?

    var isRunning: Bool {
        serverTask != nil && httpServer != nil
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
            await server.appendRoute("GET /widget-snapshot.json") { [weak self] _ in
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
                let body = (try? await request.bodyData) ?? Data()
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
                self?.logger.error("WidgetLoopbackServer failed on port \(port, privacy: .public): \(String(describing: error), privacy: .public)")
            }
            await self?.clearServerIfCurrent(server)
        }
    }

    @discardableResult
    func waitUntilListening(timeout: TimeInterval = 3.0) async -> Bool {
        if httpServer == nil {
            start()
        }
        guard let server = httpServer else { return false }
        do {
            try await server.waitUntilListening(timeout: timeout)
            logger.info("WidgetLoopbackServer listening on 127.0.0.1:\(self.listenPort, privacy: .public)")
            return true
        } catch {
            logger.warning("WidgetLoopbackServer waitUntilListening timed out/failed: \(String(describing: error), privacy: .public)")
            stop()
            return false
        }
    }

    func updateCachedPayload(_ data: Data?) {
        cachedPayload = data
    }

    func latestPayload() -> Data? {
        currentPayload()
    }

    private func handleAction(_ request: WidgetLoopbackActionRequest) async -> Data? {
        guard let handler = actionHandler else { return nil }
        guard let updated = await handler(request) else { return nil }
        cachedPayload = updated
        return updated
    }

    private func currentPayload() -> Data? {
        cachedPayload ?? snapshotDataProvider()
    }

    func stop() {
        serverTask?.cancel()
        serverTask = nil
        httpServer = nil
    }

    private func clearServerIfCurrent(_ server: HTTPServer) {
        if httpServer === server {
            httpServer = nil
            serverTask = nil
        }
    }
}
