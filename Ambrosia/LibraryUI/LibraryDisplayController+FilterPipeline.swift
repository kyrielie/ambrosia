import Combine
import Foundation
import Observation

extension LibraryDisplayController {

    // MARK: - Filter Application (Unified 3-Branch Execution)

    func applyFilterRules(resetPage: Bool = true) {
        pinCollectionSnapshot()
        let pinnedCollectionVersionAtStart = pinnedCollectionVersion
        let applyStart = LibraryFilterDebug.now()
        fullTextTask?.cancel()
        fullTextTask = nil
        filterCountTask?.cancel()
        filterComputeTask?.cancel()
        filterComputeTask = nil

        guard let library = session.library else {
            toolbarState.cancelLibraryFilterApplication()
            return
        }

        guard toolbarState.filterExpression.hasCompleteRules else {
            filteredCount = nil
            visibleTotalCount = nil
            cachedFilterTagExpansions = [:]
            toolbarState.clearPendingFullTextSearch()
            toolbarState.activeFilterResult = nil
            lastHandledReloadToken = nil
            lastObservedReloadToken = nil
            lastObservedSortField = toolbarState.sortField
            lastObservedAscending = toolbarState.ascending
            toolbarState.cancelLibraryFilterApplication()
            if resetPage { offsetState.resetForNewFilter() }
            scheduleLoadPage()
            return
        }

        let expression = toolbarState.filterExpression
        LibraryFilterDebug.log("applyFilter.start", [
            "surface": "displayController",
            "rules": LibraryFilterDebug.summary(expression: expression),
            "sqlPageable": expression.isSQLPageable
        ])

        // Branch A: Fast SQL-Pageable
        if expression.isSQLPageable {
            let filterSignature = LibraryFilterDebug.summary(expression: expression)
            if let existing = toolbarState.activeFilterResult,
               existing.isSQLBacked,
               let existingTotalCount = existing.totalCount,
               existing.filterSignature == filterSignature {
                lastHandledReloadToken = existing.reloadToken
                toolbarState.clearPendingFullTextSearch()
                toolbarState.cancelLibraryFilterApplication()
                commitSearchActivityLogEntry(resultCount: existingTotalCount)
                if resetPage { offsetState.resetForNewFilter() }
                scheduleLoadPage()
                LibraryFilterDebug.log("applyFilter.end", [
                    "surface": "displayController",
                    "mode": "sqlPagedDeferredCount.reuseCount",
                    "elapsedMS": LibraryFilterDebug.elapsedMS(since: applyStart)
                ])
                return
            }
            let newResult = FilterResult(calibreIDs: [], isSQLBacked: true)
            lastHandledReloadToken = newResult.reloadToken
            toolbarState.activeFilterResult = newResult
            toolbarState.clearPendingFullTextSearch()
            toolbarState.cancelLibraryFilterApplication()
            if resetPage { offsetState.resetForNewFilter() }
            scheduleLoadPage()
            LibraryFilterDebug.log("applyFilter.end", [
                "surface": "displayController",
                "mode": "sqlPagedDeferredCount",
                "elapsedMS": LibraryFilterDebug.elapsedMS(since: applyStart)
            ])
            return
        }

        // Branch B: LRU Cache
        if let cached = session.cachedFilterResult(
            for: expression,
            visibilitySignature: filterVisibilitySignature,
            pinnedCollectionVersion: pinnedCollectionVersionAtStart
        ) {
            toolbarState.activeFilterResult = cached
            toolbarState.clearPendingFullTextSearch()
            toolbarState.cancelLibraryFilterApplication()
            lastHandledReloadToken = cached.reloadToken
            commitSearchActivityLogEntry(resultCount: cached.totalCount ?? cached.calibreIDs.count)
            if resetPage { offsetState.resetForNewFilter() }
            scheduleLoadPage()
            LibraryFilterDebug.log("applyFilter.end", [
                "surface": "displayController",
                "mode": "cachedFilterResult",
                "elapsedMS": LibraryFilterDebug.elapsedMS(since: applyStart)
            ])
            return
        }

        // Branch C: Full Evaluator Compute
        let token = toolbarState.beginLibraryFilterApplication()
        let fulltextRules = expression.groups.flatMap(\.rules)
            .filter { $0.field == .fulltext && $0.isComplete }
        if let firstPendingRule = fulltextRules.first(where: { session.fulltextState(for: $0.value) == .unknown }) {
            startPendingFilterFullText(rule: firstPendingRule, token: token)
            return
        }

        let bookTagsRevisionAtStart = session.bookTagsRevision
        let evaluator = FilterEvaluator(
            library: library,
            ftsLibrary: fulltextRules.isEmpty ? session.ftsLibrary : session.ensureFTSLibraryLoaded(),
            metaDB: session.metaDB,
            collectionStore: session.collectionStore,
            ruleMatchCache: session.ruleMatchCache,
            bookTagsRevision: bookTagsRevisionAtStart
        )

        // Incremental Narrowing Optimization
        if IncrementalFilterFlag.isEnabled,
           let narrowing = session.narrowingBase(
            for: expression,
            visibilitySignature: filterVisibilitySignature,
            pinnedCollectionVersion: pinnedCollectionVersionAtStart
           ) {
            filterComputeTask = Task {
                let delta = narrowing.delta
                let deltaExpression = IncrementalFilterPlanner.deltaExpression(for: delta)
                let fulltextMap = LibraryQueryHelpers.fulltextMap(
                    values: delta.field == .fulltext ? [delta.value] : []
                ) { self.session.cachedFulltextIDs(for: $0) }
                let baseIDs = narrowing.base.calibreIDs
                guard let evaluated = await evaluator.evaluate(expression: deltaExpression,
                                                               fulltextMap: fulltextMap,
                                                               candidates: Set(baseIDs),
                                                               collectionMapOverride: self.pinnedCollectionMembership) else {
                    if self.toolbarState.libraryFilterApplicationToken == token, !Task.isCancelled {
                        self.toolbarState.finishLibraryFilterApplication(token: token)
                        self.scheduleLoadPage()
                    }
                    return
                }
                let deltaSet = Set(evaluated.result.calibreIDs)
                let narrowedIDs = baseIDs.filter { deltaSet.contains($0) }
                guard self.toolbarState.libraryFilterApplicationToken == token, !Task.isCancelled else { return }
                defer { self.toolbarState.finishLibraryFilterApplication(token: token) }
                let narrowed = FilterResult(calibreIDs: narrowedIDs, totalCount: narrowedIDs.count)
                self.commitSearchActivityLogEntry(resultCount: narrowedIDs.count)
                self.session.rememberFilterResult(
                    narrowed, for: expression,
                    visibilitySignature: self.filterVisibilitySignature,
                    pinnedCollectionVersion: pinnedCollectionVersionAtStart,
                    bookTagsRevision: bookTagsRevisionAtStart
                )
                self.toolbarState.clearPendingFullTextSearch()
                self.cachedFilterTagExpansions = self.cachedFilterTagExpansions.merging(evaluated.tagExpansions) { _, new in new }
                self.lastHandledReloadToken = narrowed.reloadToken
                self.toolbarState.activeFilterResult = narrowed
                if resetPage { self.offsetState.resetForNewFilter() }
                self.scheduleLoadPage()
            }
            return
        }

        filterComputeTask = Task {
            let fulltextMap = LibraryQueryHelpers.fulltextMap(values: fulltextRules.map(\.value)) {
                self.session.cachedFulltextIDs(for: $0)
            }
            guard let evaluated = await evaluator.evaluate(expression: expression,
                                                           fulltextMap: fulltextMap,
                                                           collectionMapOverride: pinnedCollectionMembership) else {
                if self.toolbarState.libraryFilterApplicationToken == token, !Task.isCancelled {
                    self.toolbarState.finishLibraryFilterApplication(token: token)
                    self.scheduleLoadPage()
                }
                return
            }
            let finalResult = evaluated.result
            let filterTagExpansions = evaluated.tagExpansions

            let visibilitySignature = self.filterVisibilitySignature
            let visibleFilteredIDs = currentVisibilityPolicy.filter(finalResult.calibreIDs)

            guard self.toolbarState.libraryFilterApplicationToken == token, !Task.isCancelled else { return }
            defer { self.toolbarState.finishLibraryFilterApplication(token: token) }

            let cacheableResult = FilterResult(
                calibreIDs: visibleFilteredIDs,
                totalCount: visibleFilteredIDs.count
            )
            self.toolbarState.activeFilterResult = cacheableResult
            self.commitSearchActivityLogEntry(resultCount: cacheableResult.totalCount ?? visibleFilteredIDs.count)
            self.session.rememberFilterResult(
                cacheableResult, for: expression, visibilitySignature: visibilitySignature,
                pinnedCollectionVersion: pinnedCollectionVersionAtStart,
                bookTagsRevision: bookTagsRevisionAtStart
            )
            self.toolbarState.clearPendingFullTextSearch()
            self.cachedFilterTagExpansions = filterTagExpansions
            self.lastHandledReloadToken = cacheableResult.reloadToken

            if resetPage { self.offsetState.resetForNewFilter() }
            self.scheduleLoadPage()
            LibraryFilterDebug.log("applyFilter.end", [
                "surface": "displayController",
                "mode": "explicitIDs",
                "ids": visibleFilteredIDs.count,
                "elapsedMS": LibraryFilterDebug.elapsedMS(since: applyStart)
            ])
        }
    }

    func startPendingFilterFullText(rule: FilterRule, token applicationToken: UUID) {
        let phrase = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else {
            toolbarState.finishLibraryFilterApplication(token: applicationToken)
            return
        }
        fullTextTask?.cancel()
        fullTextTask = Task {
            _ = await session.resolveFulltextIDs(for: phrase)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.toolbarState.libraryFilterApplicationToken == applicationToken else { return }
                self.applyFilterRules()
            }
        }
    }

    // MARK: - Load Page Orchestration

    @discardableResult
    func scheduleLoadPage(accumulate: Bool = false) -> Task<Void, Never> {
        loadGeneration += 1
        let gen = loadGeneration
        loadPageTask?.cancel()
        isLoading = true

        let task = Task {
            await self.executeLoadPage(generation: gen, accumulate: accumulate)
        }
        loadPageTask = task
        return task
    }

    func executeLoadPage(generation: Int, accumulate: Bool) async {
        guard generation == loadGeneration, !Task.isCancelled else {
            if generation == loadGeneration { isLoading = false }
            return
        }
        guard let library = session.library else {
            books = []
            items = []
            bookDisplayModels = [:]
            seriesDisplayModels = [:]
            isLoading = false
            return
        }

        guard session.snapshotsReady else {
            isLoading = false
            return
        }

        let rawQuery = toolbarState.searchText.isEmpty
            ? SearchQuery(tagTerms: [], authorTerms: [], titleTerms: [], plainTerms: [])
            : SearchQueryParser.parse(toolbarState.searchText)
        var query = queryWithCachedFullText(rawQuery)
        query.expandedTagTerms = resolvedTagExpansions

        if rawQuery.fulltextPhrase?.isEmpty == false && query.ftsMatchedIDs == nil {
            _ = startPendingSearchTextFullTextIfNeeded()
            isLoading = false
            return
        }

        let pageQuerySignpost = LaunchSignposts.begin("page.query")
        defer { LaunchSignposts.end("page.query", pageQuerySignpost) }

        var loadedPageBooks: [CalibreBook] = []
        var pageHasMore = false
        var pendingSearchMatchBadges: [Int: SearchMatchBadge]?
        var shouldTriggerDeferredSQLCount = false

        if toolbarState.sortField == .relevance {
            if rawQuery.isEmpty && toolbarState.activeFilterResult == nil {
                toolbarState.clearRelevanceSortIfNeeded()
            }
            let resolved = await resolveRelevanceRankedIDs(query: query)
            guard generation == loadGeneration, !Task.isCancelled, session.library === library else { return }
            let ranking = resolved.ranking
            pendingSearchMatchBadges = resolved.badges
            let mergedExpansions = TagRelevanceTargets.mergedExpansions(
                filter: cachedFilterTagExpansions,
                search: resolvedTagExpansions
            )
            let relevanceTargets = TagRelevanceTargets.make(
                expression: toolbarState.filterExpression,
                query: query,
                expansions: mergedExpansions
            )
            let (page, hasMore) = await library.relevanceSortedPage(
                offset: offsetState.currentPage * pageSize, limit: pageSize, ascending: toolbarState.ascending,
                CalibreLibrary.PageQuery(
                    query: query,
                    filter: toolbarState.activeFilterResult?.isSQLBacked == true ? toolbarState.filterExpression : nil,
                    restrictIDs: resolveRestrictIDs(query: query),
                    visibility: currentVisibilityPolicy,
                    filterTagExpansions: cachedFilterTagExpansions,
                    visibilityVersion: session.visibilityVersion,
                    pinnedCollectionVersion: pinnedCollectionVersion,
                    metaDB: session.metaDB,
                    rankedIDs: ranking?.ids,
                    relevanceTargets: relevanceTargets,
                    rankedIDsAreOrdered: ranking?.isOrdered ?? true
                )
            )
            loadedPageBooks = page
            pageHasMore = hasMore
            shouldTriggerDeferredSQLCount = true
        } else if toolbarState.sortField == .random {
            let (page, hasMore) = await library.randomSortedPage(
                offset: offsetState.currentPage * pageSize, limit: pageSize,
                CalibreLibrary.PageQuery(
                    query: query,
                    filter: toolbarState.activeFilterResult?.isSQLBacked == true ? toolbarState.filterExpression : nil,
                    restrictIDs: resolveRestrictIDs(query: query),
                    visibility: currentVisibilityPolicy,
                    filterTagExpansions: cachedFilterTagExpansions,
                    visibilityVersion: session.visibilityVersion,
                    pinnedCollectionVersion: pinnedCollectionVersion,
                )
            )
            loadedPageBooks = page
            pageHasMore = hasMore
        } else if toolbarState.sortField == .wordCount {
            let (page, hasMore) = await library.wordCountSortedPage(
                offset: offsetState.currentPage * pageSize, limit: pageSize, ascending: toolbarState.ascending,
                CalibreLibrary.PageQuery(
                    query: query,
                    filter: toolbarState.activeFilterResult?.isSQLBacked == true ? toolbarState.filterExpression : nil,
                    restrictIDs: resolveRestrictIDs(query: query),
                    visibility: currentVisibilityPolicy,
                    filterTagExpansions: cachedFilterTagExpansions,
                    visibilityVersion: session.visibilityVersion,
                    pinnedCollectionVersion: pinnedCollectionVersion,
                )
            )
            loadedPageBooks = page
            pageHasMore = hasMore
            shouldTriggerDeferredSQLCount = true
        } else if toolbarState.sortField == .kudos {
            let (page, hasMore) = await library.kudosSortedPage(
                offset: offsetState.currentPage * pageSize, limit: pageSize, ascending: toolbarState.ascending,
                CalibreLibrary.PageQuery(
                    query: query,
                    filter: toolbarState.activeFilterResult?.isSQLBacked == true ? toolbarState.filterExpression : nil,
                    restrictIDs: resolveRestrictIDs(query: query),
                    visibility: currentVisibilityPolicy,
                    filterTagExpansions: cachedFilterTagExpansions,
                    visibilityVersion: session.visibilityVersion,
                    pinnedCollectionVersion: pinnedCollectionVersion,
                )
            )
            loadedPageBooks = page
            pageHasMore = hasMore
            shouldTriggerDeferredSQLCount = true
        } else if toolbarState.sortField == .published || toolbarState.sortField == .updated {
            let (page, hasMore) = await library.dateSortedPage(
                offset: offsetState.currentPage * pageSize,
                limit: pageSize,
                field: toolbarState.sortField,
                ascending: toolbarState.ascending,
                CalibreLibrary.PageQuery(
                    query: query,
                    filter: toolbarState.activeFilterResult?.isSQLBacked == true ? toolbarState.filterExpression : nil,
                    restrictIDs: resolveRestrictIDs(query: query),
                    visibility: currentVisibilityPolicy,
                    filterTagExpansions: cachedFilterTagExpansions,
                    visibilityVersion: session.visibilityVersion,
                    pinnedCollectionVersion: pinnedCollectionVersion
                )
            )
            loadedPageBooks = page
            pageHasMore = hasMore
            shouldTriggerDeferredSQLCount = true
        } else if toolbarState.sortField == .title && shouldGroupSeriesRows {
            let (page, hasMore) = await library.groupAwareTitleSortedPage(
                offset: offsetState.currentPage * pageSize, limit: pageSize, ascending: toolbarState.ascending,
                CalibreLibrary.PageQuery(
                    query: query,
                    filter: toolbarState.activeFilterResult?.isSQLBacked == true ? toolbarState.filterExpression : nil,
                    restrictIDs: resolveRestrictIDs(query: query),
                    visibility: currentVisibilityPolicy,
                    filterTagExpansions: cachedFilterTagExpansions,
                    visibilityVersion: session.visibilityVersion,
                    pinnedCollectionVersion: pinnedCollectionVersion,
                    metaDB: session.metaDB
                )
            )
            loadedPageBooks = page
            pageHasMore = hasMore
            shouldTriggerDeferredSQLCount = true
        } else if let result = toolbarState.activeFilterResult, result.isSQLBacked {
            let (page, hasMore) = await executeGroupAwareSQLDrain(library: library, query: query, generation: generation, filter: toolbarState.filterExpression)
            loadedPageBooks = page
            pageHasMore = hasMore
            shouldTriggerDeferredSQLCount = true
        } else if let result = toolbarState.activeFilterResult, !result.calibreIDs.isEmpty {
            let ids = currentVisibilityPolicy.filter(LibraryQueryHelpers.intersect(result.calibreIDs, with: query.ftsMatchedIDs))
            let raw = await library.books(
                ids: ids,
                offset: offsetState.currentPage * pageSize, limit: pageSize + 1,
                sort: toolbarState.sortField, ascending: toolbarState.ascending,
                query: query
            )
            pageHasMore = raw.count > pageSize
            loadedPageBooks = Array(raw.prefix(pageSize))
        } else if toolbarState.activeFilterResult != nil {
            loadedPageBooks = []
            pageHasMore = false
        } else {
            // Unfiltered
            if shouldGroupSeriesRows {
                let (page, hasMore) = await executeGroupAwareSQLDrain(library: library, query: query, generation: generation, filter: nil)
                loadedPageBooks = page
                pageHasMore = hasMore
            } else {
                let raw = await library.books(
                    offset: offsetState.currentPage * pageSize, limit: pageFetchLimit,
                    sort: toolbarState.sortField, ascending: toolbarState.ascending,
                    query: query,
                    filter: nil,
                    filterTagExpansions: cachedFilterTagExpansions,
                    visibilityVersion: session.visibilityVersion,
                    pinnedCollectionVersion: pinnedCollectionVersion,
                )
                let visible = currentVisibilityPolicy.filter(raw)
                pageHasMore = raw.count == pageFetchLimit || visible.count > pageSize
                loadedPageBooks = Array(visible.prefix(pageSize))
            }
        }

        guard generation == loadGeneration, !Task.isCancelled else {
            if generation == loadGeneration { isLoading = false }
            return
        }

        if let pendingSearchMatchBadges {
            self.searchMatchBadges = pendingSearchMatchBadges
        }
        if shouldTriggerDeferredSQLCount {
            triggerDeferredSQLCountIfNeeded(query: query)
        }

        if accumulate {
            books.append(contentsOf: loadedPageBooks)
        } else {
            books = loadedPageBooks
        }
        hasNextPage = pageHasMore
        isLoading = false
        didFinishFirstLoad = true

        rebuildItems()
        assignPrecisionBadgesForLoadedBooks(query: query, books: loadedPageBooks)
        scheduleGroupAwareCountIfNeeded()
    }

    func resolveRestrictIDs(query: SearchQuery) -> [Int]? {
        guard let result = toolbarState.activeFilterResult else { return nil }
        if result.isSQLBacked { return nil }
        if result.calibreIDs.isEmpty { return [] }
        return LibraryQueryHelpers.intersect(result.calibreIDs, with: query.ftsMatchedIDs)
    }

    // MARK: - Group-Aware SQL Drain

    func executeGroupAwareSQLDrain(
        library: CalibreLibrary,
        query: SearchQuery,
        generation: Int,
        filter: FilterExpression?
    ) async -> ([CalibreBook], Bool) {
        guard shouldGroupSeriesRows else {
            let raw = await library.books(
                offset: offsetState.currentPage * pageSize, limit: pageFetchLimit,
                sort: toolbarState.sortField, ascending: toolbarState.ascending,
                query: query,
                filter: filter,
                filterTagExpansions: cachedFilterTagExpansions,
                visibilityVersion: session.visibilityVersion,
                pinnedCollectionVersion: pinnedCollectionVersion,
            )
            let visible = currentVisibilityPolicy.filter(raw)
            let hasMore = raw.count == pageFetchLimit || visible.count > pageSize
            return (Array(visible.prefix(pageSize)), hasMore)
        }

        let isNewPage = offsetState.currentPage == offsetState.rawSQLOffsetByPage.count
        let pageAtStart = offsetState.currentPage
        let startOffset: Int
        var visible: [CalibreBook]

        if isNewPage {
            startOffset = offsetState.rawSQLOffsetFrontier
            visible = offsetState.rawSQLOffsetOverflowFrontier
        } else if offsetState.currentPage < offsetState.rawSQLOffsetByPage.count {
            startOffset = offsetState.rawSQLOffsetByPage[offsetState.currentPage]
            visible = offsetState.seedOverflowByPage[offsetState.currentPage]
        } else {
            startOffset = offsetState.rawSQLOffsetFrontier
            visible = offsetState.rawSQLOffsetOverflowFrontier
        }

        var offset = startOffset
        var exhausted = false
        var iterations = 0
        let maxIterations = 40

        while visible.count < pageSize && iterations < maxIterations {
            iterations += 1
            let raw = await library.books(
                offset: offset, limit: pageFetchLimit,
                sort: toolbarState.sortField, ascending: toolbarState.ascending,
                query: query,
                filter: filter,
                filterTagExpansions: cachedFilterTagExpansions,
                visibilityVersion: session.visibilityVersion,
                pinnedCollectionVersion: pinnedCollectionVersion,
            )
            guard !Task.isCancelled, generation == loadGeneration, session.library === library else { break }
            offset += raw.count
            visible.append(contentsOf: currentVisibilityPolicy.filter(raw))
            if raw.count < pageFetchLimit { exhausted = true; break }
        }

        guard !Task.isCancelled, generation == loadGeneration, session.library === library else { return ([], false) }

        let overflow = Array(visible.dropFirst(pageSize))
        if isNewPage {
            offsetState.commitNewPage(
                page: pageAtStart, startOffset: startOffset,
                newFrontier: offset, overflow: overflow
            )
        }

        let hasMore = !exhausted || visible.count > pageSize
        return (Array(visible.prefix(pageSize)), hasMore)
    }

}
