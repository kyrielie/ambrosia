import Foundation

// MARK: - LibraryFTSResolver

extension LibrarySession {

    func recordFailedFulltext(key: String, message: String) {
        if failedFulltextKeys[key] == nil && failedFulltextKeys.count >= failedFulltextKeysLimit,
           let firstKey = failedFulltextKeys.keys.first {
            failedFulltextKeys.removeValue(forKey: firstKey)
        }
        failedFulltextKeys[key] = message
    }

    /// Detaches and closes `ftsLibrary`. Pass `preserveAvailabilityFlag: true` for
    /// background-idle trimming so toolbar FTS controls stay visible while the handle is closed.
    func detachFTSLibrary(preserveAvailabilityFlag: Bool = false) async {
        let fts = ftsLibrary
        ftsLibrary = nil
        await fts?.close()
        if !preserveAvailabilityFlag {
            if let url = activeURL {
                hasFulltextIndexOnDisk = FileManager.default.fileExists(
                    atPath: url.appendingPathComponent("full-text-search.db").path
                )
            } else {
                hasFulltextIndexOnDisk = false
            }
        }
    }

    /// Reconnects `ftsLibrary` for the active library.
    func reloadFTSLibrary() {
        guard let url = activeURL else {
            ftsLibrary = nil
            hasFulltextIndexOnDisk = false
            return
        }
        let exists = FileManager.default.fileExists(
            atPath: url.appendingPathComponent("full-text-search.db").path
        )
        hasFulltextIndexOnDisk = exists
        ftsLibrary = exists ? CalibreFTSLibrary(libraryURL: url) : nil
    }

    /// Lazily opens `ftsLibrary` on first full-text search or filter evaluation.
    func ensureFTSLibraryLoaded() -> CalibreFTSLibrary? {
        if let ftsLibrary { return ftsLibrary }
        reloadFTSLibrary()
        return ftsLibrary
    }

    /// Detaches and closes `passageDB` before deleting or vacuuming `ambrosia_semantic_passages.db`.
    func detachPassageDB() async {
        let db = passageDB
        passageDB = nil
        await db?.close()
    }

    /// Re-evaluates presence of `ambrosia_semantic_passages.db` and reconnects `passageDB`.
    func reloadPassageDB() {
        guard let url = activeURL else {
            passageDB = nil
            return
        }
        let passageURL = url.appendingPathComponent("ambrosia_semantic_passages.db")
        if FileManager.default.fileExists(atPath: passageURL.path) {
            passageDB = PassageDatabase(databaseURL: passageURL)
        } else {
            passageDB = nil
        }
    }

    /// Lazily opens `passageDB` when semantic search is enabled and queried.
    func ensurePassageDBLoaded() -> PassageDatabase? {
        if let passageDB { return passageDB }
        reloadPassageDB()
        return passageDB
    }

    /// Lazily creates and loads `semanticEngine` when semantic search is enabled and queried.
    func ensureSemanticEngineLoaded() async -> SemanticSearchEngine? {
        if let semanticEngine { return semanticEngine }
        guard let url = activeURL else { return nil }
        let engine = SemanticSearchEngine(storageURL: url)
        _ = await engine.load(from: url)
        guard activeURL == url else { return nil }
        semanticEngine = engine
        return engine
    }

    // MARK: - FTS resolution

    func cachedFulltextIDs(for phrase: String) -> [Int]? {
        guard let key = FTSQuery.make(phrase)?.cacheKey else { return nil }
        return resolvedFulltextCache.get(key)
    }

    /// Three-state view of a phrase. A phrase `FTSQuery` cannot build is reported as
    /// resolved-empty: it can never match, and `.unknown` would make callers search forever.
    func fulltextState(for phrase: String) -> FulltextState {
        guard let key = FTSQuery.make(phrase)?.cacheKey else { return .resolved([]) }
        if let ids = resolvedFulltextCache.get(key) { return .resolved(ids) }
        if let message = failedFulltextKeys[key] { return .failed(message) }
        return .unknown
    }

    /// Forgets a recorded failure so the next `fulltextState` is `.unknown`.
    func retryFulltext(for phrase: String) {
        guard let key = FTSQuery.make(phrase)?.cacheKey else { return }
        failedFulltextKeys.removeValue(forKey: key)
    }

    /// Resolves a `fulltext:` phrase to Calibre book ids.
    ///
    /// Only a successful search is cached, including a successful empty one. A failure
    /// (busy, syntax, missing file, cancellation) returns `[]` for this call, records
    /// `lastFulltextError` unless it was a cancellation, and caches nothing (D13).
    func resolveFulltextIDs(for phrase: String) async -> [Int] {
        guard let query = FTSQuery.make(phrase) else { return [] }
        if let hit = resolvedFulltextCache.get(query.cacheKey) { return hit }
        if failedFulltextKeys[query.cacheKey] != nil { return [] }
        guard ReaderPreferences.shared.enableFullTextSearch else {
            let disabledMessage = "Full-text search is disabled in Preferences."
            recordFailedFulltext(key: query.cacheKey, message: disabledMessage)
            lastFulltextError = disabledMessage
            return []
        }
        guard let fts = (fulltextSearcherOverride ?? ensureFTSLibraryLoaded()) else {
            #if DEBUG
            AmbrosiaLog.debug("[LibrarySession] fulltext search unavailable for phrase=\"\(query.normalized)\"")
            #endif
            recordFailedFulltext(key: query.cacheKey, message: Self.noFulltextIndexMessage)
            lastFulltextError = Self.noFulltextIndexMessage
            return []
        }
        let expectedLibrary = library
        let token = fts.beginSearch()
        do {
            let set = try await withTaskCancellationHandler {
                try await fts.searchBooks(query, token: token)
            } onCancel: {
                fts.cancel(token)
            }
            // Invariant 23: every write below happens only after this check.
            guard !Task.isCancelled, self.library === expectedLibrary else { return [] }
            if let previous = fulltextIndexStamp, previous != set.stamp {
                resolvedFulltextCache.removeAll()
                failedFulltextKeys.removeAll()
            }
            fulltextIndexStamp = set.stamp
            lastFulltextError = nil
            rememberResolvedFulltext(ids: set.bookIDs, key: query.cacheKey)
            return set.bookIDs
        } catch FTSSearchError.cancelled {
            return []
        } catch {
            guard !Task.isCancelled, self.library === expectedLibrary else { return [] }
            lastFulltextError = String(describing: error)
            recordFailedFulltext(key: query.cacheKey, message: String(describing: error))
            #if DEBUG
            AmbrosiaLog.debug("[LibrarySession] fulltext search failed (not cached) for phrase=\"\(query.normalized)\": \(error)")
            #endif
            return []
        }
    }

    /// Searches the local semantic index for works matching the given natural language query.
    func semanticSearch(query: String, minSimilarity: Double = 0.2, topK: Int = 100) async -> [(id: Int, score: Double)] {
        let isEnabled = ReaderPreferences.shared.enableSemanticSearch
        let expectedLibrary = library
        guard isEnabled, let engine = await ensureSemanticEngineLoaded() else { return [] }
        guard !Task.isCancelled, self.library === expectedLibrary else { return [] }
        let results = await engine.search(query: query, isEnabled: isEnabled, minSimilarity: minSimilarity, topK: topK)
        guard !Task.isCancelled, self.library === expectedLibrary else { return [] }
        return results
    }

    func rememberResolvedFulltext(ids: [Int], key: String) {
        resolvedFulltextCache.set(ids, for: key)
    }
}

/// Resolution state of a `fulltext:` phrase in `LibrarySession`.
enum FulltextState: Equatable {
    case unknown
    case resolved([Int])
    case failed(String)
}
