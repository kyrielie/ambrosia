import Foundation
import Observation

/// Owns the optional LAN `LocalFeedServer` lifecycle and per-library
/// auto-restart preferences on behalf of `LibrarySession`.
@Observable
@MainActor
final class FeedServerLifecycleController {

    private(set) var feedServer: LocalFeedServer?

    private func feedServerEnabledKey(for path: String) -> String {
        "feedServer.enabled.\(libraryHash(for: URL(fileURLWithPath: path)))"
    }

    private func feedServerPortKey(for path: String) -> String {
        "feedServer.port.\(libraryHash(for: URL(fileURLWithPath: path)))"
    }

    private var feedServerDefaults: UserDefaults {
        if AppEnvironment.isRunningTests {
            return UserDefaults(suiteName: "com.kyrielie.ambrosia.tests.feedServer") ?? .standard
        }
        return .standard
    }

    private func persistFeedServerRunning(_ running: Bool, port: UInt16, activePath: String?) {
        guard let path = activePath else { return }
        let ud = feedServerDefaults
        ud.set(running, forKey: feedServerEnabledKey(for: path))
        if running { ud.set(Int(port), forKey: feedServerPortKey(for: path)) }
    }

    func start(
        library: CalibreLibrary?,
        metaDB: AmbrosiaMetaDB?,
        collectionStore: CollectionStore?,
        activePath: String?,
        port: UInt16 = 8765
    ) {
        guard let library, let metaDB, let collectionStore else { return }
        if feedServer == nil { feedServer = LocalFeedServer() }
        guard let server = feedServer else { return }
        let config = LocalFeedServer.Config(port: port)
        persistFeedServerRunning(true, port: port, activePath: activePath)
        Task {
            await server.start(
                library: library,
                metaDB: metaDB,
                collectionStore: collectionStore,
                config: config
            )
        }
    }

    @discardableResult
    func startAndWaitUntilListening(
        library: CalibreLibrary?,
        metaDB: AmbrosiaMetaDB?,
        collectionStore: CollectionStore?,
        activePath: String?,
        port: UInt16 = 8765,
        timeout: TimeInterval = 5
    ) async -> Bool {
        guard let library, let metaDB, let collectionStore else { return false }
        if feedServer == nil { feedServer = LocalFeedServer() }
        guard let server = feedServer else { return false }
        let config = LocalFeedServer.Config(port: port)
        let didStart = await server.startAndWaitUntilListening(
            library: library,
            metaDB: metaDB,
            collectionStore: collectionStore,
            config: config,
            timeout: timeout
        )
        if didStart { persistFeedServerRunning(true, port: port, activePath: activePath) }
        return didStart
    }

    func stop(activePath: String?) {
        let server = feedServer
        feedServer = nil
        persistFeedServerRunning(false, port: 8765, activePath: activePath)
        Task { await server?.stop() }
    }

    func detachForTeardown() -> LocalFeedServer? {
        let server = feedServer
        feedServer = nil
        return server
    }

    func autoRestartIfNeeded(
        path: String,
        library: CalibreLibrary?,
        metaDB: AmbrosiaMetaDB?,
        collectionStore: CollectionStore?
    ) {
        guard ReaderPreferences.shared.feedServerAutoRestart else { return }
        let ud = feedServerDefaults
        guard ud.object(forKey: feedServerEnabledKey(for: path)) != nil,
              ud.bool(forKey: feedServerEnabledKey(for: path)) else { return }
        let savedPort = ud.object(forKey: feedServerPortKey(for: path)).flatMap { _ in ud.integer(forKey: feedServerPortKey(for: path)) }
        let port = savedPort.flatMap { UInt16(exactly: $0) } ?? 8765
        start(library: library, metaDB: metaDB, collectionStore: collectionStore, activePath: path, port: port)
    }
}
