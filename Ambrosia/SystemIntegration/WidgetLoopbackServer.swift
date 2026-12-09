import Foundation
import FlyingFox
import FlyingSocks
import os

/// Lightweight read-only HTTP server bound strictly to `127.0.0.1:41927` so
/// sandboxed WidgetKit extensions can fetch `widget_snapshot.json` over loopback
/// without requiring Team-ID-matched App Group container access.
final class WidgetLoopbackServer: @unchecked Sendable {
    static let shared = WidgetLoopbackServer()
    static let port: UInt16 = 41927

    private let logger = Logger(subsystem: "com.kyrielie.ambrosia", category: "widget-loopback")
    private var serverTask: Task<Void, Never>?

    private init() {}

    func start() {
        guard serverTask == nil else { return }
        serverTask = Task.detached(priority: .utility) { [weak self] in
            guard let address = try? sockaddr_in.inet(ip4: "127.0.0.1", port: Self.port) else {
                self?.logger.error("WidgetLoopbackServer could not create IPv4 address")
                return
            }
            let server = HTTPServer(address: address)
            await server.appendRoute("GET /widget-snapshot.json") { _ in
                let candidates = [WidgetAppGroup.appSupportSnapshotURL, WidgetAppGroup.snapshotURL].compactMap { $0 }
                guard let json = candidates.lazy.compactMap({ try? Data(contentsOf: $0) }).first else {
                    return HTTPResponse(statusCode: .notFound)
                }
                return HTTPResponse(
                    statusCode: .ok,
                    headers: [.contentType: "application/json"],
                    body: json
                )
            }
            do {
                self?.logger.info("WidgetLoopbackServer listening on 127.0.0.1:\(Self.port, privacy: .public)")
                try await server.run()
            } catch {
                self?.logger.error("WidgetLoopbackServer failed: \(String(describing: error), privacy: .public)")
            }
        }
    }
}
