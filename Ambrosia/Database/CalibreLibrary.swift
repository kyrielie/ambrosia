@preconcurrency import SQLite
import Foundation
import os

// MARK: - CalibreLibrary

/// Read-only query layer over Calibre's metadata.db.
/// All queries are synchronous — SQLite on a local file returns in <1ms.
/// One instance per open library; replaced wholesale when the user switches libraries.
///
/// Actor-isolated: all queries serialize automatically. See AmbrosiaMetaDB for the
/// equivalent pattern (Database/AmbrosiaMetaDB.swift).
actor CalibreLibrary {

    let root: URL                   // absolute path to the Calibre library folder
    /// Replaced by `reopenIfFileReplaced()` when Calibre swaps the file; the
    /// setter stays private so only this file can do that.
    internal private(set) var db: Connection
    /// `(st_dev, st_ino)` of `metadata.db` when `db` was opened. Read before
    /// opening so a replacement racing the open is caught on the next check.
    var dbIdentity: CalibreFileIdentity?

    // MARK: - AO3 metadata caches
    //
    // `AmbrosiaMetaDB` is the sole owner of ambrosia_meta.db (Invariant 10).
    // CalibreLibrary used to open its own read-only `Connection` to that file,
    // which violated that ownership boundary. These three caches are bulk-
    // fetched by `AmbrosiaMetaDB` and pushed in by `LibrarySession` (on open
    // and after AO3 extraction completes) via `updateAO3MetaCaches`. The
    // methods below read from these caches instead of querying a database.
    /// Compact 8-byte representation of `(published, updated)` YYYY-MM-DD strings.
    /// Zero indicates nil. Non-YMD timestamps fall back to `ao3DateOverflowCache`.
    struct CompactAO3DatePair: Sendable, Equatable {
        let publishedYMD: Int32
        let updatedYMD: Int32

        static func pack(_ raw: String?) -> Int32? {
            guard let raw else { return 0 }
            let utf8 = Array(raw.utf8)
            guard utf8.count == 10, utf8[4] == 45, utf8[7] == 45 else { return nil }
            func digit(_ byte: UInt8) -> Int32? {
                guard byte >= 48 && byte <= 57 else { return nil }
                return Int32(byte - 48)
            }
            guard let y1 = digit(utf8[0]), let y2 = digit(utf8[1]),
                  let y3 = digit(utf8[2]), let y4 = digit(utf8[3]),
                  let m1 = digit(utf8[5]), let m2 = digit(utf8[6]),
                  let d1 = digit(utf8[8]), let d2 = digit(utf8[9]) else {
                return nil
            }
            let year = y1 * 1000 + y2 * 100 + y3 * 10 + y4
            let month = m1 * 10 + m2
            let day = d1 * 10 + d2
            guard year > 0, (1...12).contains(month), (1...31).contains(day) else { return nil }
            return year * 10_000 + month * 100 + day
        }

        static func unpack(_ packed: Int32) -> String? {
            guard packed > 0 else { return nil }
            let year = packed / 10_000
            let month = (packed / 100) % 100
            let day = packed % 100
            return String(format: "%04d-%02d-%02d", year, month, day)
        }
    }

    var ao3WordCountCache: [Int: Int] = [:]
    var ao3KudosCache: [Int: Int] = [:]
    var ao3CompactDateCache: [Int: CompactAO3DatePair] = [:]
    var ao3DateOverflowCache: [Int: (published: String?, updated: String?)] = [:]
    var crossoverIDCache: Set<Int> = []
    var ao3NumericWorkIDCache: [Int: Int64] = [:]
    var ao3WorkIDOverflowCache: [Int: String] = [:]

    /// True after `.backgroundIdle`/`.critical` evicts the bulk AO3 lookup caches
    /// so `LibrarySession.rehydrateEvictedCachesIfNeeded()` can reload them on activation.
    private(set) var ao3MetaCachesEvicted: Bool = false

    /// Non-winning calibre IDs of any AO3-work duplicate group, computed via
    /// `DuplicateBookDetector` whenever `ao3NumericWorkIDCache`/`ao3CompactDateCache` are
    /// refreshed (see `updateAO3MetaCaches`). Consumed as
    /// `LibraryVisibilityPolicy.duplicateLoserIDs` when the "Deduplicate
    /// books" preference is on.
    var duplicateLoserIDCache: Set<Int> = []
    var anthologyIDCache: Set<Int>?
    var ao3PublisherIDCache: Set<Int>?

    // MARK: - Date formatters

    let isoWithFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    let isoWithoutFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    let ymdFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// In-memory cache for fast, nonisolated autocomplete suggestions across tags, authors, and series.
    nonisolated let suggestionStore = SuggestionStore()

    /// §6: Seeded random sort seed. Persisted per library so sort order stays
    /// stable across relaunches until the user explicitly requests a reshuffle.
    var randomSeed: UInt64
    let userDefaults: UserDefaults

    static func randomSeedKey(for root: URL) -> String {
        "randomSortSeed.\(libraryHash(for: root))"
    }

    init(root: URL, userDefaults: UserDefaults? = nil) throws {
        self.root = root
        let ud = userDefaults ?? (AppEnvironment.isRunningTests
            ? (UserDefaults(suiteName: "com.ambrosia.test-calibre-library") ?? .standard)
            : .standard)
        self.userDefaults = ud
        let key = Self.randomSeedKey(for: root)
        if let stored = ud.string(forKey: key).flatMap(UInt64.init), stored > 0 {
            self.randomSeed = stored
        } else {
            let initial = UInt64.random(in: 1 ... UInt64.max)
            self.randomSeed = initial
            ud.set(String(initial), forKey: key)
        }
        let dbPath = root.appendingPathComponent("metadata.db").path
        dbIdentity = CalibreFileIdentity.of(path: dbPath)
        db = try Self.openConnection(path: dbPath)
    }

    static let logger = Logger(subsystem: "com.kyrielie.ambrosia", category: "CalibreLibrary")

    /// Reads the set of relative book paths currently registered in `metadata.db`.
    /// Used by library folder scanners without opening raw SQLite connections in UI/App layers.
    static func existingBookPaths(in libraryRootURL: URL) throws -> Set<String> {
        let dbPath = libraryRootURL.appendingPathComponent("metadata.db").path
        let conn = try Connection(dbPath, readonly: true)
        conn.busyTimeout = 5.0
        var existingPaths = Set<String>()
        let stmt = try conn.prepare("SELECT path FROM books")
        while let row = try stmt.failableNext() {
            if let path = row[0] as? String {
                existingPaths.insert(path)
            }
        }
        return existingPaths
    }

    static func openConnection(path: String) throws -> Connection {
        let connection = try Connection(path, readonly: true)
        connection.busyTimeout = 5.0
        SQLiteRegexRegistration.register(on: connection)
        // Increase the page cache to 8 MB and keep temp tables in memory.
        // These are session-scoped PRAGMAs, safe on a read-only connection.
        try? connection.execute("PRAGMA cache_size = -8192")    // 8 MB page cache budget
        try? connection.execute("PRAGMA temp_store = MEMORY")
        return connection
    }

    /// Reopens the read-only connection when `metadata.db` was deleted and
    /// recreated (restore, copy over), the same file-identity check
    /// `CalibreFTSLibrary` makes. An open connection would keep reading the
    /// unlinked old file. Returns true only when a reopen happened; a failed
    /// reopen keeps the old connection and returns false, so the next call
    /// tries again. In-place writes by Calibre need no reopen: a new read
    /// transaction sees them.
    func reopenIfFileReplaced() -> Bool {
        let path = root.appendingPathComponent("metadata.db").path
        guard let current = CalibreFileIdentity.of(path: path), current != dbIdentity else { return false }
        guard let fresh = try? Self.openConnection(path: path) else { return false }
        db = fresh
        dbIdentity = current
        clearQueryCaches()
        suggestionStore.clearSnapshots()
        return true
    }

    /// Drops every cache derived from `metadata.db` contents. The AO3-derived
    /// maps are untouched; they come from `AmbrosiaMetaDB`.
    func clearQueryCaches() {
        pageCache.removeAll()
        countCache.removeAll()
        groupAwareCountCache.removeAll()
        anthologyIDCache = nil
        ao3PublisherIDCache = nil
        invalidateSortedIDs()
    }

    /// Called by `LibrarySession` whenever the AO3 metadata caches should be
    /// refreshed from `AmbrosiaMetaDB` (on library open and after extraction
    /// batches complete).
    func updateAO3MetaCaches(
        wordCounts: [Int: Int],
        kudos: [Int: Int],
        dates: [Int: (published: String?, updated: String?)],
        crossoverIDs: Set<Int>,
        workIDs: [Int: String]
    ) {
        ao3MetaCachesEvicted = false
        ao3WordCountCache = wordCounts
        ao3KudosCache = kudos
        var compactDates: [Int: CompactAO3DatePair] = [:]
        compactDates.reserveCapacity(dates.count)
        var overflowDates: [Int: (published: String?, updated: String?)] = [:]
        for (id, pair) in dates {
            if let pub = CompactAO3DatePair.pack(pair.published),
               let upd = CompactAO3DatePair.pack(pair.updated) {
                compactDates[id] = CompactAO3DatePair(publishedYMD: pub, updatedYMD: upd)
            } else {
                overflowDates[id] = pair
            }
        }
        ao3CompactDateCache = compactDates
        ao3DateOverflowCache = overflowDates
        crossoverIDCache = crossoverIDs
        var numericWorkIDs: [Int: Int64] = [:]
        numericWorkIDs.reserveCapacity(workIDs.count)
        var overflowWorkIDs: [Int: String] = [:]
        for (id, workID) in workIDs {
            if let num = Int64(workID), String(num) == workID {
                numericWorkIDs[id] = num
            } else {
                overflowWorkIDs[id] = workID
            }
        }
        ao3NumericWorkIDCache = numericWorkIDs
        ao3WorkIDOverflowCache = overflowWorkIDs
        duplicateLoserIDCache = DuplicateBookDetector.loserIDs(
            workIDs: workIDs,
            dates: dates,
            anthologyIDs: anthologyBookIDs(),
            wordCounts: wordCounts
        )
        // §Phase3: word-count-sorted pages and any page/count keyed on this
        // library's AO3 fields are now stale. Same actor reaching into its own
        // state, no version plumbing needed (see LRUCache note above pageCache).
        clearQueryCaches()
    }

    /// §6.2: last error from a search/count query, if any. Set by `bookCount(query:)`
    /// and the `bookCount(query:filter:)` sibling in FilterBuilder.swift on failure,
    /// cleared on the next successful call to either. Minimum-viable error surfacing
    /// (Phase 6.2 of the gap closure plan) — not a full `throws` refactor of the
    /// search/count path. Read cross-actor via `LibrarySession.refreshLastSearchError()`,
    /// since `CalibreLibrary` (an actor) cannot mutate `LibrarySession.lastError`
    /// (a `@MainActor` property) directly.
    var lastSearchError: String?

    /// §6.2: records a search/count failure. Actor-isolated call, safe to invoke
    /// from any method on this actor.
    func recordSearchError(_ message: String) {
        lastSearchError = message
    }

    /// §6.2: clears the last recorded search/count error, e.g. after a successful query.
    func clearSearchError() {
        lastSearchError = nil
    }

    // MARK: - §Phase3: Page/count result cache
    //
    // Declared at default (internal) visibility, NOT private: bookCount(query:filter:)
    // lives in an extension in FilterDrawer/FilterBuilder.swift, a different file,
    // and `private` here would make these invisible there.
    //
    // Invalidation:
    //  - Library switch/close: free, this whole actor instance is replaced.
    //  - Membership change (like/skip/read-later/collection/series sync): the
    //    caller passes the current visibility version and pinned collection
    //    version into cached methods below, so stale entries never match after
    //    a visibility change or a user-applied query snapshot change.
    //  - AO3 extraction batch completes: updateAO3MetaCaches(...) clears both
    //    caches directly (same actor, no version plumbing needed).
    //  - Random reshuffle: covered by randomSeed being part of the key.
    var pageCache: LRUCache<PageCacheKey, (page: [CalibreBook], hasMore: Bool)> = LRUCache(limit: 12)
    var countCache: LRUCache<CountCacheKey, Int> = LRUCache(limit: 48)
    var groupAwareCountCache: LRUCache<GroupAwareCountCacheKey, Int> = LRUCache(limit: 48)

    /// Full sorted id list per view (everything in `PageCacheKey` except the
    /// paging window), so paging within one view costs a slice plus
    /// `booksForIDs`, not a fresh materialize-and-sort. Each entry can hold
    /// tens of thousands of ints, so the capacity is deliberately small.
    /// Read through `get` so eviction is true LRU.
    var sortedIDsCache: LRUCache<SortedIDsCacheKey, [Int]> = LRUCache(limit: 3)
    var sortedIDsComputeCount: Int = 0
    /// Sorts currently being computed. A second same-key caller (for example a
    /// prefetch racing a page change) awaits the running task instead of
    /// starting another full sort. `groupAwareTitleSortedPage` suspends mid
    /// computation, so without this two callers can both run the whole sort.
    var sortedIDsInFlight: [SortedIDsCacheKey: Task<[Int], Never>] = [:]

    func trimCaches(level: CacheRegistry.MemoryPressureLevel) {
        switch level {
        case .warning:
            pageCache.removeAll()
            sortedIDsCache.removeAll()
            suggestionStore.clearSnapshots()
        case .backgroundIdle, .critical:
            pageCache.removeAll()
            countCache.removeAll()
            groupAwareCountCache.removeAll()
            sortedIDsCache.removeAll()
            suggestionStore.clearSnapshots()
            ao3WordCountCache.removeAll(keepingCapacity: false)
            ao3KudosCache.removeAll(keepingCapacity: false)
            ao3CompactDateCache.removeAll(keepingCapacity: false)
            ao3DateOverflowCache.removeAll(keepingCapacity: false)
            crossoverIDCache.removeAll(keepingCapacity: false)
            ao3NumericWorkIDCache.removeAll(keepingCapacity: false)
            ao3WorkIDOverflowCache.removeAll(keepingCapacity: false)
            duplicateLoserIDCache.removeAll(keepingCapacity: false)
            ao3MetaCachesEvicted = true
        }
        _ = try? db.execute("PRAGMA shrink_memory;")
    }
    /// Bumped on invalidation. A sort that started before the bump must not
    /// store its (stale) result into the cache.
    var sortedIDsGeneration = 0

    /// Drops every cached sorted list and forgets in-flight sorts. Callers
    /// already awaiting an in-flight task still receive its result for that
    /// one call, but it is not stored.
    func invalidateSortedIDs() {
        sortedIDsGeneration += 1
        sortedIDsCache.removeAll()
        for task in sortedIDsInFlight.values {
            task.cancel()
        }
        sortedIDsInFlight.removeAll()
    }

    // MARK: - Count

    /// Throwing total book count for callers that must distinguish SQLite errors from an empty library.
    func tryBookCount() throws -> Int {
        let rows = try db.prepare("SELECT COUNT(*) FROM books").map { $0 }
        return (rows.first?.first as? Int64).map(Int.init) ?? 0
    }

    /// Total books. Called once on open and refreshed after debounced search.
    func bookCount() -> Int {
        do {
            return try tryBookCount()
        } catch {
            Self.logger.error("Failed to query Calibre bookCount: \(error.localizedDescription, privacy: .public)")
            return 0
        }
    }

    /// Cheap change marker for `metadata.db` (see `LibraryFingerprint`). Nil when
    /// the aggregate query fails, which callers treat as "unknown, do not skip".
    /// `MAX(last_modified)` is probably unindexed in Calibre's schema, so this is
    /// one pass over `books`; it is signposted so Phase 0 can time it.
    func libraryFingerprint() -> LibraryFingerprint? {
        let signpost = LaunchSignposts.begin("fingerprint.compute")
        defer { LaunchSignposts.end("fingerprint.compute", signpost) }
        let path = root.appendingPathComponent("metadata.db").path
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let modified = (attributes?[.modificationDate] as? Date).map { Int($0.timeIntervalSince1970) } ?? 0
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        let sql = "SELECT COUNT(*), COALESCE(MAX(id), 0), COALESCE(MAX(last_modified), '') FROM books"
        guard let rows = try? db.prepare(sql).map({ $0 }), let row = rows.first,
              let count = row[0] as? Int64, let maxID = row[1] as? Int64 else { return nil }
        return LibraryFingerprint(fileModified: modified, fileSize: size, bookCount: Int(count),
                                  maxBookID: Int(maxID), maxLastModified: (row[2] as? String) ?? "")
    }

    /// Throwing book-ID scan for callers that must abort on SQLite failure instead of treating errors as empty.
    func tryAllBookIDs() throws -> [Int] {
        let rows = try db.prepare("SELECT id FROM books ORDER BY id").map { $0 }
        return rows.compactMap { row in
            if let value = row.first as? Int64 { return Int(value) }
            return row.first as? Int
        }
    }

    func allBookIDs() -> [Int] {
        do {
            return try tryAllBookIDs()
        } catch {
            Self.logger.error("Failed to query Calibre allBookIDs: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func allCalibreSeriesEntries() -> [SeriesCacheWriteInput] {
        calibreSeriesEntries(bookIDsAfter: nil, through: nil)
    }

    /// Calibre series memberships for books with `lower < id <= upper` (either
    /// bound optional). Chunked callers walk id windows so each actor hop is
    /// short and queued page fetches can run between them. Windowing by book id
    /// (not row count) never splits one book's memberships across two chunks.
    /// Ordered by book, then series name, so a book with several series keeps
    /// the same winner under insert-if-absent as the old global `s.name` order.
    func calibreSeriesEntries(bookIDsAfter lower: Int?, through upper: Int?) -> [SeriesCacheWriteInput] {
        var bounds = ""
        if let lower { bounds += " AND b.id > \(lower)" }
        if let upper { bounds += " AND b.id <= \(upper)" }
        let sql = """
        SELECT b.id, s.id, s.name, b.series_index
        FROM books b
        JOIN books_series_link bsl ON bsl.book = b.id
        JOIN series s ON s.id = bsl.series
        WHERE s.name IS NOT NULL AND TRIM(s.name) != ''\(bounds)
        ORDER BY b.id, s.name, b.series_index
        """
        let rows = (try? db.prepare(sql).map { $0 }) ?? []
        return rows.compactMap { row in
            guard let idBind = row[0] as? Int64,
                  let seriesIDBind = row[1] as? Int64,
                  let name = row[2] as? String else { return nil }
            // Calibre natively supports fractional series_index (unlike
            // series_cache.series_index, which is Int). A fractional value
            // here indicates unexpected/bad data for this library, not a
            // case to silently truncate (which would collide, e.g. 1.5 ->
            // 1, with book #1). Exclude only this series membership row —
            // the book still appears via any other valid membership or as a
            // standalone item. See Bug 3 decision log.
            let rawIndex: Double
            if let doubleValue = row[3] as? Double {
                rawIndex = doubleValue
            } else if let int64Value = row[3] as? Int64 {
                rawIndex = Double(int64Value)
            } else {
                rawIndex = 1
            }
            guard rawIndex.truncatingRemainder(dividingBy: 1) == 0 else {
                #if DEBUG
                print("[allCalibreSeriesEntries] DIAGNOSTIC fractional series_index: book=\(idBind) series=\(name) value=\(rawIndex)")
                #endif
                return nil
            }
            return SeriesCacheWriteInput(
                calibreID: Int(idBind),
                seriesName: name,
                seriesIndex: Int(rawIndex),
                ao3SeriesID: nil,
                isAnthology: false,
                calibreSeriesID: Int(seriesIDBind)
            )
        }
    }

    func anthologyBookIDs() -> Set<Int> {
        if let cached = anthologyIDCache {
            return cached
        }
        // Cheap SQL prefilter: loose, unanchored candidate net over the raw HTML
        // comment column, streamed row-by-row to avoid materializing large blobs.
        var result = Set<Int>()
        if let stmt = try? db.prepare(
            """
            SELECT book, text
            FROM comments
            WHERE LOWER(text) LIKE '%anthology%'
            """
        ) {
            defer { stmt.reset() }
            while let row = try? stmt.failableNext() {
                guard let text = row[1] as? String else { continue }
                let bookID: Int?
                if let value = row[0] as? Int64 { bookID = Int(value) } else { bookID = row[0] as? Int }
                guard let id = bookID else { continue }
                if AnthologyDetector.isAnthology(rawComment: text) {
                    result.insert(id)
                }
            }
        }
        anthologyIDCache = result
        return result
    }

    func ao3PublisherBookIDs() -> Set<Int> {
        if let cached = ao3PublisherIDCache {
            return cached
        }
        let sql = """
        SELECT bpl.book
        FROM books_publishers_link bpl
        JOIN publishers p ON p.id = bpl.publisher
        WHERE TRIM(p.name) = 'Archive of Our Own'
        """
        var result = Set<Int>()
        if let stmt = try? db.prepare(sql) {
            defer { stmt.reset() }
            while let row = try? stmt.failableNext() {
                if let value = row[0] as? Int64 {
                    result.insert(Int(value))
                } else if let value = row[0] as? Int {
                    result.insert(value)
                }
            }
        }
        ao3PublisherIDCache = result
        return result
    }

    // MARK: - §6: Crossover book IDs
    //
    // A "crossover" is any work tagged with more than one fandom in ao3_metadata.
    // We inspect fandoms_json (a JSON array) — if it decodes to an array with count > 1
    // the book is a crossover. We use SQLite's JSON1 extension: json_array_length().
    // If JSON1 is unavailable (should not happen on macOS 14+) we fall back to an
    // in-memory scan of all IDs and return empty so filtering is a no-op rather than crash.
    func crossoverBookIDs() -> Set<Int> {
        crossoverIDCache
    }

    /// Non-winning calibre IDs of any AO3-work duplicate group. See
    /// `DuplicateBookDetector` and `duplicateLoserIDCache` above.
    func duplicateLoserBookIDs() -> Set<Int> {
        duplicateLoserIDCache
    }

    // MARK: - §6: Seeded random sort helpers

    /// Replace the current random seed, producing a new shuffle order.
    func reshuffleRandom() {
        let next = UInt64.random(in: 1 ... UInt64.max)
        randomSeed = next
        userDefaults.set(String(next), forKey: Self.randomSeedKey(for: root))
    }

    static func splitmix64(_ value: UInt64) -> UInt64 {
        var hash = value &+ 0x9E3779B97F4A7C15
        hash = (hash ^ (hash >> 30)) &* 0xBF58476D1CE4E5B9
        hash = (hash ^ (hash >> 27)) &* 0x94D049BB133111EB
        return hash ^ (hash >> 31)
    }

    /// Sort an array of calibre IDs using deterministic per-ID `splitmix64` hashing.
    /// Guarantees subset invariance and input-order invariance for a given `randomSeed`.
    func sortedRandomly(_ ids: [Int]) -> [Int] {
        let seed = randomSeed
        return ids.sorted { lhs, rhs in
            let hL = Self.splitmix64(seed ^ UInt64(bitPattern: Int64(lhs)))
            let hR = Self.splitmix64(seed ^ UInt64(bitPattern: Int64(rhs)))
            return hL != hR ? hL < hR : lhs < rhs
        }
    }

    // MARK: - §6: orderByClause — updated with new sort cases
    // ao3Published / ao3Updated: sort is resolved in-memory post-fetch via sortedByAO3Date.
    // SQL only needs a stable title-order baseline here; the cross-database JOIN that was
    // previously attempted here against ao3_metadata was always invalid (ao3_metadata lives
    // in ambrosia_meta.db, not metadata.db) and caused fetchBooksInternal to throw, returning [].
    //
    // Every case ends with `, b.id ASC` (book id is unique and already indexed) so ties on
    // the primary sort key -- e.g. two books sharing a title, the same kudos count, or the
    // same series_index -- resolve to a fixed order. Without this, a JSON feed's next_url
    // pagination re-runs this full query from scratch on every page; SQLite doesn't guarantee
    // tied rows come back in the same relative order across separate executions of the same
    // query, so the page boundaries computed by paginate(_:page:maxBooksPerPage:) could shift
    // between page N and page N+1 of the same refresh, letting a book fall into the gap
    // between two pages (never returned in any page) or appear in two different pages.
    func orderByClause(sort: SortField, direction: String) -> String {
        switch sort {
        case .title:
            return "b.title \(direction), b.id ASC"
        case .author:
            return "MIN(a.sort) \(direction), b.title ASC, b.id ASC"
        case .wordCount:
            // Word-count sort is resolved entirely in Swift via wordCountSortedPage.
            // SQL only needs a stable baseline order here.
            return "b.title \(direction), b.id ASC"
        case .kudos:
            return "b.title \(direction), b.id ASC"
        case .published, .updated:
            return "b.pubdate \(direction), b.id ASC"
        case .random:
            // Seeded random is handled post-fetch in the caller (sortedRandomly).
            return "b.title ASC, b.id ASC"
        case .relevance:
            // Relevance sort is resolved in Swift via relevanceSortedPage.
            // SQL only needs a stable baseline order here.
            return "b.title \(direction), b.id ASC"
        }
    }

    /// Returns whether this library has any cached kudos counts.
    var hasKudosData: Bool {
        !ao3KudosCache.isEmpty
    }

    /// Returns calibre IDs mapped to the requested AO3 work ID, checking the
    /// compact `Int64` cache first and the string overflow cache for non-numeric IDs.
    func ao3WorkIDEntries(matching workID: String) -> [Int: String] {
        var result: [Int: String] = [:]
        if let num = Int64(workID), String(num) == workID {
            for (calibreID, cachedNum) in ao3NumericWorkIDCache where cachedNum == num {
                result[calibreID] = workID
            }
        }
        for (calibreID, cachedWorkID) in ao3WorkIDOverflowCache where cachedWorkID == workID {
            result[calibreID] = cachedWorkID
        }
        return result
    }

    // MARK: - §6: Bulk AO3 word-count fallback
    //
    // Bulk-fetches word_count values via the cached ao3WordCountCache, which
    // is bulk-fetched by AmbrosiaMetaDB and pushed in by LibrarySession.
    func fallbackWordCounts(ids: [Int]) -> [Int: Int] {
        guard !ids.isEmpty else { return [:] }
        return ao3WordCounts(ids: ids)
    }

    func ao3WordCounts(ids: [Int]) -> [Int: Int] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: Int] = [:]
        result.reserveCapacity(ids.count)
        for id in ids {
            if let val = ao3WordCountCache[id] { result[id] = val }
        }
        return result
    }

}
