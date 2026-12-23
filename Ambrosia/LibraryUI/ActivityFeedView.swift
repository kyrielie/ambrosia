// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

// MARK: - Activity window controller

@MainActor
final class ActivityWindowController: ToolWindowController {
    static let shared = ActivityWindowController()

    private init() {
        super.init(
            title: "Activity",
            initialSize: NSSize(width: 980, height: 620),
            minSize: NSSize(width: 720, height: 420),
            autosaveName: "AmbrosiaActivityWindow"
        )
    }

    override func windowWillClose(_ notification: Notification) {
        clearRootView()
    }

    static func show(
        session: LibrarySession,
        onApplySearch: @escaping (String, FilterExpression) -> Void,
        onFilterTag: @escaping (String, FilterField) -> Void
    ) {
        let hostWindow = shared.window
        shared.setRootView(
            ActivityFeedView(
                session: session,
                hostWindow: hostWindow,
                onApplySearch: onApplySearch,
                onFilterTag: onFilterTag
            )
            .environment(session)
        )
        shared.presentWindow()
    }
}

// MARK: - Feed item & date grouping

struct ActivityFeedItem: Identifiable, Hashable {
    let eventID: Int64
    let eventKind: ActivityEventKind
    let entry: ActivityFeedEntry

    var id: Int64 { eventID }
    var date: Date { entry.date }

    static func == (lhs: ActivityFeedItem, rhs: ActivityFeedItem) -> Bool {
        lhs.eventID == rhs.eventID && lhs.eventKind == rhs.eventKind
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(eventID)
        hasher.combine(eventKind)
    }

    var book: CalibreBook? {
        switch entry {
        case .session(_, let book),
             .annotation(_, _, let book),
             .collectionChange(_, let book):
            return book
        case .search:
            return nil
        }
    }

    func matches(query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let needle = trimmed.localizedLowercase

        switch entry {
        case .session(_, let book):
            return book.title.localizedLowercase.contains(needle)
                || book.authors.contains { $0.localizedLowercase.contains(needle) }

        case .annotation(let annotation, _, let book):
            return book.title.localizedLowercase.contains(needle)
                || book.authors.contains { $0.localizedLowercase.contains(needle) }
                || annotation.selectedText.localizedLowercase.contains(needle)
                || (annotation.note?.localizedLowercase.contains(needle) ?? false)

        case .collectionChange(let change, let book):
            return book.title.localizedLowercase.contains(needle)
                || book.authors.contains { $0.localizedLowercase.contains(needle) }
                || change.collectionName.localizedLowercase.contains(needle)

        case .search(let searchEntry):
            if searchEntry.searchText.localizedLowercase.contains(needle) {
                return true
            }
            if searchEntry.displaySummary.localizedLowercase.contains(needle) {
                return true
            }
            if let expr = searchEntry.filterExpression {
                for rule in expr.groups.flatMap(\.completeRules) {
                    if rule.field.label.localizedLowercase.contains(needle)
                        || rule.value.localizedLowercase.contains(needle) {
                        return true
                    }
                }
            }
            return false
        }
    }
}

enum ActivityDateBucket: Hashable {
    case today
    case yesterday
    case earlierThisWeek
    case earlierThisMonth
    case olderMonth(year: Int, month: Int)

    var title: String {
        switch self {
        case .today:
            return "Today"
        case .yesterday:
            return "Yesterday"
        case .earlierThisWeek:
            return "Earlier This Week"
        case .earlierThisMonth:
            return "Earlier This Month"
        case .olderMonth(let year, let month):
            var comps = DateComponents()
            comps.year = year
            comps.month = month
            comps.day = 1
            if let date = Calendar.current.date(from: comps) {
                return date.formatted(.dateTime.month(.wide).year())
            }
            return "\(year)-\(String(format: "%02d", month))"
        }
    }

    static func bucket(
        for date: Date,
        relativeTo now: Date = Date(),
        calendar: Calendar = .current
    ) -> ActivityDateBucket {
        if calendar.isDate(date, inSameDayAs: now) {
            return .today
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return .yesterday
        }
        let nowStart = calendar.startOfDay(for: now)
        if let weekStart = calendar.date(byAdding: .day, value: -7, to: nowStart),
           date >= weekStart {
            return .earlierThisWeek
        }
        let nowComps = calendar.dateComponents([.year, .month], from: now)
        let dateComps = calendar.dateComponents([.year, .month], from: date)
        if nowComps.year == dateComps.year && nowComps.month == dateComps.month {
            return .earlierThisMonth
        }
        return .olderMonth(year: dateComps.year ?? 0, month: dateComps.month ?? 1)
    }

    static func group(
        _ items: [ActivityFeedItem],
        relativeTo now: Date = Date(),
        calendar: Calendar = .current
    ) -> [ActivityDateSection] {
        var order: [ActivityDateBucket] = []
        var grouped: [ActivityDateBucket: [ActivityFeedItem]] = [:]
        for item in items {
            let dateBucket = bucket(for: item.date, relativeTo: now, calendar: calendar)
            if grouped[dateBucket] == nil {
                order.append(dateBucket)
                grouped[dateBucket] = []
            }
            grouped[dateBucket]?.append(item)
        }
        return order.compactMap { dateBucket in
            guard let list = grouped[dateBucket], !list.isEmpty else { return nil }
            return ActivityDateSection(bucket: dateBucket, items: list)
        }
    }
}

struct ActivityDateSection: Identifiable {
    let bucket: ActivityDateBucket
    let items: [ActivityFeedItem]
    var id: ActivityDateBucket { bucket }
}

// MARK: - Top-level view

struct ActivityFeedView: View {
    let session: LibrarySession
    weak var hostWindow: NSWindow?
    var onApplySearch: ((String, FilterExpression) -> Void)?
    var onFilterTag: ((String, FilterField) -> Void)?

    @State private var items: [ActivityFeedItem] = []
    @State private var filter: ActivityFeedFilter = .all
    @State private var searchQuery: String = ""
    @State private var selectedEventID: Int64?
    @State private var isInspectorVisible: Bool = true
    @State private var collapsedBuckets: Set<ActivityDateBucket> = []

    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var hasMorePages = false
    @State private var lastCursorDate: Date?
    @State private var lastCursorID: Int64?
    @State private var badgeCounts: [ActivityEventKind: Int] = [:]
    @State private var errorMessage: String?
    @State private var showClearActivityConfirmation = false
    @State private var showClearReadingConfirmation = false
    @State private var loadGeneration: UInt64 = 0
    @State private var cachedFilteredItems: [ActivityFeedItem] = []
    @State private var cachedSections: [ActivityDateSection] = []
    @State private var cachedItemsByID: [Int64: ActivityFeedItem] = [:]

    @FocusState private var isSearchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var themeStore = ThemePaletteStore.shared
    @Bindable private var prefs = ReaderPreferences.shared

    private let pageSize = 100

    private var resolvedAccent: Color {
        _ = prefs.libraryAppearanceMode
        return themeStore.resolvedAccentColor(systemColorScheme: colorScheme)
    }

    private var filteredItems: [ActivityFeedItem] {
        cachedFilteredItems
    }

    private var sections: [ActivityDateSection] {
        cachedSections
    }

    private var visibleFlatItems: [ActivityFeedItem] {
        cachedSections.flatMap { section in
            collapsedBuckets.contains(section.bucket) ? [] : section.items
        }
    }

    private var selectedItem: ActivityFeedItem? {
        guard let selectedEventID else { return nil }
        return cachedItemsByID[selectedEventID]
    }

    private func recomputeDerivedFeed() {
        let filtered = items.filter { $0.matches(query: searchQuery) }
        cachedFilteredItems = filtered
        cachedSections = ActivityDateBucket.group(filtered)
        cachedItemsByID = Dictionary(uniqueKeysWithValues: filtered.map { ($0.id, $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            mainBody
            Divider()
            statusBar
        }
        .task { await loadInitialPage() }
        .onChange(of: filter) { _, _ in
            Task { await loadInitialPage() }
        }
        .onChange(of: searchQuery) { _, _ in
            recomputeDerivedFeed()
            ensureValidSelection()
        }
        .onKeyPress(.upArrow) {
            guard !isSearchFocused else { return .ignored }
            moveSelection(by: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !isSearchFocused else { return .ignored }
            moveSelection(by: 1)
            return .handled
        }
        .onKeyPress(.return) {
            guard !isSearchFocused, let item = selectedItem else { return .ignored }
            performPrimaryAction(item)
            return .handled
        }
        .onKeyPress(.delete) {
            guard !isSearchFocused, let item = selectedItem else { return .ignored }
            Task { await removeItemFromHistory(item) }
            return .handled
        }
        .confirmationDialog(
            "Clear Activity & Search History?",
            isPresented: $showClearActivityConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Activity & Search History", role: .destructive) {
                Task { await clearActivityAndSearchHistory() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Clears the Activity feed and saved searches. Reading positions, stats, collections, and annotations are kept.")
        }
        .confirmationDialog(
            "Clear Reading History?",
            isPresented: $showClearReadingConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Reading History", role: .destructive) {
                Task { await clearReadingHistory() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Clears recorded reading sessions and resets Daily Reading and Reading Insights charts. Reading positions and Finished collections are kept.")
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker("Filter", selection: $filter) {
                ForEach(ActivityFeedFilter.allCases) { tab in
                    Text(shortFilterLabel(tab)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Spacer(minLength: 8)

            AmbrosiaSearchField(
                placeholder: "Filter activity…",
                text: $searchQuery,
                style: .compact,
                scope: .library,
                focus: $isSearchFocused
            )
            .frame(minWidth: 150, maxWidth: 220)

            Divider()
                .frame(height: 16)

            HStack(spacing: 4) {
                Button {
                    if let book = selectedItem?.book {
                        presentBookInfo(for: book)
                    }
                } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.borderless)
                .frame(width: 24, height: 22)
                .disabled(selectedItem?.book == nil)
                .help("Book Info (⌘I)")
                .accessibilityLabel("Book Info")
                .keyboardShortcut("i", modifiers: [.command])

                Button {
                    isInspectorVisible.toggle()
                } label: {
                    Image(systemName: "sidebar.right")
                        .foregroundStyle(isInspectorVisible ? resolvedAccent : .secondary)
                }
                .buttonStyle(.borderless)
                .frame(width: 24, height: 22)
                .help("Toggle Inspector (⌥⌘I)")
                .accessibilityLabel("Toggle Inspector")
                .keyboardShortcut("i", modifiers: [.command, .option])

                Button {
                    Task { await loadInitialPage() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .frame(width: 24, height: 22)
                .disabled(isLoading)
                .help("Refresh Activity")
                .accessibilityLabel("Refresh Activity")

                Menu {
                    Button("Clear Activity & Search History…", role: .destructive) {
                        showClearActivityConfirmation = true
                    }
                    Button("Clear Reading History…", role: .destructive) {
                        showClearReadingConfirmation = true
                    }
                } label: {
                    Image(systemName: "trash")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24, height: 22)
                .disabled(isLoading || session.metaDB == nil)
                .help("Clear History")
                .accessibilityLabel("Clear History")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: Main split body

    private var mainBody: some View {
        HStack(spacing: 0) {
            listPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isInspectorVisible {
                Divider()
                ActivityInspectorPane(
                    item: selectedItem,
                    accent: resolvedAccent,
                    onPrimaryAction: { performPrimaryAction($0) },
                    onBookInfo: { presentBookInfo(for: $0) },
                    onRemove: { item in
                        Task { await removeItemFromHistory(item) }
                    }
                )
                .frame(width: 288)
                .frame(maxHeight: .infinity)
            }
        }
    }

    // MARK: List pane

    @ViewBuilder
    private var listPane: some View {
        if isLoading && items.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let msg = errorMessage {
            ContentUnavailableView(
                "Activity Unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text(msg)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filteredItems.isEmpty {
            if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView(
                    "No Matching Activity",
                    systemImage: "magnifyingglass",
                    description: Text("Try a different search term or clear the filter.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    filter == .all ? "No Activity" : "No \(filter.rawValue)",
                    systemImage: filter.emptyStateSymbol,
                    description: Text(filter.emptyStateMessage)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(sections) { section in
                        Section {
                            if !collapsedBuckets.contains(section.bucket) {
                                ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                                    let isSelected = item.id == selectedEventID
                                    ActivityCompactRow(
                                        item: item,
                                        isSelected: isSelected,
                                        isAlternate: index % 2 == 1,
                                        accent: resolvedAccent
                                    )
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) {
                                        selectedEventID = item.id
                                        performPrimaryAction(item)
                                    }
                                    .onTapGesture(count: 1) {
                                        selectedEventID = item.id
                                    }
                                    .contextMenu {
                                        Button(ActivityFeedFormatting.primaryActionLabel(for: item.entry)) {
                                            selectedEventID = item.id
                                            performPrimaryAction(item)
                                        }
                                        if let book = item.book {
                                            Button("Book Info…") {
                                                selectedEventID = item.id
                                                presentBookInfo(for: book)
                                            }
                                        }
                                        Divider()
                                        Button("Remove from History", role: .destructive) {
                                            Task { await removeItemFromHistory(item) }
                                        }
                                    }
                                }
                            }
                        } header: {
                            ActivityDateSectionHeader(
                                title: section.bucket.title,
                                count: section.items.count,
                                isCollapsed: collapsedBuckets.contains(section.bucket)
                            ) {
                                if collapsedBuckets.contains(section.bucket) {
                                    collapsedBuckets.remove(section.bucket)
                                } else {
                                    collapsedBuckets.insert(section.bucket)
                                }
                            }
                        }
                    }

                    if hasMorePages {
                        HStack {
                            Spacer()
                            Button {
                                Task { await loadNextPage() }
                            } label: {
                                if isLoadingMore {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text("Load More")
                                        .font(.caption)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isLoadingMore)
                            .padding(.vertical, 10)
                            Spacer()
                        }
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }

    // MARK: Status bar

    private var statusBar: some View {
        HStack {
            Text(statusCountText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer()

            Text(statusHintText)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var statusCountText: String {
        let shown = filteredItems.count
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(shown.formatted()) matching"
        }
        let total = totalCount(for: filter)
        if total > shown {
            return "\(shown.formatted()) of \(total.formatted()) items"
        }
        return shown == 1 ? "1 item" : "\(shown.formatted()) items"
    }

    private var statusHintText: String {
        guard let item = selectedItem else {
            return "Double-click a row to open or re-apply"
        }
        let action = ActivityFeedFormatting.primaryActionLabel(for: item.entry).lowercased()
        if item.book != nil {
            return "⌘I for Book Info · Double-click to \(action)"
        }
        return "Double-click to \(action)"
    }

    // MARK: Actions

    private func performPrimaryAction(_ item: ActivityFeedItem) {
        switch item.entry {
        case .session(_, let book),
             .collectionChange(_, let book):
            AppDelegate.shared?.openReaderWindow(book: book)

        case .annotation(let annotation, _, let book):
            AppDelegate.shared?.openReaderWindow(book: book, jumpToAnnotation: annotation)

        case .search(let searchEntry):
            let expr = searchEntry.filterExpression ?? FilterExpression()
            if let onApplySearch {
                onApplySearch(searchEntry.searchText, expr)
            } else if let lwc = AppDelegate.shared?.libraryWindowController,
                      let ts = lwc.toolbarStateForCommands {
                ts.searchText = searchEntry.searchText
                ts.filterExpression = expr
                lwc.libraryViewController?.displayController.applyFilterRules()
                lwc.window?.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func presentBookInfo(for book: CalibreBook) {
        guard let targetWindow = hostWindow ?? NSApp.keyWindow else { return }
        BookInfoPresenter.present(
            book: book,
            ao3Record: nil,
            session: session,
            in: targetWindow,
            onFilterTag: onFilterTag,
            onOpenInReader: {
                AppDelegate.shared?.openReaderWindow(book: book)
            }
        )
    }

    private func moveSelection(by delta: Int) {
        let flat = visibleFlatItems
        guard !flat.isEmpty else { return }
        guard let currentID = selectedEventID,
              let idx = flat.firstIndex(where: { $0.id == currentID }) else {
            selectedEventID = flat.first?.id
            return
        }
        let nextIndex = min(max(idx + delta, 0), flat.count - 1)
        selectedEventID = flat[nextIndex].id
    }

    private func ensureValidSelection() {
        let visible = filteredItems
        if let selectedEventID, visible.contains(where: { $0.id == selectedEventID }) {
            return
        }
        selectedEventID = visible.first?.id
    }

    // MARK: Filtering helpers

    private func shortFilterLabel(_ tab: ActivityFeedFilter) -> String {
        switch tab {
        case .all:         return "All"
        case .sessions:    return "Reading"
        case .annotations: return "Annotations"
        case .collections: return "Collections"
        case .searches:    return "Searches"
        }
    }

    private func kinds(for tab: ActivityFeedFilter) -> [ActivityEventKind]? {
        switch tab {
        case .all:         return nil
        case .sessions:    return [.session]
        case .annotations: return [.annotation]
        case .collections: return [.collectionAdd, .collectionRemove]
        case .searches:    return [.search]
        }
    }

    private func totalCount(for tab: ActivityFeedFilter) -> Int {
        switch tab {
        case .all:
            return badgeCounts.values.reduce(0, +)
        case .sessions:
            return badgeCounts[.session] ?? 0
        case .annotations:
            return badgeCounts[.annotation] ?? 0
        case .collections:
            return (badgeCounts[.collectionAdd] ?? 0) + (badgeCounts[.collectionRemove] ?? 0)
        case .searches:
            return badgeCounts[.search] ?? 0
        }
    }

    // MARK: Data loading & mutations

    @MainActor
    private func loadInitialPage() async {
        loadGeneration &+= 1
        let generation = loadGeneration
        guard let metaDB = session.metaDB, let library = session.library else {
            errorMessage = "Open a Calibre library to see activity."
            isLoading = false
            return
        }
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        lastCursorDate = nil
        lastCursorID = nil

        do {
            let activeKinds = kinds(for: filter)
            async let countsTask = metaDB.activityEventCounts()
            async let pageTask = metaDB.fetchActivityEvents(
                kinds: activeKinds,
                limit: pageSize + 1
            )
            let (counts, rawEvents) = try await (countsTask, pageTask)
            guard generation == loadGeneration, !Task.isCancelled else { return }
            let slice = Array(rawEvents.prefix(pageSize))
            let resolved = try await resolveFeedItems(from: slice, metaDB: metaDB, library: library)
            guard generation == loadGeneration, !Task.isCancelled else { return }
            badgeCounts = counts
            hasMorePages = rawEvents.count > pageSize
            lastCursorDate = slice.last?.occurredAt
            lastCursorID = slice.last?.id
            items = resolved
            recomputeDerivedFeed()
            ensureValidSelection()
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
            items = []
            recomputeDerivedFeed()
            hasMorePages = false
            selectedEventID = nil
        }

        if generation == loadGeneration {
            isLoading = false
        }
    }

    @MainActor
    private func loadNextPage() async {
        let generation = loadGeneration
        guard !isLoadingMore,
              hasMorePages,
              let metaDB = session.metaDB,
              let library = session.library,
              let cursorDate = lastCursorDate,
              let cursorID = lastCursorID else {
            return
        }
        isLoadingMore = true
        do {
            let rawEvents = try await metaDB.fetchActivityEvents(
                kinds: kinds(for: filter),
                beforeOccurredAt: cursorDate,
                beforeID: cursorID,
                limit: pageSize + 1
            )
            guard generation == loadGeneration, !Task.isCancelled else {
                if generation == loadGeneration { isLoadingMore = false }
                return
            }
            let slice = Array(rawEvents.prefix(pageSize))
            let nextItems = try await resolveFeedItems(from: slice, metaDB: metaDB, library: library)
            guard generation == loadGeneration, !Task.isCancelled else {
                if generation == loadGeneration { isLoadingMore = false }
                return
            }
            hasMorePages = rawEvents.count > pageSize
            if let last = slice.last {
                lastCursorDate = last.occurredAt
                lastCursorID = last.id
            }
            items.append(contentsOf: nextItems)
            recomputeDerivedFeed()
        } catch {
            if generation == loadGeneration, !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
        }
        if generation == loadGeneration {
            isLoadingMore = false
        }
    }

    @MainActor
    private func removeItemFromHistory(_ item: ActivityFeedItem) async {
        guard let metaDB = session.metaDB else { return }
        do {
            try await metaDB.deleteActivityEvent(id: item.eventID)
            let currentFlat = visibleFlatItems
            let removedIndex = currentFlat.firstIndex(where: { $0.id == item.id })

            items.removeAll { $0.id == item.id }
            recomputeDerivedFeed()
            if let currentCount = badgeCounts[item.eventKind], currentCount > 0 {
                badgeCounts[item.eventKind] = currentCount - 1
            }

            if selectedEventID == item.id {
                let updatedFlat = visibleFlatItems
                if let removedIndex, !updatedFlat.isEmpty {
                    let nextIdx = min(removedIndex, updatedFlat.count - 1)
                    selectedEventID = updatedFlat[nextIdx].id
                } else {
                    selectedEventID = updatedFlat.first?.id
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resolveFeedItems(
        from events: [StoredActivityEvent],
        metaDB: AmbrosiaMetaDB,
        library: CalibreLibrary
    ) async throws -> [ActivityFeedItem] {
        let bookIDs = Array(Set(events.compactMap(\.calibreID)))
        let bookMap: [Int: CalibreBook] = bookIDs.isEmpty
            ? [:]
            : LibraryQueryHelpers.indexed(await library.booksForIDs(bookIDs).map { ($0.id, $0) })

        let annIDs = events.compactMap { $0.kind == .annotation ? $0.entityID : nil }
        let annotationMap = try await metaDB.annotations(byIDs: annIDs)

        let searchDecoder = JSONDecoder()
        searchDecoder.dateDecodingStrategy = .iso8601

        var resolved: [ActivityFeedItem] = []
        resolved.reserveCapacity(events.count)

        for event in events {
            guard let data = event.payloadJSON.data(using: .utf8) else { continue }
            switch event.kind {
            case .search:
                if let searchEntry = try? searchDecoder.decode(SearchActivityEntry.self, from: data) {
                    resolved.append(ActivityFeedItem(
                        eventID: event.id,
                        eventKind: event.kind,
                        entry: .search(searchEntry)
                    ))
                }
            case .session:
                guard let calibreID = event.calibreID,
                      let book = bookMap[calibreID],
                      let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    continue
                }
                let startEpoch = (dict["session_start"] as? Double) ?? event.occurredAt.timeIntervalSince1970
                let endEpoch = (dict["session_end"] as? Double) ?? startEpoch
                let words = dict["words_read"] as? Int
                let pStart = dict["percent_start"] as? Double
                let pEnd = dict["percent_end"] as? Double
                let sessionEntry = ReadingHistoryEntry(
                    id: Int64(event.entityID ?? "") ?? event.id,
                    calibreID: calibreID,
                    sessionStart: Date(timeIntervalSince1970: startEpoch),
                    sessionEnd: Date(timeIntervalSince1970: endEpoch),
                    wordsRead: words,
                    percentStart: pStart,
                    percentEnd: pEnd,
                    fandoms: [],
                    categories: []
                )
                resolved.append(ActivityFeedItem(
                    eventID: event.id,
                    eventKind: event.kind,
                    entry: .session(sessionEntry, book: book)
                ))
            case .annotation:
                guard let calibreID = event.calibreID,
                      let book = bookMap[calibreID],
                      let entityID = event.entityID,
                      let annotation = annotationMap[entityID] else {
                    continue
                }
                resolved.append(ActivityFeedItem(
                    eventID: event.id,
                    eventKind: event.kind,
                    entry: .annotation(annotation, calibreID: calibreID, book: book)
                ))
            case .collectionAdd, .collectionRemove:
                guard let calibreID = event.calibreID,
                      let book = bookMap[calibreID],
                      let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    continue
                }
                let collectionID = (dict["collection_id"] as? String) ?? event.entityID ?? ""
                let collectionName = (dict["collection_name"] as? String) ?? collectionID
                let isSystem = (dict["is_system"] as? Bool) ?? false
                let change = CollectionActivityEntry(
                    id: "\(event.id)",
                    collectionID: collectionID,
                    collectionName: collectionName,
                    kind: event.kind == .collectionRemove ? "removed" : "added",
                    calibreID: calibreID,
                    addedAt: event.occurredAt,
                    isSystem: isSystem
                )
                resolved.append(ActivityFeedItem(
                    eventID: event.id,
                    eventKind: event.kind,
                    entry: .collectionChange(change, book: book)
                ))
            }
        }
        return resolved
    }

    @MainActor
    private func clearActivityAndSearchHistory() async {
        guard let metaDB = session.metaDB else { return }
        do {
            try await metaDB.clearActivityAndSearchHistory()
            SearchActivityLog.shared.resetDeduplicationState()
            await loadInitialPage()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func clearReadingHistory() async {
        guard let metaDB = session.metaDB else { return }
        do {
            try await metaDB.clearReadingHistory()
            NotificationCenter.default.post(name: .bookStateDidChange, object: nil)
            await WidgetSnapshotWriter.shared.flushNow(session: session, force: true)
            await loadInitialPage()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Date section header

private struct ActivityDateSectionHeader: View {
    let title: String
    let count: Int
    let isCollapsed: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 10)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("(\(count))")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .bottom) {
                Divider()
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Compact 29pt row

private struct ActivityCompactRow: View {
    let item: ActivityFeedItem
    let isSelected: Bool
    let isAlternate: Bool
    let accent: Color

    @State private var isHovered = false

    private var rowBackground: Color {
        if isSelected {
            return accent
        }
        if isHovered {
            return Color.primary.opacity(0.045)
        }
        return isAlternate ? Color.primary.opacity(0.025) : Color.clear
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: ActivityFeedFormatting.monochromeSymbol(for: item.entry))
                .font(.system(size: 12))
                .foregroundStyle(isSelected ? Color.white.opacity(0.92) : .secondary)
                .frame(width: 15, alignment: .center)

            Text(ActivityFeedFormatting.primaryTitle(for: item.entry))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isSelected ? Color.white : .primary)
                .lineLimit(1)
                .layoutPriority(1)

            Text(ActivityFeedFormatting.inlineSummary(for: item.entry))
                .font(.system(size: 11.5))
                .foregroundStyle(isSelected ? Color.white.opacity(0.82) : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            Text(ActivityFeedFormatting.compactTimestamp(for: item.date))
                .font(.system(size: 11))
                .foregroundStyle(isSelected ? Color.white.opacity(0.80) : .secondary)
                .monospacedDigit()
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 29)
        .background(rowBackground)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Lean right inspector

private struct ActivityInspectorPane: View {
    let item: ActivityFeedItem?
    let accent: Color
    let onPrimaryAction: (ActivityFeedItem) -> Void
    let onBookInfo: (CalibreBook) -> Void
    let onRemove: (ActivityFeedItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let item {
                inspectorHeader(for: item)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        inspectorBody(for: item)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                inspectorFooter(for: item)
            } else {
                ContentUnavailableView(
                    "No Selection",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Select an activity item to inspect details.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func inspectorHeader(for item: ActivityFeedItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(ActivityFeedFormatting.kindTitle(for: item.entry).uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .tracking(0.4)

                Text(ActivityFeedFormatting.primaryTitle(for: item.entry))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let book = item.book, !book.authors.isEmpty {
                    Text(book.authors.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 4)

            if let book = item.book {
                Button {
                    onBookInfo(book)
                } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.borderless)
                .help("Book Info (⌘I)")
                .accessibilityLabel("Book Info")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func inspectorBody(for item: ActivityFeedItem) -> some View {
        switch item.entry {
        case .session(let session, _):
            let pctEnd = min(max(session.percentEnd ?? 0, 0), 1)
            let rangeText = ActivityFeedFormatting.progressRange(
                start: session.percentStart,
                end: session.percentEnd
            )
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Progress")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(rangeText)
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                }
                ProgressView(value: pctEnd)
                    .tint(accent)
            }

            VStack(alignment: .leading, spacing: 7) {
                InspectorKVRow(
                    key: "Time",
                    value: ActivityFeedFormatting.sessionTimeRange(
                        start: session.sessionStart,
                        end: session.sessionEnd
                    )
                )
                let duration = session.sessionEnd.timeIntervalSince(session.sessionStart)
                if duration > 60 {
                    InspectorKVRow(
                        key: "Duration",
                        value: ActivityFeedFormatting.formattedDuration(duration)
                    )
                }
                if let words = session.wordsRead, words > 0 {
                    InspectorKVRow(
                        key: "Words Read",
                        value: words.formatted()
                    )
                }
            }

        case .annotation(let annotation, _, _):
            if !annotation.isPointAnnotation, !annotation.selectedText.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("PASSAGE")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .tracking(0.4)
                    HStack(alignment: .top, spacing: 8) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.22))
                            .frame(width: 2)
                        Text("\u{201C}\(annotation.selectedText)\u{201D}")
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let note = annotation.note, !note.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("NOTE")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .tracking(0.4)
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                InspectorKVRow(
                    key: "Location",
                    value: "Section \(annotation.spineIndex + 1)"
                )
                InspectorKVRow(
                    key: "Recorded",
                    value: ActivityFeedFormatting.fullTimestamp(for: item.date)
                )
            }

        case .collectionChange(let change, _):
            VStack(alignment: .leading, spacing: 7) {
                InspectorKVRow(
                    key: "Action",
                    value: change.kind == "removed" ? "Removed from" : "Added to"
                )
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Collection")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 74, alignment: .leading)
                    HStack(spacing: 5) {
                        Text(change.collectionName)
                            .font(.caption)
                            .foregroundStyle(.primary)
                        if change.isSystem {
                            Text("System")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.primary.opacity(0.06))
                                .clipShape(RoundedRectangle(cornerRadius: 3.5))
                        }
                    }
                }
                InspectorKVRow(
                    key: "Recorded",
                    value: ActivityFeedFormatting.fullTimestamp(for: item.date)
                )
            }

        case .search(let searchEntry):
            if !searchEntry.searchText.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("SEARCH QUERY")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .tracking(0.4)
                    Text("\u{201C}\(searchEntry.searchText)\u{201D}")
                        .font(.callout)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
            }

            if let expr = searchEntry.filterExpression {
                let rules = expr.groups.flatMap(\.completeRules)
                if !rules.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("FILTER RULES")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .tracking(0.4)
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(rules) { rule in
                                let label = rule.op.isNegated
                                    ? "Not \(rule.field.label): \(rule.value)"
                                    : "\(rule.field.label): \(rule.value)"
                                Text(label)
                                    .font(.caption)
                                    .foregroundStyle(rule.op.isNegated ? .secondary : .primary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.primary.opacity(0.055))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4)
                                            .strokeBorder(
                                                Color.primary.opacity(0.12),
                                                style: StrokeStyle(
                                                    lineWidth: 0.75,
                                                    dash: rule.op.isNegated ? [3, 2] : []
                                                )
                                            )
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                InspectorKVRow(
                    key: "Matches",
                    value: "\(searchEntry.resultCount) \(searchEntry.resultCount == 1 ? "work" : "works")"
                )
                InspectorKVRow(
                    key: "Recorded",
                    value: ActivityFeedFormatting.fullTimestamp(for: item.date)
                )
            }
        }
    }

    private func inspectorFooter(for item: ActivityFeedItem) -> some View {
        VStack(spacing: 6) {
            Button {
                onPrimaryAction(item)
            } label: {
                Text(ActivityFeedFormatting.primaryActionLabel(for: item.entry))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)

            if let book = item.book {
                Button {
                    onBookInfo(book)
                } label: {
                    Text("Book Info…")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }

            Button(role: .destructive) {
                onRemove(item)
            } label: {
                Text("Remove from History")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct InspectorKVRow: View {
    let key: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(key)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 74, alignment: .leading)
            Text(value)
                .font(.caption)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Formatting helpers

enum ActivityFeedFormatting {
    static func monochromeSymbol(for entry: ActivityFeedEntry) -> String {
        switch entry {
        case .session:
            return "book"
        case .annotation(let annotation, _, _):
            return annotation.isPointAnnotation ? "bookmark" : "text.alignleft"
        case .collectionChange:
            return "folder"
        case .search(let searchEntry):
            return searchEntry.hasFilterRules ? "line.3.horizontal.decrease" : "magnifyingglass"
        }
    }

    static func kindTitle(for entry: ActivityFeedEntry) -> String {
        switch entry {
        case .session:
            return "Reading Session"
        case .annotation(let annotation, _, _):
            return annotation.isPointAnnotation ? "Bookmark" : "Highlight"
        case .collectionChange:
            return "Collection Change"
        case .search(let searchEntry):
            return searchEntry.hasFilterRules ? "Saved Filter" : "Saved Search"
        }
    }

    static func primaryActionLabel(for entry: ActivityFeedEntry) -> String {
        switch entry {
        case .session:          return "Resume Reading"
        case .annotation:       return "Jump to Passage"
        case .collectionChange: return "Open Book"
        case .search:           return "Re-apply Filter"
        }
    }

    static func primaryTitle(for entry: ActivityFeedEntry) -> String {
        switch entry {
        case .session(_, let book),
             .annotation(_, _, let book),
             .collectionChange(_, let book):
            return book.title
        case .search(let searchEntry):
            if !searchEntry.searchText.isEmpty {
                return "\u{201C}\(searchEntry.searchText)\u{201D}"
            }
            let ruleCount = searchEntry.filterExpression?.groups.flatMap(\.completeRules).count ?? 0
            if ruleCount > 0 {
                return "\(ruleCount) filter \(ruleCount == 1 ? "rule" : "rules")"
            }
            return "Saved Search"
        }
    }

    static func inlineSummary(for entry: ActivityFeedEntry) -> String {
        switch entry {
        case .session(let session, _):
            var parts: [String] = []
            if let pctEnd = session.percentEnd {
                let pct = Int((min(max(pctEnd, 0), 1) * 100).rounded())
                parts.append("\(pct)%")
            }
            let duration = session.sessionEnd.timeIntervalSince(session.sessionStart)
            if duration > 60 {
                parts.append(formattedDuration(duration))
            }
            if let words = session.wordsRead, words > 0 {
                parts.append("\(words.formatted()) words")
            }
            return parts.joined(separator: " · ")

        case .annotation(let annotation, _, _):
            let loc = "Sec. \(annotation.spineIndex + 1)"
            if !annotation.isPointAnnotation, !annotation.selectedText.isEmpty {
                let snippet = annotation.selectedText
                    .replacingOccurrences(of: "\n", with: " ")
                    .prefix(90)
                return "\(loc) · \u{201C}\(snippet)\u{201D}"
            }
            if let note = annotation.note, !note.isEmpty {
                return "\(loc) · Bookmark: \(note.prefix(80))"
            }
            return "\(loc) · Bookmark"

        case .collectionChange(let change, _):
            let verb = change.kind == "removed" ? "Removed from" : "Added to"
            return "\(verb) \(change.collectionName)"

        case .search(let searchEntry):
            var parts: [String] = []
            parts.append("\(searchEntry.resultCount) \(searchEntry.resultCount == 1 ? "work" : "works")")
            if let expr = searchEntry.filterExpression {
                let rules = expr.groups.flatMap(\.completeRules)
                if !rules.isEmpty {
                    let preview = rules.prefix(3).map { rule in
                        rule.op.isNegated
                            ? "Not \(rule.field.label): \(rule.value)"
                            : "\(rule.field.label): \(rule.value)"
                    }.joined(separator: ", ")
                    parts.append(preview)
                }
            }
            return parts.joined(separator: " · ")
        }
    }

    static func progressRange(start: Double?, end: Double?) -> String {
        let endPct = Int((min(max(end ?? 0, 0), 1) * 100).rounded())
        if let start {
            let startPct = Int((min(max(start, 0), 1) * 100).rounded())
            if startPct != endPct {
                return "\(startPct)% to \(endPct)%"
            }
        }
        return "\(endPct)%"
    }

    static func sessionTimeRange(start: Date, end: Date) -> String {
        let startStr = start.formatted(date: .omitted, time: .shortened)
        let endStr = end.formatted(date: .omitted, time: .shortened)
        if startStr == endStr {
            return endStr
        }
        return "\(startStr) to \(endStr)"
    }

    static func formattedDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }

    static func compactTimestamp(for date: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func fullTimestamp(for date: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        let timeStr = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) {
            return "Today, \(timeStr)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday, \(timeStr)"
        }
        let dateStr = date.formatted(.dateTime.month(.abbreviated).day())
        return "\(dateStr), \(timeStr)"
    }
}

// MARK: - Pill label (shared)

struct PillLabel: View {
    let text: String
    let symbol: String

    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var themeStore = ThemePaletteStore.shared
    @Bindable private var prefs = ReaderPreferences.shared

    private var resolvedAccent: Color {
        _ = prefs.libraryAppearanceMode
        return themeStore.resolvedAccentColor(systemColorScheme: colorScheme)
    }

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(resolvedAccent.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}
