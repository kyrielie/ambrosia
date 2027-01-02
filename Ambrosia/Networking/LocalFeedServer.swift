import CryptoKit
import Darwin
import FlyingFox
import Foundation
import os

// MARK: - Current-search snapshot persistence

struct CurrentSearchSnapshot: Codable {
    let calibreIDs: [Int]
    let publishedAt: String     // ISO 8601
    let label: String           // e.g. "tag: Horror"
}

extension CurrentSearchSnapshot {
    private static let defaultsKeyBase = "feedServer.currentSearchSnapshot"

    static func defaultsKey(libraryHash: String) -> String {
        "\(defaultsKeyBase).\(libraryHash)"
    }

    static var userDefaults: UserDefaults {
        AppEnvironment.isRunningTests
            ? (UserDefaults(suiteName: "com.ambrosia.test-feed-server") ?? .standard)
            : .standard
    }

    static func load(libraryHash: String) -> CurrentSearchSnapshot? {
        guard let data = userDefaults.data(forKey: defaultsKey(libraryHash: libraryHash)) else { return nil }
        return try? JSONDecoder().decode(CurrentSearchSnapshot.self, from: data)
    }

    func save(libraryHash: String) {
        let data = try? JSONEncoder().encode(self)
        CurrentSearchSnapshot.userDefaults.set(data, forKey: CurrentSearchSnapshot.defaultsKey(libraryHash: libraryHash))
    }

    static func publish(calibreIDs: [Int], label: String, libraryHash: String) {
        let snapshot = CurrentSearchSnapshot(
            calibreIDs: calibreIDs,
            publishedAt: Date.ISO8601FormatStyle().format(Date()),
            label: label.isEmpty ? "Current Search" : label
        )
        snapshot.save(libraryHash: libraryHash)
    }
}

// MARK: - Per-item HTML cache keys

struct HTMLCacheKey: Hashable {
    let calibreID: Int
    let epubMtime: Date
    let removeParagraphIndents: Bool
    let ao3Order: AO3WorkLayoutOrder
}

struct FeedReaderPrefsSnapshot: Sendable {
    let removeParagraphIndents: Bool
    let ao3Order: AO3WorkLayoutOrder
}

struct FeedVisibilityPreferencesSnapshot: Sendable {
    let showSkipped: Bool
    let hideNonAO3: Bool
    let hideAnthology: Bool
    let hideDuplicates: Bool
    let sessionBlocked: Set<Int>
}

// MARK: - EPUB-parse concurrency governor

actor EPUBParseGovernor {
    static let shared = EPUBParseGovernor(maxConcurrent: 8)

    private let maxConcurrent: Int
    private var inFlight = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    init(maxConcurrent: Int) {
        self.maxConcurrent = maxConcurrent
    }

    func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if inFlight < maxConcurrent {
            inFlight += 1
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                waiters.append((id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: waiterID) }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let entry = waiters.remove(at: idx)
            entry.continuation.resume(returning: false)
        }
    }

    func release() {
        while !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        inFlight = max(0, inFlight - 1)
    }

    /// Runs `work` under the governor's shared concurrency budget, returning `nil` if cancelled while waiting.
    func run<T>(_ work: () async -> T) async -> T? {
        guard await acquire() else { return nil }
        defer { release() }
        return await work()
    }
}

// MARK: - LocalFeedServer actor

actor LocalFeedServer {

    // MARK: Configuration

    struct Config {
        var port: UInt16 = 8765
    }

    enum FeedFormat: Equatable {
        case rss
        case json
    }

    enum FeedBuildResult<Body> {
        case notModified(etag: String)
        case body(etag: String, data: Body)
    }

    // MARK: Stored state

    private(set) var config: Config
    private var serverTask: Task<Void, Never>?
    private var httpServer: HTTPServer?
    private var bonjourService: NetService?
    var htmlCache: [HTMLCacheKey: String] = [:]
    var htmlCacheOrder: [HTMLCacheKey] = []
    var htmlCacheTotalBytes: Int = 0
    let htmlCacheMaxBytes = 128_000_000
    var htmlInFlight: [HTMLCacheKey: Task<String?, Never>] = [:]
    var cacheGeneration: Int = 0
    var explicitBlockedIDs: Set<Int> = []
    var visibilitySnapshotProvider: (@Sendable (CalibreLibrary) async -> FeedVisibilityPreferencesSnapshot)?

    func setVisibilitySnapshotProvider(
        _ provider: (@Sendable (CalibreLibrary) async -> FeedVisibilityPreferencesSnapshot)?
    ) {
        visibilitySnapshotProvider = provider
    }

    // MARK: - MainActor-readable mirrors

    private struct RuntimeMirrorState: Sendable {
        var isRunning: Bool = false
        var port: UInt16 = Config().port
    }

    private let runtimeMirror = OSAllocatedUnfairLock(initialState: RuntimeMirrorState())

    nonisolated var isRunning: Bool {
        runtimeMirror.withLock { $0.isRunning }
    }

    nonisolated var port: UInt16 {
        runtimeMirror.withLock { $0.port }
    }

    private func setRuntimeMirror(isRunning: Bool? = nil, port: UInt16? = nil) {
        runtimeMirror.withLock { state in
            if let isRunning { state.isRunning = isRunning }
            if let port { state.port = port }
        }
    }

    nonisolated var localNetworkURLSync: String? {
        let snapshot = runtimeMirror.withLock { $0 }
        guard snapshot.isRunning else { return nil }
        if let ip = Self.localLANIP() { return "http://\(ip):\(snapshot.port)" }
        return "http://localhost:\(snapshot.port)"
    }

    var library: CalibreLibrary?
    var metaDB: AmbrosiaMetaDB?
    var collectionStore: CollectionStore?

    static var preferencesDefaults: UserDefaults {
        AppEnvironment.isRunningTests
            ? (UserDefaults(suiteName: "com.ambrosia.test-reader-preferences") ?? .standard)
            : .standard
    }

    var libraryNamespace: String {
        library.map { libraryHash(for: $0.root) } ?? ""
    }

    // MARK: - Init

    init(config: Config = Config()) {
        self.config = config
    }

    /// Best-guess local network IPv4 address by scanning en0/en1 interfaces.
    private static func localLANIP() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(first) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let ifa = current.pointee
            guard let addrPtr = ifa.ifa_addr else {
                ptr = ifa.ifa_next
                continue
            }
            if addrPtr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: ifa.ifa_name)
                if name.hasPrefix("en") {
                    var addr = addrPtr.pointee
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(&addr, socklen_t(addrPtr.pointee.sa_len),
                                   &hostname, socklen_t(NI_MAXHOST),
                                   nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: hostname)
                        if !ip.isEmpty && ip != "127.0.0.1" {
                            return ip
                        }
                    }
                }
            }
            ptr = ifa.ifa_next
        }
        return nil
    }

    // MARK: - Lifecycle

    func start(library: CalibreLibrary,
               metaDB: AmbrosiaMetaDB,
               collectionStore: CollectionStore,
               config: Config = Config()) {
        self.library = library
        self.metaDB = metaDB
        self.collectionStore = collectionStore
        self.config = config
        setRuntimeMirror(isRunning: true, port: config.port)
        startBonjourOPDS(port: config.port)
        restartServerTask()
    }

    @discardableResult
    func startAndWaitUntilListening(library: CalibreLibrary,
                                    metaDB: AmbrosiaMetaDB,
                                    collectionStore: CollectionStore,
                                    config: Config = Config(),
                                    timeout: TimeInterval = 5) async -> Bool {
        start(library: library, metaDB: metaDB, collectionStore: collectionStore, config: config)
        guard let server = httpServer else { return isRunning }
        do {
            try await server.waitUntilListening(timeout: timeout)
            return true
        } catch {
            stop()
            return false
        }
    }

    func stop() {
        stopBonjourOPDS()
        serverTask?.cancel()
        serverTask = nil
        httpServer = nil
        setRuntimeMirror(isRunning: false)
        library = nil
        metaDB = nil
        collectionStore = nil
        explicitBlockedIDs = []
        invalidateAllCaches()
    }

    func updateLibrary(_ library: CalibreLibrary,
                       metaDB: AmbrosiaMetaDB,
                       collectionStore: CollectionStore) {
        self.library = library
        self.metaDB = metaDB
        self.collectionStore = collectionStore
        explicitBlockedIDs = []
        invalidateAllCaches()
    }

    func updateBlockedIDs(_ ids: Set<Int>) {
        explicitBlockedIDs = ids
    }

    func invalidateAllCaches() {
        cacheGeneration &+= 1
        for task in htmlInFlight.values {
            task.cancel()
        }
        htmlInFlight.removeAll()
        htmlCache.removeAll()
        htmlCacheOrder.removeAll()
        htmlCacheTotalBytes = 0
    }

    // MARK: - Route registration

    private func restartServerTask() {
        serverTask?.cancel()
        let capturedSelf = self
        let port = config.port
        let server = HTTPServer(address: .inet(port: port))
        httpServer = server
        serverTask = Task {
            do {
                await server.appendRoute("GET /", handler: { [capturedSelf] _ in
                    try await capturedSelf.handleIndex()
                })
                await server.appendRoute("GET /feeds.opml", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPML(request: request)
                })
                await server.appendRoute("GET /feed/collection/*", handler: { [capturedSelf] request in
                    try await capturedSelf.handleCollectionFeed(request: request)
                })
                await server.appendRoute("GET /feed/search.xml", handler: { [capturedSelf] request in
                    try await capturedSelf.handleSearchFeed(format: .rss, request: request)
                })
                await server.appendRoute("GET /feed/search.json", handler: { [capturedSelf] request in
                    try await capturedSelf.handleSearchFeed(format: .json, request: request)
                })
                await server.appendRoute("GET /feed/random-daily.xml", handler: { [capturedSelf] request in
                    try await capturedSelf.handleRandomDailyFeed(format: .rss, request: request)
                })
                await server.appendRoute("GET /feed/random-daily.json", handler: { [capturedSelf] request in
                    try await capturedSelf.handleRandomDailyFeed(format: .json, request: request)
                })
                await server.appendRoute("GET /book/*", handler: { [capturedSelf] request in
                    try await capturedSelf.handleBookHTML(request: request)
                })
                await server.appendRoute("GET /export/nectar-backup.zip", handler: { [capturedSelf] request in
                    try await capturedSelf.handleNectarBackupZip(request: request)
                })
                await server.appendRoute("GET /opds", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSRoot(request: request)
                })
                await server.appendRoute("GET /opds/search.xml", handler: { [capturedSelf] _ in
                    try await capturedSelf.handleOPDSSearchDescriptor()
                })
                await server.appendRoute("GET /opds/collections", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSCollections(request: request)
                })
                await server.appendRoute("GET /opds/fandoms", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSFandoms(request: request)
                })
                await server.appendRoute("GET /opds/series", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSSeriesList(request: request)
                })
                await server.appendRoute("GET /opds/all", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSAcquisition(kind: "all", request: request)
                })
                await server.appendRoute("GET /opds/recent", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSAcquisition(kind: "recent", request: request)
                })
                await server.appendRoute("GET /opds/completed", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSAcquisition(kind: "completed", request: request)
                })
                await server.appendRoute("GET /opds/in-progress", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSAcquisition(kind: "in-progress", request: request)
                })
                await server.appendRoute("GET /opds/saved-search", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSAcquisition(kind: "saved-search", request: request)
                })
                await server.appendRoute("GET /opds/fandom", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSAcquisition(kind: "fandom", request: request)
                })
                await server.appendRoute("GET /opds/series-items", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSAcquisition(kind: "series-items", request: request)
                })
                await server.appendRoute("GET /opds/search", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSAcquisition(kind: "search", request: request)
                })
                await server.appendRoute("GET /opds/collection/*", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSAcquisition(kind: "collection", request: request)
                })
                await server.appendRoute("GET /opds/book/*", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSBookEPUB(request: request)
                })
                await server.appendRoute("GET /opds/cover/*", handler: { [capturedSelf] request in
                    try await capturedSelf.handleOPDSCover(request: request)
                })
                try await server.run()
                if httpServer === server {
                    setRuntimeMirror(isRunning: false)
                    httpServer = nil
                }
            } catch {
                if httpServer === server {
                    setRuntimeMirror(isRunning: false)
                    httpServer = nil
                }
                if !Task.isCancelled {
                    #if DEBUG
                    AmbrosiaLog.debug("[LocalFeedServer] Server stopped with error: \(error)")
                    #endif
                }
            }
        }
    }

    // MARK: - Shared HTTP & cache helpers

    func ifNoneMatchHeader(_ request: HTTPRequest) -> String? {
        request.headers[HTTPHeader("If-None-Match")]
            ?? request.headers[HTTPHeader("if-none-match")]
    }

    nonisolated static func dailyIndex(seed: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((seed % count) + count) % count
    }

    /// Returns true if the `Accept-Encoding` header explicitly permits `gzip`
    /// with a non-zero quality factor (RFC 9110 §12.5.3).
    nonisolated static func acceptsGzip(_ acceptEncoding: String?) -> Bool {
        guard let header = acceptEncoding, !header.isEmpty else { return false }
        for part in header.split(separator: ",") {
            let pieces = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard let encoding = pieces.first, encoding == "gzip" || encoding == "x-gzip" else { continue }
            var qValue = 1.0
            for param in pieces.dropFirst() where param.hasPrefix("q=") {
                if let parsed = Double(param.dropFirst(2)) {
                    qValue = parsed
                }
            }
            if qValue > 0 { return true }
        }
        return false
    }

    func httpResponse<Body>(for result: FeedBuildResult<Body>,
                            request: HTTPRequest,
                            contentType: String,
                            encode: (Body) -> Data) async -> HTTPResponse {
        switch result {
        case .notModified(let etag):
            return HTTPResponse(
                statusCode: .notModified,
                headers: [HTTPHeader("ETag"): etag]
            )
        case .body(let etag, let payload):
            let raw = encode(payload)
            let acceptEncoding = request.headers[HTTPHeader("Accept-Encoding")]
                ?? request.headers[HTTPHeader("accept-encoding")]
            if Self.acceptsGzip(acceptEncoding),
               let compressed = await Task.detached(priority: .utility, operation: {
                   autoreleasepool { try? GzipEncoder.gzip(raw) }
               }).value {
                return HTTPResponse(
                    statusCode: .ok,
                    headers: [
                        .contentType: contentType,
                        HTTPHeader("ETag"): etag,
                        HTTPHeader("Content-Encoding"): "gzip",
                        HTTPHeader("Vary"): "Accept-Encoding"
                    ],
                    body: compressed
                )
            }
            return HTTPResponse(
                statusCode: .ok,
                headers: [
                    .contentType: contentType,
                    HTTPHeader("ETag"): etag,
                    HTTPHeader("Vary"): "Accept-Encoding"
                ],
                body: raw
            )
        }
    }

    func trimCaches(level: CacheRegistry.MemoryPressureLevel) {
        switch level {
        case .warning:
            let targetBytes = htmlCacheMaxBytes / 4
            while htmlCacheTotalBytes > targetBytes, !htmlCacheOrder.isEmpty {
                let evictKey = htmlCacheOrder.removeFirst()
                if let evicted = htmlCache.removeValue(forKey: evictKey) {
                    htmlCacheTotalBytes = max(0, htmlCacheTotalBytes - evicted.utf8.count)
                }
            }
        case .backgroundIdle, .critical:
            htmlCache.removeAll()
            htmlCacheOrder.removeAll()
            htmlCacheTotalBytes = 0
        }
    }

    func collectionList() async -> [(id: String, name: String)] {
        let rows = (try? await collectionStore?.collections()) ?? []
        return rows.map { ($0.id, $0.name) }
    }

    private func startBonjourOPDS(port: UInt16) {
        stopBonjourOPDS()
        guard !AppEnvironment.isRunningTests else { return }
        let service = NetService(domain: "local.", type: "_opds._tcp.", name: "Ambrosia Library", port: Int32(port))
        let txt = NetService.data(fromTXTRecord: ["path": Data("/opds".utf8)])
        service.setTXTRecord(txt)
        service.publish()
        bonjourService = service
    }

    private func stopBonjourOPDS() {
        bonjourService?.stop()
        bonjourService = nil
    }
}
