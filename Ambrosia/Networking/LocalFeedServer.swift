import CryptoKit
import Darwin
import FlyingFox
import Foundation
import os

// MARK: - §9 / §4: LocalFeedServer
//
// Lightweight RSS 2.0 + `content:encoded` feed server backed by FlyingFox.
// Serves three routes:
//   GET /                             — HTML index listing all available feeds
//   GET /feed/collection/<id>.xml     — one item per book in the named collection
//   GET /feed/search.xml              — the last-published current-search snapshot
//
// Lifecycle:
//   • Started from the Preferences toggle (off by default).
//   • Torn down and recreated on library switch (same pattern as AmbrosiaMetaDB).
//   • The server runs inside a Task owned by this actor; cancelling that task
//     stops FlyingFox immediately.
//
// Security posture:
//   • Binds to all network interfaces (.inet) so other devices on the LAN can connect.
//   • No auth — this is a local-only feed for a single user's library.
//   • Off by default; user must enable in Preferences.
//
// Thread safety:
//   • This is a Swift actor — all mutable state is actor-isolated.
//   • FlyingFox handlers fire on their own Tasks; they call back into this actor
//     via async methods.

// MARK: - Current-search snapshot persistence (§4 point 8)
//
// A tiny UserDefaults key, namespaced per-library: "feedServer.currentSearchSnapshot.<hash>"
// Stored as JSON: { "ids": [Int], "timestamp": ISO8601 String, "label": String }
// Explicitly a snapshot — not re-queried on every poll.
//
// Namespaced by libraryHash so switching libraries doesn't surface a stale
// snapshot published from a different library's search.

struct CurrentSearchSnapshot: Codable {
    let calibreIDs: [Int]
    let publishedAt: String     // ISO 8601
    let label: String           // e.g. "tag: Horror" — displayed in the feed title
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

// MARK: - Per-item HTML cache (§4 point 6)
//
// Keyed by (calibreID, epub file mtime). Invalidated only when the EPUB file changes,
// not on every poll. In-memory — no new SQLite table.

private struct HTMLCacheKey: Hashable {
    let calibreID: Int
    let epubMtime: Date
    // Included so flipping "Remove paragraph indents" or AO3 work layout order
    // busts previously-cached merged HTML instead of serving stale HTML until
    // epubMtime changes or the entry is evicted.
    let removeParagraphIndents: Bool
    let ao3Order: AO3WorkLayoutOrder
}

private struct FeedReaderPrefsSnapshot: Sendable {
    let removeParagraphIndents: Bool
    let ao3Order: AO3WorkLayoutOrder
}

// MARK: - EPUB-parse concurrency governor (§9 Nectar interop fix)
//
// Both the .json and .sqlite feed routes build their per-page rows by calling
// cachedMergedHTML, which does a full EPUB parse on a cache miss. Each route
// used to bound concurrency only *within* its own page (a TaskGroup per
// request), which meant several requests in flight at once (observed in
// practice: a client opening one connection per collection) multiplied their
// concurrent parse load instead of sharing a budget — e.g. 150-book sqlite
// pages × 5 simultaneous collection walks was enough concurrent EPUB parsing
// to blow through available CPU/disk bandwidth, slowing every in-flight
// request rather than just the busiest one. cachedMergedHTML wraps its
// actual parse in EPUBParseGovernor.shared.run(_:) so this is one process-
// wide cap shared by every caller (single-book JSON items, grouped/series
// JSON items, and .sqlite transfer rows alike), not something each call
// site has to opt into separately.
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

    // MARK: Stored state

    private(set) var config: Config
    private var serverTask: Task<Void, Never>?
    private var httpServer: HTTPServer?
    private var htmlCache: [HTMLCacheKey: String] = [:]
    private var htmlCacheOrder: [HTMLCacheKey] = []       // oldest first, for eviction
    private var htmlCacheTotalBytes: Int = 0
    private let htmlCacheMaxBytes = 128_000_000            // 128 MB budget
    private var htmlInFlight: [HTMLCacheKey: Task<String?, Never>] = [:]
    private var cacheGeneration: Int = 0
    private var explicitBlockedIDs: Set<Int> = []

    // MARK: - MainActor-readable mirrors
    //
    // `isRunning`, `port`, and `localNetworkURLSync` are read synchronously from
    // @MainActor UI code while written from actor-isolated lifecycle methods.
    // Guarded with OSAllocatedUnfairLock for Swift 6 data-race safety.

    private struct RuntimeMirrorState: Sendable {
        var isRunning: Bool = false
        var port: UInt16 = Config().port
    }

    private let runtimeMirror = OSAllocatedUnfairLock(initialState: RuntimeMirrorState())

    /// Synchronous read for @MainActor UI.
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

    /// Synchronous URL for the started-server alert. Returns nil when not running.
    nonisolated var localNetworkURLSync: String? {
        let snapshot = runtimeMirror.withLock { $0 }
        guard snapshot.isRunning else { return nil }
        if let ip = Self.localLANIP() { return "http://\(ip):\(snapshot.port)" }
        return "http://localhost:\(snapshot.port)"
    }

    // Injected at start — replaced on library switch.
    private var library: CalibreLibrary?
    private var metaDB: AmbrosiaMetaDB?
    private var collectionStore: CollectionStore?

    /// Per-library namespace for UserDefaults-backed prefs (excluded
    /// collections, daily-story toggle, search snapshot).
    /// Empty when no library is set (server shouldn't be running then anyway).
    /// Matches `ReaderPreferences`'s backing store so feed exclusions, daily-story
    /// toggles, and `groupBySeries` stay isolated from host defaults during tests
    /// without hopping onto `@MainActor`.
    static var preferencesDefaults: UserDefaults {
        AppEnvironment.isRunningTests
            ? (UserDefaults(suiteName: "com.ambrosia.test-reader-preferences") ?? .standard)
            : .standard
    }

    private var libraryNamespace: String {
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
                // en0 = Wi-Fi, en1 = Ethernet on most Macs; skip loopback (lo0).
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

    /// Start the server. Safe to call while already running (no-op if port unchanged).
    func start(library: CalibreLibrary,
               metaDB: AmbrosiaMetaDB,
               collectionStore: CollectionStore,
               config: Config = Config()) {
        self.library = library
        self.metaDB  = metaDB
        self.collectionStore = collectionStore
        self.config  = config
        setRuntimeMirror(isRunning: true, port: config.port)
        restartServerTask()
    }

    /// Start the server and suspend until the socket is actually bound and
    /// listening (or `timeout` elapses). Replaces the previous pattern of a
    /// fixed `asyncAfter` delay before reading `isRunning`/`localNetworkURLSync`,
    /// which could read stale state under port contention or slow network-stack
    /// init (design-philosophy audit, Finding 4). Returns `true` once actually
    /// listening, `false` if the timeout elapsed first.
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

    /// Stop the server and release library references.
    func stop() {
        serverTask?.cancel()
        serverTask = nil
        httpServer = nil
        setRuntimeMirror(isRunning: false)
        library = nil
        metaDB  = nil
        collectionStore = nil
        explicitBlockedIDs = []
        invalidateAllCaches()
    }

    /// Replace library references on a library switch without restarting the task.
    func updateLibrary(_ library: CalibreLibrary,
                       metaDB: AmbrosiaMetaDB,
                       collectionStore: CollectionStore) {
        self.library = library
        self.metaDB  = metaDB
        self.collectionStore = collectionStore
        explicitBlockedIDs = []
        invalidateAllCaches()
    }

    func updateBlockedIDs(_ ids: Set<Int>) {
        explicitBlockedIDs = ids
    }

    private func invalidateAllCaches() {
        cacheGeneration &+= 1
        for task in htmlInFlight.values {
            task.cancel()
        }
        htmlInFlight.removeAll()
        feedUnitsCache.removeAll()
        sqliteWalkCache.removeAll()
        feedWalkAccumulators.removeAll()
        htmlCache.removeAll()
        htmlCacheOrder.removeAll()
        htmlCacheTotalBytes = 0
    }

    // MARK: - Private: server task

    private func restartServerTask() {
        serverTask?.cancel()
        let capturedSelf = self
        let port = config.port
        let server = HTTPServer(address: .inet(port: port))
        httpServer = server
        serverTask = Task {
            do {
                // Starting the server always makes it reachable on the local
                // network — that's the whole point of "Start". A loopback-only
                // mode was tried and removed: it let Start silently not do
                // that, which contradicted the feature's own contract.

                // All routes are unauthenticated. Anything on the local
                // network that knows (or guesses) a feed URL can fetch it —
                // see Invariant 24 in the architecture doc.
                await server.appendRoute("GET /", handler: { [capturedSelf] _ in
                    try await capturedSelf.handleIndex()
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
                // Phase 2: SQLite transfer routes (Wire Contract). Additive
                // only, alongside the .xml/.json siblings above — those are
                // untouched.
                //
                // /feed/collection/<id>.sqlite is dispatched from inside
                // handleCollectionFeed (the existing "GET /feed/collection/*"
                // route above), not a second wildcard route registered here:
                // FlyingFox's route-matching precedence between two
                // overlapping wildcard patterns ("*" vs "*.sqlite") isn't
                // confirmed anywhere in the dump, so adding a second wildcard
                // risks silently never firing (or shadowing the existing one)
                // depending on match order — extending the one proven route's
                // own suffix-dispatch is the safe option here.
                //
                // /feed/search.sqlite and /feed/random-daily.sqlite have no
                // such ambiguity — the existing .xml/.json routes for these
                // are exact literal paths, not wildcards, so a third exact
                // path alongside them is unambiguous.
                await server.appendRoute("GET /feed/search.sqlite", handler: { [capturedSelf] request in
                    try await capturedSelf.handleSearchSQLiteFeed(request: request)
                })
                await server.appendRoute("GET /feed/random-daily.sqlite", handler: { [capturedSelf] request in
                    try await capturedSelf.handleRandomDailySQLiteFeed(request: request)
                })
                await server.appendRoute("GET /feeds.opml", handler: { [capturedSelf] _ in
                    try await capturedSelf.handleOPML()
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
                    print("[LocalFeedServer] Server stopped with error: \(error)")
                    #endif
                }
            }
        }
    }

    // MARK: - Route handlers

    /// Serialization format for a feed route. `.rss` keeps the existing hand-rolled
    /// XML string builder; `.json` uses the Codable-based JSON Feed 1.1 builder.
    /// Both consume the same book/AO3-metadata fetch — see `fetchFeedBooks(calibreIDs:)`.
    private enum FeedFormat {
        case rss
        case json
        case sqlite
    }

    private func handleIndex() async throws -> HTTPResponse {
        let ud = Self.preferencesDefaults
        let excludedRaw = ud.string(forKey: "rp.feedServerExcludedCollectionIDs.\(libraryNamespace)") ?? ""
        let excluded = excludedRaw.isEmpty ? Set<String>() : Set(excludedRaw.split(separator: ",").map(String.init))
        let dailyEnabledKey = "rp.feedServerEnableDailyStory.\(libraryNamespace)"
        let dailyEnabled = ud.object(forKey: dailyEnabledKey).flatMap { _ in ud.bool(forKey: dailyEnabledKey) as Bool? } ?? false

        let collections = ((try? await collectionStore?.collections()) ?? [])
            .filter { !excluded.contains($0.id) }
        var links = collections.map { col in
            let encodedID = htmlEscape(col.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? col.id)
            return "<li><a href=\"/feed/collection/\(encodedID).xml\">\(htmlEscape(col.name))</a> " +
                "(<a href=\"/feed/collection/\(encodedID).json\">JSON</a>)</li>"
        }.joined(separator: "\n")

        if dailyEnabled {
            links += "\n<li><a href=\"/feed/random-daily.xml\">Daily Story</a> " +
                "(<a href=\"/feed/random-daily.json\">JSON</a>)</li>"
        }

        if let snapshot = CurrentSearchSnapshot.load(libraryHash: libraryNamespace) {
            links += "\n<li><a href=\"/feed/search.xml\">Current Search: \(htmlEscape(snapshot.label))</a> " +
                "(<a href=\"/feed/search.json\">JSON</a>)</li>"
        }

        let html = """
        <!DOCTYPE html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Ambrosia Feeds</title></head>
        <body>
        <h1>Ambrosia Library Feeds</h1>
        <ul>
        \(links)
        </ul>
        <p><a href="/feeds.opml">Export all feeds as OPML</a></p>
        </body>
        </html>
        """
        return HTTPResponse(statusCode: .ok,
                            headers: [.contentType: "text/html; charset=utf-8"],
                            body: Data(html.utf8))
    }

    private func handleCollectionFeed(request: HTTPRequest) async throws -> HTTPResponse {
        // Extract collection ID and format from path: /feed/collection/<id>.xml|.json
        let path = request.path               // e.g. "/feed/collection/abc123.xml"
        guard path.hasPrefix("/feed/collection/") else {
            return HTTPResponse(statusCode: .notFound)
        }
        let suffix = String(path.dropFirst("/feed/collection/".count))
        let format: FeedFormat
        if suffix.hasSuffix(".sqlite") {
            format = .sqlite
        } else if suffix.hasSuffix(".json") {
            format = .json
        } else {
            format = .rss
        }
        let collectionID: String
        if suffix.hasSuffix(".sqlite") {
            collectionID = String(suffix.dropLast(7))
        } else if suffix.hasSuffix(".json") {
            collectionID = String(suffix.dropLast(5))
        } else if suffix.hasSuffix(".xml") {
            collectionID = String(suffix.dropLast(4))
        } else {
            collectionID = suffix
        }

        guard !collectionID.isEmpty else {
            return HTTPResponse(statusCode: .notFound)
        }

        let collections = (try? await collectionStore?.collections()) ?? []
        guard let collection = collections.first(where: { $0.id == collectionID }) else {
            return HTTPResponse(statusCode: .notFound)
        }

        // Return 404 if this collection has been excluded in Preferences.
        let excludedRaw = Self.preferencesDefaults.string(forKey: "rp.feedServerExcludedCollectionIDs.\(libraryNamespace)") ?? ""
        let excluded = excludedRaw.isEmpty ? Set<String>() : Set(excludedRaw.split(separator: ",").map(String.init))
        guard !excluded.contains(collectionID) else {
            return HTTPResponse(statusCode: .notFound)
        }
        let memberIDs = (try? await collectionStore?.members(of: collectionID)) ?? []

        switch format {
        case .rss:
            let result = try await buildRSSFeed(
                title: "\(collection.name)",
                feedDescription: "Books in the \(collection.name) collection",
                calibreIDs: memberIDs,
                ifNoneMatch: ifNoneMatchHeader(request)
            )
            return await httpResponse(for: result, request: request, contentType: "application/rss+xml; charset=utf-8") { Data($0.utf8) }
        case .json:
            let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
            let page = request.query["page"].flatMap { Int($0) } ?? 1
            // per_page is still parsed for backward source-compatibility but no
            // longer controls page size — see jsonFeedMaxBooksPerPage in
            // buildJSONFeed for why (a client-supplied item count no longer
            // bounds per-request EPUB-parse work once grouping can multiply the
            // cost of a single item).
            let encodedID = collectionID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? collectionID
            let perPage: Int? = request.query["per_page"].flatMap { Int($0) }
            let result = try await buildJSONFeed(
                title: "\(collection.name)",
                feedDescription: "Books in the \(collection.name) collection",
                calibreIDs: memberIDs,
                feedURL: "\(baseURL)/feed/collection/\(encodedID).json",
                page: page,
                perPage: perPage,
                ifNoneMatch: ifNoneMatchHeader(request)
            )
            return await httpResponse(for: result, request: request, contentType: "application/feed+json; charset=utf-8") { $0 }
        case .sqlite:
            let encodedID = collectionID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? collectionID
            let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
            let page = request.query["page"].flatMap { Int($0) } ?? 1
            let wireVersion = request.query["wire_version"].flatMap { Int32($0) }
            return try await buildSQLiteTransferResponse(
                calibreIDs: memberIDs,
                feedURL: "\(baseURL)/feed/collection/\(encodedID).sqlite",
                page: page,
                wireVersion: wireVersion
            )
        }
    }

    private func handleSearchFeed(format: FeedFormat, request: HTTPRequest) async throws -> HTTPResponse {
        guard let snapshot = CurrentSearchSnapshot.load(libraryHash: libraryNamespace) else {
            switch format {
            case .rss:
                let empty = RSSFeedBuilder.buildEmptyFeed(title: "Current Search",
                                           message: "No search has been published yet.")
                return HTTPResponse(statusCode: .ok,
                                    headers: [.contentType: "application/rss+xml; charset=utf-8"],
                                    body: Data(empty.utf8))
            case .json:
                let empty = JSONFeedBuilder.buildEmptyJSONFeed(title: "Current Search",
                                               feedDescription: "No search has been published yet.",
                                               feedURL: "\(localNetworkURLSync ?? "http://localhost:\(port)")/feed/search.json")
                return HTTPResponse(statusCode: .ok,
                                    headers: [.contentType: "application/feed+json; charset=utf-8"],
                                    body: empty)
            case .sqlite:
                // Never reached: the .sqlite route is served by
                // handleSearchSQLiteFeed, not this function.
                assertionFailure("handleSearchFeed(.sqlite) — use handleSearchSQLiteFeed")
                return HTTPResponse(statusCode: .notFound)
            }
        }
        switch format {
        case .rss:
            let result = try await buildRSSFeed(
                title: "\(snapshot.label)",
                feedDescription: "Published search snapshot from \(snapshot.publishedAt)",
                calibreIDs: snapshot.calibreIDs,
                ifNoneMatch: ifNoneMatchHeader(request)
            )
            return await httpResponse(for: result, request: request, contentType: "application/rss+xml; charset=utf-8") { Data($0.utf8) }
        case .json:
            let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
            let page = request.query["page"].flatMap { Int($0) } ?? 1
            let perPage: Int? = request.query["per_page"].flatMap { Int($0) }
            let result = try await buildJSONFeed(
                title: "\(snapshot.label)",
                feedDescription: "Published search snapshot from \(snapshot.publishedAt)",
                calibreIDs: snapshot.calibreIDs,
                feedURL: "\(baseURL)/feed/search.json",
                page: page,
                perPage: perPage,
                ifNoneMatch: ifNoneMatchHeader(request)
            )
            return await httpResponse(for: result, request: request, contentType: "application/feed+json; charset=utf-8") { $0 }
        case .sqlite:
            assertionFailure("handleSearchFeed(.sqlite) — use handleSearchSQLiteFeed")
            return HTTPResponse(statusCode: .notFound)
        }
    }

    /// A single random book, re-picked once per UTC calendar day. The seed is
    /// derived from the day index, not a stored value, so it is stable for any
    /// number of polls within the same day and changes deterministically at
    /// the next UTC midnight.
    private func handleRandomDailyFeed(format: FeedFormat, request: HTTPRequest) async throws -> HTTPResponse {
        let ud = Self.preferencesDefaults
        let dailyEnabledKey = "rp.feedServerEnableDailyStory.\(libraryNamespace)"
        let dailyEnabled = ud.object(forKey: dailyEnabledKey).flatMap { _ in ud.bool(forKey: dailyEnabledKey) as Bool? } ?? false
        guard dailyEnabled else {
            return HTTPResponse(statusCode: .notFound)
        }
        guard let library else {
            return HTTPResponse(statusCode: .serviceUnavailable)
        }
        let allIDs = await library.allBookIDs()
        guard !allIDs.isEmpty else {
            switch format {
            case .rss:
                return HTTPResponse(statusCode: .ok,
                                    headers: [.contentType: "application/rss+xml; charset=utf-8"],
                                    body: Data(RSSFeedBuilder.buildEmptyFeed(title: "Daily Story",
                                                              message: "No books in library.").utf8))
            case .json:
                let empty = JSONFeedBuilder.buildEmptyJSONFeed(title: "Daily Story",
                                                               feedDescription: "No books in library.",
                                                               feedURL: "\(localNetworkURLSync ?? "http://localhost:\(port)")/feed/random-daily.json")
                return HTTPResponse(statusCode: .ok,
                                    headers: [.contentType: "application/feed+json; charset=utf-8"],
                                    body: empty)
            case .sqlite:
                assertionFailure("handleRandomDailyFeed(.sqlite) — use handleRandomDailySQLiteFeed")
                return HTTPResponse(statusCode: .notFound)
            }
        }
        let seed = Int(floor(Date().timeIntervalSince1970 / 86400))
        let picked = allIDs[Self.dailyIndex(seed: seed, count: allIDs.count)]
        switch format {
        case .rss:
            let result = try await buildRSSFeed(
                title: "Daily Story",
                feedDescription: "A random story from your library, refreshed each day.",
                calibreIDs: [picked],
                ifNoneMatch: ifNoneMatchHeader(request)
            )
            return await httpResponse(for: result, request: request, contentType: "application/rss+xml; charset=utf-8") { Data($0.utf8) }
        case .json:
            let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
            let result = try await buildJSONFeed(
                title: "Daily Story",
                feedDescription: "A random story from your library, refreshed each day.",
                calibreIDs: [picked],
                feedURL: "\(baseURL)/feed/random-daily.json",
                ifNoneMatch: ifNoneMatchHeader(request)
            )
            return await httpResponse(for: result, request: request, contentType: "application/feed+json; charset=utf-8") { $0 }
        case .sqlite:
            assertionFailure("handleRandomDailyFeed(.sqlite) — use handleRandomDailySQLiteFeed")
            return HTTPResponse(statusCode: .notFound)
        }
    }

    // MARK: - Phase 2: SQLite transfer route handlers
    //
    // Unlike the RSS/JSON Feed routes, there is no series-grouping pass here —
    // the Wire Contract's `items` table is deliberately one flat row per book
    // (Phase 2a: "populate one row per book"); Nectar's client does its own
    // presentation-level grouping if it wants any, this route just hands over
    // the raw per-book data.

    private func handleSearchSQLiteFeed(request: HTTPRequest) async throws -> HTTPResponse {
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        let feedURL = "\(baseURL)/feed/search.sqlite"
        let page = request.query["page"].flatMap { Int($0) } ?? 1
        let wireVersion = request.query["wire_version"].flatMap { Int32($0) }
        guard let snapshot = CurrentSearchSnapshot.load(libraryHash: libraryNamespace) else {
            return try await buildSQLiteTransferResponse(
                calibreIDs: [], feedURL: feedURL, page: page, wireVersion: wireVersion
            )
        }
        return try await buildSQLiteTransferResponse(
            calibreIDs: snapshot.calibreIDs, feedURL: feedURL, page: page, wireVersion: wireVersion
        )
    }

    private func handleRandomDailySQLiteFeed(request: HTTPRequest) async throws -> HTTPResponse {
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        let feedURL = "\(baseURL)/feed/random-daily.sqlite"
        let page = request.query["page"].flatMap { Int($0) } ?? 1
        let wireVersion = request.query["wire_version"].flatMap { Int32($0) }
        let ud = Self.preferencesDefaults
        let dailyEnabledKey = "rp.feedServerEnableDailyStory.\(libraryNamespace)"
        let dailyEnabled = ud.object(forKey: dailyEnabledKey).flatMap { _ in ud.bool(forKey: dailyEnabledKey) as Bool? } ?? false
        guard dailyEnabled else {
            return HTTPResponse(statusCode: .notFound)
        }
        guard let library else {
            return HTTPResponse(statusCode: .serviceUnavailable)
        }
        let allIDs = await library.allBookIDs()
        guard !allIDs.isEmpty else {
            return try await buildSQLiteTransferResponse(
                calibreIDs: [], feedURL: feedURL, page: page, wireVersion: wireVersion
            )
        }
        // Same daily-seed derivation as handleRandomDailyFeed — kept in sync
        // by both reading from the day-index seed rather than a stored value,
        // so a client polling both the .json and .sqlite routes on the same
        // UTC day always gets the same picked book from either.
        let seed = Int(floor(Date().timeIntervalSince1970 / 86400))
        let picked = allIDs[Self.dailyIndex(seed: seed, count: allIDs.count)]
        return try await buildSQLiteTransferResponse(
            calibreIDs: [picked], feedURL: feedURL, page: page, wireVersion: wireVersion
        )
    }
    /// current-search snapshot feed when one has been published. The random
    /// daily feed is a permanent entry — it has no collection ID and is
    /// always available once a library is open.
    func generateOPML(baseURL: String) async -> String {
        let ud = Self.preferencesDefaults
        let excludedRaw = ud.string(forKey: "rp.feedServerExcludedCollectionIDs.\(libraryNamespace)") ?? ""
        let excluded = excludedRaw.isEmpty ? Set<String>() : Set(excludedRaw.split(separator: ",").map(String.init))
        let dailyEnabledKey = "rp.feedServerEnableDailyStory.\(libraryNamespace)"
        let dailyEnabled = ud.object(forKey: dailyEnabledKey).flatMap { _ in ud.bool(forKey: dailyEnabledKey) as Bool? } ?? false

        let collections = ((try? await collectionStore?.collections()) ?? [])
            .filter { !excluded.contains($0.id) }
        let snapshot = CurrentSearchSnapshot.load(libraryHash: libraryNamespace)

        return OPMLFeedBuilder.buildOPML(
            collections: collections,
            dailyEnabled: dailyEnabled,
            searchSnapshot: snapshot,
            baseURL: baseURL
        )
    }

    private func handleOPML() async throws -> HTTPResponse {
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        let opml = await generateOPML(baseURL: baseURL)
        return HTTPResponse(
            statusCode: .ok,
            headers: [.contentType: "text/x-opml; charset=utf-8"],
            body: Data(opml.utf8)
        )
    }

    // MARK: - Shared feed data fetch (used by both RSS and JSON Feed builders)

    /// Bulk-fetches Calibre book stubs plus their AO3 metadata for a set of
    /// calibre IDs. Both `buildRSSFeed` and `buildJSONFeed` serialize this same
    /// pairing differently — this is the one place that touches Calibre/AmbrosiaMetaDB.
    /// Callers fetch this once, use it to compute an ETag, and only proceed to the
    /// (expensive — full merged HTML per item) builder call if the client's
    /// `If-None-Match` doesn't already match.
    /// Named once so RSS and JSON Feed generation (and their shared ETag/pagination
    /// helpers) don't each repeat a three-element tuple type. `seriesEntries` is
    /// every `series_cache` row for this book — legitimately zero, one, or more
    /// (a work can be a non-leading member of more than one series at once; see
    /// `AmbrosiaMetaDB.singletonNonLeadingSeriesEntries`), fetched once per feed
    /// build rather than per item.

    /// `context` is a short caller label (e.g. "feed:collection/<id>",
    /// "feed:search", "feed:random-daily") forwarded to
    /// `CalibreLibrary.books(ids:...)` so its `books.page.end` debug log can
    /// be attributed to this feed build rather than lumped in with the app's
    /// own concurrent UI browsing.
    private func fetchFeedBooks(calibreIDs: [Int], context: String) async -> [FeedBookPair] {
        guard let library, let metaDB, !calibreIDs.isEmpty else { return [] }
        // Applied here rather than per-route: all three routes (.xml, .json,
        // .sqlite) funnel through this one function, so filtering here is the
        // single choke point that keeps feeds in sync with the app's own
        // library-visibility toggles (Settings > Library), matching what
        // LibraryRootView/EmailLibraryViewController apply via
        // LibraryVisibilityPolicy.filter(_:) before rendering a row. Series
        // grouping's own anthology/duplicate exclusion (groupedDisplayUnits)
        // is a separate, narrower concern — whether a book counts toward a
        // group — and is intentionally not folded into this policy.
        let skippedIDs = Set((try? await collectionStore?.members(of: SystemCollectionID.skipped)) ?? [])
        let prefsSnapshot = await MainActor.run {
            let sessionBlocked = (AppDelegate.shared?.session.library === library)
                ? (AppDelegate.shared?.session.cachedBlockedIDs ?? [])
                : []
            return (
                showSkipped: ReaderPreferences.shared.showSkippedCollection,
                hideNonAO3: ReaderPreferences.shared.hideNonAO3PublisherBooks,
                hideAnthology: ReaderPreferences.shared.hideAnthologyBooks,
                hideDuplicates: ReaderPreferences.shared.hideDuplicateBooks,
                sessionBlocked: sessionBlocked
            )
        }
        let policy = LibraryVisibilityPolicy(
            showSkippedCollection: prefsSnapshot.showSkipped,
            shouldGroupSeriesRows: false,
            hideNonAO3PublisherBooks: prefsSnapshot.hideNonAO3,
            hideAnthologyBooks: prefsSnapshot.hideAnthology,
            hideDuplicateBooks: prefsSnapshot.hideDuplicates,
            skippedIDs: skippedIDs,
            seriesOrMergedIDs: [],
            ao3PublisherIDs: await library.ao3PublisherBookIDs(),
            anthologyIDs: await library.anthologyBookIDs(),
            duplicateLoserIDs: await library.duplicateLoserBookIDs(),
            blockedIDs: explicitBlockedIDs.union(prefsSnapshot.sessionBlocked)
        )
        let effectiveIDs = policy.filter(calibreIDs)
        guard !effectiveIDs.isEmpty else { return [] }
        let ao3Map = (try? await metaDB.ao3Metadata(for: effectiveIDs)) ?? [:]
        // Batched the same way as ao3Map above — one query for every book in this
        // build rather than a per-item lookup — so per-book series membership is
        // available to both the RSS and JSON Feed item builders without either of
        // them touching series_cache directly.
        let seriesRows = (try? await metaDB.seriesEntries(for: effectiveIDs)) ?? []
        let seriesByBook = Dictionary(grouping: seriesRows, by: \.calibreID)
        // No cap here — callers decide how many IDs to pass in. RSS passes the
        // full list (no pagination protocol exists for RSS); JSON Feed passes
        // one page's worth (see buildJSONFeed's book-count page cap,
        // jsonFeedMaxBooksPerPage).
        let books = await library.books(ids: effectiveIDs, offset: 0, limit: effectiveIDs.count,
                                        sort: .title, ascending: true, context: context)
        return books.map { ($0, ao3Map[$0.id], seriesByBook[$0.id] ?? []) }
    }

    // MARK: - Series grouping for feeds
    //
    // Mirrors LibraryRootView/EmailLibraryViewController's "Group series" toggle
    // (ReaderPreferences.shared.groupBySeries, backed by UserDefaults key
    // "groupBySeries") using the same buildSeriesGroups(...) function
    // (Ambrosia/LibraryUI/SeriesGroupBuilder.swift) they use, so a feed's item
    // count matches the app's own series-card count for the same collection.
    //
    // Unlike the UI path, there is no `.orphanedSeriesEntry` case here: a feed
    // item is either one book or one whole series group. A book that's a solo,
    // non-leading member of a series with no group (no other visible members)
    // simply falls through to `.book`, since a feed has no UI-only "flag this
    // membership" concept worth inventing. Multi-series leadership is not
    // special-cased either — a book leading two series produces two grouped
    // feed items, matching assignSeriesItems' behavior.

    /// Groups `pairs` into display units when `groupBySeries` is on; otherwise
    /// returns one `.book` unit per pair, unchanged.
    ///
    /// `members` on the `.series` case carries every group member's own
    /// `FeedBookPair` (book + its ao3 record + its own seriesEntries), not just
    /// `SeriesGroup.works` ([CalibreBook] only) — content-HTML concatenation and
    /// tag-bucket reconstruction both need each member's AO3 record, which
    /// `SeriesGroup` itself doesn't carry.
    private func groupedDisplayUnits(from pairs: [FeedBookPair]) async -> [FeedDisplayUnit] {
        guard Self.preferencesDefaults.bool(forKey: "groupBySeries"), let library, let metaDB else {
            return pairs.map { .book($0) }
        }

        let pairByID = LibraryQueryHelpers.indexed(pairs.map { ($0.book.id, $0) })
        let entries = pairs.flatMap { $0.seriesEntries }
        let anthologyIDs = Set(pairs.filter { $0.book.isDescriptionAnthology }.map { $0.book.id })
        let hideDuplicateBooks = await MainActor.run { ReaderPreferences.shared.hideDuplicateBooks }
        let duplicateLoserIDs = hideDuplicateBooks
            ? await library.duplicateLoserBookIDs()
            : []

        let groupedByKey = Dictionary(
            grouping: entries.filter { !anthologyIDs.contains($0.calibreID) && !duplicateLoserIDs.contains($0.calibreID) },
            by: \.seriesKey
        )
        // Sorted rather than raw `.keys`: Dictionary iteration order isn't part of
        // Swift's contract, and this feeds into which series get grouped in what
        // order on every next_url page of a paginated refresh -- same class of
        // non-determinism as the SQL ORDER BY tiebreak above, just at the
        // series-grouping layer instead of the row-ordering layer.
        let seriesKeys = Array(groupedByKey.keys).sorted()
        guard !seriesKeys.isEmpty else { return pairs.map { .book($0) } }

        let allEntries = (try? await metaDB.seriesEntries(keys: seriesKeys)) ?? []
        let allIDs = Array(Set(allEntries.map(\.calibreID)))
        // A group's members can extend beyond this page/collection (e.g. book 3
        // of a 5-book series where only 1, 2, 4, 5 matched the feed's collection
        // filter) — fetch every member so the group is complete, not just the
        // page-local subset.
        let allBooks = await library.booksForIDs(allIDs)
        let byID = LibraryQueryHelpers.indexed(allBooks.map { ($0.id, $0) })
        let seriesMetadata = (try? await metaDB.ao3Metadata(for: allIDs)) ?? [:]

        let seriesByKey = buildSeriesGroups(
            allEntries: allEntries,
            byID: byID,
            seriesMetadata: seriesMetadata,
            anthologyIDs: anthologyIDs,
            duplicateLoserIDs: duplicateLoserIDs
        )

        // Members resolved only via allBooks/seriesMetadata (i.e. outside the
        // original `pairs`/collection filter) need a synthesized FeedBookPair so
        // downstream item-building has a uniform (book, ao3, seriesEntries) shape
        // regardless of whether the member was already present in `pairs`.
        let allSeriesEntriesByBook = Dictionary(grouping: allEntries, by: \.calibreID)
        func pairFor(_ book: CalibreBook) -> FeedBookPair {
            pairByID[book.id] ?? (book, seriesMetadata[book.id], allSeriesEntriesByBook[book.id] ?? [])
        }

        // Precomputed once, outside the loop, rather than re-deriving an
        // unordered `groupedByKey.values.flatMap.filter` slice per pair:
        //   - Correctness: `.values` iteration order isn't part of Swift's
        //     Dictionary contract, so a book leading two+ series could see its
        //     entries in a different relative order between calls, changing
        //     which series-group item gets emitted first and shifting that
        //     book across a page boundary on a later next_url fetch. Sorting
        //     by seriesKey (with seriesIndex as tiebreak) fixes the order.
        //   - Performance: avoids an O(entries) rescan of the full grouped
        //     set for every one of `pairs`, i.e. O(pairs x entries) overall.
        // Broken into typed sub-steps (rather than one grouping/flatMap/
        // mapValues/ternary-sort chain) because the compiler couldn't
        // type-check the single-expression version in reasonable time.
        let allGroupedEntries: [SeriesCacheEntry] = groupedByKey.values.flatMap { $0 }
        let entriesByBookID: [Int: [SeriesCacheEntry]] = Dictionary(grouping: allGroupedEntries, by: \.calibreID)
        func orderedBySeries(_ entries: [SeriesCacheEntry]) -> [SeriesCacheEntry] {
            entries.sorted { lhs, rhs in
                if lhs.seriesKey != rhs.seriesKey {
                    return lhs.seriesKey < rhs.seriesKey
                }
                return lhs.seriesIndex < rhs.seriesIndex
            }
        }
        let sortedEntriesByBookID: [Int: [SeriesCacheEntry]] = entriesByBookID.mapValues(orderedBySeries)

        var emittedSeriesKeys = Set<String>()
        var units: [FeedDisplayUnit] = []

        // A series group is only emitted as a `.series` unit when its leading
        // work is itself present in `pairs` — matching the existing, correct
        // behavior for a leader excluded from this page/collection (its
        // followers still fall through to standalone `.book` units in that
        // case, since the group can't be represented without a leader).
        // Precompute which groups clear that bar, and the full set of member
        // IDs those groups will consume, *before* the per-pair pass below.
        // This has to happen up front rather than incrementally during the
        // pass, since `pairs` is title-sorted, not series-order — a follower
        // can be iterated before its leader, so there's no single forward
        // pass that can both discover a group and suppress its followers'
        // standalone emission at the same time.
        //
        // Before this existed: every non-leading series member fell through
        // to `if !emittedAny { units.append(.book(pair)) }` regardless of
        // whether its group had already been (or was about to be) emitted,
        // because the condition above only ever matches a *leader* against
        // itself. Followers were counted twice — once nested in the group's
        // `members`, once as their own top-level unit — which is why grouped
        // totals came out at or above the raw candidate count instead of
        // collapsing multi-member series into one item apiece.
        var consumedMemberIDs = Set<Int>()
        for group in seriesByKey.values {
            guard let leader = group.works.first, pairByID[leader.id] != nil else { continue }
            for work in group.works { consumedMemberIDs.insert(work.id) }
        }

        // Diagnostic only, alongside the emission loop below — does not
        // change what gets emitted. `consumedMemberIDs` only suppresses the
        // standalone `.book` fallback for a follower whose *own* leading
        // group got emitted; it does not stop that same follower from also
        // being pulled into a second, *different* emitted group's `members`
        // list when it's a non-leading member of more than one series at
        // once (e.g. a crossover work). That case is legitimate per
        // assignSeriesItems' multi-series behavior, but it's
        // indistinguishable downstream from an actual duplication bug —
        // both put the same calibre ID on two different feed pages — so log
        // which one actually happened instead of requiring it to be
        // reconstructed by hand from paginated `ids=` lines later.
        var memberSeriesKeys: [Int: Set<String>] = [:]

        for pair in pairs {
            let bookEntries = sortedEntriesByBookID[pair.book.id] ?? []
            var emittedAny = false
            for entry in bookEntries {
                guard let group = seriesByKey[entry.seriesKey],
                      !emittedSeriesKeys.contains(entry.seriesKey),
                      group.works.first?.id == pair.book.id else { continue }
                let memberPairs = group.works.map(pairFor)
                units.append(.series(group, members: memberPairs))
                emittedSeriesKeys.insert(entry.seriesKey)
                emittedAny = true
                for member in memberPairs { memberSeriesKeys[member.book.id, default: []].insert(entry.seriesKey) }
            }
            if !emittedAny && !consumedMemberIDs.contains(pair.book.id) {
                units.append(.book(pair))
            }
        }

        let crossSeriesDuplicates = memberSeriesKeys.filter { $0.value.count > 1 }
        if !crossSeriesDuplicates.isEmpty {
            LibraryFilterDebug.log("feed.grouping.crossSeriesMember", [
                "count": crossSeriesDuplicates.count,
                "ids": crossSeriesDuplicates.keys.sorted().map(String.init).joined(separator: ","),
                "detail": crossSeriesDuplicates.sorted(by: { $0.key < $1.key })
                    .map { "\($0.key):\($0.value.sorted().joined(separator: "+"))" }
                    .joined(separator: ",")
            ])
        }
        // §SeriesGrouping Phase 3: `pairs` arrives title-sorted per-book
        // (fetchFeedBooks always fetches with sort: .title), which is fine
        // for standalone books but leaves a grouped series wherever its
        // leading book's own title happens to alphabetize — the same
        // mis-ordering Phase 2 fixed for the in-app title sort. Re-sort the
        // built units by the same key: the series' own name for a `.series`
        // unit, the book's own title for a standalone `.book` unit.
        func displaySortKey(_ unit: FeedDisplayUnit) -> (title: String, tiebreak: String) {
            switch unit {
            case .book(let pair):
                return (pair.book.title.lowercased(), "b:\(pair.book.id)")
            case .series(let group, _):
                return (group.seriesName.lowercased(), "s:\(group.seriesKey)")
            }
        }
        units.sort { lhs, rhs in
            let k1 = displaySortKey(lhs)
            let k2 = displaySortKey(rhs)
            if k1.title != k2.title { return k1.title < k2.title }
            return k1.tiebreak < k2.tiebreak
        }
        return units
    }

    /// A cheap ETag over the fetched pairs plus any pagination/format params that
    /// affect the response shape. Reflects collection-membership changes (the pair
    /// list itself), AO3 re-extraction (`ao3.updatedDate`), and series_cache changes
    /// that can happen independently of re-extraction (e.g. a Calibre-fallback series
    /// row inserted later, or the anthology-hide toggle) — it does not reflect a bare
    /// Calibre comment/tag edit made outside AO3 extraction, since that has no
    /// cheap-to-read "last modified" signal available here. Good enough to skip the
    /// expensive per-item work on a repeat poll where nothing relevant changed; not a
    /// substitute for a real content-hash if that gap matters later.
    /// Folds in `groupBySeries` plus enough of each unit's identity (member
    /// calibre ids and their `ao3.updatedDate`, plus the series key for grouped
    /// units) that toggling the setting or a group-membership change invalidates
    /// the ETag, per the confirmed decision to fold grouping identity into the
    /// cache key.
    private func computeFeedETag(units: [FeedDisplayUnit], extra: String) -> String {
        var combined = extra
        combined += "|groupBySeries:\(Self.preferencesDefaults.bool(forKey: "groupBySeries"))"
        for unit in units {
            switch unit {
            case .book(let pair):
                combined += "|b:\(pair.book.id):\(pair.ao3?.updatedDate ?? "")"
                for entry in pair.seriesEntries.sorted(by: { $0.seriesName < $1.seriesName }) {
                    combined += ":\(entry.seriesName):\(entry.ao3SeriesID ?? ""):\(entry.isAnthology)"
                }
            case .series(let group, let members):
                combined += "|s:\(group.seriesKey)"
                for pair in members {
                    combined += ":\(pair.book.id):\(pair.ao3?.updatedDate ?? "")"
                }
            }
        }
        let digest = SHA256.hash(data: Data(combined.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\"\(hex)\""
    }

    private func ifNoneMatchHeader(_ request: HTTPRequest) -> String? {
        request.headers[HTTPHeader("If-None-Match")]
    }

    /// Result of a feed build: either the client's `If-None-Match` already
    /// matched (skip re-rendering entirely) or here's the freshly built body.
    private enum FeedBuildResult<Body> {
        case notModified(etag: String)
        case body(etag: String, data: Body)
    }

    /// Phase 1: gzip every `.xml`/`.json` feed body before it goes on the wire
    /// (Wire Contract → Compression). `URLSession` on the Nectar side decodes
    /// `Content-Encoding: gzip` transparently — no client-side coordination
    /// needed, this is standard HTTP, unlike the `.sqlite` route's LZFSE
    /// (Phase 2), which deliberately does NOT set this header.
    ///
    /// If compression fails for any reason, falls back to serving the
    /// uncompressed body with no `Content-Encoding` header rather than
    /// dropping the response — a slightly bigger response beats a broken one.
    /// Non-negative modulo index safe even if system clock is pre-1970.
    nonisolated static func dailyIndex(seed: Int, count: Int) -> Int {
        precondition(count > 0)
        return ((seed % count) + count) % count
    }

    /// Returns true if the `Accept-Encoding` header explicitly permits `gzip`
    /// with a non-zero quality factor (RFC 9110 §12.5.3).
    nonisolated static func acceptsGzip(_ acceptEncoding: String?) -> Bool {
        guard let acceptEncoding, !acceptEncoding.isEmpty else { return false }
        for part in acceptEncoding.split(separator: ",") {
            let segments = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard let encoding = segments.first, encoding == "gzip" || encoding == "x-gzip" else { continue }
            var quality: Double = 1.0
            for param in segments.dropFirst() where param.hasPrefix("q=") {
                if let parsed = Double(param.dropFirst(2)) {
                    quality = parsed
                }
            }
            if quality > 0 { return true }
        }
        return false
    }

    private func httpResponse<Body>(for result: FeedBuildResult<Body>,
                                    request: HTTPRequest,
                                    contentType: String,
                                    toData: (Body) -> Data) async -> HTTPResponse {
        switch result {
        case .notModified(let etag):
            return HTTPResponse(
                statusCode: .notModified,
                headers: [.eTag: etag, HTTPHeader("Vary"): "Accept-Encoding"]
            )
        case .body(let etag, let data):
            let uncompressed = toData(data)
            let clientAcceptsGzip = Self.acceptsGzip(request.headers[HTTPHeader("Accept-Encoding")])
            guard clientAcceptsGzip else {
                return HTTPResponse(
                    statusCode: .ok,
                    headers: [
                        .contentType: contentType,
                        .eTag: etag,
                        HTTPHeader("Vary"): "Accept-Encoding"
                    ],
                    body: uncompressed
                )
            }
            let gzipped = await Task.detached(priority: .utility) {
                try? GzipEncoder.gzip(uncompressed)
            }.value
            guard let gzipped else {
                return HTTPResponse(
                    statusCode: .ok,
                    headers: [
                        .contentType: contentType,
                        .eTag: etag,
                        HTTPHeader("Vary"): "Accept-Encoding"
                    ],
                    body: uncompressed
                )
            }
            return HTTPResponse(
                statusCode: .ok,
                headers: [
                    .contentType: contentType,
                    .eTag: etag,
                    HTTPHeader("Content-Encoding"): "gzip",
                    HTTPHeader("Vary"): "Accept-Encoding"
                ],
                body: gzipped
            )
        }
    }

    // MARK: - RSS generation

    private func buildRSSFeed(title: String,
                              feedDescription: String,
                              calibreIDs: [Int],
                              ifNoneMatch: String?) async throws -> FeedBuildResult<String> {
        guard let library else {
            return .body(etag: "\"empty\"", data: RSSFeedBuilder.buildEmptyFeed(title: title, message: "No library open."))
        }

        // RSS has no pagination protocol (unlike JSON Feed) — the full list is
        // always passed in, so grouping here has no page-cap interaction to
        // worry about. Concatenating every member's HTML for a large grouped
        // item is an accepted tradeoff (infrequent fetches, no objection to long
        // load times) rather than something this patch needs to bound.
        let pairs = await fetchFeedBooks(calibreIDs: calibreIDs, context: "feed:rss:\(title)")
        let units = await groupedDisplayUnits(from: pairs)

        // One line per RSS build — there's no page loop to summarize later, so
        // this is both the per-response and "walk complete" log in one. See the
        // matching "feed.page.end" / "feed.walk.complete" pair on the JSON Feed
        // side for the paginated equivalent.
        LibraryFilterDebug.log("feed.rss.end", [
            "feed": title,
            "candidates": calibreIDs.count,
            "groupedTotal": units.count,
            "rawBooks": rawBookCount(in: units),
            "ids": flatItemIDs(in: units).map(String.init).joined(separator: ",")
        ])

        let etag = computeFeedETag(units: units, extra: "rss")
        if let ifNoneMatch, ifNoneMatch == etag {
            return .notModified(etag: etag)
        }

        let prefsSnapshot = await currentReaderPrefsSnapshot()
        var items: [String] = []
        for unit in units {
            switch unit {
            case .book(let pair):
                let html = await cachedMergedHTML(book: pair.book, library: library, prefsSnapshot: prefsSnapshot)
                items.append(RSSFeedBuilder.buildRSSItem(book: pair.book, ao3: pair.ao3, seriesEntries: pair.seriesEntries, contentEncoded: html))
            case .series(let group, let members):
                var htmlParts: [String] = []
                for pair in members {
                    let html = await cachedMergedHTML(book: pair.book, library: library, prefsSnapshot: prefsSnapshot)
                    htmlParts.append(html)
                }
                items.append(RSSFeedBuilder.buildGroupedRSSItem(group: group, members: members, memberHTMLs: htmlParts))
            }
        }

        let xml = RSSFeedBuilder.buildFeed(title: title, feedDescription: feedDescription, items: items)
        return .body(etag: etag, data: xml)
    }

    // MARK: - JSON Feed generation
    //
    // JSON Feed 1.1 (https://www.jsonfeed.org/version/1.1/), served as an additional
    // route alongside RSS — same routes, `.json` instead of `.xml` — not a replacement.
    // Reuses `fetchFeedBooks` for the Calibre/AO3 fetch; only the serializer differs.
    // Two things this gets us that hand-rolled RSS strings can't cleanly express:
    //   - `authors` as a real array of `{name, url}` objects instead of one
    //     comma-joined string in a single RSS <author> tag.
    //   - `tags` as a real array (fandoms/relationships/characters/additional tags/
    //     categories/Calibre tags), where the RSS builder has no tag/category field
    //     at all today.
    // `JSONEncoder` also removes the hand-rolled `xmlEscape` class of bug (its four-
    // character escape list) for this route — JSON string escaping is handled by
    // the encoder, not by us.
    //
    // JSON Feed 1.1 has no book-specific fields, so word count, chapter progress,
    // completion, AO3 rating/warnings/categories, series, and date_modified ride
    // in a per-item `_ambrosia` extension object (the spec's underscore-prefixed
    // convention for reader-specific data) rather than being flattened into prose
    // inside `summary`. Readers that don't recognize `_ambrosia` just ignore it.

    /// Cap on cumulative *underlying book count* per page, not item count. A
    /// grouped item can hide an arbitrary number of member EPUB-parses (one
    /// series with 40 members is one item), so capping by item count alone could
    /// still reintroduce the FlyingFox 15s-timeout risk this was designed around,
    /// just hidden behind a small-looking per_page number. Applied
    /// unconditionally — a client-supplied `per_page` no longer directly bounds
    /// page size once grouping can multiply the per-item cost; this constant is
    /// the real bound on server-side work per request instead.
    private static let jsonFeedMaxBooksPerPage = 30

    /// Analogous cap for the `.sqlite` transfer route. Every row here costs a
    /// full EPUB parse (`cachedMergedHTML`) on a cache miss, a materially
    /// heavier per-row cost than the JSON route's lighter per-item
    /// serialization — but unlike the JSON route, `.sqlite` transfer requests
    /// on the Nectar client bypass the generic 15s feed-download timeout
    /// entirely (`AmbrosiaSQLiteTransferFetcher` uses its own 300s session
    /// specifically because a whole-database page can take a while), so this
    /// cap is no longer sized against a 15s deadline. What it still has to
    /// guard against is *this device* running many concurrent EPUB parses at
    /// once when several collections are walked in parallel — that's now
    /// `EPUBParseGovernor`'s job (see above), not this constant's. 150 stays
    /// as a page-size default for practical page-count reasons; if you want
    /// to size it against measured wall-clock time, do that with the governor
    /// in place, not without it — a large page size only accumulates queued
    /// work under the governor rather than accumulating uncontrolled parallel
    /// CPU/disk load the way it used to.
    private static let sqliteFeedMaxBooksPerPage = 150

    /// Splits `units` into pages bounded by cumulative underlying book count
    /// (`maxBooksPerPage`), not item count. A single unit that alone exceeds the
    /// cap (e.g. a 40-member series) still gets its own page rather than being
    /// split — a feed item must stay whole — so a page can exceed the cap by at
    /// most one unit's worth of books; the cap prevents *accumulating* many such
    /// units onto one page, not a single oversized one.
    private func paginate(_ units: [FeedDisplayUnit], page: Int, maxBooksPerPage: Int) -> (units: [FeedDisplayUnit], hasMore: Bool) {
        func bookCount(_ unit: FeedDisplayUnit) -> Int {
            switch unit {
            case .book: return 1
            case .series(_, let members): return members.count
            }
        }

        var pages: [[FeedDisplayUnit]] = []
        var current: [FeedDisplayUnit] = []
        var currentCount = 0
        for unit in units {
            let count = bookCount(unit)
            if !current.isEmpty && currentCount + count > maxBooksPerPage {
                pages.append(current)
                current = []
                currentCount = 0
            }
            current.append(unit)
            currentCount += count
        }
        if !current.isEmpty { pages.append(current) }

        let index = max(page, 1) - 1
        guard index < pages.count else { return ([], false) }
        return (pages[index], index + 1 < pages.count)
    }

    // MARK: - Feed logging helpers

    /// Sum of underlying books represented by `units` — 1 per `.book`,
    /// `members.count` per `.series`. Same accounting as `paginate`'s local
    /// `bookCount`, exposed here for logging so the two never drift apart.
    private func rawBookCount(in units: [FeedDisplayUnit]) -> Int {
        units.reduce(0) { total, unit in
            switch unit {
            case .book: return total + 1
            case .series(_, let members): return total + members.count
            }
        }
    }

    /// Every `calibreID` represented in `units` — the book itself for `.book`,
    /// every member for `.series` — so a log line can answer "is this ID on
    /// this page" without re-deriving it from the response body.
    private func flatItemIDs(in units: [FeedDisplayUnit]) -> [Int] {
        units.flatMap { unit -> [Int] in
            switch unit {
            case .book(let pair): return [pair.book.id]
            case .series(_, let members): return members.map { $0.book.id }
            }
        }
    }

    /// Per-feed-walk state accumulated across paginated JSON Feed requests,
    /// keyed by `feedWalkKey(for:)`. Each page of a `next_url` walk is an
    /// independent HTTP request, so this is the only place that can answer
    /// "how did this whole refresh add up" — flushed and removed by
    /// `flushFeedWalkSummary` once a page comes back with `hasMore == false`.
    private var feedWalkAccumulators: [String: (pages: Int, groupedItems: Int, rawBooks: Int)] = [:]

    /// Caches the expensive fetch+group result for one pagination walk so that
    /// `buildJSONFeed` does the full-collection `fetchFeedBooks` +
    /// `groupedDisplayUnits` work exactly once per walk instead of once per
    /// page. Before this cache existed, every `next_url` page re-fetched and
    /// re-grouped the *entire* candidate set (full CalibreBook rows, authors,
    /// tags, comments, AO3 metadata for every ID) only to discard all but one
    /// page's worth — for a 763-book collection paginated in ~30-book pages,
    /// that's ~41x the necessary DB work per full refresh, and per-page latency
    /// climbed with it until slow pages started missing the client's 15s
    /// timeout, aborting the walk partway through (see `isPartial` handling on
    /// the NetNewsWire side).
    ///
    /// Keyed by `feedWalkKey(for:)` (the feed URL with `page`/`per_page`
    /// stripped) — the same key `feedWalkAccumulators` uses — so this lives and
    /// dies with the same walk.
    private struct FeedUnitsCacheEntry {
        let candidateIDs: Set<Int>   // fingerprint: which IDs this grouping was computed from
        let units: [FeedDisplayUnit]
        var lastAccessedAt: Date     // sliding TTL anchor — see groupedUnitsForWalk
    }

    private var feedUnitsCache: [String: FeedUnitsCacheEntry] = [:]

    /// Walk cache entries idle longer than this are treated as stale and
    /// recomputed rather than reused — protects against serving a page from a
    /// walk that never finished (client crashed, network dropped) indefinitely.
    ///
    /// This is a *sliding* window measured from the entry's last access, not
    /// its creation: `groupedUnitsForWalk` bumps `lastAccessedAt` on every hit.
    /// An earlier version measured from creation time only, which meant a
    /// walk slow enough to take longer than the TTL to page through (observed
    /// in practice: a 763-book/41-page collection walk interleaved with a
    /// 453-book/28-page search walk on the same connection) would have its
    /// entry expire mid-walk even though it was being actively read every few
    /// hundred milliseconds. That forced a silent recompute partway through
    /// pagination — wasteful on its own, but worse, nothing guarantees
    /// `groupedDisplayUnits` reproduces the exact same ordering on a second
    /// call (SQLite tie-breaking among same-titled books, etc.), so pages
    /// straddling the recompute boundary could duplicate or skip items
    /// relative to the client's already-fetched pages. A sliding TTL means an
    /// actively-progressing walk never expires on its own; only a genuinely
    /// abandoned one does.
    private static let feedUnitsCacheTTL: TimeInterval = 120

    /// `feedURL` with any `page=`/`per_page=` query stripped, so every page of
    /// the same walk accumulates under one key regardless of which page
    /// number is embedded in its own `feedURL`.
    private func feedWalkKey(for feedURL: String) -> String {
        guard let qIndex = feedURL.firstIndex(of: "?") else { return feedURL }
        return String(feedURL[..<qIndex])
    }

    private func recordFeedWalkPage(key: String, pageItems: Int, rawBooks: Int) {
        var entry = feedWalkAccumulators[key] ?? (pages: 0, groupedItems: 0, rawBooks: 0)
        entry.pages += 1
        entry.groupedItems += pageItems
        entry.rawBooks += rawBooks
        feedWalkAccumulators[key] = entry
    }

    private func flushFeedWalkSummary(key: String, feed: String) {
        guard let entry = feedWalkAccumulators.removeValue(forKey: key) else { return }
        feedUnitsCache.removeValue(forKey: key)
        LibraryFilterDebug.log("feed.walk.complete", [
            "feed": feed,
            "feedURL": key,
            "pages": entry.pages,
            "groupedItems": entry.groupedItems,
            "rawBooks": entry.rawBooks
        ])
    }

    /// Returns the full grouped `FeedDisplayUnit` list for `calibreIDs`, reusing
    /// a cached result from an earlier page of the same walk when one exists,
    /// still matches `calibreIDs`, and isn't stale. Falls through to the full
    /// `fetchFeedBooks` + `groupedDisplayUnits` computation (and caches the
    /// result) on a cache miss, a candidate-set change (collection/search
    /// membership shifted between pages of the same walk), or an expired entry.
    ///
    /// Known limitation (documented, not fixed here): if two overlapping
    /// pagination walks of the *same* feed run concurrently (the NetNewsWire-side
    /// concurrent-refresh issue observed separately), the second walk's page-1
    /// request will recompute and overwrite the cache entry the first walk's
    /// later pages are relying on. This doesn't break correctness — the first
    /// walk's next page will just also get a (possibly slightly different,
    /// since the collection could have changed) cache miss and recompute — but
    /// it does mean the cache benefit degrades under concurrent duplicate
    /// walks. This should be fixed on the client side (NetNewsWire's
    /// `LocalAccountRefresher` re-entrancy guard) rather than by adding locking
    /// here, since locking here would only convert "wasted recompute" into
    /// "one walk blocking on another's full recompute," which is worse for
    /// latency.
    private func groupedUnitsForWalk(walkKey: String, calibreIDs: [Int]) async -> [FeedDisplayUnit] {
        let candidateSet = Set(calibreIDs)
        let now = Date()

        if var cached = feedUnitsCache[walkKey] {
            let age = now.timeIntervalSince(cached.lastAccessedAt)
            if cached.candidateIDs == candidateSet, age < Self.feedUnitsCacheTTL {
                cached.lastAccessedAt = now
                feedUnitsCache[walkKey] = cached
                LibraryFilterDebug.log("feed.unitsCache", [
                    "walkKey": walkKey,
                    "hit": true,
                    "candidateCount": calibreIDs.count,
                    "ageSeconds": age
                ])
                return cached.units
            }
            // Miss with an existing entry: distinguish *why* for anyone reading
            // the log later — a candidate-set change and a TTL expiry look
            // identical as a bare "hit=false" and used to be logged the same
            // way, which made this exact bug (TTL expiring mid-walk) invisible
            // without manually diffing candidateCount across surrounding lines.
            let reason = cached.candidateIDs != candidateSet ? "candidateChanged" : "ttlExpired"
            LibraryFilterDebug.log("feed.unitsCache", [
                "walkKey": walkKey,
                "hit": false,
                "reason": reason,
                "candidateCount": calibreIDs.count,
                "previousCandidateCount": cached.candidateIDs.count,
                "ageSeconds": age
            ])
            let allPairs = await fetchFeedBooks(calibreIDs: calibreIDs, context: "feed:json:\(walkKey)")
            let allUnits = await groupedDisplayUnits(from: allPairs)
            feedUnitsCache[walkKey] = FeedUnitsCacheEntry(candidateIDs: candidateSet, units: allUnits, lastAccessedAt: now)
            pruneStaleFeedUnitsCacheEntries(now: now)
            return allUnits
        }

        let allPairs = await fetchFeedBooks(calibreIDs: calibreIDs, context: "feed:json:\(walkKey)")
        let allUnits = await groupedDisplayUnits(from: allPairs)
        feedUnitsCache[walkKey] = FeedUnitsCacheEntry(candidateIDs: candidateSet, units: allUnits, lastAccessedAt: now)
        pruneStaleFeedUnitsCacheEntries(now: now)
        LibraryFilterDebug.log("feed.unitsCache", [
            "walkKey": walkKey,
            "hit": false,
            "reason": "newWalk",
            "candidateCount": calibreIDs.count
        ])
        return allUnits
    }

    /// Bounds cache growth for walks that never reach `hasMore == false` (client
    /// disconnects mid-walk, crashes, etc.) — `flushFeedWalkSummary` already
    /// evicts on a clean finish; this is the backstop for the unclean case.
    /// Uses the same sliding `lastAccessedAt` as `groupedUnitsForWalk`, so an
    /// actively-progressing walk is never pruned out from under itself.
    private func pruneStaleFeedUnitsCacheEntries(now: Date) {
        feedUnitsCache = feedUnitsCache.filter { now.timeIntervalSince($0.value.lastAccessedAt) < Self.feedUnitsCacheTTL }
        pruneOrphanedWalkAccumulators()
    }

    // MARK: - Phase 2: `.sqlite` route walk cache
    //
    // Reuses the JSON route's walk-key/cache/TTL *scaffolding* (feedWalkKey,
    // the sliding feedUnitsCacheTTL, per-walk logging) but not
    // groupedUnitsForWalk itself: that function calls groupedDisplayUnits,
    // which collapses series members into one unit whenever the
    // "groupBySeries" UserDefaults preference is on — a global toggle, not
    // specific to the JSON route. The `.sqlite` route's `items` table is
    // deliberately one flat row per book with no grouping pass (see the
    // Phase 2 comment on the route handlers below), so it needs its own
    // cache of flat `FeedBookPair` lists that is never subject to that
    // preference, rather than reusing FeedDisplayUnit-shaped results that
    // could silently start grouping the moment a user flips that toggle.
    private struct SQLiteWalkCacheEntry {
        let candidateIDs: Set<Int>
        let pairs: [FeedBookPair]
        var lastAccessedAt: Date
        let walkID: String
    }

    private var sqliteWalkCache: [String: SQLiteWalkCacheEntry] = [:]

    /// Returns the full flat `FeedBookPair` list for `calibreIDs` for this
    /// walk key, reusing a cached result from an earlier page of the same
    /// walk when the candidate set still matches and the entry hasn't gone
    /// stale (same sliding-TTL semantics as `groupedUnitsForWalk`). Also
    /// returns the walk's `walk_id`, generated fresh whenever a new entry is
    /// computed (cache miss, candidate-set change, or TTL expiry) and reused
    /// on a cache hit — this is the value written into every page's
    /// `transfer_manifest` table so the client can detect a server-side walk
    /// restart between pages.
    private func pairsForSQLiteWalk(walkKey: String, calibreIDs: [Int]) async -> (pairs: [FeedBookPair], walkID: String) {
        let candidateSet = Set(calibreIDs)
        let now = Date()

        if var cached = sqliteWalkCache[walkKey] {
            let age = now.timeIntervalSince(cached.lastAccessedAt)
            if cached.candidateIDs == candidateSet, age < Self.feedUnitsCacheTTL {
                cached.lastAccessedAt = now
                sqliteWalkCache[walkKey] = cached
                return (cached.pairs, cached.walkID)
            }
        }

        // Cache miss (no entry, candidate-set change, or TTL expiry): always
        // a new walk_id — a client resuming with the old one will see the
        // mismatch and know to discard its progress and restart at page 1.
        let pairs = await fetchFeedBooks(calibreIDs: calibreIDs, context: "feed:sqlite:\(walkKey)")
        let walkID = UUID().uuidString
        sqliteWalkCache[walkKey] = SQLiteWalkCacheEntry(candidateIDs: candidateSet, pairs: pairs, lastAccessedAt: now, walkID: walkID)
        pruneStaleSQLiteWalkCacheEntries(now: now)
        return (pairs, walkID)
    }

    private func pruneStaleSQLiteWalkCacheEntries(now: Date) {
        sqliteWalkCache = sqliteWalkCache.filter { now.timeIntervalSince($0.value.lastAccessedAt) < Self.feedUnitsCacheTTL }
        pruneOrphanedWalkAccumulators()
    }

    private func pruneOrphanedWalkAccumulators() {
        feedWalkAccumulators = feedWalkAccumulators.filter { key, _ in
            feedUnitsCache[key] != nil || sqliteWalkCache[key] != nil
        }
    }

    /// Book-count-bounded pagination over a flat pair list — simpler than
    /// `paginate(_:page:maxBooksPerPage:)` since every element here is
    /// exactly one book (no series units that can't be split), so page
    /// boundaries are plain index slices.
    static func safePageRange(totalCount: Int, page: Int, maxPerPage: Int) -> (range: Range<Int>, hasMore: Bool) {
        guard maxPerPage > 0 else { return (0..<max(0, totalCount), false) }
        let index = max(page, 1) - 1
        let (start, overflow) = index.multipliedReportingOverflow(by: maxPerPage)
        guard !overflow, start < totalCount else { return (0..<0, false) }
        let (endCandidate, endOverflow) = start.addingReportingOverflow(maxPerPage)
        let end = endOverflow ? totalCount : min(endCandidate, totalCount)
        return (start..<end, end < totalCount)
    }

    private func paginatePairs(_ pairs: [FeedBookPair], page: Int, maxPerPage: Int) -> (pairs: [FeedBookPair], hasMore: Bool) {
        let (range, hasMore) = Self.safePageRange(totalCount: pairs.count, page: page, maxPerPage: maxPerPage)
        guard !range.isEmpty else { return ([], false) }
        return (Array(pairs[range]), hasMore)
    }

    #if DEBUG
    // MARK: - Test hooks (AmbrosiaTests only, via @testable import)
    //
    // FeedDisplayUnit and FeedUnitsCacheEntry are both `private` (correctly —
    // they're implementation details of grouping/caching), so they can't be
    // named outside this file. These hooks expose only Int/Bool, which keeps
    // that encapsulation intact while still letting tests assert on cache
    // hit/miss/invalidate/evict behavior without reaching into actor-private
    // storage directly.

    var feedUnitsCacheEntryCount: Int { feedUnitsCache.count }

    func feedUnitsCacheContainsKey(_ walkKey: String) -> Bool {
        feedUnitsCache[walkKey] != nil
    }

    /// Runs `groupedUnitsForWalk` and returns only the resulting count, so
    /// tests can assert cache behavior (call counts, entry identity) without
    /// needing to name `FeedDisplayUnit` outside this file.
    func testHook_groupedUnitCount(walkKey: String, calibreIDs: [Int]) async -> Int {
        await groupedUnitsForWalk(walkKey: walkKey, calibreIDs: calibreIDs).count
    }
    #endif

    private func buildJSONFeed(title: String,
                               feedDescription: String,
                               calibreIDs: [Int],
                               feedURL: String,
                               page: Int = 1,
                               // Accepted for backward source-compatibility with existing call
                               // sites/query-string parsing, but intentionally unused for page
                               // sizing (see jsonFeedMaxBooksPerPage) — confirmed decision: the
                               // book-count cap applies unconditionally, so a client-supplied
                               // per_page no longer controls page size even when grouping is off.
                               perPage: Int? = nil,
                               ifNoneMatch: String?) async throws -> FeedBuildResult<Data> {
        guard let library else {
            return .body(etag: "\"empty\"",
                         data: JSONFeedBuilder.buildEmptyJSONFeed(title: title, feedDescription: "No library open.", feedURL: feedURL))
        }

        // Cheap SQL fetch returns every matching book, title-sorted. Then, when
        // groupBySeries is on, series members collapse into single display units
        // before pagination — see groupedDisplayUnits. Only the current page's
        // slice gets the expensive per-item work below (full merged EPUB HTML per
        // book, concatenated across every member for a grouped item), so payload
        // size and per-request parse cost stay bounded no matter how large the
        // underlying collection or an individual series is. `perPage` is
        // deliberately unused for the page-size cap now (see
        // jsonFeedMaxBooksPerPage) since a client-supplied item count no longer
        // bounds per-request EPUB-parse work once a single item can represent an
        // arbitrary number of books.
        let walkKey = feedWalkKey(for: feedURL)
        let allUnits = await groupedUnitsForWalk(walkKey: walkKey, calibreIDs: calibreIDs)
        let clampedPage = max(page, 1)
        let (pageUnits, hasMore) = paginate(allUnits, page: clampedPage, maxBooksPerPage: Self.jsonFeedMaxBooksPerPage)

        // One structured line per page response — this is the one place that
        // simultaneously knows the page number, pre/post-grouping counts,
        // hasMore, and exactly which book/series-member IDs are in this
        // response, so a "did page 3 actually contain what it should"
        // question can be answered by grepping this one line instead of
        // manually cross-referencing FlyingFox's access log with
        // books.page.end.
        let pageRawBooks = rawBookCount(in: pageUnits)
        LibraryFilterDebug.log("feed.page.end", [
            "feed": title,
            "feedURL": feedURL,
            "page": clampedPage,
            "candidates": calibreIDs.count,
            "groupedTotal": allUnits.count,
            "pageItems": pageUnits.count,
            "pageBooks": pageRawBooks,
            "hasMore": hasMore,
            "ids": flatItemIDs(in: pageUnits).map(String.init).joined(separator: ",")
        ])
        recordFeedWalkPage(key: walkKey, pageItems: pageUnits.count, rawBooks: pageRawBooks)
        if !hasMore {
            flushFeedWalkSummary(key: walkKey, feed: title)
        }

        let etag = computeFeedETag(units: pageUnits, extra: "json:\(allUnits.count):\(clampedPage):\(hasMore)")
        if let ifNoneMatch, ifNoneMatch == etag {
            return .notModified(etag: etag)
        }

        // Built concurrently (bounded by EPUBParseGovernor, shared with the
        // .sqlite route) rather than one unit at a time: this loop used to be
        // a plain sequential `for await`, so a page whose units mostly missed
        // the merged-HTML cache paid for every EPUB parse back-to-back and
        // could exceed Nectar's DownloadSession 15s timeout on an otherwise
        // unremarkable 30-book page. Order is restored from the indexed
        // results since task-group completion order isn't page order.
        let prefsSnapshot = await currentReaderPrefsSnapshot()
        let indexedItems = await withTaskGroup(of: (Int, JSONFeedItem).self) { group in
            for (index, unit) in pageUnits.enumerated() {
                group.addTask {
                    let item: JSONFeedItem
                    switch unit {
                    case .book(let pair):
                        let html = await self.cachedMergedHTML(book: pair.book, library: library, prefsSnapshot: prefsSnapshot)
                        item = JSONFeedBuilder.buildJSONFeedItem(book: pair.book, ao3: pair.ao3, seriesEntries: pair.seriesEntries, contentHTML: html)
                    case .series(let seriesGroup, let members):
                        var htmlParts: [String] = []
                        for pair in members {
                            let html = await self.cachedMergedHTML(book: pair.book, library: library, prefsSnapshot: prefsSnapshot)
                            htmlParts.append(html)
                        }
                        item = JSONFeedBuilder.buildGroupedJSONFeedItem(group: seriesGroup, members: members, memberHTMLs: htmlParts)
                    }
                    return (index, item)
                }
            }
            var results: [(Int, JSONFeedItem)] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
        let items = indexedItems.sorted { $0.0 < $1.0 }.map { $0.1 }

        let nextURL: String?
        if hasMore {
            let separator = feedURL.contains("?") ? "&" : "?"
            nextURL = "\(feedURL)\(separator)page=\(clampedPage + 1)"
        } else {
            nextURL = nil
        }

        let doc = JSONFeedBuilder.buildJSONFeedDocument(
            title: title,
            feedDescription: feedDescription,
            feedURL: feedURL,
            nextURL: nextURL,
            items: items
        )
        let data = JSONFeedBuilder.encode(doc) ?? JSONFeedBuilder.buildEmptyJSONFeed(title: title, feedDescription: feedDescription, feedURL: feedURL)
        return .body(etag: etag, data: data)
    }

    // MARK: - Phase 2: SQLite transfer route (build + compress + serve)

    /// One flat `items` row per book — no series grouping here (unlike the
    /// RSS/JSON Feed builders), per Phase 2a. `library`/`metaDB` guards mirror
    /// `buildRSSFeed`'s "no library open" handling: an empty-but-valid
    /// transfer DB rather than an error, so a client polling this route while
    /// no library is open gets a well-formed (empty) response, not a 5xx.
    private func buildSQLiteTransferResponse(
        calibreIDs: [Int],
        feedURL: String,
        page: Int,
        wireVersion requestedWireVersion: Int32? = nil
    ) async throws -> HTTPResponse {
        let clampedPage = max(page, 1)
        let walkKey = feedWalkKey(for: feedURL)

        // A fresh page=1 request always starts a new walk — clear any
        // existing entry for this key rather than reusing it, so "page=1
        // always means start over" stays an unambiguous rule for the client.
        // (Matches the JSON route's implicit behavior: a fresh page=1
        // request has no special-cased "reuse an in-progress walk" logic
        // there either.)
        if clampedPage == 1 {
            sqliteWalkCache.removeValue(forKey: walkKey)
        }

        guard let library, metaDB != nil else {
            return try await sqliteResponse(for: [], manifest: emptySQLiteManifest())
        }

        // Wire Contract: skipped books are excluded from `items` entirely.
        // Now enforced once, upstream, inside fetchFeedBooks via
        // LibraryVisibilityPolicy — no longer duplicated here. See that
        // function's doc comment.
        guard !calibreIDs.isEmpty else {
            return try await sqliteResponse(for: [], manifest: emptySQLiteManifest())
        }

        let (allPairs, walkID) = await pairsForSQLiteWalk(walkKey: walkKey, calibreIDs: calibreIDs)
        let (pagePairs, hasMore) = paginatePairs(allPairs, page: clampedPage, maxPerPage: Self.sqliteFeedMaxBooksPerPage)

        LibraryFilterDebug.log("feed.page.end", [
            "feed": "sqlite",
            "feedURL": feedURL,
            "page": clampedPage,
            "candidates": calibreIDs.count,
            "groupedTotal": allPairs.count,
            "pageItems": pagePairs.count,
            "pageBooks": pagePairs.count,
            "hasMore": hasMore,
            "ids": pagePairs.map { String($0.book.id) }.joined(separator: ",")
        ])
        recordFeedWalkPage(key: walkKey, pageItems: pagePairs.count, rawBooks: pagePairs.count)
        if !hasMore {
            flushFeedWalkSummary(key: walkKey, feed: "sqlite")
            sqliteWalkCache.removeValue(forKey: walkKey)
        }

        // Status columns: collection membership, batched the same way
        // fetchFeedBooks batches ao3Map/seriesRows above — one membership
        // query per system collection for this whole build, not per book.
        let readLaterIDs = Set((try? await collectionStore?.members(of: SystemCollectionID.readLater)) ?? [])
        let likedIDs = Set((try? await collectionStore?.members(of: SystemCollectionID.liked)) ?? [])
        let finishedIDs = Set((try? await collectionStore?.members(of: SystemCollectionID.finished)) ?? [])
        let progressByID = await readingProgressByCalibreID(for: pagePairs.map { $0.book.id })

        // Per-book EPUB parsing (cachedMergedHTML) is independent CPU-bound
        // work; a TaskGroup lets these run concurrently instead of the
        // previous strictly-serial `await` loop. Results are re-sorted by
        // original index before building the DB — order doesn't matter for
        // correctness (`items` has no ordering guarantee consumed by the
        // client), but deterministic output keeps `feed.page.end`'s `ids`
        // field diffable across requests, same reasoning as the logging
        // above.
        let prefsSnapshot = await currentReaderPrefsSnapshot()
        var indexedRows: [(Int, TransferDatabaseBuilder.Row)] = []
        indexedRows.reserveCapacity(pagePairs.count)
        await withTaskGroup(of: (Int, TransferDatabaseBuilder.Row).self) { group in
            for (index, pair) in pagePairs.enumerated() {
                group.addTask {
                    let row = await self.transferRow(
                        for: pair,
                        library: library,
                        readerState: BookReaderState(
                            isReadLater: readLaterIDs.contains(pair.book.id),
                            isLiked: likedIDs.contains(pair.book.id),
                            isFinished: finishedIDs.contains(pair.book.id)
                        ),
                        readingProgress: progressByID[pair.book.id],
                        prefsSnapshot: prefsSnapshot
                    )
                    return (index, row)
                }
            }
            for await result in group {
                indexedRows.append(result)
            }
        }
        indexedRows.sort { $0.0 < $1.0 }
        let rows = indexedRows.map { $0.1 }

        LibraryFilterDebug.log("feed.sqlite.end", [
            "candidates": calibreIDs.count,
            "filtered": allPairs.count,
            "rows": rows.count
        ])

        let manifest = TransferDatabaseBuilder.ManifestRow(
            walkID: walkID,
            pageNumber: clampedPage,
            hasMore: hasMore,
            pageRowCount: rows.count,
            expectedTotalRowCount: allPairs.count
        )
        let wireVersion: Int32 = {
            if let requestedWireVersion, requestedWireVersion >= 2 {
                return requestedWireVersion
            }
            guard let comps = URLComponents(string: feedURL),
                  let raw = comps.queryItems?.first(where: { $0.name == "wire_version" })?.value,
                  let parsedVersion = Int32(raw), parsedVersion >= 2 else {
                return TransferDatabaseBuilder.wireFormatVersion
            }
            return parsedVersion
        }()
        return try await sqliteResponse(for: rows, manifest: manifest, wireVersion: wireVersion)
    }

    /// Manifest for the "no library open" / "nothing left after skip
    /// filtering" cases — a well-formed, single-page, zero-row walk rather
    /// than an error, mirroring the empty-rows contract these guards already
    /// had before pagination existed.
    private func emptySQLiteManifest() -> TransferDatabaseBuilder.ManifestRow {
        TransferDatabaseBuilder.ManifestRow(walkID: UUID().uuidString, pageNumber: 1, hasMore: false, pageRowCount: 0, expectedTotalRowCount: 0)
    }

    /// `BookState.totalReadPercent` for a batch of calibre IDs, keyed by
    /// calibre ID. Reads directly from AmbrosiaMetaDB.
    private func readingProgressByCalibreID(for calibreIDs: [Int]) async -> [Int: Double] {
        guard let metaDB, !calibreIDs.isEmpty else { return [:] }
        let states = await metaDB.bookStates(for: calibreIDs)
        return states.reduce(into: [Int: Double]()) { partial, pair in
            partial[pair.key] = pair.value.totalReadPercent
        }
    }

    /// Per-book reader-state flags needed to build one transfer-DB row.
    /// Grouped together (rather than three separate Bool parameters) since
    /// they're always looked up and passed together at the one call site.
    private struct BookReaderState {
        var isReadLater: Bool
        var isLiked: Bool
        var isFinished: Bool
    }

    /// Builds one `items` row. Field-for-field mirrors `buildJSONFeedItem`'s
    /// mapping (same source data: `CalibreBook`, `AO3MetadataRecord`,
    /// `AO3TagBuckets`, `anthologySeriesEntry`) so the two wire formats never
    /// silently disagree about what a given book's metadata is — the only
    /// difference is JSON arrays are Swift `[String]` there and
    /// pre-serialized JSON-text columns here (Wire Contract: `*_json`
    /// columns), since SQLite has no native array type.
    private func transferRow(for pair: FeedBookPair,
                             library: CalibreLibrary,
                             readerState: BookReaderState,
                             readingProgress: Double?,
                             prefsSnapshot: FeedReaderPrefsSnapshot? = nil) async -> TransferDatabaseBuilder.Row {
        let isReadLater = readerState.isReadLater
        let isLiked = readerState.isLiked
        let isFinished = readerState.isFinished
        let book = pair.book
        let ao3 = pair.ao3

        let summary = book.comment.map { HTMLStripper.strip($0) } ?? ""
        let contentHTML = await cachedMergedHTML(book: book, library: library, prefsSnapshot: prefsSnapshot)

        let datePublished: String?
        if let ao3Date = ao3?.publishedDate, !ao3Date.isEmpty {
            datePublished = FeedDateFormatter.iso8601DateString(from: ao3Date)
        } else if let calibreDate = book.publishedDate,
                  calibreDate > FeedDateFormatter.calibrePubdateSentinel {
            datePublished = FeedDateFormatter.iso8601DateString(from: calibreDate)
        } else {
            datePublished = nil
        }
        let dateModified = ao3?.updatedDate.flatMap { $0.isEmpty ? nil : FeedDateFormatter.iso8601DateString(from: $0) }

        let authors: [JSONFeedAuthor] = book.authors.map { name in
            let url = (book.authors.count == 1 && ao3?.authors.count == 1)
                ? ao3?.authors.first?.profileURL : nil
            return JSONFeedAuthor(name: name, url: url)
        }

        let buckets = AO3TagBuckets.from(tags: book.tags)
        var seenTags = Set<String>()
        var tags: [String] = []
        for tag in buckets.regular + (ao3?.additionalTags ?? []) where seenTags.insert(tag).inserted {
            tags.append(tag)
        }
        // Same dedup pass as buildJSONFeedItem, so this route's *_json
        // columns never silently disagree with the JSON Feed's _ambrosia
        // fields for the same book (see this function's doc comment).
        let fandoms       = dedupPreservingOrder(ao3?.fandoms.compactMap { $0.isEmpty ? nil : $0 } ?? [])
        let relationships = dedupPreservingOrder(ao3?.relationships.compactMap { $0.isEmpty ? nil : $0 } ?? [])
        let characters    = dedupPreservingOrder(ao3?.characters.compactMap { $0.isEmpty ? nil : $0 } ?? [])
        let categories    = dedupPreservingOrder(buckets.categories + (ao3?.categories ?? []))
        let warnings      = dedupPreservingOrder(buckets.warnings)
        let ratings       = AO3Rating.highest(among: book.tags).map { [$0.rawValue] } ?? []
        let anthologyEntry = anthologySeriesEntry(for: book, seriesEntries: pair.seriesEntries)
        let seriesEntries = ao3?.series.map { JSONFeedSeriesEntry(name: $0.name, index: $0.index, ao3ID: $0.ao3ID) } ?? []

        let compactEncoder = JSONEncoder()
        compactEncoder.outputFormatting = [.withoutEscapingSlashes]
        func json<T: Encodable>(_ value: T) -> String {
            (try? String(data: compactEncoder.encode(value), encoding: .utf8)) ?? "[]"
        }

        let collections = dedupPreservingOrder(ao3?.ao3Collections.compactMap { $0.isEmpty ? nil : $0 } ?? [])
        let additionalTags = dedupPreservingOrder(ao3?.additionalTags.compactMap { $0.isEmpty ? nil : $0 } ?? [])

        return TransferDatabaseBuilder.Row(
            calibreID: book.id,
            ao3WorkID: ao3?.workID.flatMap { $0.isEmpty ? nil : $0 },
            isAnthology: anthologyEntry != nil,
            ao3SeriesID: anthologyEntry?.ao3SeriesID,
            seriesName: anthologyEntry != nil && (anthologyEntry?.ao3SeriesID?.isEmpty ?? true) ? anthologyEntry?.seriesName : nil,
            url: ao3?.storyURL,
            title: book.displayTitle,
            contentHTML: contentHTML,
            summary: summary.isEmpty ? nil : summary,
            datePublished: datePublished,
            dateModified: dateModified,
            authorsJSON: json(authors),
            tagsJSON: json(tags),
            wordCount: ao3?.wordCount ?? book.wordCount,
            chapterCurrent: ao3?.chapterCurrent,
            chapterTotal: ao3?.chapterTotal,
            isComplete: ao3?.isComplete,
            fandomsJSON: json(fandoms),
            relationshipsJSON: json(relationships),
            charactersJSON: json(characters),
            ratingsJSON: json(ratings),
            warningsJSON: json(warnings),
            categoriesJSON: json(categories),
            seriesJSON: json(seriesEntries),
            isReadLater: isReadLater,
            isLiked: isLiked,
            isFinished: isFinished,
            readingProgress: readingProgress,
            ao3Language: ao3?.language.flatMap { $0.isEmpty ? nil : $0 },
            collectionsJSON: json(collections),
            kudos: ao3?.kudosCount ?? book.kudos,
            additionalTagsJSON: json(additionalTags),
            isRestricted: ao3?.isRestricted
        )
    }

    /// Writes `rows` to a fresh temp-file SQLite DB, LZFSE-compresses the
    /// file's raw bytes, and returns the HTTP response. Per the Wire
    /// Contract: no `Content-Encoding` header — LZFSE isn't a registered
    /// HTTP content-coding, so this is a deliberate route-specific payload
    /// contract, not content negotiation. A failed build/compress is a hard
    /// error (503) here, not a silent empty-body fallback, since a
    /// truncated/garbled `.sqlite` payload the client can't tell apart from a
    /// valid one is worse than an explicit failure.
    private func sqliteResponse(
        for rows: [TransferDatabaseBuilder.Row],
        manifest: TransferDatabaseBuilder.ManifestRow,
        wireVersion: Int32 = TransferDatabaseBuilder.wireFormatVersion
    ) async throws -> HTTPResponse {
        let compressed: Data? = await Task.detached(priority: .utility) {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("ambrosia-feed-transfer-\(UUID().uuidString).sqlite")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            do {
                try TransferDatabaseBuilder.build(
                    rows: rows,
                    manifest: manifest,
                    wireVersion: wireVersion,
                    at: tempURL
                )
                return try autoreleasepool {
                    let fileData = try Data(contentsOf: tempURL)
                    let nsData = fileData as NSData
                    return try nsData.compressed(using: .lzfse) as Data
                }
            } catch {
                #if DEBUG
                print("[LocalFeedServer] sqlite transfer build/compress failed: \(error)")
                #endif
                return nil
            }
        }.value

        guard let compressed else {
            return HTTPResponse(statusCode: .serviceUnavailable)
        }

        return HTTPResponse(
            statusCode: .ok,
            headers: [.contentType: "application/x-ambrosia-feed-transfer"],
            body: compressed
        )
    }

    // MARK: - §4 point 6: per-item HTML cache

    private func currentReaderPrefsSnapshot() async -> FeedReaderPrefsSnapshot {
        await MainActor.run {
            FeedReaderPrefsSnapshot(
                removeParagraphIndents: ReaderPreferences.shared.removeParagraphIndents,
                ao3Order: ReaderPreferences.shared.ao3WorkLayoutOrder
            )
        }
    }

    private func cachedMergedHTML(
        book: CalibreBook,
        library: CalibreLibrary,
        prefsSnapshot: FeedReaderPrefsSnapshot? = nil
    ) async -> String {
        guard let epubURL = book.epubURL(libraryRoot: library.root) else { return "" }
        let mtime = (try? epubURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantPast
        let resolvedPrefs: FeedReaderPrefsSnapshot
        if let prefsSnapshot {
            resolvedPrefs = prefsSnapshot
        } else {
            resolvedPrefs = await currentReaderPrefsSnapshot()
        }
        let cacheKey = HTMLCacheKey(
            calibreID: book.id,
            epubMtime: mtime,
            removeParagraphIndents: resolvedPrefs.removeParagraphIndents,
            ao3Order: resolvedPrefs.ao3Order
        )

        if let cached = htmlCache[cacheKey] {
            if let idx = htmlCacheOrder.firstIndex(of: cacheKey), idx != htmlCacheOrder.count - 1 {
                htmlCacheOrder.remove(at: idx)
                htmlCacheOrder.append(cacheKey)
            }
            return cached
        }
        if let inFlightTask = htmlInFlight[cacheKey] {
            return await inFlightTask.value ?? ""
        }

        let generation = cacheGeneration
        let parseTask = Task<String?, Never> {
            let result = await EPUBParseGovernor.shared.run {
                await Task.detached(priority: .utility) { () -> String? in
                    do {
                        var parser = EPUBParser(epubURL: epubURL)
                        try parser.parse()
                        return try parser.mergedHTML(
                            userCSS: "",
                            removeParagraphIndents: resolvedPrefs.removeParagraphIndents,
                            ao3Order: resolvedPrefs.ao3Order
                        )
                    } catch {
                        return nil
                    }
                }.value
            }
            return result.flatMap { $0 }
        }
        htmlInFlight[cacheKey] = parseTask
        let parsedHTML = await parseTask.value
        if generation == cacheGeneration {
            htmlInFlight.removeValue(forKey: cacheKey)
        }

        guard let html = parsedHTML else {
            return ""
        }
        guard generation == cacheGeneration else {
            return html
        }

        if let old = htmlCache.removeValue(forKey: cacheKey) {
            htmlCacheTotalBytes = max(0, htmlCacheTotalBytes - old.utf8.count)
            htmlCacheOrder.removeAll { $0 == cacheKey }
        }
        htmlCache[cacheKey] = html
        htmlCacheOrder.append(cacheKey)
        htmlCacheTotalBytes += html.utf8.count

        while htmlCacheTotalBytes > htmlCacheMaxBytes, !htmlCacheOrder.isEmpty {
            let evictKey = htmlCacheOrder.removeFirst()
            if let evicted = htmlCache.removeValue(forKey: evictKey) {
                htmlCacheTotalBytes = max(0, htmlCacheTotalBytes - evicted.utf8.count)
            }
        }

        return html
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
        case .critical:
            htmlCache.removeAll()
            htmlCacheOrder.removeAll()
            htmlCacheTotalBytes = 0
            feedUnitsCache.removeAll()
            sqliteWalkCache.removeAll()
            feedWalkAccumulators.removeAll()
        }
    }

    // MARK: - UI helpers (called from LibraryWindowController)

    /// Returns all collections. ManageFeedsView uses this for its picker;
    /// per-collection exclusion display is handled in the view using ReaderPreferences.
    func collectionList() async -> [(id: String, name: String)] {
        let rows = (try? await collectionStore?.collections()) ?? []
        return rows.map { ($0.id, $0.name) }
    }

    // MARK: - Helpers

    private func htmlEscape(_ string: String) -> String { xmlEscape(string) }
}
