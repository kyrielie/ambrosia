import AppKit
import Observation

// MARK: - View mode

enum LibraryViewMode: Int {
    case list    = 0
    case email   = 1
    case ranking = 2
}

enum LibraryListCommand: Sendable {
    case openSelected
    case toggleLike
    case toggleReadLater
    case markRead
    case skip
    case addToCollection
    case showSeriesWorks
}

// MARK: - LibraryToolbarState

@Observable
final class LibraryToolbarState {

    // MARK: - Toolbar-driven fields

    var searchText: String          = "" {
        didSet {
            let trimmed = searchText.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !hasActiveFilter {
                    clearRelevanceSortIfNeeded()
                }
            } else if ReaderPreferences.shared.defaultSearchSortToRelevance {
                applyRelevanceSort()
            }
        }
    }
    var previousSortFieldBeforeRelevance: SortField = .title
    var previousAscendingBeforeRelevance: Bool      = true
    var previousAscendingBeforeNumeric: Bool        = true
    var sortField: SortField       = .title {
        didSet {
            if oldValue != .relevance {
                previousSortFieldBeforeRelevance = oldValue
                previousAscendingBeforeRelevance = ascending
            }
            let oldIsNumeric = (oldValue == .wordCount || oldValue == .kudos)
            let newIsNumeric = (sortField == .wordCount || sortField == .kudos)
            if !oldIsNumeric {
                previousAscendingBeforeNumeric = ascending
            }
            if newIsNumeric && !oldIsNumeric {
                // D3: Numeric sorts default to descending
                ascending = false
            } else if oldIsNumeric && !newIsNumeric && sortField != .relevance {
                // Restore prior direction on leaving numeric sorts
                ascending = previousAscendingBeforeNumeric
            }
            lastViewDidChange()
        }
    }
    var ascending: Bool            = true { didSet { lastViewDidChange() } }
    var viewMode: LibraryViewMode = .list {
        didSet {
            DispatchQueue.main.async {
                AppDelegate.shared?.updateReaderMenuState()
            }
        }
    }
    let userDefaults: UserDefaults

    var groupBySeries: Bool {
        didSet { userDefaults.set(groupBySeries, forKey: "groupBySeries") }
    }
    var showAO3FilterSidebar: Bool {
        didSet { userDefaults.set(showAO3FilterSidebar, forKey: "showAO3FilterSidebar") }
    }

    var showFilterDrawer: Bool = false
    var triggerExport: Bool = false
    var triggerEPUBExport: Bool = false
    var triggerAnnotationExport: Bool = false
    var reshuffleToken: Bool = false
    var toggleEmailSidebar: Bool = false
    var toggleEmailReaderSidebar: Bool = false
    var showEmailReaderSidebar: Bool = false
    var isEmailReaderSidebarVisible: Bool = false
    var emailReaderSidebarMode: EmailReaderSidebarMode = .annotations
    @ObservationIgnored var listCommandHandler: ((LibraryListCommand) -> Void)?

    // MARK: - Filter state

    var filterExpression: FilterExpression = FilterExpression() { didSet { lastViewDidChange() } }
    var activeFilterResult: FilterResult? {
        didSet {
            if !hasActiveFilter && searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                clearRelevanceSortIfNeeded()
            }
        }
    }
    var pendingFullTextSearch: PendingFullTextSearch?
    var isApplyingLibraryFilter: Bool = false
    var libraryFilterApplicationToken: UUID?
    private var shouldSuppressNextSearchTextReload = false

    /// Switches sort order to relevance descending (highest score first),
    /// capturing the previous sort field and direction for restoration.
    func applyRelevanceSort() {
        if sortField != .relevance {
            previousSortFieldBeforeRelevance = sortField
            previousAscendingBeforeRelevance = ascending
            sortField = .relevance
            ascending = false
        }
    }

    /// Restores the previous non-relevance sort field if currently sorting by relevance.
    func clearRelevanceSortIfNeeded() {
        if sortField == .relevance {
            sortField = previousSortFieldBeforeRelevance
            ascending = previousAscendingBeforeRelevance
        }
    }

    // MARK: - Search → filter commit
    //
    // When the user commits a scoped search token (e.g. tag:horror, author:rowling)
    // via Return or suggestion tap, LibraryWindowController calls
    // commitSearchTokenAsFilter(_:). The active content view (BookListRow or
    // EmailLibraryViewController) registers the handler via registerFilterCommitHandler.
    //
    // This avoids any direct reference between the AppKit toolbar layer and the
    // SwiftUI/AppKit content layer.

    /// Registered by the active content view. Called on the main thread.
    var filterCommitHandler: ((FilterRule) -> Void)?

    /// Set by LibraryViewController immediately before the List surface's
    /// NSHostingView is removed from the hierarchy. LibraryRootView's async
    /// reload paths must check this and no-op if true, since unstructured
    /// Task { } blocks triggered by .onChange are not auto-cancelled when a
    /// SwiftUI view is removed from an NSHostingView.
    var isListSurfaceTornDown: Bool = false

    init(userDefaults: UserDefaults = ReaderPreferences.shared.userDefaults) {
        self.userDefaults = userDefaults
        groupBySeries = userDefaults.bool(forKey: "groupBySeries")
        showAO3FilterSidebar = userDefaults.bool(forKey: "showAO3FilterSidebar")
    }

    /// Resets all ephemeral search, filter, and count state when switching libraries.
    func resetForNewLibrary() {
        stopRecordingLastView()
        searchText = ""
        sortField = .title
        ascending = true
        previousSortFieldBeforeRelevance = .title
        previousAscendingBeforeRelevance = true
        previousAscendingBeforeNumeric = true
        filterExpression = FilterExpression()
        activeFilterResult = nil
        pendingFullTextSearch = nil
        isApplyingLibraryFilter = false
        libraryFilterApplicationToken = nil
        lastViewDidChange()
    }

    // MARK: - Last view (sort, direction, filter)
    //
    // Lives here, not in LibraryRootView, because this state is shared with the
    // Email surface: a filter changed there must be remembered too.

    @ObservationIgnored private var lastViewLibraryHash: String?
    @ObservationIgnored private let lastViewDebounce = DebounceTimer(delay: 0.4)

    var currentLastViewState: LastViewState {
        LastViewState(sortField: sortField, ascending: ascending, filterExpression: filterExpression)
    }

    /// True while nothing has moved off the default view, so a restored view
    /// is never applied over something the user already chose.
    var isAtDefaultView: Bool {
        sortField == .title && ascending && !filterExpression.hasCompleteRules && activeFilterResult == nil
    }

    /// Starts remembering view changes for `libraryHash`. Pending writes for a
    /// previous library are cancelled first so they can never land on the wrong key.
    func beginRecordingLastView(libraryHash: String?) {
        // Re-pointing at the same library (a surface switch) must not drop a
        // write that is still waiting out its debounce.
        if lastViewLibraryHash != libraryHash { lastViewDebounce.cancel() }
        lastViewLibraryHash = libraryHash
    }

    var recordingLastViewHash: String? { lastViewLibraryHash }

    func stopRecordingLastView() {
        beginRecordingLastView(libraryHash: nil)
    }

    func flushPendingLastView() {
        guard let hash = lastViewLibraryHash else { return }
        lastViewDebounce.cancel()
        let state = LastViewValidator.validate(currentLastViewState, collectionNames: nil).state
        LastViewStore().save(state, libraryHash: hash)
    }

    private func lastViewDidChange() {
        guard let hash = lastViewLibraryHash else { return }
        // Sanitize before writing so incomplete rows and fulltext rules never
        // reach disk (restore would drop them anyway).
        let state = LastViewValidator.validate(currentLastViewState, collectionNames: nil).state
        lastViewDebounce.schedule {
            LastViewStore().save(state, libraryHash: hash)
        }
    }

    func registerFilterCommitHandler(_ handler: @escaping (FilterRule) -> Void) {
        filterCommitHandler = handler
    }

    // MARK: - Convenience

    var hasActiveFilter: Bool { activeFilterResult != nil || pendingFullTextSearch != nil }

    /// True while a SQL-pageable filter's row set is already applied but its
    /// total count hasn't come back from `scheduleDeferredSQLFilterCount` yet.
    /// `applyFilterRules()` clears `isApplyingLibraryFilter` as soon as the
    /// filtered rows are pageable (so the list itself isn't stuck "loading"),
    /// but the *count* used in the toolbar label and filter chip is still
    /// pending — without this, those labels briefly fall back to their
    /// "Filtered fics" / "Filtered results" placeholder text as if nothing
    /// were happening, instead of showing a spinner until the real count
    /// arrives.
    var isFilterCountPending: Bool {
        guard let result = activeFilterResult else { return false }
        return result.isSQLBacked && result.totalCount == nil
    }

    @discardableResult
    func beginLibraryFilterApplication() -> UUID {
        let token = UUID()
        libraryFilterApplicationToken = token
        isApplyingLibraryFilter = true
        return token
    }

    func finishLibraryFilterApplication(token: UUID) {
        guard libraryFilterApplicationToken == token else { return }
        libraryFilterApplicationToken = nil
        isApplyingLibraryFilter = false
    }

    func cancelLibraryFilterApplication() {
        libraryFilterApplicationToken = nil
        isApplyingLibraryFilter = false
        pendingFullTextSearch = nil
    }

    func clearPendingFullTextSearch() {
        pendingFullTextSearch = nil
    }

    func suppressNextSearchTextReload() {
        shouldSuppressNextSearchTextReload = true
    }

    func consumeSearchTextReloadSuppression() -> Bool {
        guard shouldSuppressNextSearchTextReload else { return false }
        shouldSuppressNextSearchTextReload = false
        return true
    }
}
