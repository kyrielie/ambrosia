import Foundation

// MARK: - AO3FilterFacetController
//
// Popup-side glue that answers "what's the current base result set, and what
// does it look like with the popup's own in-progress checkboxes applied
// (excluding one field at a time)?" — mirroring AO3's own facet-scoping
// behavior (§2 of the plan: facet counts are scoped to whatever the
// search/filter is already narrowed to, and recompute live as more boxes are
// checked).
//
// This intentionally reuses `FilterBuilder` for the "intersect with other
// fields' current selections" step (via a throwaway `FilterExpression` built
// purely for scoping) rather than duplicating its SQL machinery. Only
// `AO3FilterPopupState.buildExpression()` builds the "real" expression that
// gets written to `LibraryToolbarState` on Apply.
@MainActor
final class AO3FilterFacetController {
    let metaDB: AmbrosiaMetaDB
    let library: CalibreLibrary
    let ftsLibrary: CalibreFTSLibrary?
    let filterBuilder: FilterBuilder

    /// Fixed for the popup's lifetime: the toolbar/drawer's current match
    /// set, captured once when the popup opens. The popup never mutates
    /// `filterExpression` until Apply, so this doesn't change underneath it
    /// while the popup is open.
    let baseIDs: Set<Int>

    /// True when `toolbarState.filterExpression` (the base drawer/search
    /// filter, as it stood when this controller was built) had no complete
    /// rules at all -- i.e. `baseIDs` is the whole library structurally, not
    /// just coincidentally. Used by `isWhollyUnconstrained` to decide whether
    /// a facet query can skip ID-list scoping entirely.
    private let baseExpressionIsEmpty: Bool
    private let hasBlockedExclusions: Bool

    private let crossoverMap: Set<Int>
    private let statusMap: [AO3CompletionStatus: Set<Int>]
    private let collectionMap: [String: Set<Int>]
    private let wordCountFallbackMap: [Int: Int]?
    private let kudosFallbackMap: [Int: Int]?
    private let seriesNamesMap: [Int: [String]]
    private weak var session: LibrarySession?

    private init(metaDB: AmbrosiaMetaDB, library: CalibreLibrary, ftsLibrary: CalibreFTSLibrary?,
                 filterBuilder: FilterBuilder,
                 baseIDs: Set<Int>, baseExpressionIsEmpty: Bool,
                 hasBlockedExclusions: Bool,
                 crossoverMap: Set<Int>, statusMap: [AO3CompletionStatus: Set<Int>],
                 collectionMap: [String: Set<Int>],
                 wordCountFallbackMap: [Int: Int]?,
                 kudosFallbackMap: [Int: Int]?,
                 seriesNamesMap: [Int: [String]],
                 session: LibrarySession?) {
        self.metaDB = metaDB
        self.library = library
        self.ftsLibrary = ftsLibrary
        self.filterBuilder = filterBuilder
        self.baseIDs = baseIDs
        self.baseExpressionIsEmpty = baseExpressionIsEmpty
        self.hasBlockedExclusions = hasBlockedExclusions
        self.crossoverMap = crossoverMap
        self.statusMap = statusMap
        self.collectionMap = collectionMap
        self.wordCountFallbackMap = wordCountFallbackMap
        self.kudosFallbackMap = kudosFallbackMap
        self.seriesNamesMap = seriesNamesMap
        self.session = session
    }

    static func make(toolbarState: LibraryToolbarState,
                     metaDB: AmbrosiaMetaDB,
                     library: CalibreLibrary,
                     ftsLibrary: CalibreFTSLibrary?,
                     collectionStore: CollectionStore?,
                     session: LibrarySession? = nil) async -> AO3FilterFacetController {
        let expression = toolbarState.filterExpression
        let tagExpansions = await TagExpansionResolver.filterTagExpansions(for: expression, metaDB: metaDB)
        let filterBuilder = FilterBuilder(library: library, ftsLibrary: ftsLibrary, metaDB: metaDB, tagExpansions: tagExpansions)

        let crossoverMap = await library.crossoverBookIDs()

        var statusMap: [AO3CompletionStatus: Set<Int>] = [:]
        for status in AO3CompletionStatus.allCases {
            statusMap[status] = (try? await metaDB.ao3CompletionStatusIDs(status)) ?? []
        }

        var collectionMap: [String: Set<Int>] = (try? await collectionStore?.membershipMap()) ?? [:]
        if expression.hasCompleteRules {
            if expression.referencesSeriesOrMergedCollection {
                collectionMap[SystemCollectionID.seriesOrMergedName] = (try? await metaDB.leadsAtLeastOneSeriesIDs()) ?? []
            }
            if expression.referencesFailedExtractionCollection {
                let failedIDs = Set((try? await metaDB.allAO3Diagnostics(failedOnly: false).map(\.calibreID)) ?? [])
                collectionMap[SystemCollectionID.failedExtractionName] = failedIDs
            }
        }

        let wordCountFallbackMap: [Int: Int]? = await library.ao3WordCountCache
        let kudosFallbackMap: [Int: Int]? = await library.ao3KudosCache

        let seriesNamesMap: [Int: [String]]
        if expression.groups.flatMap(\.completeRules).contains(where: { $0.field == .series }) {
            let allIDsForSeries = await library.allCalibreIDs()
            let seriesEntries = (try? await metaDB.seriesEntries(for: allIDsForSeries)) ?? []
            seriesNamesMap = Dictionary(grouping: seriesEntries, by: \.calibreID)
                .mapValues { $0.map(\.seriesName) }
        } else {
            seriesNamesMap = [:]
        }

        let rawBaseIDs: Set<Int>
        let trimmedSearch = toolbarState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchQuery = trimmedSearch.isEmpty ? nil : SearchQueryParser.parseMultiToken(trimmedSearch)

        if expression.hasCompleteRules {
            let baseResult = await filterBuilder.matchingIDs(
                expression: expression,
                collectionMap: collectionMap,
                statusMap: statusMap,
                crossoverMap: crossoverMap,
                wordCountFallbackMap: wordCountFallbackMap,
                kudosFallbackMap: kudosFallbackMap,
                seriesNamesMap: seriesNamesMap
            )
            if let searchQuery {
                let searchIDs = await library.fetchAllMatchingIDs(
                    query: searchQuery,
                    filter: nil,
                    restrictIDs: baseResult.calibreIDs
                )
                rawBaseIDs = Set(searchIDs)
            } else {
                rawBaseIDs = Set(baseResult.calibreIDs)
            }
        } else {
            if let searchQuery {
                let searchIDs = await library.fetchAllMatchingIDs(
                    query: searchQuery,
                    filter: nil,
                    restrictIDs: nil
                )
                rawBaseIDs = Set(searchIDs)
            } else {
                rawBaseIDs = Set(await library.allCalibreIDs())
            }
        }

        // D6: Exclude blacklisted works from AO3 filter facets when hideBlockedBooks is enabled.
        let hasBlockedExclusions: Bool
        let baseIDs: Set<Int>
        if ReaderPreferences.shared.hideBlockedBooks,
           let blocked = session?.cachedBlockedIDs,
           !blocked.isEmpty {
            hasBlockedExclusions = true
            baseIDs = rawBaseIDs.subtracting(blocked)
        } else {
            hasBlockedExclusions = false
            baseIDs = rawBaseIDs
        }

        return AO3FilterFacetController(
            metaDB: metaDB, library: library, ftsLibrary: ftsLibrary, filterBuilder: filterBuilder,
            baseIDs: baseIDs, baseExpressionIsEmpty: !expression.hasCompleteRules && trimmedSearch.isEmpty,
            hasBlockedExclusions: hasBlockedExclusions,
            crossoverMap: crossoverMap, statusMap: statusMap,
            collectionMap: collectionMap,
            wordCountFallbackMap: wordCountFallbackMap,
            kudosFallbackMap: kudosFallbackMap,
            seriesNamesMap: seriesNamesMap,
            session: session
        )
    }

    func scopedIDs(ignoring field: AO3FacetField?, state: AO3FilterPopupState) async -> [Int] {
        let popupExpression = otherFieldsExpression(ignoring: field, state: state)
        guard !popupExpression.isEmpty else { return Array(baseIDs) }

        let popupTagExpansions = await TagExpansionResolver.filterTagExpansions(
            for: popupExpression,
            metaDB: metaDB
        )
        let scopedBuilder = FilterBuilder(
            library: library,
            ftsLibrary: ftsLibrary,
            metaDB: metaDB,
            tagExpansions: popupTagExpansions
        )
        let result = await scopedBuilder.matchingIDs(
            expression: popupExpression,
            collectionMap: collectionMap,
            statusMap: statusMap,
            crossoverMap: crossoverMap,
            wordCountFallbackMap: wordCountFallbackMap,
            kudosFallbackMap: kudosFallbackMap,
            seriesNamesMap: seriesNamesMap,
            candidateIDs: baseIDs
        )
        return Array(baseIDs.intersection(result.calibreIDs))
    }

    /// True only when there is no base toolbar filter AND no popup selection
    /// (for any field but `field` itself) that could narrow this facet —
    /// i.e. the query is structurally "everything," not just coincidentally
    /// equal to it right now. Checked against expression completeness rather
    /// than `baseIDs.count`, since counting `baseIDs` against the full
    /// library ID list would itself require the expensive path this exists
    /// to avoid.
    func isWhollyUnconstrained(ignoring field: AO3FacetField?, state: AO3FilterPopupState) -> Bool {
        baseExpressionIsEmpty && !hasBlockedExclusions && otherFieldsExpression(ignoring: field, state: state).isEmpty
    }

    /// Entry point for `AO3FilterPopupView`'s tag-facet queries. Routes to
    /// the cheap unconstrained + visibilityVersion-cached path when nothing
    /// is narrowing this facet at all, and falls back to the existing
    /// scoped-and-uncached path as soon as any filter/selection applies.
    func topFacets(for field: AO3FacetField, state: AO3FilterPopupState,
                   limit: Int, visibilityVersion: Int) async -> [(name: String, count: Int)] {
        let seedIdentity = AO3TagSeedDatabaseConfig.shared.currentSeedIdentity()
        let bookTagsRevision = session?.bookTagsRevision ?? 0
        if isWhollyUnconstrained(ignoring: field, state: state) {
            if let session,
               session.metaDB === metaDB,
               let cached = session.wholeLibraryFacetCache[field],
               cached.version == visibilityVersion,
               cached.seedIdentity == seedIdentity,
               cached.bookTagsRevision == bookTagsRevision,
               cached.entries.count >= limit {
                return Array(cached.entries.prefix(limit))
            }
            let entries = await metaDB.canonicalFacetsUnconstrained(for: field, limit: limit)
            if let session, session.metaDB === metaDB, session.bookTagsRevision == bookTagsRevision {
                session.wholeLibraryFacetCache[field] = (visibilityVersion, seedIdentity, bookTagsRevision, entries)
            }
            return entries
        }
        let ids = await scopedIDs(ignoring: field, state: state)
        return await metaDB.canonicalFacets(for: field, scopedTo: ids, limit: limit)
    }

    /// Rating counterpart to `topFacets(for:state:limit:visibilityVersion:)`.
    func topRatingFacets(state: AO3FilterPopupState, visibilityVersion: Int) async -> [(name: String, count: Int)] {
        let ratingScopedState = ratingExcludedState(state)
        let seedIdentity = AO3TagSeedDatabaseConfig.shared.currentSeedIdentity()
        let bookTagsRevision = session?.bookTagsRevision ?? 0
        if isWhollyUnconstrained(ignoring: nil, state: ratingScopedState) {
            if let session,
               session.metaDB === metaDB,
               let cached = session.wholeLibraryRatingCache,
               cached.version == visibilityVersion,
               cached.seedIdentity == seedIdentity,
               cached.bookTagsRevision == bookTagsRevision {
                return cached.entries
            }
            let entries = await metaDB.topRatingFacetsUnconstrained()
            if let session, session.metaDB === metaDB, session.bookTagsRevision == bookTagsRevision {
                session.wholeLibraryRatingCache = (visibilityVersion, seedIdentity, bookTagsRevision, entries)
            }
            return entries
        }
        let ids = await scopedIDs(ignoring: nil, state: ratingScopedState)
        return await metaDB.topRatingFacets(scopedTo: ids)
    }

    /// Builds a throwaway `FilterExpression` representing every popup field's
    /// current selections EXCEPT `field` (and except rating, which has its
    /// own scoping entry point below). Used purely for scoping — never
    /// written to `LibraryToolbarState`.
    private func otherFieldsExpression(ignoring field: AO3FacetField?, state: AO3FilterPopupState) -> FilterExpression {
        var includeGroup = FilterGroup(conjunction: .and)
        var excludeGroup = FilterGroup(conjunction: .and)

        func addTagRules(_ include: Set<String>, _ exclude: Set<String>, _ filterField: FilterField) {
            for value in include { includeGroup.rules.append(FilterRule(field: filterField, op: .equals, value: value)) }
            for value in exclude { excludeGroup.rules.append(FilterRule(field: filterField, op: .notEquals, value: value)) }
        }

        if field != .fandom { addTagRules(state.includedFandoms, state.excludedFandoms, .tag) }
        if field != .relationship { addTagRules(state.includedRelationships, state.excludedRelationships, .tag) }
        if field != .character { addTagRules(state.includedCharacters, state.excludedCharacters, .tag) }
        if field != .freeform { addTagRules(state.includedFreeforms, state.excludedFreeforms, .tag) }
        if field != .author { addTagRules(state.includedAuthors, state.excludedAuthors, .authorName) }
        if field != .warning {
            for warning in state.includedWarnings { includeGroup.rules.append(FilterRule(field: .warning, op: .equals, value: warning.rawValue)) }
            for warning in state.excludedWarnings { excludeGroup.rules.append(FilterRule(field: .warning, op: .notEquals, value: warning.rawValue)) }
        }
        if field != .category {
            for category in state.includedCategories { includeGroup.rules.append(FilterRule(field: .category, op: .equals, value: category.rawValue)) }
            for category in state.excludedCategories { excludeGroup.rules.append(FilterRule(field: .category, op: .notEquals, value: category.rawValue)) }
        }

        // Rating, crossover, and completion status always narrow every tag
        // facet — none of them has a same-type facet list of its own to
        // avoid self-narrowing.
        if let includedRating = state.includedRating {
            includeGroup.rules.append(FilterRule(field: .rating, op: .equals, value: includedRating.rawValue))
        }
        for rating in state.excludedRatings {
            excludeGroup.rules.append(FilterRule(field: .rating, op: .notEquals, value: rating.rawValue))
        }
        switch state.crossoverState {
        case .any: break
        case .includeOnly: includeGroup.rules.append(FilterRule(field: .crossover, op: .equals))
        case .excludeOnly: includeGroup.rules.append(FilterRule(field: .crossover, op: .notEquals))
        }
        switch state.completionState {
        case .any: break
        case .includeOnly: includeGroup.rules.append(FilterRule(field: .status, op: .equals, value: AO3CompletionStatus.complete.rawValue))
        case .excludeOnly: includeGroup.rules.append(FilterRule(field: .status, op: .equals, value: AO3CompletionStatus.workInProgress.rawValue))
        }

        if let wordsFrom = state.wordsFrom {
            includeGroup.rules.append(FilterRule(field: .wordCountGT, op: .equals, value: "\(wordsFrom)"))
        }
        if let wordsTo = state.wordsTo {
            includeGroup.rules.append(FilterRule(field: .wordCountLT, op: .equals, value: "\(wordsTo)"))
        }
        includeGroup.rules.append(contentsOf: state.passthroughRules)

        var expr = FilterExpression()
        expr.groups = [includeGroup, excludeGroup].filter { !$0.rules.isEmpty }
        expr.groupConjunction = .and
        return expr
    }

    /// Contextual tag search for inline autocomplete search boxes.
    func searchTags(
        query: String,
        field: AO3FacetField,
        fandomContext: [String] = [],
        limit: Int = 10
    ) async -> [(name: String, count: Int)] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if fandomContext.isEmpty {
            if field == .author, let authorSnapshot = library.suggestionStore.authorSnapshot {
                return authorSnapshot.search(query: trimmed, limit: limit).map { ($0.value, $0.frequency) }
            }
            if field != .author, let tagSnapshot = library.suggestionStore.tagSnapshot {
                let mask: UInt8?
                switch field {
                case .fandom:       mask = AO3TagRole.fandom.bitMask
                case .relationship: mask = AO3TagRole.relationship.bitMask
                case .character:    mask = AO3TagRole.character.bitMask
                case .freeform:     mask = AO3TagRole.freeform.bitMask
                case .warning:      mask = AO3TagRole.warning.bitMask
                case .category:     mask = AO3TagRole.category.bitMask
                case .author:       mask = nil
                }
                return tagSnapshot.search(query: trimmed, limit: limit, roleMask: mask).map { ($0.value, $0.frequency) }
            }
        }
        return await metaDB.searchTags(query: query, field: field, fandomContext: fandomContext, limit: limit)
    }

    /// Returns a lightweight copy of `state` with rating selections cleared,
    /// so rating's own scoping doesn't narrow against itself. Only rating
    /// fields are cleared; every other field's selections still apply.
    private func ratingExcludedState(_ state: AO3FilterPopupState) -> AO3FilterPopupState {
        let copy = AO3FilterPopupState(capturedDigest: state.capturedDigest)
        copy.includedFandoms = state.includedFandoms
        copy.excludedFandoms = state.excludedFandoms
        copy.includedRelationships = state.includedRelationships
        copy.excludedRelationships = state.excludedRelationships
        copy.includedCharacters = state.includedCharacters
        copy.excludedCharacters = state.excludedCharacters
        copy.includedFreeforms = state.includedFreeforms
        copy.excludedFreeforms = state.excludedFreeforms
        copy.includedWarnings = state.includedWarnings
        copy.excludedWarnings = state.excludedWarnings
        copy.includedCategories = state.includedCategories
        copy.excludedCategories = state.excludedCategories
        copy.includedAuthors = state.includedAuthors
        copy.excludedAuthors = state.excludedAuthors
        copy.crossoverState = state.crossoverState
        copy.completionState = state.completionState
        copy.wordsFrom = state.wordsFrom
        copy.wordsTo = state.wordsTo
        copy.passthroughRules = state.passthroughRules
        // includedRating/excludedRatings intentionally left at their defaults (nil/[]).
        return copy
    }
}
