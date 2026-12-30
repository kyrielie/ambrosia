// swiftlint:disable file_length type_body_length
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

    private(set) var items: [LibraryItem] = []
    private(set) var books: [CalibreBook] = []
    private(set) var bookStates: [Int: BookState] = [:] {
        didSet {
            rowContentEpoch &+= 1
            recomputeLastOpenedBookID()
        }
    }
    private(set) var lastOpenedBookID: Int?
    private(set) var rowContentEpoch: Int = 0
    private(set) var ao3Metadata: [Int: AO3MetadataRecord] = [:]
    private(set) var ao3ExtractionDiagnostics: [Int: AO3ExtractionDiagnostic] = [:]
    private(set) var singletonSeriesWarnings: [Int: [SingletonSeriesWarning]] = [:]
    private(set) var bookDisplayModels: [Int: BookRowDisplayModel] = [:]
    private(set) var seriesDisplayModels: [String: SeriesRowDisplayModel] = [:]
    private var displayModelsHideFanworks: Bool = ReaderPreferences.shared.hideFanworksTagPill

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
    private(set) var selectedBook: CalibreBook? {
        didSet {
            Task { @MainActor in
                AppDelegate.shared?.updateReaderMenuState()
            }
        }
    }

    var selectedItems: [LibraryItem] {
        guard !selectedItemIDs.isEmpty else { return [] }
        return items.filter { selectedItemIDs.contains($0.id) }
    }

    // MARK: - Pagination & Offset State

    private(set) var offsetState = PagingOffsetState()
    private(set) var hasNextPage = false
    var hasPreviousPage: Bool { offsetState.currentPage > 0 }
    let pageSize = 25
    var pageFetchLimit: Int { (pageSize * 3) + 1 }

    // MARK: - Aggregation & Status Metrics

    private(set) var filteredCount: Int?
    private(set) var visibleTotalCount: Int?
    private(set) var isLoading: Bool = false
    private(set) var didFinishFirstLoad: Bool = false
    private(set) var rebuildDegraded: Bool = false

    // MARK: - AO3 Filter Sidebar Caching
    var cachedAO3FacetController: AO3FilterFacetController?
    var cachedAO3FilterPopupState: AO3FilterPopupState?

    // MARK: - Internal Tasks & Generation Counters

    private enum TaskSlot: Hashable, Sendable {
        case loadPage, filterCompute, filterCount, searchCount, fullText
        case rebuild, bookStates, coalescedVisibilityRefresh, groupAwareCount
    }

    private var loadGeneration = 0
    @ObservationIgnored private let taskSlots = TaskSlotRegistry<TaskSlot>()
    private var loadPageTask: Task<Void, Never>? {
        get { taskSlots[.loadPage] }
        set { taskSlots[.loadPage] = newValue }
    }
    private var filterComputeTask: Task<Void, Never>? {
        get { taskSlots[.filterCompute] }
        set { taskSlots[.filterCompute] = newValue }
    }
    private var filterCountTask: Task<Void, Never>? {
        get { taskSlots[.filterCount] }
        set { taskSlots[.filterCount] = newValue }
    }
    private var searchCountTask: Task<Void, Never>? {
        get { taskSlots[.searchCount] }
        set { taskSlots[.searchCount] = newValue }
    }
    private var fullTextTask: Task<Void, Never>? {
        get { taskSlots[.fullText] }
        set { taskSlots[.fullText] = newValue }
    }
    private var rebuildTask: Task<Void, Never>? {
        get { taskSlots[.rebuild] }
        set { taskSlots[.rebuild] = newValue }
    }
    private var bookStatesTask: Task<Void, Never>? {
        get { taskSlots[.bookStates] }
        set { taskSlots[.bookStates] = newValue }
    }
    private var coalescedVisibilityRefreshTask: Task<Void, Never>? {
        get { taskSlots[.coalescedVisibilityRefresh] }
        set { taskSlots[.coalescedVisibilityRefresh] = newValue }
    }
    private var groupAwareCountTask: Task<Void, Never>? {
        get { taskSlots[.groupAwareCount] }
        set { taskSlots[.groupAwareCount] = newValue }
    }
    private var cancellables: Set<AnyCancellable> = []
    private let debouncer = DebounceTimer(delay: 0.4)

    // MARK: - Search Match Badges
    public private(set) var searchMatchBadges: [Int: SearchMatchBadge] = [:]

    // MARK: - Cached Query Expansions & Observation Baselines

    private(set) var resolvedTagExpansions: [String: [String]] = [:]
    private(set) var cachedFilterTagExpansions: [String: [String]] = [:]
    private(set) var lastHandledReloadToken: String?
    private var lastObservedSearchText: String = ""
    private var lastObservedSortField: SortField = .title
    private var lastObservedAscending: Bool = true
    private var lastObservedReshuffleToken: Bool = false
    private var lastObservedGroupBySeries: Bool = false
    private var lastObservedFilterExpression: FilterExpression = FilterExpression()
    private var lastObservedReloadToken: String?
    private var lastObservedLibraryHash: String?
    private(set) var pinnedCollectionVersion: Int
    private(set) var pinnedCollectionMembership: [String: Set<Int>]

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
        taskSlots.cancelAll()
        debouncer.cancel()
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

    private func startObserving() {
        scheduleToolbarObservation()
        startObservingPreferences()
        startObservingNotifications()

        toolbarState.registerFilterCommitHandler { [weak self] rule in
            self?.addOrReplaceRule(rule)
        }
    }

    private func scheduleToolbarObservation() {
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

    private func handleToolbarStateChange() {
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

    private func reloadForPinnedQuery() {
        if toolbarState.filterExpression.hasCompleteRules {
            applyFilterRules()
        } else {
            scheduleLoadPage()
        }
    }

    private func handleDebouncedSearchText() {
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

    private func startObservingPreferences() {
        observeShowSkippedPreference()
        startObservingVisibilityPreferences()
    }

    private func observeShowSkippedPreference() {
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

    private var lastObservedHideNonAO3 = ReaderPreferences.shared.hideNonAO3PublisherBooks
    private var lastObservedHideAnthology = ReaderPreferences.shared.hideAnthologyBooks
    private var lastObservedHideDuplicates = ReaderPreferences.shared.hideDuplicateBooks
    private var lastObservedHideBlocked = ReaderPreferences.shared.hideBlockedBooks
    private var lastObservedKeepInteracted = ReaderPreferences.shared.keepInteractedWorksVisible
    private var lastHandledVisibilityVersion = 0

    private func startObservingVisibilityPreferences() {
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

    private func startObservingNotifications() {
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

    private var filterVisibilitySignature: String {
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

    private func updateSelectedBook() {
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

    private func recomputeLastOpenedBookID() {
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

    private func scheduleCoalescedVisibilityRefresh() {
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

    private var keepsPageOnMembershipChange: Bool {
        !shouldGroupSeriesRows && toolbarState.sortField != .random
    }

    private func pinCollectionSnapshot() {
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
            ftsLibrary: session.ftsLibrary,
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

    private func startPendingFilterFullText(rule: FilterRule, token applicationToken: UUID) {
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

    private func executeLoadPage(generation: Int, accumulate: Bool) async {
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

    private func resolveRestrictIDs(query: SearchQuery) -> [Int]? {
        guard let result = toolbarState.activeFilterResult else { return nil }
        if result.isSQLBacked { return nil }
        if result.calibreIDs.isEmpty { return [] }
        return LibraryQueryHelpers.intersect(result.calibreIDs, with: query.ftsMatchedIDs)
    }

    // MARK: - Group-Aware SQL Drain

    private func executeGroupAwareSQLDrain(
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

            async let pageMetadataTask = metaDB.ao3Metadata(for: pageIDs)
            async let pageDiagnosticsTask = metaDB.ao3ExtractionDiagnostics(for: pageIDs)
            async let entriesTask = metaDB.seriesEntries(for: pageIDs)
            async let singletonWarningsTask = metaDB.singletonNonLeadingSeriesEntries(for: pageIDs)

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

                async let allEntriesTask = metaDB.seriesEntries(keys: seriesKeys)

                let allEntries: [SeriesCacheEntry]
                do {
                    allEntries = try await allEntriesTask
                } catch {
                    degraded = true
                    allEntries = []
                }
                let allIDs = Array(Set(allEntries.map(\.calibreID)))

                async let allBooksTask = library.booksForIDs(allIDs)
                async let seriesMetadataTask = metaDB.ao3Metadata(for: allIDs)
                async let seriesDiagnosticsTask = metaDB.ao3ExtractionDiagnostics(for: allIDs)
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

    private func enrichWarnings(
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
    private func rebuildDisplayModels() {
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

    private func loadBookStatesForCurrentPage() {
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
            let states = await metaDB.bookStates(for: ids)
            guard !Task.isCancelled else { return }
            self.bookStates = states
        }
    }

    // MARK: - Deferred Counts & Expansions

    private func triggerDeferredSQLCountIfNeeded(query: SearchQuery) {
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

    private func scheduleGroupAwareCountIfNeeded() {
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

    private func queryWithCachedFullText(_ rawQuery: SearchQuery) -> SearchQuery {
        var query = rawQuery
        if let phrase = rawQuery.fulltextPhrase, !phrase.isEmpty {
            query.ftsMatchedIDs = session.cachedFulltextIDs(for: phrase)
        }
        return query
    }

    private func startPendingSearchTextFullTextIfNeeded() -> Bool {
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

    private func resolveRelevanceRankedIDs(query: SearchQuery) async -> (ranking: RelevanceRanking?, badges: [Int: SearchMatchBadge]?) {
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
    private func computeSearchMatchBadges(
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

    private func assignPrecisionBadgesForLoadedBooks(query: SearchQuery, books: [CalibreBook]) {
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

    private func commitSearchActivityLogEntry(resultCount: Int) {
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
