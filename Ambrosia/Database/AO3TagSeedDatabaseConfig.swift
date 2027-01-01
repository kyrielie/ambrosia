import Foundation
import Observation
@preconcurrency import SQLite

@Observable
final class AO3TagSeedDatabaseConfig: @unchecked Sendable {
    static let shared = AO3TagSeedDatabaseConfig()

    struct Counts: Equatable, Sendable {
        let canonicalTags: Int
        let synonyms: Int
        let hierarchyEdges: Int
        let subtagSections: Int
    }

    enum ValidationStatus: Equatable, Sendable {
        case disabled
        case notConfigured
        case valid(Counts)
        case invalid(String)
    }

    enum SeedError: LocalizedError, Equatable, Sendable {
        case fileNotFound(String)
        case unreadableFile(String)
        case notADatabase(String)
        case missingTables([String])
        case openFailed(String)

        var errorDescription: String? {
            switch self {
            case .fileNotFound(let name):
                return "Tag synonym database \"\(name)\" could not be found. Choose a new file or reconnect the drive."
            case .unreadableFile(let name):
                return "Ambrosia does not have permission to read \"\(name)\". Check file permissions or choose another copy."
            case .notADatabase(let name):
                return "\"\(name)\" is not a valid SQLite tag synonym database. Choose a valid AO3 tag synonym database file."
            case .missingTables(let tables):
                return "Tag synonym database is missing required tables (\(tables.joined(separator: ", "))). Choose a valid AO3 tag synonym database."
            case .openFailed(let detail):
                return "Could not open the tag synonym database: \(detail)"
            }
        }
    }

    private enum Keys {
        static let enabled = "ao3TagSeedDatabase.enabled"
        static let path = "ao3TagSeedDatabase.path"
    }

    private let readLock = NSRecursiveLock()
    private var cachedReadDB: (path: String, conn: Connection)?
    @ObservationIgnored private var cachedValidIdentity: String?
    @ObservationIgnored private var isInitializing = true
    @ObservationIgnored private var lockedIsEnabled: Bool = false
    @ObservationIgnored private var lockedDatabasePath: String?
    public let userDefaults: UserDefaults

    var isEnabled: Bool = false {
        didSet {
            readLock.lock()
            lockedIsEnabled = isEnabled
            cachedReadDB = nil
            cachedValidIdentity = nil
            readLock.unlock()
            guard !isInitializing else { return }
            userDefaults.set(isEnabled, forKey: Keys.enabled)
            refreshValidation()
        }
    }

    var databasePath: String? {
        didSet {
            readLock.lock()
            lockedDatabasePath = databasePath
            cachedReadDB = nil
            cachedValidIdentity = nil
            readLock.unlock()
            guard !isInitializing else { return }
            if let databasePath, !databasePath.isEmpty {
                userDefaults.set(databasePath, forKey: Keys.path)
            } else {
                userDefaults.removeObject(forKey: Keys.path)
            }
            refreshValidation()
        }
    }

    private(set) var validationStatus: ValidationStatus = .notConfigured

    var databaseURL: URL? {
        guard let databasePath, !databasePath.isEmpty else { return nil }
        return URL(fileURLWithPath: databasePath)
    }

    init(userDefaults: UserDefaults? = nil) {
        if let userDefaults {
            self.userDefaults = userDefaults
        } else if AppEnvironment.isRunningTests {
            self.userDefaults = UserDefaults(suiteName: "com.ambrosia.test-seed-config") ?? .standard
        } else {
            self.userDefaults = .standard
        }
        loadFromDefaults()
    }

    private func loadFromDefaults() {
        let enabledValue: Bool = userDefaults.object(forKey: Keys.enabled) == nil
            ? false
            : userDefaults.bool(forKey: Keys.enabled)
        let pathValue = userDefaults.string(forKey: Keys.path)

        isEnabled = enabledValue
        databasePath = pathValue
        isInitializing = false

        if enabledValue {
            Task.detached(priority: .utility) { [weak self] in
                self?.refreshValidation()
            }
        } else {
            setValidationStatus(.disabled)
        }
    }

    func chooseDatabase(url: URL) {
        databasePath = url.path
        isEnabled = true
    }

    func clearDatabase() {
        databasePath = nil
        isEnabled = false
    }

    func refreshValidation() {
        readLock.lock()
        let enabled = lockedIsEnabled
        let path = lockedDatabasePath
        readLock.unlock()

        let newStatus: ValidationStatus
        if !enabled {
            newStatus = .disabled
        } else if let path, !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            do {
                let counts = try Self.counts(url: url)
                newStatus = .valid(counts)
            } catch {
                newStatus = .invalid(error.localizedDescription)
            }
        } else {
            newStatus = .notConfigured
        }
        setValidationStatus(newStatus)
    }

    private func setValidationStatus(_ status: ValidationStatus) {
        if Thread.isMainThread {
            validationStatus = status
        } else {
            Task { @MainActor [weak self] in
                self?.validationStatus = status
            }
        }
    }

    func validDatabaseURLIfEnabled() -> URL? {
        readLock.lock()
        let enabled = lockedIsEnabled
        let path = lockedDatabasePath
        let cachedID = cachedValidIdentity
        readLock.unlock()

        guard enabled, let path, !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        if let identity = try? Self.identity(for: url),
           identity == cachedID {
            return url
        }
        do {
            try Self.validate(url: url)
            let identity = try? Self.identity(for: url)
            readLock.lock()
            if lockedDatabasePath == path {
                cachedValidIdentity = identity
            }
            readLock.unlock()
            return url
        } catch {
            readLock.lock()
            cachedValidIdentity = nil
            readLock.unlock()
            refreshValidation()
            return nil
        }
    }

    /// Returns the fingerprint identity of the currently active seed database,
    /// or `"off"` if seeds are disabled or invalid.
    func currentSeedIdentity() -> String {
        guard let url = validDatabaseURLIfEnabled(),
              let seedID = try? Self.identity(for: url) else {
            return "off"
        }
        return seedID
    }

    static func mapError(_ error: Error, fileName: String) -> SeedError {
        if let seedError = error as? SeedError {
            return seedError
        }
        if let sqliteError = error as? SQLite.Result {
            switch sqliteError {
            case .error(let message, let code, _):
                switch code {
                case 26, 11: // SQLITE_NOTADB, SQLITE_CORRUPT
                    return .notADatabase(fileName)
                case 3, 13: // SQLITE_PERM, SQLITE_ACCES
                    return .unreadableFile(fileName)
                case 14: // SQLITE_CANTOPEN
                    return .fileNotFound(fileName)
                default:
                    let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
                    return .openFailed(clean.isEmpty ? "The database file could not be read." : clean)
                }
            default:
                return .openFailed("The database file could not be read.")
            }
        }
        if let cocoaError = error as? CocoaError {
            switch cocoaError.code {
            case .fileReadNoSuchFile, .fileNoSuchFile:
                return .fileNotFound(fileName)
            case .fileReadNoPermission:
                return .unreadableFile(fileName)
            default:
                break
            }
        }
        return .openFailed(error.localizedDescription)
    }

    static func validate(url: URL) throws {
        let fileName = url.lastPathComponent
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SeedError.fileNotFound(fileName)
        }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw SeedError.unreadableFile(fileName)
        }
        do {
            let db = try Connection(url.path, readonly: true)
            let rows = try db.prepare("SELECT name FROM sqlite_master WHERE type='table'").map { $0[0] as? String ?? "" }
            let tables = Set(rows)
            let required = ["canonical_tags", "tag_synonyms", "tag_parent_links", "tag_subtag_sections"]
            let missing = required.filter { !tables.contains($0) }
            guard missing.isEmpty else { throw SeedError.missingTables(missing) }
        } catch {
            throw mapError(error, fileName: fileName)
        }
    }

    static func counts(url: URL) throws -> Counts {
        try validate(url: url)
        let db = try Connection(url.path, readonly: true)
        return Counts(
            canonicalTags: try count("canonical_tags", db: db),
            synonyms: try count("tag_synonyms", db: db),
            hierarchyEdges: try count("tag_parent_links", db: db),
            subtagSections: try count("tag_subtag_sections", db: db)
        )
    }

    static func identity(for url: URL) throws -> String {
        // `URL.resourceValues(forKeys:)` caches values on the URL value itself,
        // so a second call against the same URL instance (or a copy sharing its
        // cache) can return stale size/mtime after the file underneath has
        // changed. FileManager's attributesOfItem(atPath:) always stats the
        // file fresh, so use that instead.
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? Int) ?? 0
        let modifiedDate = (attributes[.modificationDate] as? Date) ?? .distantPast
        let modified = Int(modifiedDate.timeIntervalSince1970)
        return "\(url.standardizedFileURL.path)|\(size)|\(modified)"
    }

    private static func count(_ table: String, db: Connection) throws -> Int {
        let value = try db.scalar("SELECT COUNT(*) FROM \(table)")
        if let int64 = value as? Int64 { return Int(int64) }
        if let int = value as? Int { return int }
        return 0
    }

    // MARK: - Direct Read-Only Queries (Zero Data Duplication)

    /// Closes the cached read-only handle to `ao3_tag_seeds.db` during idle or memory-pressure
    /// trimming. The next lookup reopens it lazily via `readConnection()`.
    func closeCachedConnection() {
        readLock.lock()
        defer { readLock.unlock() }
        if let conn = cachedReadDB?.conn {
            _ = try? conn.execute("PRAGMA shrink_memory;")
        }
        cachedReadDB = nil
    }

    private func readConnection() -> Connection? {
        readLock.lock()
        defer { readLock.unlock() }
        guard lockedIsEnabled, let path = lockedDatabasePath, !path.isEmpty else {
            cachedReadDB = nil
            return nil
        }
        let url = URL(fileURLWithPath: path)
        if let cached = cachedReadDB, cached.path == url.path {
            return cached.conn
        }
        let identity = try? Self.identity(for: url)
        if identity == nil || identity != cachedValidIdentity {
            do {
                try Self.validate(url: url)
                cachedValidIdentity = identity
            } catch {
                cachedReadDB = nil
                cachedValidIdentity = nil
                refreshValidation()
                return nil
            }
        }
        guard let conn = try? Connection(url.path, readonly: true) else {
            cachedReadDB = nil
            return nil
        }
        cachedReadDB = (url.path, conn)
        return conn
    }

    func canonicalTag(for term: String) -> String {
        readLock.lock()
        defer { readLock.unlock() }
        guard let db = readConnection() else { return term }
        let sql = """
            SELECT c.name
            FROM tag_synonyms s
            JOIN canonical_tags c ON c.id = s.canonical_id
            WHERE LOWER(s.synonym) = LOWER(?)
            LIMIT 1
            """
        if let row = (try? db.prepare(sql, [term as Binding?]).map { $0 })?.first,
           let canonical = row[0] as? String {
            return canonical
        }
        return term
    }

    func expandedTerms(for term: String) -> [String] {
        readLock.lock()
        defer { readLock.unlock() }
        guard let db = readConnection() else { return [term] }
        let sql = """
            WITH root(id, name) AS (
                SELECT id, name FROM canonical_tags WHERE LOWER(name) = LOWER(?)
                UNION
                SELECT c.id, c.name
                FROM tag_synonyms s
                JOIN canonical_tags c ON c.id = s.canonical_id
                WHERE LOWER(s.synonym) = LOWER(?)
            )
            SELECT name FROM root
            UNION
            SELECT synonym
            FROM tag_synonyms
            WHERE canonical_id IN (SELECT id FROM root)
            """
        guard let rows = try? db.prepare(sql, [term as Binding?, term as Binding?]).map({ $0 }) else {
            return [term]
        }
        var seen = Set<String>()
        var terms: [String] = []
        for row in rows {
            guard let value = row[0] as? String else { continue }
            if seen.insert(value.lowercased()).inserted { terms.append(value) }
        }
        return terms.isEmpty ? [term] : terms
    }

    func expandedTermsBatch(for tags: [String]) -> [String: [String]] {
        guard !tags.isEmpty else { return [:] }
        readLock.lock()
        defer { readLock.unlock() }
        guard let db = readConnection() else {
            return LibraryQueryHelpers.indexed(tags.map { ($0, [$0]) })
        }

        var rootIDsByMatchedTerm: [String: Set<Int64>] = [:]
        var canonicalNameByRootID: [Int64: String] = [:]
        let tagChunkSize = 400
        for start in stride(from: 0, to: tags.count, by: tagChunkSize) {
            let chunk = Array(tags[start..<min(start + tagChunkSize, tags.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
            let lowerBindings: [Binding?] = chunk.map { $0.lowercased() as Binding? }

            let rootSQL = """
                SELECT LOWER(name) AS matched_term, id, name
                FROM canonical_tags
                WHERE LOWER(name) IN (\(placeholders))
                UNION ALL
                SELECT LOWER(s.synonym) AS matched_term, c.id, c.name
                FROM tag_synonyms s
                JOIN canonical_tags c ON c.id = s.canonical_id
                WHERE LOWER(s.synonym) IN (\(placeholders))
                """
            guard let rootRows = try? db.prepare(rootSQL, lowerBindings + lowerBindings).map({ $0 }) else {
                return LibraryQueryHelpers.indexed(tags.map { ($0, [$0]) })
            }

            for row in rootRows {
                guard let matchedTerm = row[0] as? String,
                      let rootID = (row[1] as? Int64) ?? (row[1] as? Int).map(Int64.init),
                      let canonicalName = row[2] as? String else { continue }
                rootIDsByMatchedTerm[matchedTerm, default: []].insert(rootID)
                canonicalNameByRootID[rootID] = canonicalName
            }
        }

        let allRootIDs = Array(Set(canonicalNameByRootID.keys))
        var synonymsByRootID: [Int64: [String]] = [:]
        let idChunkSize = 900
        for start in stride(from: 0, to: allRootIDs.count, by: idChunkSize) {
            let chunk = Array(allRootIDs[start..<min(start + idChunkSize, allRootIDs.count)])
            let idPlaceholders = chunk.map { _ in "?" }.joined(separator: ", ")
            let synonymSQL = """
                SELECT canonical_id, synonym
                FROM tag_synonyms
                WHERE canonical_id IN (\(idPlaceholders))
                """
            let idBindings: [Binding?] = chunk.map { $0 as Binding? }
            if let synonymRows = try? db.prepare(synonymSQL, idBindings).map({ $0 }) {
                for row in synonymRows {
                    guard let rootID = (row[0] as? Int64) ?? (row[0] as? Int).map(Int64.init),
                          let synonym = row[1] as? String else { continue }
                    synonymsByRootID[rootID, default: []].append(synonym)
                }
            }
        }

        var result: [String: [String]] = [:]
        for tag in tags {
            let matchedTerm = tag.lowercased()
            guard let rootIDs = rootIDsByMatchedTerm[matchedTerm], !rootIDs.isEmpty else {
                result[tag] = [tag]
                continue
            }
            var seen = Set<String>()
            var terms: [String] = []
            for rootID in rootIDs {
                if let name = canonicalNameByRootID[rootID], seen.insert(name.lowercased()).inserted {
                    terms.append(name)
                }
                for synonym in synonymsByRootID[rootID] ?? [] where seen.insert(synonym.lowercased()).inserted {
                    terms.append(synonym)
                }
            }
            result[tag] = terms.isEmpty ? [tag] : terms
        }
        return result
    }

    /// Batched canonical tag lookup. Returns a dictionary mapping each input tag
    /// to its canonical tag name (or the tag unchanged if unmapped).
    /// Chunks queries in batches of 400 to strictly respect SQLite parameter limits.
    func canonicalTagsBatch(for tags: [String]) -> [String: String] {
        guard !tags.isEmpty else { return [:] }
        readLock.lock()
        defer { readLock.unlock() }
        guard let db = readConnection() else {
            var identity: [String: String] = [:]
            for tag in tags { identity[tag] = tag }
            return identity
        }

        let chunkSize = 400
        var result: [String: String] = [:]
        result.reserveCapacity(tags.count)

        for startIndex in stride(from: 0, to: tags.count, by: chunkSize) {
            let chunk = Array(tags[startIndex..<min(startIndex + chunkSize, tags.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
            let lowerBindings: [Binding?] = chunk.map { $0.lowercased() as Binding? }

            let sql = """
                SELECT LOWER(name) AS matched_term, name
                FROM canonical_tags
                WHERE LOWER(name) IN (\(placeholders))
                UNION ALL
                SELECT LOWER(s.synonym) AS matched_term, c.name
                FROM tag_synonyms s
                JOIN canonical_tags c ON c.id = s.canonical_id
                WHERE LOWER(s.synonym) IN (\(placeholders))
                """
            var canonicalByLower: [String: String] = [:]
            if let rows = try? db.prepare(sql, lowerBindings + lowerBindings).map({ $0 }) {
                for row in rows {
                    guard let matched = row[0] as? String,
                          let canonical = row[1] as? String else { continue }
                    if canonicalByLower[matched] == nil {
                        canonicalByLower[matched] = canonical
                    }
                }
            }

            for tag in chunk {
                let lower = tag.lowercased()
                result[tag] = canonicalByLower[lower] ?? tag
            }
        }

        return result
    }
}
