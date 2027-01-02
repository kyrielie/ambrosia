import AmbrosiaQuery
import SQLite
import Foundation

// MARK: - Search query integration

extension CalibreLibrary {

    // MARK: - WHERE clause builder for SearchQuery

    /// Translates a `SearchQuery` into a SQL WHERE fragment and binding args.
    /// Caller is responsible for prepending "WHERE " when the clause is non-empty.
    func whereClause(for query: SearchQuery) -> (String, [Binding?]) {
        if let ftsIDs = query.ftsMatchedIDs, !ftsIDs.isEmpty {
            let ftsSQL = SQLIDList.clause(column: "b.id")
            let ftsBinding = SQLIDList.binding(ftsIDs)
            var stripped = query
            stripped.ftsMatchedIDs = nil
            stripped.plainTerms = []
            let rest = CalibreSearchSQLBuilder.whereClause(for: stripped)
            if rest.sql.isEmpty {
                return (ftsSQL, [ftsBinding])
            }
            return ("\(ftsSQL) AND \(rest.sql)", [ftsBinding] + rest.args.sqliteBindings)
        }
        let frag = CalibreSearchSQLBuilder.whereClause(for: query)
        return (frag.sql, frag.args.sqliteBindings)
    }

    // MARK: - Count queries using SearchQuery

    func bookCount(query: SearchQuery) -> Int {
        do {
            let (qClause, qArgs) = whereClause(for: query)
            let count = try CalibreCatalogStore.bookCount(whereClause: qClause, args: qArgs, db: db)
            clearSearchError()
            return count
        } catch {
            let message = "bookCount(query:) error: \(error)"
            #if DEBUG
            AmbrosiaLog.debug("[CalibreLibrary] \(message)")
            #endif
            recordSearchError(message)
            return 0
        }
    }

    // MARK: - Autocomplete suggestion queries

    nonisolated func tagMatches(prefix: String, limit: Int = 8, roleMask: UInt8? = nil) async -> [SuggestionMatch] {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let snapshot = suggestionStore.tagSnapshot {
            return snapshot.search(query: trimmed, limit: limit, roleMask: roleMask)
        }
        return await _tagSuggestionsFallback(prefix: trimmed, limit: limit)
    }

    nonisolated func authorMatches(prefix: String, limit: Int = 8) async -> [SuggestionMatch] {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let snapshot = suggestionStore.authorSnapshot {
            return snapshot.search(query: trimmed, limit: limit)
        }
        return await _authorSuggestionsFallback(prefix: trimmed, limit: limit)
    }

    nonisolated func seriesMatches(prefix: String, limit: Int = 8) async -> [SuggestionMatch] {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let snapshot = suggestionStore.seriesSnapshot {
            return snapshot.search(query: trimmed, limit: limit)
        }
        return await _seriesSuggestionsFallback(prefix: trimmed, limit: limit)
    }

    func titleSuggestions(prefix: String, limit: Int = 8) -> [String] {
        CalibreCatalogStore.titleSuggestions(prefix: prefix, limit: limit, db: db)
    }

    private func _tagSuggestionsFallback(prefix: String, limit: Int) -> [SuggestionMatch] {
        CalibreCatalogStore.tagSuggestionsFallback(prefix: prefix, limit: limit, db: db)
    }

    private func _authorSuggestionsFallback(prefix: String, limit: Int) -> [SuggestionMatch] {
        CalibreCatalogStore.authorSuggestionsFallback(prefix: prefix, limit: limit, db: db)
    }

    private func _seriesSuggestionsFallback(prefix: String, limit: Int) -> [SuggestionMatch] {
        CalibreCatalogStore.seriesSuggestionsFallback(prefix: prefix, limit: limit, db: db)
    }
}
