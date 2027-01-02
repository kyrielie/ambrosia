import CryptoKit
import Foundation
import os
@preconcurrency import SQLite

struct ReadingHistoryEntry: Identifiable, Hashable, Sendable {
    let id: Int64
    let calibreID: Int
    let sessionStart: Date
    let sessionEnd: Date
    let wordsRead: Int?
    let percentStart: Double?
    let percentEnd: Double?
    let fandoms: [String]
    let categories: [String]
}

enum MetaDBError: LocalizedError {
    case applicationSupportUnavailable

    var errorDescription: String? {
        switch self {
        case .applicationSupportUnavailable:
            return "Could not locate the Application Support directory."
        }
    }
}

func libraryHash(for libraryURL: URL) -> String {
    let resolved = libraryURL.resolvingSymlinksInPath().path
    let digest = SHA256.hash(data: Data(resolved.utf8))
    return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
}

enum MetaDBMutation: Sendable, Equatable {
    case annotationsDidChange
    case readingGoalDidChange
}

actor AmbrosiaMetaDB {
    private var onMutation: (@Sendable (MetaDBMutation) -> Void)?

    func setMutationHandler(_ handler: (@Sendable (MetaDBMutation) -> Void)?) {
        onMutation = handler
    }

    func notifyMutation(_ mutation: MetaDBMutation) {
        onMutation?(mutation)
    }
    let libraryHash: String
    let databaseURL: URL
    private static let logger = Logger(subsystem: "com.kyrielie.ambrosia", category: "AmbrosiaMetaDB")

    /// Write connection -- holds the WAL writer lock during transactions.
    let db: Connection
    /// Dedicated read-only WAL actor so read-only queries execute concurrently
    /// with write transactions on `AmbrosiaMetaDB`.
    nonisolated let reader: AmbrosiaMetaDBReader
    let isoFormatter = ISO8601DateFormatter()

    // MARK: - Per-ID / per-key caches
    //
    // AmbrosiaMetaDB is the sole owner of ambrosia_meta.db reads and writes
    // (Invariant 10); these caches live here rather than in a view-level
    // cache so both LibraryRootView and EmailLibraryViewController share a
    // single source of truth. Keyed per-row (by calibreID, or by series
    // key), not by the requested ID *set* — callers' page-ID-set and
    // all-series-ID-set requests overlap heavily but are rarely identical,
    // so a set-keyed cache (like CalibreLibrary.PageCacheKey) would rarely
    // hit. Every write site that touches ao3_metadata,
    // ao3_extraction_diagnostics, or series_cache must
    // evict the corresponding entries below.
    var ao3MetadataCache = LRUCache<Int, AO3MetadataRecord>(limit: 400)

    /// Incremented every time `book_tags` is rewritten for a book. `writeBookTags`
    /// is the only writer of that table. Part of the filter-result and rule-match
    /// cache keys, so cached tag results do not survive an extraction pass that
    /// changed the tags they were computed from.
    var bookTagsRevision: Int = 0
    var visibilityInputsRevision: Int = 0

    func bumpVisibilityInputsRevision(persist: Bool = true) {
        visibilityInputsRevision &+= 1
        if persist {
            persistVisibilityInputsRevision()
        }
    }

    func persistVisibilityInputsRevision() {
        do {
            try setLibraryState(LibraryStateKey.visibilityInputsRevision, String(visibilityInputsRevision))
        } catch {
            Self.logger.error("Failed to persist visibilityInputsRevision: \(error.localizedDescription, privacy: .public)")
        }
    }
    var lastSyncedTagCanonicalRevision: Int = 0
    var ao3DiagnosticsCache = LRUCache<Int, AO3ExtractionDiagnostic>(limit: 250)
    var seriesEntriesCache = LRUCache<Int, [SeriesCacheEntry]>(limit: 500)
    var seriesEntriesByKeyCache = LRUCache<String, [SeriesCacheEntry]>(limit: 250)
    var singletonWarningsCache = LRUCache<Int, [SingletonSeriesWarning]>(limit: 500)
    var hasSeriesFlagsCache: Bool?
    var bookStateCache = LRUCache<Int, BookState>(limit: 500)

    struct ListedNameIndexCache {
        var revision: Int
        var level0: [String: Set<String>]
        var level1: [String: Set<String>]
    }

    var listedNameIndices: [ListedRole: ListedNameIndexCache] = [:]
    var listedRoleCoverageCache: [ListedRole: (revision: Int, ids: Set<Int>)] = [:]
    var rawRelationshipCountsCache: (revision: Int, counts: [Int: Int])?
    var variantRelationshipCountsCache: (revision: Int, seedIdentity: String, counts: [Int: Int])?

    init(libraryURL: URL) throws {
        self.libraryHash = Ambrosia.libraryHash(for: libraryURL)
        let dir = try Self.databaseDirectory(for: libraryHash)
        self.databaseURL = dir.appendingPathComponent("ambrosia_meta.db")
        let writePath = databaseURL.path
        self.db = try Connection(writePath)
        db.busyTimeout = 5.0
        SQLiteRegexRegistration.register(on: db)
        // WAL mode: readers never block writers and writers never block readers.
        // Must be set on the write connection before migrations run and before readDB opens.
        try db.execute("PRAGMA journal_mode = WAL")
        try db.execute("PRAGMA synchronous = NORMAL")
        // Pass 3 / D2: Enable memory-mapped I/O on ambrosia_meta.db only (256 MB cap).
        try? db.execute("PRAGMA mmap_size = 268435456")
        #if DEBUG
        if let currentMmapSize = try? db.scalar("PRAGMA mmap_size") as? Int64 {
            AmbrosiaLog.debug("[AmbrosiaMetaDB] PRAGMA mmap_size = \(currentMmapSize)")
        }
        #endif
        try Self.runMigrations(db: db)
        do {
            try db.run("INSERT OR REPLACE INTO library_state (key, value) VALUES (?, ?)", ["library_path", libraryURL.path])
        } catch {
            Self.logger.error("Failed to record library_path in library_state: \(error.localizedDescription, privacy: .public)")
        }
        if let savedRevision = try? db.scalar(
            "SELECT value FROM library_state WHERE key = ?",
            [LibraryStateKey.visibilityInputsRevision]
        ) as? String, let parsedRevision = Int(savedRevision) {
            self.visibilityInputsRevision = parsedRevision
        }
        self.reader = try AmbrosiaMetaDBReader(databasePath: writePath)
    }

    private static let baseDirectoryOverrideLock = OSAllocatedUnfairLock<URL?>(initialState: nil)

    public static var baseDirectoryOverride: URL? {
        get { baseDirectoryOverrideLock.withLock { $0 } }
        set { baseDirectoryOverrideLock.withLock { $0 = newValue } }
    }

    static func librariesBaseDirectory() throws -> URL {
        if let baseDirectoryOverride {
            try FileManager.default.createDirectory(at: baseDirectoryOverride, withIntermediateDirectories: true)
            return baseDirectoryOverride
        }
        if AppEnvironment.isRunningTests {
            let testDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("AmbrosiaTestSupport", isDirectory: true)
                .appendingPathComponent("libraries", isDirectory: true)
            try FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
            return testDir
        }
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw MetaDBError.applicationSupportUnavailable
        }
        let dir = support.appendingPathComponent("Ambrosia").appendingPathComponent("libraries")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func databaseDirectory(for hash: String) throws -> URL {
        let dir = try librariesBaseDirectory().appendingPathComponent(hash)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Scans the production libraries directory and cleans up any orphaned database directories
    /// that were created by tests or belong to non-existent temporary libraries.
    static func pruneStaleTestDatabases(force: Bool = false) {
        // Release builds must never delete unregistered directories under libraries/.
        #if !DEBUG
        _ = force
        return
        #else
        guard !AppEnvironment.isRunningTests || force else { return }
        guard let base = try? librariesBaseDirectory() else { return }
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { return }

        var knownHashes = Set(LibraryIndexManager.shared.entries().map(\.hash))
        for path in LibraryRegistry.shared.knownPaths {
            knownHashes.insert(Ambrosia.libraryHash(for: URL(fileURLWithPath: path)))
        }

        for dir in contents {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let folderName = dir.lastPathComponent
            guard folderName != "index.json" else { continue }

            let isRegistered = knownHashes.contains(folderName)
            let dbFile = dir.appendingPathComponent("ambrosia_meta.db")
            guard fm.fileExists(atPath: dbFile.path) else {
                if !isRegistered {
                    try? fm.removeItem(at: dir)
                }
                continue
            }

            // Only prune confirmed test-library databases; never delete unregistered
            // user databases on transient read-only open errors or moved local folders.
            let shouldPrune: Bool = autoreleasepool {
                guard let db = try? Connection(dbFile.path, readonly: true) else {
                    return false
                }
                let pathVal = (try? db.scalar("SELECT value FROM library_state WHERE key = 'library_path'")) as? String
                if let pathVal {
                    let libURL = URL(fileURLWithPath: pathVal)
                    if AppEnvironment.isTestLibraryURL(libURL) {
                        return true
                    }
                    return false
                }

                // Check diagnostics table for any test EPUB paths, safely verifying table existence first
                let hasDiagnostics = (try? db.scalar("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'ao3_extraction_diagnostics'")) != nil
                if hasDiagnostics {
                    let epubPath = (try? db.scalar("SELECT epub_path FROM ao3_extraction_diagnostics WHERE epub_path IS NOT NULL LIMIT 1")) as? String
                    if let epubPath, AppEnvironment.isTestLibraryURL(URL(fileURLWithPath: epubPath)) {
                        return true
                    }
                }
                return false
            }

            if shouldPrune {
                try? fm.removeItem(at: dir)
            }
        }
        #endif
    }

    func clearAO3TagSynonymCacheAndReloadSeeds() throws {
        AO3TagSeedDatabaseConfig.shared.refreshValidation()
        try transaction {
            try run("DELETE FROM tag_canonical_map")
            try removeLibraryState(LibraryStateKey.tagCanonicalSeedIdentity)
        }
        lastSyncedTagCanonicalRevision = -1
        variantRelationshipCountsCache = nil
        bumpVisibilityInputsRevision()
    }

    func ao3TagSeedCounts() throws -> AO3TagSeedDatabaseConfig.Counts {
        if let url = AO3TagSeedDatabaseConfig.shared.validDatabaseURLIfEnabled() {
            return try AO3TagSeedDatabaseConfig.counts(url: url)
        }
        return AO3TagSeedDatabaseConfig.Counts(canonicalTags: 0, synonyms: 0, hierarchyEdges: 0, subtagSections: 0)
    }

    /// Synchronizes `tag_canonical_map` with the configured seed database if needed.
    ///
    /// If seeds are disabled or unconfigured, clears the map and sets marker to `"off"`.
    /// If seeds are enabled and valid, synchronizes synonyms and canonicals for all distinct
    /// tag names present in `book_tags`.
    /// Returns true if a re-synchronization was executed, false if already up-to-date.
    @discardableResult
    func syncTagCanonicalMapIfNeeded(seedURL: URL? = nil, explicitIdentity: String? = nil) throws -> Bool {
        let isConfigEnabled = AO3TagSeedDatabaseConfig.shared.isEnabled
        let resolvedURL = seedURL ?? (isConfigEnabled ? AO3TagSeedDatabaseConfig.shared.validDatabaseURLIfEnabled() : nil)
        let targetIdentity: String
        if let explicit = explicitIdentity {
            targetIdentity = explicit
        } else if let validURL = resolvedURL {
            targetIdentity = (try? AO3TagSeedDatabaseConfig.identity(for: validURL)) ?? "off"
        } else {
            targetIdentity = "off"
        }

        let currentMarker = libraryState(LibraryStateKey.tagCanonicalSeedIdentity)
        if currentMarker == targetIdentity && lastSyncedTagCanonicalRevision == bookTagsRevision {
            return false
        }

        guard targetIdentity != "off", let validURL = resolvedURL else {
            try db.transaction {
                try run("DELETE FROM tag_canonical_map")
                try setLibraryState(LibraryStateKey.tagCanonicalSeedIdentity, "off")
            }
            lastSyncedTagCanonicalRevision = bookTagsRevision
            bumpVisibilityInputsRevision()
            return true
        }

        // Collect distinct library tags and query the external seed database strictly read-only.
        var tagsByLower: [String: [String]] = [:]
        let libTagsStmt = try db.prepare("SELECT DISTINCT tag_name FROM book_tags")
        defer { libTagsStmt.reset() }
        while let row = try libTagsStmt.failableNext() {
            if let tagName = row[0] as? String {
                tagsByLower[tagName.lowercased(), default: []].append(tagName)
            }
        }

        var canonicalByLower: [String: String] = [:]
        if !tagsByLower.isEmpty {
            let seedConn = try Connection(validURL.path, readonly: true)
            seedConn.busyTimeout = 5.0
            let lowerList = Array(tagsByLower.keys)
            let chunkSize = 5000
            let synStmt = try seedConn.prepare("""
                SELECT LOWER(s.synonym), c.name
                FROM tag_synonyms s
                JOIN canonical_tags c ON c.id = s.canonical_id
                WHERE LOWER(s.synonym) IN (SELECT value FROM json_each(?))
            """)
            let canonStmt = try seedConn.prepare("""
                SELECT LOWER(c.name), c.name
                FROM canonical_tags c
                WHERE LOWER(c.name) IN (SELECT value FROM json_each(?))
            """)
            var offset = 0
            while offset < lowerList.count {
                let end = min(offset + chunkSize, lowerList.count)
                let slice = Array(lowerList[offset..<end])
                let jsonData = try JSONSerialization.data(withJSONObject: slice)
                let jsonString = String(data: jsonData, encoding: .utf8) ?? "[]"

                _ = synStmt.bind([jsonString])
                while let row = try synStmt.failableNext() {
                    if let synLower = row[0] as? String, let canonical = row[1] as? String {
                        canonicalByLower[synLower] = canonical
                    }
                }
                synStmt.reset()

                _ = canonStmt.bind([jsonString])
                while let row = try canonStmt.failableNext() {
                    if let canonLower = row[0] as? String, let canonical = row[1] as? String {
                        canonicalByLower[canonLower] = canonical
                    }
                }
                canonStmt.reset()
                offset = end
            }
        }

        try db.transaction {
            try db.execute("DELETE FROM tag_canonical_map;")
            let insertStmt = try db.prepare(
                "INSERT OR REPLACE INTO tag_canonical_map (tag_name, canonical_name) VALUES (?, ?)"
            )
            for (lower, canonicalName) in canonicalByLower {
                for originalTag in tagsByLower[lower] ?? [] {
                    try insertStmt.run(originalTag, canonicalName)
                }
            }
            try setLibraryState(LibraryStateKey.tagCanonicalSeedIdentity, targetIdentity)
        }

        lastSyncedTagCanonicalRevision = bookTagsRevision
        bumpVisibilityInputsRevision()
        return true
    }

    func vacuumAndCheckpoint() throws {
        try run("PRAGMA wal_checkpoint(TRUNCATE);")
        try run("VACUUM;")
        try run("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    func run(_ sql: String, _ bindings: [Binding?] = []) throws {
        try db.run(sql, bindings)
    }

    func prepare(_ sql: String, _ bindings: [Binding?] = []) throws -> [[Binding?]] {
        let stmt = try db.prepare(sql, bindings)
        defer { stmt.reset() }
        var rows: [[Binding?]] = []
        while let row = try stmt.failableNext() {
            rows.append(row)
        }
        return rows
    }

    func scalar(_ sql: String, _ bindings: [Binding?] = []) throws -> Binding? {
        try db.scalar(sql, bindings)
    }

    // MARK: - library_state

    func libraryState(_ key: String) -> String? {
        guard let rows = try? prepare("SELECT value FROM library_state WHERE key = ?", [key]),
              let first = rows.first else { return nil }
        return first.first as? String
    }

    func setLibraryState(_ key: String, _ value: String) throws {
        try db.run(
            """
            INSERT INTO library_state (key, value) VALUES (?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """,
            [key, value]
        )
    }

    func removeLibraryState(_ key: String) throws {
        try db.run("DELETE FROM library_state WHERE key = ?", [key])
    }

    /// Bumped every time a write rewrites a book's `series_cache` rows. A series
    /// seed that began at count N may only record itself as complete if the count
    /// is still N when it finishes (see `markSeriesSeeded`).
    var seriesRewriteCount = 0

    /// Called by every write that replaces a book's `series_cache` rows. Drops
    /// the seed marker so the next launch re-seeds the Calibre fallback rows
    /// that rewrite removed.
    func invalidateSeriesSeedMarker() throws {
        seriesRewriteCount &+= 1
        try db.run("DELETE FROM library_state WHERE key = ?", [LibraryStateKey.seriesSeedFingerprint])
    }

    /// Records that the Calibre series seed completed for `fingerprint`, unless a
    /// series-rewriting write landed since the seed started. Runs on the actor
    /// with no suspension, so the check and the write are atomic. Returns whether
    /// it was recorded.
    @discardableResult
    func markSeriesSeeded(_ fingerprint: LibraryFingerprint, ifRewriteCountIs expected: Int) throws -> Bool {
        guard seriesRewriteCount == expected else { return false }
        try setLibraryState(LibraryStateKey.seriesSeedFingerprint, fingerprint.encoded())
        return true
    }

    func transaction(
        _ mode: Connection.TransactionMode = .immediate,
        _ block: () throws -> Void
    ) throws {
        try db.transaction(mode, block: block)
    }

    /// Variant that passes `self` into the block so callers (e.g. CollectionStore)
    /// can issue writes inside a transaction without extra actor hops.
    /// The closure is isolated to `self` so it may call actor-isolated methods directly.
    func transaction(
        _ mode: Connection.TransactionMode = .immediate,
        _ block: @Sendable (isolated AmbrosiaMetaDB) throws -> Void
    ) throws {
        try db.transaction(mode) { try block(self) }
    }

    static func decodeAnnotationColorKey(rawKey: String?, legacyHex: String?) -> AnnotationColor {
        if let rawKey, let key = AnnotationColor(rawValue: rawKey) {
            return key
        }
        return AnnotationColor(legacyHex: legacyHex)
    }

    static let annotationSelectColumns = """
        id, calibre_id, spine_index, start_char, end_char, selected_text,
        note, color_hex, created_at, color_key,
        spine_href, quote_prefix, quote_suffix, chapter_title,
        needs_reanchor, last_reanchored_at, orphaned_at,
        has_highlight, original_text, replacement_text, updated_at
        """

    static func decodeAnnotationRow(
        _ row: Statement.Element,
        iso: ISO8601DateFormatter
    ) -> (annotation: Annotation, calibreID: Int)? {
        guard let idString = row[metaSafe: 0] as? String,
              let id = UUID(uuidString: idString),
              let calibreID = row.int(at: 1),
              let spine = row.int(at: 2),
              let start = row.int(at: 3),
              let end = row.int(at: 4),
              let selectedText = row[metaSafe: 5] as? String,
              let createdStr = row[metaSafe: 8] as? String else { return nil }

        let hex = (row[metaSafe: 7] as? String) ?? "#FFD60A"
        let key = decodeAnnotationColorKey(rawKey: row[metaSafe: 9] as? String, legacyHex: hex)
        let createdDate = iso.date(from: createdStr) ?? Date()
        let updatedDate = (row[metaSafe: 20] as? String).flatMap { iso.date(from: $0) } ?? createdDate
        let originalText = row[metaSafe: 18] as? String
        let hasHighlight = (row.int(at: 17) ?? 1) != 0 || originalText == nil

        let annotation = Annotation(
            id: id,
            spineIndex: spine,
            spineHref: (row[metaSafe: 10] as? String) ?? "",
            startChar: start,
            endChar: end,
            selectedText: selectedText,
            quotePrefix: (row[metaSafe: 11] as? String) ?? "",
            quoteSuffix: (row[metaSafe: 12] as? String) ?? "",
            chapterTitle: row[metaSafe: 13] as? String,
            note: row[metaSafe: 6] as? String,
            colorKey: key,
            colorHex: hex,
            hasHighlight: hasHighlight,
            originalText: originalText,
            replacementText: row[metaSafe: 19] as? String,
            needsReanchor: (row.int(at: 14) ?? 0) != 0,
            lastReanchoredAt: (row[metaSafe: 15] as? String).flatMap { iso.date(from: $0) },
            orphanedAt: (row[metaSafe: 16] as? String).flatMap { iso.date(from: $0) },
            createdDate: createdDate,
            updatedAt: updatedDate
        )
        return (annotation, calibreID)
    }

    /// Trims in-memory LRU caches and SQLite page caches in response to system memory pressure.
    func trimCaches(aggressive: Bool) {
        if aggressive {
            ao3MetadataCache.removeAll()
            ao3DiagnosticsCache.removeAll()
            seriesEntriesCache.removeAll()
            seriesEntriesByKeyCache.removeAll()
            singletonWarningsCache.removeAll()
            bookStateCache.removeAll()
            listedNameIndices.removeAll()
            listedRoleCoverageCache.removeAll()
            rawRelationshipCountsCache = nil
            variantRelationshipCountsCache = nil
        } else {
            ao3MetadataCache.trim(toFraction: 0.5)
            ao3DiagnosticsCache.trim(toFraction: 0.5)
            seriesEntriesCache.trim(toFraction: 0.5)
            seriesEntriesByKeyCache.trim(toFraction: 0.5)
            singletonWarningsCache.trim(toFraction: 0.5)
            bookStateCache.trim(toFraction: 0.5)
        }
        _ = try? db.execute("PRAGMA shrink_memory;")
        let readerActor = self.reader
        Task { await readerActor.shrinkMemory() }
    }
}

extension Array {
    subscript(metaSafe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

extension Array where Element == Binding? {
    func int(at index: Int) -> Int? {
        if let value = self[metaSafe: index] as? Int64 { return Int(value) }
        return self[metaSafe: index] as? Int
    }

    func int64(at index: Int) -> Int64? {
        if let value = self[metaSafe: index] as? Int64 { return value }
        if let value = self[metaSafe: index] as? Int { return Int64(value) }
        return nil
    }

    func double(at index: Int) -> Double? {
        if let value = self[metaSafe: index] as? Double { return value }
        if let value = self[metaSafe: index] as? Int64 { return Double(value) }
        if let value = self[metaSafe: index] as? Int { return Double(value) }
        return nil
    }

    func binding(at index: Int) -> Binding? {
        guard indices.contains(index) else { return nil }
        return self[index]
    }
}

// MARK: - Shared JSON Column Decoding

extension AmbrosiaMetaDB {
    nonisolated static func decodeJSON<T: Decodable>(
        _ type: T.Type,
        from value: Binding?,
        decoder: JSONDecoder = JSONDecoder()
    ) -> T? {
        guard let string = value as? String,
              let data = string.data(using: .utf8) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }

    nonisolated static func decodeStrings(
        from value: Binding?,
        decoder: JSONDecoder = JSONDecoder()
    ) -> [String] {
        decodeJSON([String].self, from: value, decoder: decoder) ?? []
    }

    nonisolated static func decodeStrings(
        from string: String?,
        decoder: JSONDecoder = JSONDecoder()
    ) -> [String] {
        guard let string, let data = string.data(using: .utf8) else { return [] }
        return (try? decoder.decode([String].self, from: data)) ?? []
    }
}
