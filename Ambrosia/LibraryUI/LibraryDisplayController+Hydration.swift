import Combine
import Foundation
import Observation

extension LibraryDisplayController {

    // MARK: - Rebuild Items & Series Grouping

    func rebuildItems() {
        guard !books.isEmpty, let metaDB = session.metaDB, let library = session.library else {
            rebuildTask?.cancel()
            items = books.map { .book($0) }
            rebuildDegraded = false
            rebuildDisplayModels()
            return
        }

        let pageBooks = books
        let shouldGroup = shouldGroupSeriesRows
        let anthologySnapshot = session.cachedAnthologyIDs
        let duplicateLoserSnapshot = session.cachedDuplicateLoserIDs
        let blockedSnapshot = ReaderPreferences.shared.hideBlockedBooks ? session.cachedBlockedIDs : []
        rebuildTask?.cancel()
        rebuildTask = Task {
            var degraded = false
            let pageIDs = pageBooks.map(\.id)
            let rebuildSignpost = LaunchSignposts.begin("page.rebuildMetadata")
            defer { LaunchSignposts.end("page.rebuildMetadata", rebuildSignpost) }

            async let pageMetadataTask = metaDB.ao3MetadataStore.ao3Metadata(for: pageIDs)
            async let pageDiagnosticsTask = metaDB.ao3MetadataStore.ao3ExtractionDiagnostics(for: pageIDs)
            async let entriesTask = metaDB.ao3MetadataStore.seriesEntries(for: pageIDs)
            async let singletonWarningsTask = metaDB.ao3MetadataStore.singletonNonLeadingSeriesEntries(for: pageIDs)

            let pageMetadata: [Int: AO3MetadataRecord]
            do {
                pageMetadata = try await pageMetadataTask
            } catch {
                degraded = true
                pageMetadata = [:]
            }
            let pageDiagnostics = (try? await pageDiagnosticsTask) ?? [:]
            let entries: [SeriesCacheEntry]
            do {
                entries = try await entriesTask
            } catch {
                degraded = true
                entries = []
            }
            let rawWarnings = (try? await singletonWarningsTask) ?? [:]

            if shouldGroup {
                let groupedEntries = Dictionary(
                    grouping: entries.filter { !anthologySnapshot.contains($0.calibreID) },
                    by: \.seriesKey
                )
                let seriesKeys = groupedEntries.keys.sorted()

                async let allEntriesTask = metaDB.ao3MetadataStore.seriesEntries(keys: seriesKeys)

                let allEntries: [SeriesCacheEntry]
                do {
                    allEntries = try await allEntriesTask
                } catch {
                    degraded = true
                    allEntries = []
                }
                let allIDs = Array(Set(allEntries.map(\.calibreID)))

                async let allBooksTask = library.booksForIDs(allIDs)
                async let seriesMetadataTask = metaDB.ao3MetadataStore.ao3Metadata(for: allIDs)
                async let seriesDiagnosticsTask = metaDB.ao3MetadataStore.ao3ExtractionDiagnostics(for: allIDs)
                async let fallbackWordCountsTask = library.fallbackWordCounts(ids: allIDs)

                let allBooks = await allBooksTask
                let seriesMetadata: [Int: AO3MetadataRecord]
                do {
                    seriesMetadata = try await seriesMetadataTask
                } catch {
                    degraded = true
                    seriesMetadata = [:]
                }
                let seriesDiagnostics = (try? await seriesDiagnosticsTask) ?? [:]
                let fallbackWordCounts = await fallbackWordCountsTask

                let warnings = self.enrichWarnings(rawWarnings, books: pageBooks)
                let byID = LibraryQueryHelpers.indexed(allBooks.map { ($0.id, $0) })
                let seriesByKey = buildSeriesGroups(
                    allEntries: allEntries,
                    byID: byID,
                    seriesMetadata: seriesMetadata,
                    seriesDiagnostics: seriesDiagnostics,
                    anthologyIDs: anthologySnapshot,
                    duplicateLoserIDs: duplicateLoserSnapshot,
                    blockedIDs: blockedSnapshot,
                    fallbackWordCounts: fallbackWordCounts
                )

                var collapsedIDs = Set<Int>()
                for group in seriesByKey.values {
                    collapsedIDs.formUnion(group.works.map(\.id))
                }

                let nextItems = assignSeriesItems(
                    pageBooks: pageBooks,
                    entries: entries,
                    seriesByKey: seriesByKey,
                    collapsedIDs: collapsedIDs,
                    singletonWarningsByCalibreID: warnings,
                    anthologyIDs: anthologySnapshot
                )

                guard !Task.isCancelled, session.library === library else { return }
                self.items = nextItems
                self.ao3Metadata = pageMetadata
                self.ao3ExtractionDiagnostics = pageDiagnostics
                self.singletonSeriesWarnings = warnings
                self.rebuildDegraded = degraded
                self.rebuildDisplayModels()
                self.loadBookStatesForCurrentPage()
            } else {
                guard !Task.isCancelled, session.library === library else { return }
                self.items = pageBooks.map { .book($0) }
                self.ao3Metadata = pageMetadata
                self.ao3ExtractionDiagnostics = pageDiagnostics
                self.singletonSeriesWarnings = self.enrichWarnings(rawWarnings, books: pageBooks)
                self.rebuildDegraded = degraded
                self.rebuildDisplayModels()
                self.loadBookStatesForCurrentPage()
            }
        }
    }

    func enrichWarnings(
        _ warnings: [Int: [SingletonSeriesWarning]],
        books: [CalibreBook]
    ) -> [Int: [SingletonSeriesWarning]] {
        let titlesByID = LibraryQueryHelpers.indexed(books.map { ($0.id, $0.displayTitle) })
        return warnings.reduce(into: [:]) { result, pair in
            let (id, warningsForBook) = pair
            result[id] = warningsForBook.map { warning in
                SingletonSeriesWarning(
                    seriesKey: warning.seriesKey,
                    seriesName: warning.seriesName,
                    seriesIndex: warning.seriesIndex,
                    title: titlesByID[id] ?? warning.title
                )
            }
        }
    }

    // MARK: - Metadata Batch Hydration

    /// Precomputes row display models once per page/metadata update so SwiftUI
    /// list rows do not rebuild tag pills or strip HTML during scroll.
    func rebuildDisplayModels() {
        rowContentEpoch &+= 1
        let hideFanworks = ReaderPreferences.shared.hideFanworksTagPill
        displayModelsHideFanworks = hideFanworks
        var nextBooks: [Int: BookRowDisplayModel] = [:]
        var nextSeries: [String: SeriesRowDisplayModel] = [:]
        nextBooks.reserveCapacity(items.count)

        for item in items {
            switch item {
            case .book(let book), .orphanedSeriesEntry(let book, _):
                nextBooks[book.id] = BookRowDisplayModel.build(
                    book: book,
                    ao3Metadata: ao3Metadata[book.id],
                    hideFanworksTagPill: hideFanworks
                )
            case .series(let series):
                nextSeries[series.seriesKey] = SeriesRowDisplayModel.build(
                    series: series,
                    hideFanworksTagPill: hideFanworks,
                    formatDate: SeriesListRow.formatDate
                )
            }
        }
        bookDisplayModels = nextBooks
        seriesDisplayModels = nextSeries
    }

    func displayModel(for book: CalibreBook, hideFanworksTagPill: Bool) -> BookRowDisplayModel {
        if displayModelsHideFanworks == hideFanworksTagPill, let cached = bookDisplayModels[book.id] {
            return cached
        }
        return BookRowDisplayModel.build(
            book: book,
            ao3Metadata: ao3Metadata[book.id],
            hideFanworksTagPill: hideFanworksTagPill
        )
    }

    func displayModel(for series: SeriesGroup, hideFanworksTagPill: Bool) -> SeriesRowDisplayModel {
        if displayModelsHideFanworks == hideFanworksTagPill, let cached = seriesDisplayModels[series.seriesKey] {
            return cached
        }
        return SeriesRowDisplayModel.build(
            series: series,
            hideFanworksTagPill: hideFanworksTagPill,
            formatDate: SeriesListRow.formatDate
        )
    }

    func loadBookStatesForCurrentPage() {
        bookStatesTask?.cancel()
        guard let metaDB = session.metaDB else { return }
        var idSet = Set(books.map(\.id))
        for item in items {
            if case .series(let series) = item {
                idSet.formUnion(series.works.map(\.id))
            }
        }
        let ids = Array(idSet)
        guard !ids.isEmpty else { return }
        bookStatesTask = Task {
            let states = await metaDB.readingHistoryStore.bookStates(for: ids)
            guard !Task.isCancelled else { return }
            self.bookStates = states
        }
    }

    // MARK: - Deferred Counts & Expansions

    func triggerDeferredSQLCountIfNeeded(query: SearchQuery) {
        guard let result = toolbarState.activeFilterResult, result.isSQLBacked, result.totalCount == nil else { return }
        filterCountTask?.cancel()
        let expectedFilter = toolbarState.filterExpression
        let expectedPinnedVersion = pinnedCollectionVersion
        filterCountTask = Task {
            guard let library = session.library else { return }
            let count = await library.bookCount(
                query: query,
                filter: expectedFilter,
                filterTagExpansions: cachedFilterTagExpansions,
                pinnedCollectionVersion: expectedPinnedVersion
            )
            guard !Task.isCancelled,
                  session.library === library,
                  toolbarState.filterExpression == expectedFilter,
                  pinnedCollectionVersion == expectedPinnedVersion else { return }
            if let current = toolbarState.activeFilterResult, current.isSQLBacked {
                let filterSignature = LibraryFilterDebug.summary(expression: toolbarState.filterExpression)
                let updated = FilterResult(
                    calibreIDs: [],
                    totalCount: count,
                    isSQLBacked: true,
                    filterSignature: filterSignature
                )
                lastHandledReloadToken = updated.reloadToken
                toolbarState.activeFilterResult = updated
                filteredCount = count
                commitSearchActivityLogEntry(resultCount: count)
            }
        }
    }

    func scheduleGroupAwareCountIfNeeded() {
        guard shouldGroupSeriesRows, let library = session.library else {
            visibleTotalCount = nil
            return
        }
        groupAwareCountTask?.cancel()
        let policy = currentVisibilityPolicy
        let version = session.visibilityVersion
        let pinnedCollectionVersion = self.pinnedCollectionVersion
        let filterForSQL = toolbarState.activeFilterResult?.isSQLBacked == true ? toolbarState.filterExpression : nil
        let query = queryWithCachedFullText(SearchQueryParser.parse(toolbarState.searchText))
        let restrictIDs = resolveRestrictIDs(query: query)
        let tagExpansions = cachedFilterTagExpansions

        groupAwareCountTask = Task {
            let count = await library.visibleBookCount(CalibreLibrary.PageQuery(
                query: query,
                filter: filterForSQL,
                restrictIDs: restrictIDs,
                visibility: policy,
                filterTagExpansions: tagExpansions,
                visibilityVersion: version,
                pinnedCollectionVersion: pinnedCollectionVersion
            ))
            guard !Task.isCancelled, session.library === library else { return }
            self.visibleTotalCount = count
        }
    }

    func resolveTagExpansionsIfNeeded() async {
        guard let metaDB = session.metaDB else { return }
        let rawQuery = SearchQueryParser.parse(toolbarState.searchText)
        let tagTerms = rawQuery.tagTerms
        guard !tagTerms.isEmpty else {
            resolvedTagExpansions = [:]
            return
        }
        let expectedLibrary = session.library
        let expansions = await TagExpansionResolver.resolvedTagExpansions(for: tagTerms, metaDB: metaDB)
        let currentTagTerms = SearchQueryParser.parse(toolbarState.searchText).tagTerms
        guard !Task.isCancelled, session.library === expectedLibrary, currentTagTerms == tagTerms else { return }
        self.resolvedTagExpansions = expansions
    }

    func queryWithCachedFullText(_ rawQuery: SearchQuery) -> SearchQuery {
        var query = rawQuery
        if let phrase = rawQuery.fulltextPhrase, !phrase.isEmpty {
            query.ftsMatchedIDs = session.cachedFulltextIDs(for: phrase)
        }
        return query
    }

    func startPendingSearchTextFullTextIfNeeded() -> Bool {
        let phrase = SearchQueryParser.parse(toolbarState.searchText).fulltextPhrase
        guard let phraseString = phrase, !phraseString.isEmpty else { return false }
        fullTextTask?.cancel()
        let expectedLibrary = session.library
        fullTextTask = Task {
            _ = await session.resolveFulltextIDs(for: phraseString)
            guard !Task.isCancelled,
                  session.library === expectedLibrary,
                  SearchQueryParser.parse(toolbarState.searchText).fulltextPhrase == phraseString else { return }
            scheduleLoadPage()
        }
        return true
    }

    func resolveRelevanceRankedIDs(query: SearchQuery) async -> (ranking: RelevanceRanking?, badges: [Int: SearchMatchBadge]?) {
        guard let library = session.library else { return (nil, nil) }

        var semanticHits: [(id: Int, score: Double)] = []
        if let phrase = query.semanticPhrase, !phrase.isEmpty {
            semanticHits = await session.semanticSearch(query: phrase)
        } else if !query.plainTerms.isEmpty && ReaderPreferences.shared.enableSemanticSearch {
            let joined = query.plainTerms.joined(separator: " ")
            semanticHits = await session.semanticSearch(query: joined)
        }

        guard !Task.isCancelled else { return (nil, nil) }

        let ftsIDs = query.ftsMatchedIDs ?? []
        let plan = RelevanceRankingPlanner.plan(
            ftsIDs: ftsIDs,
            semanticHits: semanticHits,
            hasPlainTerms: !query.plainTerms.isEmpty
        )

        switch plan {
        case .empty:
            let badges = computeSearchMatchBadges(query: query, fused: nil, semanticHits: [], ftsIDs: [])
            return (nil, badges)

        case .ftsOnly(let ids):
            let badges = computeSearchMatchBadges(query: query, fused: nil, semanticHits: [], ftsIDs: Set(ids))
            return (RelevanceRanking(ids: ids, isOrdered: false), badges)

        case .semanticOnly(let ranking, let hits):
            let badges = computeSearchMatchBadges(query: query, fused: nil, semanticHits: hits, ftsIDs: [])
            return (ranking, badges)

        case .fused(let ranking, let fused, let hits, let ftsIDs):
            let badges = computeSearchMatchBadges(query: query, fused: fused, semanticHits: hits, ftsIDs: ftsIDs)
            return (ranking, badges)

        case .needsLexicalFallback(let hits):
            let lexicalIDs = await library.fetchAllMatchingIDs(
                query: query,
                filter: toolbarState.activeFilterResult?.isSQLBacked == true ? toolbarState.filterExpression : nil,
                restrictIDs: resolveRestrictIDs(query: query),
                filterTagExpansions: cachedFilterTagExpansions
            )
            guard !Task.isCancelled else { return (nil, nil) }
            let (ranking, fused) = RelevanceRankingPlanner.fuseLexicalFallback(
                lexicalIDs: lexicalIDs,
                semanticHits: hits
            )
            let badges = computeSearchMatchBadges(query: query, fused: fused, semanticHits: hits, ftsIDs: [])
            return (ranking, badges)
        }
    }
}

extension LibraryDisplayController {
    func computeSearchMatchBadges(
        query: SearchQuery,
        fused: [HybridSearchResult]? = nil,
        semanticHits: [(id: Int, score: Double)]? = nil,
        ftsIDs: Set<Int> = []
    ) -> [Int: SearchMatchBadge] {
        var badges: [Int: SearchMatchBadge] = [:]

        if let fused {
            for result in fused {
                let semScore = result.semanticScore.map { Int(round($0 * 100)) }
                if let sem = semScore {
                    if result.lexicalRank != nil && result.semanticRank != nil {
                        badges[result.bookID] = .hybrid(semanticPercent: sem)
                    } else if result.semanticRank != nil {
                        badges[result.bookID] = .semantic(percent: sem)
                    }
                } else if result.lexicalRank != nil && ftsIDs.contains(result.bookID) {
                    badges[result.bookID] = .bodyText()
                }
            }
        } else if let semanticHits, !semanticHits.isEmpty {
            for hit in semanticHits {
                let percent = Int(round(hit.score * 100))
                badges[hit.id] = .semantic(percent: percent)
            }
        }

        for id in ftsIDs where badges[id] == nil {
            badges[id] = .bodyText()
        }

        return badges
    }

    func assignPrecisionBadgesForLoadedBooks(query: SearchQuery, books: [CalibreBook]) {
        guard !query.isEmpty else {
            if toolbarState.searchText.isEmpty && toolbarState.activeFilterResult == nil {
                searchMatchBadges.removeAll()
            }
            return
        }

        let exactTags = query.tagTerms.map(SearchTerm.parse).filter { $0.mode == .exact }.map(\.value)
        let exactTitles = query.titleTerms.map(SearchTerm.parse).filter { $0.mode == .exact }.map(\.value)
        let exactAuthors = query.authorTerms.map(SearchTerm.parse).filter { $0.mode == .exact }.map(\.value)
        let exactSeries = query.seriesTerms.map(SearchTerm.parse).filter { $0.mode == .exact }.map(\.value)

        guard !exactTags.isEmpty || !exactTitles.isEmpty || !exactAuthors.isEmpty || !exactSeries.isEmpty else {
            return
        }

        for book in books {
            if case .hybrid = searchMatchBadges[book.id] {
                continue
            }

            if let matchedTag = exactTags.first(where: { tag in
                book.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame })
            }) {
                searchMatchBadges[book.id] = .exactTag(matchedTag)
                continue
            }

            if exactTitles.contains(where: { $0.caseInsensitiveCompare(book.title) == .orderedSame }) {
                searchMatchBadges[book.id] = .exactTitle
                continue
            }

            if exactAuthors.contains(where: { author in
                book.authors.contains(where: { $0.caseInsensitiveCompare(author) == .orderedSame })
            }) {
                searchMatchBadges[book.id] = .exactAuthor
                continue
            }

            if let series = book.series, exactSeries.contains(where: { $0.caseInsensitiveCompare(series) == .orderedSame }) {
                searchMatchBadges[book.id] = .exactSeries
                continue
            }
        }
    }

    func commitSearchActivityLogEntry(resultCount: Int) {
        let text = toolbarState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let expr = toolbarState.filterExpression.hasCompleteRules ? toolbarState.filterExpression : nil
        guard !text.isEmpty || expr != nil else { return }
        SearchActivityLog.shared.append(
            searchText: text,
            filterExpression: expr,
            resultCount: resultCount,
            metaDB: session.metaDB
        )
    }
}
