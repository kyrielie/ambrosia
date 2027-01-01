import Combine
import Foundation
import Observation

// MARK: - LibraryDisplayController
//
// Extracted as part of Phase 2 (Presentation Model & View Controller Unification).
// Single `@Observable` `@MainActor` controller that owns the query planner,
// 3-branch filter execution, pagination offset bookkeeping, series grouping,
// and metadata hydration for both List mode (LibraryRootView) and Email mode
// (EmailLibraryViewController).
//
// Consolidates the query orchestration formerly duplicated across ~5,000 lines
// of code into this single controller, eliminating cross-surface reload races
// (suppressNextReloadToken), redundant re-fetches on mode switch, and divergent
// series-grouping drain bugs.
@Observable
@MainActor
final class LibraryDisplayController {

    // MARK: - Dependencies

    let session: LibrarySession
    let toolbarState: LibraryToolbarState

    // MARK: - Published Display State

    var items: [LibraryItem] = []
    var books: [CalibreBook] = []
    var bookStates: [Int: BookState] = [:] {
        didSet {
            rowContentEpoch &+= 1
            recomputeLastOpenedBookID()
        }
    }
    var lastOpenedBookID: Int?
    var rowContentEpoch: Int = 0
    var ao3Metadata: [Int: AO3MetadataRecord] = [:]
    var ao3ExtractionDiagnostics: [Int: AO3ExtractionDiagnostic] = [:]
    var singletonSeriesWarnings: [Int: [SingletonSeriesWarning]] = [:]
    var bookDisplayModels: [Int: BookRowDisplayModel] = [:]
    var seriesDisplayModels: [String: SeriesRowDisplayModel] = [:]
    var displayModelsHideFanworks: Bool = ReaderPreferences.shared.hideFanworksTagPill

    // MARK: - Selection State (Used prominently in Email / Split mode)

    var selectedItemID: String? {
        didSet {
            updateSelectedBook()
        }
    }
    var selectedItemIDs: Set<String> = [] {
        didSet {
            let singleID = selectedItemIDs.count == 1 ? selectedItemIDs.first : nil
            if selectedItemID != singleID {
                selectedItemID = singleID
            } else {
                updateSelectedBook()
            }
        }
    }
    var selectedBook: CalibreBook? {
        didSet {
            Task { @MainActor in
                LibraryRouter.shared.updateReaderMenuState()
            }
        }
    }

    var selectedItems: [LibraryItem] {
        guard !selectedItemIDs.isEmpty else { return [] }
        return items.filter { selectedItemIDs.contains($0.id) }
    }

    // MARK: - Pagination & Offset State

    var offsetState = PagingOffsetState()
    var hasNextPage = false
    var hasPreviousPage: Bool { offsetState.currentPage > 0 }
    let pageSize = 25
    var pageFetchLimit: Int { (pageSize * 3) + 1 }

    // MARK: - Aggregation & Status Metrics

    var filteredCount: Int?
    var visibleTotalCount: Int?
    var isLoading: Bool = false
    var didFinishFirstLoad: Bool = false
    var rebuildDegraded: Bool = false

    // MARK: - AO3 Filter Sidebar Caching
    var cachedAO3FacetController: AO3FilterFacetController?
    var cachedAO3FilterPopupState: AO3FilterPopupState?
    @ObservationIgnored private var cacheRegistryToken: UUID?

    // MARK: - Internal Tasks & Generation Counters

    enum TaskSlot: Hashable, Sendable {
        case loadPage, filterCompute, filterCount, searchCount, fullText
        case rebuild, bookStates, coalescedVisibilityRefresh, groupAwareCount
    }

    var loadGeneration = 0
    @ObservationIgnored let taskSlots = TaskSlotRegistry<TaskSlot>()
    var loadPageTask: Task<Void, Never>? {
        get { taskSlots[.loadPage] }
        set { taskSlots[.loadPage] = newValue }
    }
    var filterComputeTask: Task<Void, Never>? {
        get { taskSlots[.filterCompute] }
        set { taskSlots[.filterCompute] = newValue }
    }
    var filterCountTask: Task<Void, Never>? {
        get { taskSlots[.filterCount] }
        set { taskSlots[.filterCount] = newValue }
    }
    var searchCountTask: Task<Void, Never>? {
        get { taskSlots[.searchCount] }
        set { taskSlots[.searchCount] = newValue }
    }
    var fullTextTask: Task<Void, Never>? {
        get { taskSlots[.fullText] }
        set { taskSlots[.fullText] = newValue }
    }
    var rebuildTask: Task<Void, Never>? {
        get { taskSlots[.rebuild] }
        set { taskSlots[.rebuild] = newValue }
    }
    var bookStatesTask: Task<Void, Never>? {
        get { taskSlots[.bookStates] }
        set { taskSlots[.bookStates] = newValue }
    }
    var coalescedVisibilityRefreshTask: Task<Void, Never>? {
        get { taskSlots[.coalescedVisibilityRefresh] }
        set { taskSlots[.coalescedVisibilityRefresh] = newValue }
    }
    var groupAwareCountTask: Task<Void, Never>? {
        get { taskSlots[.groupAwareCount] }
        set { taskSlots[.groupAwareCount] = newValue }
    }
    var cancellables: Set<AnyCancellable> = []
    let debouncer = DebounceTimer(delay: 0.4)

    // MARK: - Search Match Badges
    public var searchMatchBadges: [Int: SearchMatchBadge] = [:]

    // MARK: - Cached Query Expansions & Observation Baselines

    var resolvedTagExpansions: [String: [String]] = [:]
    var cachedFilterTagExpansions: [String: [String]] = [:]
    var lastHandledReloadToken: String?
    var lastObservedSearchText: String = ""
    var lastObservedSortField: SortField = .title
    var lastObservedAscending: Bool = true
    var lastObservedReshuffleToken: Bool = false
    var lastObservedGroupBySeries: Bool = false
    var lastObservedFilterExpression: FilterExpression = FilterExpression()
    var lastObservedReloadToken: String?
    var lastObservedLibraryHash: String?
    var pinnedCollectionVersion: Int
    var pinnedCollectionMembership: [String: Set<Int>]

    // MARK: - Initialization

    init(session: LibrarySession, toolbarState: LibraryToolbarState) {
        self.session = session
        self.toolbarState = toolbarState
        self.pinnedCollectionVersion = session.collectionVersion
        self.pinnedCollectionMembership = session.pinnableCollectionMembership()
        self.lastObservedSearchText = toolbarState.searchText
        self.lastObservedSortField = toolbarState.sortField
        self.lastObservedAscending = toolbarState.ascending
        self.lastObservedReshuffleToken = toolbarState.reshuffleToken
        self.lastObservedGroupBySeries = toolbarState.groupBySeries
        self.lastObservedFilterExpression = toolbarState.filterExpression
        self.lastObservedReloadToken = toolbarState.activeFilterResult?.reloadToken
        self.lastObservedLibraryHash = session.isOpen ? session.activeLibraryHash : nil

        cacheRegistryToken = CacheRegistry.shared.register(name: "LibraryDisplayController") { [weak self] _ in
            self?.trimTransientCaches()
        }
        startObserving()
        if session.isOpen {
            if !applyRestoredLastViewIfNeeded() {
                if toolbarState.filterExpression.hasCompleteRules {
                    applyFilterRules(resetPage: true)
                } else {
                    scheduleLoadPage()
                }
            }
        }
    }

    deinit {
        if let token = cacheRegistryToken {
            Task { @MainActor in
                CacheRegistry.shared.unregister(token)
            }
        }
        taskSlots.cancelAll()
        debouncer.cancel()
    }

    func trimTransientCaches() {
        cachedAO3FacetController = nil
        cachedAO3FilterPopupState = nil
        cachedFilterTagExpansions.removeAll()
    }

    @discardableResult
    func applyRestoredLastViewIfNeeded() -> Bool {
        guard session.snapshotsReady else { return false }
        let hash = session.activeLibraryHash
        if toolbarState.recordingLastViewHash != hash { toolbarState.stopRecordingLastView() }
        defer { toolbarState.beginRecordingLastView(libraryHash: hash) }
        guard let restored = session.takeRestoredLastView(), toolbarState.isAtDefaultView else { return false }
        offsetState.resetForNewFilter()
        let expression = restored.filterExpression ?? FilterExpression()
        toolbarState.sortField = restored.sortField
        toolbarState.ascending = restored.ascending
        toolbarState.filterExpression = expression
        lastObservedSortField = restored.sortField
        lastObservedAscending = restored.ascending
        lastObservedFilterExpression = expression
        if expression.hasCompleteRules {
            applyFilterRules()
        } else {
            scheduleLoadPage()
        }
        return true
    }

    // MARK: - Observation Orchestration

    func startObserving() {
        scheduleToolbarObservation()
        startObservingPreferences()
        startObservingNotifications()

        toolbarState.registerFilterCommitHandler { [weak self] rule in
            self?.addOrReplaceRule(rule)
        }
    }

    func scheduleToolbarObservation() {
        withObservationTracking {
            _ = self.toolbarState.sortField
            _ = self.toolbarState.ascending
            _ = self.toolbarState.reshuffleToken
            _ = self.toolbarState.groupBySeries
            _ = self.toolbarState.filterExpression
            _ = self.toolbarState.searchText
            _ = self.toolbarState.activeFilterResult?.reloadToken
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handleToolbarStateChange()
                self.scheduleToolbarObservation()
            }
        }
    }

    func handleToolbarStateChange() {
        var queryChanged = false
        if toolbarState.sortField != lastObservedSortField {
            lastObservedSortField = toolbarState.sortField
            pinCollectionSnapshot()
            offsetState.resetForNewFilter()
            queryChanged = true
        }
        if toolbarState.ascending != lastObservedAscending {
            lastObservedAscending = toolbarState.ascending
            pinCollectionSnapshot()
            offsetState.resetForNewFilter()
            queryChanged = true
        }
        if toolbarState.reshuffleToken != lastObservedReshuffleToken {
            lastObservedReshuffleToken = toolbarState.reshuffleToken
            pinCollectionSnapshot()
            queryChanged = true
        }
        if toolbarState.groupBySeries != lastObservedGroupBySeries {
            lastObservedGroupBySeries = toolbarState.groupBySeries
            pinCollectionSnapshot()
            offsetState.resetForNewFilter()
            queryChanged = true
        }
        if toolbarState.filterExpression != lastObservedFilterExpression {
            lastObservedFilterExpression = toolbarState.filterExpression
            offsetState.resetForNewFilter()
            if toolbarState.filterExpression.hasCompleteRules {
                applyFilterRules()
            } else {
                scheduleLoadPage()
            }
            queryChanged = false
        }
        if toolbarState.searchText != lastObservedSearchText {
            lastObservedSearchText = toolbarState.searchText
            pinCollectionSnapshot()
            offsetState.resetForNewFilter()
            if toolbarState.consumeSearchTextReloadSuppression() {
                LibraryFilterDebug.log("searchText.suppressed", [
                    "surface": "displayController",
                    "searchText": toolbarState.searchText
                ])
                filteredCount = nil
            } else {
                debouncer.schedule { [weak self] in
                    MainActor.assumeIsolated {
                        self?.handleDebouncedSearchText()
                    }
                }
            }
        }
        if queryChanged {
            reloadForPinnedQuery()
        }
        let currentToken = toolbarState.activeFilterResult?.reloadToken
        if currentToken != lastObservedReloadToken {
            let hadPreviousToken = lastObservedReloadToken != nil
            lastObservedReloadToken = currentToken
            if let currentToken, currentToken != lastHandledReloadToken {
                lastHandledReloadToken = currentToken
                offsetState.resetForNewFilter()
                scheduleLoadPage()
            } else if currentToken == nil && hadPreviousToken && lastHandledReloadToken != nil {
                lastHandledReloadToken = nil
                filteredCount = nil
                visibleTotalCount = nil
                cachedFilterTagExpansions = [:]
                offsetState.resetForNewFilter()
                scheduleLoadPage()
            }
        }
    }

    func reloadForPinnedQuery() {
        if toolbarState.filterExpression.hasCompleteRules {
            applyFilterRules()
        } else {
            scheduleLoadPage()
        }
    }

    func handleDebouncedSearchText() {
        LibraryFilterDebug.log("searchText.debounced", [
            "surface": "displayController",
            "searchText": toolbarState.searchText
        ])
        if let phrase = activeFullTextPhrase {
            session.retryFulltext(for: phrase)
        }
        if !toolbarState.filterExpression.hasCompleteRules,
           toolbarState.activeFilterResult?.isSQLBacked == true,
           toolbarState.activeFilterResult?.totalCount != nil {
            let suppressedResult = FilterResult(calibreIDs: [], isSQLBacked: true)
            lastHandledReloadToken = suppressedResult.reloadToken
            toolbarState.activeFilterResult = suppressedResult
        }
        if !toolbarState.searchText.isEmpty {
            session.ensureSuggestionSnapshotsLoaded()
        }
        if startPendingSearchTextFullTextIfNeeded() {
            return
        }
        filterCountTask?.cancel()
        filterCountTask = nil
        searchCountTask?.cancel()
        searchCountTask = nil

        let tagTerms = toolbarState.searchText.isEmpty
            ? []
            : SearchQueryParser.parse(toolbarState.searchText).tagTerms
        let needsTagExpansion = tagTerms != Array(resolvedTagExpansions.keys).sorted()
        if toolbarState.filterExpression.hasCompleteRules {
            // Let applyFilterRules() drive the reload rather than racing with a parallel scheduleLoadPage().
            if needsTagExpansion {
                searchCountTask = Task {
                    await resolveTagExpansionsIfNeeded()
                    guard !Task.isCancelled else { return }
                    applyFilterRules()
                }
            } else {
                applyFilterRules()
            }
            return
        }
        let token = toolbarState.beginLibraryFilterApplication()
        let expectedLibrary = session.library
        searchCountTask = Task {
            if needsTagExpansion {
                await resolveTagExpansionsIfNeeded()
            }
            guard !Task.isCancelled, session.library === expectedLibrary else {
                toolbarState.finishLibraryFilterApplication(token: token)
                return
            }
            await scheduleLoadPage().value
            guard !Task.isCancelled,
                  session.library === expectedLibrary,
                  toolbarState.libraryFilterApplicationToken == token else {
                toolbarState.finishLibraryFilterApplication(token: token)
                return
            }
            if toolbarState.searchText.isEmpty {
                filteredCount = nil
            } else {
                let query = SearchQueryParser.parse(toolbarState.searchText)
                let count = await expectedLibrary?.bookCount(query: query)
                guard !Task.isCancelled,
                      session.library === expectedLibrary,
                      toolbarState.libraryFilterApplicationToken == token else {
                    toolbarState.finishLibraryFilterApplication(token: token)
                    return
                }
                filteredCount = count
                await session.refreshLastSearchError()
            }
            if !Task.isCancelled && toolbarState.libraryFilterApplicationToken == token {
                let resultCount = toolbarState.activeFilterResult?.totalCount
                    ?? filteredCount
                    ?? books.count
                commitSearchActivityLogEntry(resultCount: resultCount)
            }
            toolbarState.finishLibraryFilterApplication(token: token)
        }
    }

    func startObservingPreferences() {
        observeShowSkippedPreference()
        startObservingVisibilityPreferences()
    }

    func observeShowSkippedPreference() {
        withObservationTracking {
            _ = ReaderPreferences.shared.showSkippedCollection
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.offsetState.resetForNewFilter()
                if self.toolbarState.filterExpression.hasCompleteRules {
                    self.applyFilterRules()
                } else {
                    self.scheduleLoadPage()
                }
                self.observeShowSkippedPreference()
            }
        }
    }

    var lastObservedHideNonAO3 = ReaderPreferences.shared.hideNonAO3PublisherBooks
    var lastObservedHideAnthology = ReaderPreferences.shared.hideAnthologyBooks
    var lastObservedHideDuplicates = ReaderPreferences.shared.hideDuplicateBooks
    var lastObservedHideBlocked = ReaderPreferences.shared.hideBlockedBooks
    var lastObservedKeepInteracted = ReaderPreferences.shared.keepInteractedWorksVisible
    var lastHandledVisibilityVersion = 0

    func startObservingVisibilityPreferences() {
        let prefs = ReaderPreferences.shared
        withObservationTracking {
            _ = prefs.hideNonAO3PublisherBooks
            _ = prefs.hideAnthologyBooks
            _ = prefs.hideDuplicateBooks
            _ = prefs.hideBlockedBooks
            _ = prefs.keepInteractedWorksVisible
            _ = self.session.visibilityVersion
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let prefs = ReaderPreferences.shared
                let hideNonAO3 = prefs.hideNonAO3PublisherBooks
                let hideAnthology = prefs.hideAnthologyBooks
                let hideDuplicates = prefs.hideDuplicateBooks
                let hideBlocked = prefs.hideBlockedBooks
                let keepInteracted = prefs.keepInteractedWorksVisible
                let visVersion = self.session.visibilityVersion

                let snapshotPrefChanged = hideNonAO3 != self.lastObservedHideNonAO3
                    || hideAnthology != self.lastObservedHideAnthology
                    || hideDuplicates != self.lastObservedHideDuplicates
                let keepInteractedChanged = keepInteracted != self.lastObservedKeepInteracted
                let hideBlockedOrVersionChanged = hideBlocked != self.lastObservedHideBlocked
                    || visVersion != self.lastHandledVisibilityVersion

                self.lastObservedHideNonAO3 = hideNonAO3
                self.lastObservedHideAnthology = hideAnthology
                self.lastObservedHideDuplicates = hideDuplicates
                self.lastObservedHideBlocked = hideBlocked
                self.lastObservedKeepInteracted = keepInteracted

                if self.session.snapshotsReady && self.lastObservedLibraryHash == self.session.activeLibraryHash {
                    if snapshotPrefChanged {
                        await self.refreshVisibilitySnapshots()
                    } else if keepInteractedChanged {
                        await self.session.refreshVisibilityRules()
                        self.lastHandledVisibilityVersion = self.session.visibilityVersion
                        self.offsetState.resetForNewFilter()
                        if self.toolbarState.filterExpression.hasCompleteRules {
                            self.applyFilterRules()
                        } else {
                            self.scheduleLoadPage()
                        }
                    } else if hideBlockedOrVersionChanged {
                        self.lastHandledVisibilityVersion = self.session.visibilityVersion
                        self.offsetState.resetForNewFilter()
                        if self.toolbarState.filterExpression.hasCompleteRules {
                            self.applyFilterRules()
                        } else {
                            self.scheduleLoadPage()
                        }
                    }
                }
                self.startObservingVisibilityPreferences()
            }
        }
    }

    func startObservingNotifications() {
        NotificationCenter.default.publisher(
            for: UserDefaults.didChangeNotification,
            object: toolbarState.userDefaults
        )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let persisted = self.toolbarState.userDefaults.bool(forKey: "groupBySeries")
                if self.toolbarState.groupBySeries != persisted {
                    self.toolbarState.groupBySeries = persisted
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .seriesOrMergedCollectionDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleCoalescedVisibilityRefresh()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .libraryContentsDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleCoalescedVisibilityRefresh()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .bookStateDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self else { return }
                if let calibreID = note.userInfo?["calibreID"] as? Int,
                   let percent = note.userInfo?["totalReadPercent"] as? Double {
                    if var existing = self.bookStates[calibreID] {
                        existing.totalReadPercent = percent
                        self.bookStates[calibreID] = existing
                    } else {
                        self.bookStates[calibreID] = BookState(calibreID: calibreID, totalReadPercent: percent)
                    }
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .librarySnapshotsDidBecomeReady)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let currentHash = self.session.activeLibraryHash
                let isNewLibrary = (currentHash != self.lastObservedLibraryHash)
                self.lastObservedLibraryHash = currentHash
                self.lastHandledVisibilityVersion = self.session.visibilityVersion

                if isNewLibrary {
                    self.loadGeneration &+= 1
                    self.loadPageTask?.cancel()
                    self.searchCountTask?.cancel()
                    self.filterComputeTask?.cancel()
                    self.filterCountTask?.cancel()
                    self.fullTextTask?.cancel()
                    self.rebuildTask?.cancel()
                    self.bookStatesTask?.cancel()
                    self.coalescedVisibilityRefreshTask?.cancel()
                    self.groupAwareCountTask?.cancel()
                    self.debouncer.cancel()
                    self.cachedAO3FacetController = nil
                    self.cachedAO3FilterPopupState = nil
                    self.resolvedTagExpansions = [:]
                    self.cachedFilterTagExpansions = [:]
                    self.searchMatchBadges = [:]
                    self.bookDisplayModels = [:]
                    self.seriesDisplayModels = [:]
                    self.selectedItemID = nil
                    self.selectedBook = nil
                    self.isLoading = false
                    self.didFinishFirstLoad = false
                    self.toolbarState.resetForNewLibrary()
                    self.lastObservedSortField = self.toolbarState.sortField
                    self.lastObservedAscending = self.toolbarState.ascending
                    self.lastObservedFilterExpression = self.toolbarState.filterExpression
                    self.lastObservedSearchText = self.toolbarState.searchText
                    self.lastObservedReloadToken = nil
                    self.lastHandledReloadToken = nil
                    self.offsetState.resetForNewFilter()
                }

                if !self.applyRestoredLastViewIfNeeded() {
                    if self.toolbarState.filterExpression.hasCompleteRules {
                        self.applyFilterRules(resetPage: isNewLibrary)
                    } else {
                        self.scheduleLoadPage()
                    }
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Computed Visibility Policy

    var currentVisibilityPolicy: LibraryVisibilityPolicy {
        let isViewingFailedExtractions = toolbarState.filterExpression.groups
            .flatMap(\.rules)
            .contains { $0.field == .collection && $0.value == SystemCollectionID.failedExtractionName }

        return LibraryVisibilityPolicy(
            showSkippedCollection: ReaderPreferences.shared.showSkippedCollection || isViewingFailedExtractions,
            shouldGroupSeriesRows: shouldGroupSeriesRows && !isViewingFailedExtractions,
            hideNonAO3PublisherBooks: ReaderPreferences.shared.hideNonAO3PublisherBooks && !isViewingFailedExtractions,
            hideAnthologyBooks: ReaderPreferences.shared.hideAnthologyBooks && !isViewingFailedExtractions,
            hideDuplicateBooks: ReaderPreferences.shared.hideDuplicateBooks && !isViewingFailedExtractions,
            hideBlockedBooks: ReaderPreferences.shared.hideBlockedBooks && !isViewingFailedExtractions,
            skippedIDs: session.cachedSkippedIDs,
            seriesOrMergedIDs: session.cachedSeriesOrMergedIDs,
            ao3PublisherIDs: session.cachedAO3PublisherIDs,
            anthologyIDs: session.cachedAnthologyIDs,
            duplicateLoserIDs: session.cachedDuplicateLoserIDs,
            blockedIDs: session.cachedBlockedIDs
        )
    }

    var filterVisibilitySignature: String {
        LibraryVisibilityPolicy.signature(
            showSkippedCollection: ReaderPreferences.shared.showSkippedCollection,
            hideNonAO3PublisherBooks: ReaderPreferences.shared.hideNonAO3PublisherBooks,
            hideAnthologyBooks: ReaderPreferences.shared.hideAnthologyBooks,
            hideDuplicateBooks: ReaderPreferences.shared.hideDuplicateBooks,
            hideBlockedBooks: ReaderPreferences.shared.hideBlockedBooks
        )
    }

    var shouldGroupSeriesRows: Bool {
        toolbarState.groupBySeries || toolbarState.filterExpression.hasSeriesOrMergedEqualsRule
    }

    // MARK: - Selection Resolution

    func updateSelectedBook() {
        guard let id = selectedItemID ?? selectedItemIDs.first(where: { _ in selectedItemIDs.count == 1 }) else {
            selectedBook = nil
            return
        }
        for item in items {
            switch item {
            case .book(let book) where item.id == id:
                selectedBook = book
                return
            case .series(let series) where item.id == id:
                selectedBook = series.works.first
                return
            case .orphanedSeriesEntry(let book, _) where item.id == id:
                selectedBook = book
                return
            default:
                continue
            }
        }
        selectedBook = nil
    }

    // MARK: - Pagination Actions

    func nextPage() {
        guard hasNextPage else { return }
        offsetState.currentPage += 1
        scheduleLoadPage()
    }

    func previousPage() {
        guard offsetState.currentPage > 0 else { return }
        offsetState.currentPage -= 1
        scheduleLoadPage()
    }

    func loadNextBatchIfAvailable() {
        guard hasNextPage, !isLoading else { return }
        offsetState.currentPage += 1
        scheduleLoadPage(accumulate: true)
    }

    func reloadCurrentPage() {
        scheduleLoadPage()
    }

    func addOrReplaceRule(_ rule: FilterRule) {
        let previousExpression = toolbarState.filterExpression
        LibraryQueryHelpers.addOrReplaceRule(rule, in: &toolbarState.filterExpression)
        guard toolbarState.filterExpression != previousExpression else { return }
        lastObservedFilterExpression = toolbarState.filterExpression
        offsetState.resetForNewFilter()
        applyFilterRules()
    }

    func refreshBookStates() {
        loadBookStatesForCurrentPage()
    }

    func recomputeLastOpenedBookID() {
        var latestID: Int?
        var latestDate = Date(timeIntervalSince1970: 0)
        for (bookID, state) in bookStates {
            guard state.lastOpenedDate.timeIntervalSince1970 > 0 else { continue }
            if state.lastOpenedDate > latestDate {
                latestDate = state.lastOpenedDate
                latestID = bookID
            }
        }
        if lastOpenedBookID != latestID {
            lastOpenedBookID = latestID
        }
    }

    func scheduleCoalescedVisibilityRefresh() {
        coalescedVisibilityRefreshTask?.cancel()
        coalescedVisibilityRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled, let self else { return }
            await self.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func refreshVisibilitySnapshots(resetPage: Bool = true) async {
        let previousVisibilityVersion = session.visibilityVersion
        await session.refreshCollectionSnapshots()
        lastHandledVisibilityVersion = session.visibilityVersion
        guard resetPage || session.visibilityVersion != previousVisibilityVersion else { return }
        let shouldReset = resetPage || !keepsPageOnMembershipChange
        if shouldReset { offsetState.resetForNewFilter() }
        if toolbarState.filterExpression.hasCompleteRules {
            applyFilterRules(resetPage: shouldReset)
        } else {
            scheduleLoadPage()
        }
    }

    var keepsPageOnMembershipChange: Bool {
        !shouldGroupSeriesRows && toolbarState.sortField != .random
    }

    func pinCollectionSnapshot() {
        pinnedCollectionVersion = session.collectionVersion
        pinnedCollectionMembership = session.pinnableCollectionMembership()
    }

    var activeFullTextPhrase: String? {
        let phrase = SearchQueryParser.parse(toolbarState.searchText).fulltextPhrase?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return phrase?.isEmpty == false ? phrase : nil
    }

    var fulltextPhrasesInUse: [String] {
        var phrases: [String] = []
        if let phrase = activeFullTextPhrase { phrases.append(phrase) }
        phrases += toolbarState.filterExpression.groups.flatMap(\.rules)
            .filter { $0.field == .fulltext && $0.isComplete }
            .map(\.value)
        return phrases
    }

    var fulltextFailureMessage: String? {
        for phrase in fulltextPhrasesInUse {
            if case .failed(let message) = session.fulltextState(for: phrase) { return message }
        }
        return nil
    }

    func retryFailedFulltext() {
        let phrases = fulltextPhrasesInUse
        for phrase in phrases { session.retryFulltext(for: phrase) }
        let hasFilterRule = toolbarState.filterExpression.groups.flatMap(\.rules)
            .contains { $0.field == .fulltext && $0.isComplete }
        if hasFilterRule { applyFilterRules() }
        if activeFullTextPhrase != nil { _ = startPendingSearchTextFullTextIfNeeded() }
    }

    // MARK: - Filter Ribbon Mutations

    func clearAllFilters() {
        filterComputeTask?.cancel()
        filterComputeTask = nil
        filterCountTask?.cancel()
        filterCountTask = nil
        searchCountTask?.cancel()
        searchCountTask = nil
        fullTextTask?.cancel()
        fullTextTask = nil
        debouncer.cancel()
        filteredCount = nil
        visibleTotalCount = nil
        cachedFilterTagExpansions = [:]
        toolbarState.clearPendingFullTextSearch()
        if activeFullTextPhrase != nil {
            let updatedSearch = SearchQueryParser.removingFulltext(from: toolbarState.searchText)
            toolbarState.searchText = updatedSearch
            lastObservedSearchText = updatedSearch
        }
        toolbarState.filterExpression = FilterExpression()
        lastObservedFilterExpression = toolbarState.filterExpression
        toolbarState.activeFilterResult = nil
        lastHandledReloadToken = nil
        lastObservedReloadToken = nil
        lastObservedSortField = toolbarState.sortField
        lastObservedAscending = toolbarState.ascending
        toolbarState.cancelLibraryFilterApplication()
        pinCollectionSnapshot()
        offsetState.resetForNewFilter()
        scheduleLoadPage()
    }

    func removeRule(id: UUID) {
        let changed = LibraryQueryHelpers.removeRule(id: id, in: &toolbarState.filterExpression)
        if changed {
            lastObservedFilterExpression = toolbarState.filterExpression
            offsetState.resetForNewFilter()
            applyFilterRules()
        }
    }

    func toggleRuleNegation(id: UUID) {
        let changed = LibraryQueryHelpers.toggleNegation(id: id, in: &toolbarState.filterExpression)
        if changed {
            lastObservedFilterExpression = toolbarState.filterExpression
            offsetState.resetForNewFilter()
            applyFilterRules()
        }
    }

    func convertTagRule(id: UUID, to field: FilterField) {
        let changed = LibraryQueryHelpers.convertTagRule(id: id, to: field, in: &toolbarState.filterExpression)
        if changed {
            lastObservedFilterExpression = toolbarState.filterExpression
            offsetState.resetForNewFilter()
            applyFilterRules()
        }
    }

    func convertPositionRuleToTag(id: UUID) {
        let changed = LibraryQueryHelpers.convertPositionRuleToTag(id: id, in: &toolbarState.filterExpression)
        if changed {
            lastObservedFilterExpression = toolbarState.filterExpression
            offsetState.resetForNewFilter()
            applyFilterRules()
        }
    }

    func setRuleVariants(id: UUID, enabled: Bool) {
        let changed = LibraryQueryHelpers.setRuleVariants(id: id, enabled: enabled, in: &toolbarState.filterExpression)
        if changed {
            lastObservedFilterExpression = toolbarState.filterExpression
            offsetState.resetForNewFilter()
            applyFilterRules()
        }
    }

    func removeFullTextPhrase() {
        let updated = SearchQueryParser.removingFulltext(from: toolbarState.searchText)
        fullTextTask?.cancel()
        fullTextTask = nil
        toolbarState.clearPendingFullTextSearch()
        toolbarState.searchText = updated
    }

    func cancelPendingFullText() {
        fullTextTask?.cancel()
        fullTextTask = nil
        toolbarState.clearPendingFullTextSearch()
    }

}
