// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Target domain for unified autocomplete queries across Search Bar, Filter Drawer,
/// AO3 Filter Popup, and Visibility Rules.
enum LibrarySuggestionScope: Equatable, Sendable {
    case tags(roleMask: UInt8? = nil)
    case authors
    case series
    case titles
}

/// Single shared autocomplete provider backed by `SuggestionStore` (`SuggestionSnapshot`
/// + `SuggestionScorer`) with a canonical 100 ms debounce window and optional `fandomContext`
/// intersection via `AmbrosiaMetaDB`.
enum LibrarySuggestionProvider {

    /// Canonical autocomplete debounce duration shared across all suggestion surfaces.
    static let debounceDuration: Duration = .milliseconds(100)

    /// Canonical autocomplete debounce duration in nanoseconds for `Task.sleep(nanoseconds:)`.
    static let debounceNanoseconds: UInt64 = 100_000_000

    /// Synchronous snapshot lookup over `SuggestionStore`, used for deterministic ranking
    /// parity across surfaces and direct unit testing.
    static func matchesFromStore(
        query: String,
        scope: LibrarySuggestionScope,
        store: SuggestionStore,
        limit: Int = 8
    ) -> [SuggestionMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        switch scope {
        case .tags(let roleMask):
            return store.tagSnapshot?.search(query: trimmed, limit: limit, roleMask: roleMask) ?? []
        case .authors:
            return store.authorSnapshot?.search(query: trimmed, limit: limit) ?? []
        case .series:
            return store.seriesSnapshot?.search(query: trimmed, limit: limit) ?? []
        case .titles:
            return []
        }
    }

    /// Queries autocomplete matches for a `LibrarySuggestionScope`, triggering an optional
    /// injected warmup closure without touching global singletons.
    static func matches(
        query: String,
        scope: LibrarySuggestionScope,
        library: CalibreLibrary,
        limit: Int = 8,
        onWarmup: (@MainActor () -> Void)? = nil
    ) async -> [SuggestionMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        if let onWarmup {
            await onWarmup()
        }

        switch scope {
        case .tags(let roleMask):
            return await library.tagMatches(prefix: trimmed, limit: limit, roleMask: roleMask)
        case .authors:
            return await library.authorMatches(prefix: trimmed, limit: limit)
        case .series:
            return await library.seriesMatches(prefix: trimmed, limit: limit)
        case .titles:
            let titles = await library.titleSuggestions(prefix: trimmed, limit: limit)
            return titles.map { SuggestionMatch(value: $0, matchClass: .substring) }
        }
    }

    /// Queries autocomplete matches for a `FilterField` in the Filter Drawer.
    static func matches(
        query: String,
        filterField: FilterField,
        library: CalibreLibrary,
        limit: Int = 7,
        onWarmup: (@MainActor () -> Void)? = nil
    ) async -> [SuggestionMatch] {
        guard let scope = scope(for: filterField) else { return [] }
        return await matches(
            query: query,
            scope: scope,
            library: library,
            limit: limit,
            onWarmup: onWarmup
        )
    }

    /// Maps a `FilterField` to its `LibrarySuggestionScope`, or `nil` for non-autocompleted fields.
    static func scope(for filterField: FilterField) -> LibrarySuggestionScope? {
        switch filterField {
        case .tag:
            return .tags(roleMask: nil)
        case .firstRelationship:
            return .tags(roleMask: AO3TagRole.relationship.bitMask)
        case .firstCharacter:
            return .tags(roleMask: AO3TagRole.character.bitMask)
        case .authorName:
            return .authors
        case .series:
            return .series
        case .title:
            return .titles
        default:
            return nil
        }
    }

    /// Contextual facet search for the AO3 Filter Popup and facet browsers.
    /// Uses `SuggestionStore` (`SuggestionSnapshot` + `SuggestionScorer`) when `fandomContext`
    /// is empty, falling back to `AmbrosiaMetaDB.searchTags` only when snapshots are cold or
    /// when `fandomContext` narrows results to co-occurring tags.
    static func facetMatches(
        query: String,
        field: AO3FacetField,
        library: CalibreLibrary,
        metaDB: AmbrosiaMetaDB,
        fandomContext: [String] = [],
        limit: Int = 10,
        onWarmup: (@MainActor () -> Void)? = nil
    ) async -> [(name: String, count: Int)] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        if let onWarmup {
            await onWarmup()
        }

        if fandomContext.isEmpty {
            let scope: LibrarySuggestionScope = field == .author
                ? .authors
                : .tags(roleMask: field.tagRole?.bitMask)
            let snapshotMatches = matchesFromStore(
                query: trimmed,
                scope: scope,
                store: library.suggestionStore,
                limit: limit
            )
            if !snapshotMatches.isEmpty || hasWarmSnapshot(for: scope, in: library.suggestionStore) {
                return snapshotMatches.map { ($0.value, $0.frequency) }
            }
        }

        return await metaDB.searchTags(
            query: trimmed,
            field: field,
            fandomContext: fandomContext,
            limit: limit
        )
    }

    private static func hasWarmSnapshot(for scope: LibrarySuggestionScope, in store: SuggestionStore) -> Bool {
        switch scope {
        case .tags:    return store.tagSnapshot != nil
        case .authors: return store.authorSnapshot != nil
        case .series:  return store.seriesSnapshot != nil
        case .titles:  return false
        }
    }
}
