import SwiftUI

// MARK: - Top-level view

struct ActivityFeedView: View {
    let session: LibrarySession

    // Received from LibraryViewController so toolbar buttons work in this mode.
    @Environment(LibraryToolbarState.self) private var toolbarState

    @State private var entries: [ActivityFeedEntry] = []
    @State private var filter: ActivityFeedFilter = .all
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var hasMorePages = false
    @State private var lastCursorDate: Date?
    @State private var lastCursorID: Int64?
    @State private var badgeCounts: [ActivityEventKind: Int] = [:]
    @State private var errorMessage: String?
    @State private var showClearActivityConfirmation = false
    @State private var showClearReadingConfirmation = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let pageSize = 100

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            filterBar
            Divider()
            content
        }
        // Filter presentation is hosted once by LibraryViewController, shared
        // across list, email, and ranking modes.
        .onChange(of: toolbarState.triggerExport) { _, triggered in
            // The activity view has no book list; silently reset the flag.
            // Export is handled by whichever content view owns the current book list.
            if triggered { toolbarState.triggerExport = false }
        }
        .onChange(of: toolbarState.triggerEPUBExport) { _, triggered in
            if triggered { toolbarState.triggerEPUBExport = false }
        }
        .onChange(of: toolbarState.triggerAnnotationExport) { _, triggered in
            if triggered { toolbarState.triggerAnnotationExport = false }
        }
        .task { await loadInitialPage() }
        .onChange(of: filter) { _, _ in
            Task { await loadInitialPage() }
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

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Activity")
                    .font(.title3.weight(.semibold))
                Text("Sessions, annotations, collection changes, and searches")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                Menu {
                    Button("Clear Activity & Search History…", role: .destructive) {
                        showClearActivityConfirmation = true
                    }
                    Button("Clear Reading History…", role: .destructive) {
                        showClearReadingConfirmation = true
                    }
                } label: {
                    Label("Clear", systemImage: "trash")
                }
                .disabled(isLoading || session.metaDB == nil)

                Button {
                    Task { await loadInitialPage() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(isLoading)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: Filter bar

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ActivityFeedFilter.allCases) { tab in
                    ActivityFilterChip(
                        label: tab.rawValue,
                        symbol: tab.sfSymbol,
                        badgeCount: count(for: tab),
                        selected: filter == tab
                    ) {
                        if reduceMotion {
                            filter = tab
                        } else {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                filter = tab
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if isLoading && entries.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let msg = errorMessage {
            ContentUnavailableView(
                "Activity Unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text(msg)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if entries.isEmpty {
            ContentUnavailableView(
                filter == .all ? "No Activity" : "No \(filter.rawValue)",
                systemImage: filter.emptyStateSymbol,
                description: Text(filter.emptyStateMessage)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(entries) { entry in
                        ActivityFeedRow(entry: entry) {
                            handleRowTap(entry)
                        }
                        Divider()
                            .padding(.leading, 50)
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
                                }
                            }
                            .disabled(isLoadingMore)
                            .padding(.vertical, 12)
                            Spacer()
                        }
                    }
                }
            }
        }
    }

    // MARK: Row tap handler

    private func handleRowTap(_ entry: ActivityFeedEntry) {
        switch entry {
        case .session(_, let book),
             .collectionChange(_, let book):
            AppDelegate.shared?.openReaderWindow(book: book)

        case .annotation(let annotation, _, let book):
            AppDelegate.shared?.openReaderWindow(book: book, jumpToAnnotation: annotation)

        case .search(let searchEntry):
            // Re-apply the search and filter, then switch to list view.
            toolbarState.searchText        = searchEntry.searchText
            toolbarState.filterExpression  = searchEntry.filterExpression ?? FilterExpression()
            toolbarState.viewMode          = .list
        }
    }

    // MARK: Filtering

    private func kinds(for tab: ActivityFeedFilter) -> [ActivityEventKind]? {
        switch tab {
        case .all:         return nil
        case .sessions:    return [.session]
        case .annotations: return [.annotation]
        case .collections: return [.collectionAdd, .collectionRemove]
        case .searches:    return [.search]
        }
    }

    private func count(for tab: ActivityFeedFilter) -> Int {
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

    // MARK: Data loading

    @MainActor
    private func loadInitialPage() async {
        guard let metaDB = session.metaDB, let library = session.library else {
            errorMessage = "Open a Calibre library to see activity."
            isLoading = false
            return
        }
        isLoading = true
        errorMessage = nil
        lastCursorDate = nil
        lastCursorID = nil

        do {
            async let countsTask = metaDB.activityEventCounts()
            async let pageTask = metaDB.fetchActivityEvents(
                kinds: kinds(for: filter),
                limit: pageSize + 1
            )
            let (counts, rawEvents) = try await (countsTask, pageTask)
            badgeCounts = counts
            let slice = Array(rawEvents.prefix(pageSize))
            hasMorePages = rawEvents.count > pageSize
            lastCursorDate = slice.last?.occurredAt
            lastCursorID = slice.last?.id
            entries = try await resolveFeedEntries(from: slice, metaDB: metaDB, library: library)
        } catch {
            errorMessage = error.localizedDescription
            entries = []
            hasMorePages = false
        }

        isLoading = false
    }

    @MainActor
    private func loadNextPage() async {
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
            let slice = Array(rawEvents.prefix(pageSize))
            hasMorePages = rawEvents.count > pageSize
            if let last = slice.last {
                lastCursorDate = last.occurredAt
                lastCursorID = last.id
            }
            let nextEntries = try await resolveFeedEntries(from: slice, metaDB: metaDB, library: library)
            entries.append(contentsOf: nextEntries)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoadingMore = false
    }

    private func resolveFeedEntries(
        from events: [StoredActivityEvent],
        metaDB: AmbrosiaMetaDB,
        library: CalibreLibrary
    ) async throws -> [ActivityFeedEntry] {
        let bookIDs = Array(Set(events.compactMap(\.calibreID)))
        let bookMap: [Int: CalibreBook] = bookIDs.isEmpty
            ? [:]
            : LibraryQueryHelpers.indexed(await library.booksForIDs(bookIDs).map { ($0.id, $0) })

        let annIDs = events.compactMap { $0.kind == .annotation ? $0.entityID : nil }
        let annotationMap = try await metaDB.annotations(byIDs: annIDs)

        let searchDecoder = JSONDecoder()
        searchDecoder.dateDecodingStrategy = .iso8601

        var resolved: [ActivityFeedEntry] = []
        resolved.reserveCapacity(events.count)

        for event in events {
            guard let data = event.payloadJSON.data(using: .utf8) else { continue }
            switch event.kind {
            case .search:
                if let searchEntry = try? searchDecoder.decode(SearchActivityEntry.self, from: data) {
                    resolved.append(.search(searchEntry))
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
                resolved.append(.session(sessionEntry, book: book))
            case .annotation:
                guard let calibreID = event.calibreID,
                      let book = bookMap[calibreID],
                      let entityID = event.entityID,
                      let annotation = annotationMap[entityID] else {
                    continue
                }
                resolved.append(.annotation(annotation, calibreID: calibreID, book: book))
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
                resolved.append(.collectionChange(change, book: book))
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

// MARK: - Filter chip

private struct ActivityFilterChip: View {
    let label: String
    let symbol: String
    let badgeCount: Int
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.caption.weight(.medium))
                Text(label)
                    .font(.caption.weight(selected ? .semibold : .regular))
                if badgeCount != 0 {
                    Text("\(badgeCount)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(selected ? .white : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(selected ? ThemePaletteStore.shared.appAccentPalette.primaryColor : Color.secondary.opacity(0.25))
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(selected ? ThemePaletteStore.shared.appAccentPalette.primaryColor.opacity(0.15) : Color.clear)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(
                        selected ? ThemePaletteStore.shared.appAccentPalette.primaryColor : Color.secondary.opacity(0.3),
                        lineWidth: 1
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? ThemePaletteStore.shared.appAccentPalette.primaryColor : Color.primary)
    }
}

// MARK: - Feed row

struct ActivityFeedRow: View {
    let entry: ActivityFeedEntry
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 12) {
                // Compact AppKit-style icon indicator
                Image(systemName: rowSymbol)
                    .font(.system(size: 15))
                    .foregroundStyle(rowTint)
                    .frame(width: 24, height: 24)

                VStack(alignment: .leading, spacing: 3) {
                    titleLine
                    subtitleLine
                    detailBlock
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    // MARK: Common lines

    @ViewBuilder
    private var titleLine: some View {
        HStack(alignment: .firstTextBaseline) {
            if let book = entry.book {
                Text(book.displayTitle)
                    .font(.headline)
                    .lineLimit(1)
            } else if case .search(let searchEntry) = entry {
                Text(searchEntry.displaySummary.isEmpty ? "Search" : searchEntry.displaySummary)
                    .font(.headline)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(Self.relativeDateFormatter.localizedString(for: entry.date, relativeTo: Date()))
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private var subtitleLine: some View {
        HStack(spacing: 6) {
            if let book = entry.book {
                Text(book.displayAuthors)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("·")
                    .foregroundStyle(.tertiary)
            }
            Text(eventLabel)
                .font(.subheadline)
                .foregroundStyle(rowTint)
        }
    }

    // MARK: Event detail block

    @ViewBuilder
    private var detailBlock: some View {
        switch entry {

        case .session(let session, _):
            let pct = min(max(session.percentEnd ?? 0, 0), 1)
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: pct)
                    .tint(pct >= 1 ? .green : .accentColor)
                HStack(spacing: 10) {
                    Text("\(Int((pct * 100).rounded()))%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let wordsRead = session.wordsRead, wordsRead > 0 {
                        Text("·").foregroundStyle(.tertiary).font(.caption)
                        Text("\(wordsRead.formatted()) words read")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    let duration = session.sessionEnd.timeIntervalSince(session.sessionStart)
                    if duration > 60 {
                        Text(formattedDuration(duration))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !session.fandoms.isEmpty || !session.categories.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(session.fandoms.prefix(3), id: \.self) { PillLabel(text: $0, symbol: "sparkles") }
                            ForEach(session.categories.prefix(2), id: \.self) { PillLabel(text: $0, symbol: "person.2") }
                        }
                    }
                }
            }

        case .annotation(let annotation, _, _):
            VStack(alignment: .leading, spacing: 4) {
                if !annotation.isPointAnnotation, !annotation.selectedText.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Rectangle()
                            .fill(ReaderPreferences.shared.highlightPalette.swiftUIColor(
                                for: annotation.colorKey,
                                isDark: ReaderPreferences.shared.effectiveIsDark
                            ))
                            .frame(width: 3)
                            .clipShape(Capsule())
                        Text("\u{201C}\(annotation.selectedText.prefix(200))\u{201D}")
                            .font(.callout).italic()
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Label("Bookmark — spine \(annotation.spineIndex)", systemImage: "bookmark.fill")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let note = annotation.note, !note.isEmpty {
                    Text(note.prefix(120))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).padding(.top, 1)
                }
            }

        case .collectionChange(let change, _):
            HStack(spacing: 6) {
                Image(systemName: change.isSystem ? "star.circle.fill" : "folder.fill")
                    .font(.caption).foregroundStyle(.secondary)
                Text(change.collectionName)
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(ThemePaletteStore.shared.appAccentPalette.primaryColor.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 6))

        case .search(let searchEntry):
            VStack(alignment: .leading, spacing: 6) {
                // Search text pill
                if !searchEntry.searchText.isEmpty {
                    Label("\"\(searchEntry.searchText)\"", systemImage: "magnifyingglass")
                        .font(.callout)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.blue.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                // Filter rule pills
                if let expr = searchEntry.filterExpression {
                    let rules = expr.groups.flatMap(\.completeRules)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(rules.prefix(5)) { rule in
                                PillLabel(
                                    text: rule.op.isNegated
                                        ? "Not \(rule.field.label): \(rule.value)"
                                        : "\(rule.field.label): \(rule.value)",
                                    symbol: rule.op.isNegated ? "minus.circle" : "line.3.horizontal.decrease"
                                )
                            }
                            if rules.count > 5 {
                                Text("+\(rules.count - 5) more")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                // Result count + re-apply hint
                HStack(spacing: 4) {
                    Text("\(searchEntry.resultCount) result\(searchEntry.resultCount == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("·")
                        .font(.caption).foregroundStyle(.tertiary)
                    Text("Click to re-apply")
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: Visual identity

    private var rowSymbol: String {
        switch entry {
        case .session:                       return "book.fill"
        case .annotation(let annotation, _, _): return annotation.isPointAnnotation ? "bookmark.fill" : "highlighter"
        case .collectionChange(let change, _): return change.kind == "removed" ? "folder.badge.minus" : "folder.badge.plus"
        case .search(let searchEntry):        return searchEntry.hasFilterRules ? "line.3.horizontal.decrease.circle.fill" : "magnifyingglass"
        }
    }

    private var rowTint: Color {
        switch entry {
        case .session:                       return .purple
        case .annotation(let annotation, _, _):
            return annotation.isPointAnnotation ? .blue : ReaderPreferences.shared.highlightPalette.swiftUIColor(
                for: annotation.colorKey,
                isDark: ReaderPreferences.shared.effectiveIsDark
            )
        case .collectionChange:              return .green
        case .search(let searchEntry):        return searchEntry.hasFilterRules ? .orange : .blue
        }
    }

    private var eventLabel: String {
        switch entry {
        case .session:                       return "Reading session"
        case .annotation(let annotation, _, _): return annotation.isPointAnnotation ? "Bookmark" : "Highlight"
        case .collectionChange(let change, _):  return (change.kind == "removed" ? "Removed from " : "Added to ") + "\u{201C}\(change.collectionName)\u{201D}"
        case .search(let searchEntry):        return searchEntry.hasFilterRules ? "Filter" : "Search"
        }
    }

    // MARK: Helpers

    private func formattedDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }
}

// MARK: - Pill label (shared)

struct PillLabel: View {
    let text: String
    let symbol: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(ThemePaletteStore.shared.appAccentPalette.primaryColor.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}
