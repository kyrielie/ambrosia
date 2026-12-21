import SwiftUI

// MARK: - AO3FilterPopupView
//
// Reproduces AO3's own `_filters.html.erb` layout, not just its individual
// controls:
//   - The submit button ("Sort and Filter") and the "Sort by" dropdown are
//     the first two `<dt>/<dd>` pairs in the form -- both live at the top of
//     this view too, not in a bottom bar.
//   - Include and Exclude are two entirely separate top-level sections
//     (`%w(include exclude).each do |filter_action|`), each iterating all
//     seven tag types in AO3's own order (rating, archive_warning, category,
//     fandom, character, relationship, freeform) and rendering ONE checkbox
//     per tag per section -- not a single row with paired include/exclude
//     toggles.
//   - Within each accordion's `<ul><li>`, every row is a single checkbox
//     label, left-aligned, with no independent spacing per row.

struct AO3FilterPopupView: View {
    @Bindable var state: AO3FilterPopupState
    let toolbarState: LibraryToolbarState
    let facetController: AO3FilterFacetController
    /// Snapshot of `LibrarySession.visibilityVersion` at the time this view
    /// was installed. Passed straight through to
    /// `AO3FilterFacetController.topFacets`/`topRatingFacets` as the cache
    /// key for the whole-library facet baseline -- a plain value, not
    /// something this view needs to observe for live updates, since a
    /// mid-session membership change is meant to invalidate the *next*
    /// popup open/reopen (a fresh `AO3FilterPopupWindowController` rebuild),
    /// not repaint the popup that's already on screen.
    let visibilityVersion: Int
    // §9: Invoked after apply() writes to toolbarState, so the owning
    // AO3FilterPopupWindowController can resync state.capturedDigest and
    // rebuild facetController.baseIDs against the newly-applied expression.
    // Without this, apply() left both stale: baseIDs kept reflecting the
    // pre-Apply toolbar filter (so any further toggle's facet counts stopped
    // matching the filter actually in effect), and capturedDigest kept its
    // pre-Apply value, so the *next* reopen of this same popup saw its own
    // just-applied expression as an external change and silently discarded
    // the checkboxes that produced it. See fix plan §3b.
    var onApply: () -> Void = {}

    @State private var facets: [AO3FacetField: [(name: String, count: Int)]] = [:]
    @State private var ratingFacets: [(name: String, count: Int)] = []
    @State private var facetRefreshTask: Task<Void, Never>?
    @State private var facetLimits: [AO3FacetField: Int] = [:]
    private let facetDebouncer = DebounceTimer(delay: 0.15)

    private static let facetPageSize = 10

    private func limit(for field: AO3FacetField) -> Int {
        facetLimits[field] ?? Self.facetPageSize
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SortSection(sortField: $state.sortField, ascending: $state.ascending)

                Divider()

                FilterDirectionSection(
                    title: "Include", direction: .include, state: state,
                    facets: facets, ratingFacets: ratingFacets, facetLimits: facetLimits,
                    facetController: facetController,
                    onToggle: refreshFacets, onLoadMore: loadMoreFacets
                )

                Divider()

                FilterDirectionSection(
                    title: "Exclude", direction: .exclude, state: state,
                    facets: facets, ratingFacets: ratingFacets, facetLimits: facetLimits,
                    facetController: facetController,
                    onToggle: refreshFacets, onLoadMore: loadMoreFacets
                )

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("More Options").font(.headline)
                    TriStateSection(
                        title: "Crossovers", selection: $state.crossoverState, onChange: refreshFacets,
                        anyLabel: "Include crossovers", excludeLabel: "Exclude crossovers", includeOnlyLabel: "Show only crossovers"
                    )
                    TriStateSection(
                        title: "Completion Status", selection: $state.completionState, onChange: refreshFacets,
                        anyLabel: "All works", excludeLabel: "Works in progress only", includeOnlyLabel: "Complete works only"
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Word Count").font(.subheadline.bold())
                        HStack(spacing: 8) {
                            Text("From:").font(.caption).foregroundStyle(.secondary)
                            TextField("", value: $state.wordsFrom, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 80)
                                .onChange(of: state.wordsFrom) { refreshFacets() }
                            Text("To:").font(.caption).foregroundStyle(.secondary)
                            TextField("", value: $state.wordsTo, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 80)
                                .onChange(of: state.wordsTo) { refreshFacets() }
                        }
                    }
                    .padding(.top, 4)
                }
                }
                .padding()
            }

            Divider()

            HStack {
                Button("Reset") { resetSelections() }
                Spacer()
                Button("Sort and Filter") { apply() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [.command])
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .task(id: FacetReloadKey(searchText: toolbarState.searchText, baseIDs: facetController.baseIDs)) {
            refreshFacets()
        }
        .frame(minWidth: 300, minHeight: 400)
        .preventInitialButtonFocus()
    }

    private func resetSelections() {
        state.includedFandoms = []
        state.excludedFandoms = []
        state.includedRelationships = []
        state.excludedRelationships = []
        state.includedCharacters = []
        state.excludedCharacters = []
        state.includedFreeforms = []
        state.excludedFreeforms = []
        state.includedWarnings = []
        state.excludedWarnings = []
        state.includedCategories = []
        state.excludedCategories = []
        state.includedAuthors = []
        state.excludedAuthors = []
        state.includedRating = nil
        state.excludedRatings = []
        state.crossoverState = .any
        state.completionState = .any
        state.wordsFrom = nil
        state.wordsTo = nil
        state.passthroughRules = []
        state.passthroughGroups = []
        state.passthroughGroupConjunction = .and
        facetLimits = [:]
        apply()
        refreshFacets()
    }

    // §9: Previously ran one full matchingIDs pass per facet field, serially,
    // on every checkbox toggle — 7 sequential round trips (6 tag-shaped
    // AO3FacetField cases plus rating) per toggle, per filterlogs.txt's
    // near-identical consecutive matchingIDs.start/end pairs. Each field's
    // scopedIDs call only reads `state`/`baseIDs`, both immutable for the
    // duration of one refreshFacets() invocation, so the calls are
    // independent and can run concurrently. CalibreLibrary/AmbrosiaMetaDB are
    // both actors, so this overlaps wait time across fields rather than
    // truly parallelizing SQLite execution — still a real win over the fully
    // serial await chain. See fix plan §2.
    //
    // §10: Also routes through AO3FilterFacetController.topFacets/
    // topRatingFacets rather than calling AmbrosiaMetaDB.topFacets(scopedTo:)
    // directly. With no active drawer/search filter and no popup selections
    // -- the single most common way this popup gets opened -- the old direct
    // call passed the ENTIRE library's ID list as one bound parameter per ID,
    // silently failing past SQLite's default 999-parameter limit (the
    // `try?` in AmbrosiaMetaDB.topFacets swallowed the error and returned
    // `[]`). The controller now detects that "wholly unconstrained" case and
    // uses an ID-list-free query instead, cached per visibilityVersion.
    private struct FacetReloadKey: Equatable {
        let searchText: String
        let baseIDs: Set<Int>
    }

    private func refreshFacets() {
        facetRefreshTask?.cancel()
        facetDebouncer.schedule {
            facetRefreshTask = Task { @MainActor in
                let currentState = state
                let currentVisibility = visibilityVersion
                async let ratingFacetsTask = facetController.topRatingFacets(
                    state: currentState,
                    visibilityVersion: currentVisibility
                )
                var newFacets: [AO3FacetField: [(name: String, count: Int)]] = [:]
                await withTaskGroup(of: (AO3FacetField, [(name: String, count: Int)]).self) { group in
                    for field in AO3FacetField.allCases {
                        let fieldLimit = limit(for: field)
                        group.addTask { @MainActor in
                            let entries = await facetController.topFacets(
                                for: field,
                                state: currentState,
                                limit: fieldLimit,
                                visibilityVersion: currentVisibility
                            )
                            return (field, entries)
                        }
                    }
                    for await (field, entries) in group {
                        newFacets[field] = entries
                    }
                }
                let ratingFacetsResult = await ratingFacetsTask
                guard !Task.isCancelled else { return }
                facets = newFacets
                ratingFacets = ratingFacetsResult
            }
        }
    }

    /// "Load more" for a single tag facet type: bumps that field's own limit
    /// and refetches just that field, rather than re-running every field's
    /// `matchingIDs`/`topFacets` query like a full `refreshFacets()` would.
    private func loadMoreFacets(_ field: AO3FacetField) {
        facetLimits[field] = limit(for: field) + Self.facetPageSize
        Task {
            let entries = await facetController.topFacets(
                for: field, state: state, limit: limit(for: field), visibilityVersion: visibilityVersion
            )
            guard !Task.isCancelled else { return }
            facets[field] = entries
        }
    }

    private func apply() {
        toolbarState.filterExpression = state.buildExpression()
        toolbarState.sortField = state.sortField
        toolbarState.ascending = state.ascending
        state.capturedDigest = AO3FilterPopupDigest.current(toolbarState: toolbarState)
        onApply()
    }
}

// MARK: - FilterDirection

enum FilterDirection: String {
    case include
    case exclude
}

// MARK: - AccordionSection
//
// A DisclosureGroup replacement whose ENTIRE header row is the tap target
// (AO3's own JS toggles the drawer on a click anywhere in the `<h5>` row,
// not just its text) and whose content sits flush against the leading edge
// -- no indentation, matching AO3's own unindented `<ul>` list.

struct AccordionSection<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption)
                        .frame(width: 10)
                    Text(title)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityAddTraits(.isHeader)

            if isExpanded {
                content()
            }
        }
    }
}

// MARK: - RadioRow
//
// A radio-button row whose entire horizontal area is clickable and which
// sits flush left, unlike `Picker(.radioGroup)`, which indents each option.

struct RadioRow: View {
    let label: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                Text(label)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - FilterDirectionSection
//
// One whole top-level "Include" or "Exclude" block: every tag type's
// accordion, in AO3's own order (rating, archive_warning, category, fandom,
// character, relationship, freeform).

struct FilterDirectionSection: View {
    let title: String
    let direction: FilterDirection
    @Bindable var state: AO3FilterPopupState
    let facets: [AO3FacetField: [(name: String, count: Int)]]
    let ratingFacets: [(name: String, count: Int)]
    let facetLimits: [AO3FacetField: Int]
    let facetController: AO3FilterFacetController?
    let onToggle: () -> Void
    let onLoadMore: (AO3FacetField) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title3.bold())

            RatingDirectionalSection(direction: direction, entries: ratingFacets, state: state, onToggle: onToggle)
            DirectionalEnumFacetSection(
                title: AO3FacetField.warning.sectionLabel, direction: direction, allCases: AO3Warning.allCases,
                selected: warningBinding, counts: warningCount, onSelect: warningSelect
            )
            DirectionalEnumFacetSection(
                title: AO3FacetField.category.sectionLabel, direction: direction, allCases: AO3Category.allCases,
                selected: categoryBinding, counts: categoryCount, onSelect: categorySelect
            )
            DirectionalTagFacetSection(
                field: .fandom, direction: direction, entries: facets[.fandom] ?? [],
                limit: facetLimits[.fandom] ?? 10, state: state, facetController: facetController, onToggle: onToggle,
                onLoadMore: { onLoadMore(.fandom) }
            )
            DirectionalTagFacetSection(
                field: .character, direction: direction, entries: facets[.character] ?? [],
                limit: facetLimits[.character] ?? 10, state: state, facetController: facetController, onToggle: onToggle,
                onLoadMore: { onLoadMore(.character) }
            )
            DirectionalTagFacetSection(
                field: .relationship, direction: direction, entries: facets[.relationship] ?? [],
                limit: facetLimits[.relationship] ?? 10, state: state, facetController: facetController, onToggle: onToggle,
                onLoadMore: { onLoadMore(.relationship) }
            )
            DirectionalTagFacetSection(
                field: .freeform, direction: direction, entries: facets[.freeform] ?? [],
                limit: facetLimits[.freeform] ?? 10, state: state, facetController: facetController, onToggle: onToggle,
                onLoadMore: { onLoadMore(.freeform) }
            )
            DirectionalTagFacetSection(
                field: .author, direction: direction, entries: facets[.author] ?? [],
                limit: facetLimits[.author] ?? 10, state: state, facetController: facetController, onToggle: onToggle,
                onLoadMore: { onLoadMore(.author) }
            )
        }
    }

    // MARK: Warning/Category plumbing (per-direction bindings into the shared include/exclude sets)

    private var warningBinding: Set<AO3Warning> {
        direction == .include ? state.includedWarnings : state.excludedWarnings
    }
    private func warningCount(_ warning: AO3Warning) -> Int {
        (facets[.warning] ?? []).first { $0.name == warning.rawValue }?.count ?? 0
    }
    private func warningSelect(_ warning: AO3Warning, _ isOn: Bool) {
        switch direction {
        case .include:
            if isOn { state.includedWarnings.insert(warning); state.excludedWarnings.remove(warning) } else { state.includedWarnings.remove(warning) }
        case .exclude:
            if isOn { state.excludedWarnings.insert(warning); state.includedWarnings.remove(warning) } else { state.excludedWarnings.remove(warning) }
        }
        onToggle()
    }

    private var categoryBinding: Set<AO3Category> {
        direction == .include ? state.includedCategories : state.excludedCategories
    }
    private func categoryCount(_ category: AO3Category) -> Int {
        (facets[.category] ?? []).first { $0.name == category.rawValue }?.count ?? 0
    }
    private func categorySelect(_ category: AO3Category, _ isOn: Bool) {
        switch direction {
        case .include:
            if isOn { state.includedCategories.insert(category); state.excludedCategories.remove(category) } else { state.includedCategories.remove(category) }
        case .exclude:
            if isOn { state.excludedCategories.insert(category); state.includedCategories.remove(category) } else { state.excludedCategories.remove(category) }
        }
        onToggle()
    }
}

// MARK: - DirectionalTagFacetSection
//
// One tag type's accordion within a single Include OR Exclude section --
// one checkbox per tag, left-aligned in a plain leading VStack (no HStack
// spacers, no per-row independent widths).

struct DirectionalTagFacetSection: View {
    let field: AO3FacetField
    let direction: FilterDirection
    let entries: [(name: String, count: Int)]
    let limit: Int
    @Bindable var state: AO3FilterPopupState
    let facetController: AO3FilterFacetController?
    let onToggle: () -> Void
    let onLoadMore: () -> Void
    @State private var isExpanded = false
    @State private var searchText = ""
    @State private var searchResults: [(name: String, count: Int)] = []
    @State private var searchTask: Task<Void, Never>?

    private var stringField: AO3FilterPopupState.StringTagField {
        switch field {
        case .fandom: return .fandom
        case .relationship: return .relationship
        case .character: return .character
        case .freeform: return .freeform
        case .author: return .author
        case .warning, .category: return .freeform // unused here; warning/category use DirectionalEnumFacetSection
        }
    }

    private func isOn(_ value: String) -> Bool {
        direction == .include ? state.isIncluded(value, field: stringField) : state.isExcluded(value, field: stringField)
    }

    private func toggle(_ value: String) {
        if direction == .include { state.toggleInclude(value, field: stringField) } else { state.toggleExclude(value, field: stringField) }
        onToggle()
    }

    private var hasActiveSelection: Bool {
        entries.contains { isOn($0.name) } || !selectedTagsNotInEntries.isEmpty
    }

    private var allSelectedForThisFieldAndDirection: Set<String> {
        switch stringField {
        case .fandom: return direction == .include ? state.includedFandoms : state.excludedFandoms
        case .relationship: return direction == .include ? state.includedRelationships : state.excludedRelationships
        case .character: return direction == .include ? state.includedCharacters : state.excludedCharacters
        case .freeform: return direction == .include ? state.includedFreeforms : state.excludedFreeforms
        case .author: return direction == .include ? state.includedAuthors : state.excludedAuthors
        }
    }

    private var selectedTagsNotInEntries: [String] {
        let entryNames = Set(entries.map(\.name))
        return allSelectedForThisFieldAndDirection.filter { !entryNames.contains($0) }.sorted()
    }

    // `entries.count` hit the requested `limit` exactly -- there may be more
    // tags in this scope than we've fetched, so offer another page. If the
    // DB returned fewer rows than asked for, we've already seen every tag.
    private var hasMore: Bool { entries.count >= limit }

    var body: some View {
        AccordionSection(title: field.sectionLabel, isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 3) {
                // 1. Common tag entries
                ForEach(entries, id: \.name) { entry in
                    Toggle(isOn: Binding(get: { isOn(entry.name) }, set: { _ in toggle(entry.name) })) {
                        Text("\(entry.name) (\(entry.count))")
                    }
                    .toggleStyle(.checkbox)
                }

                // 2. Checked tags not currently in top entries
                ForEach(selectedTagsNotInEntries, id: \.self) { tagName in
                    Toggle(isOn: Binding(get: { true }, set: { _ in toggle(tagName) })) {
                        Text(tagName)
                    }
                    .toggleStyle(.checkbox)
                }

                // 3. Load more button
                if hasMore {
                    Button("Load more", action: onLoadMore)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                }

                // 4. Authentic AO3 inline search box placed at the bottom
                Divider().padding(.vertical, 2)

                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.caption2)
                    TextField("Search other \(field.sectionLabel.lowercased())…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.caption)
                    if !searchText.isEmpty {
                        Button {
                            searchTask?.cancel()
                            searchTask = nil
                            searchText = ""
                            searchResults = []
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color(NSColor.controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .padding(.top, 2)
                .onChange(of: searchText) { _, newValue in
                    performSearch(query: newValue)
                }

                // 5. Search results shown directly under the search box
                if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    if searchResults.isEmpty {
                        Text("No matching tags found")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                            .padding(.vertical, 2)
                    } else {
                        ForEach(searchResults, id: \.name) { result in
                            Toggle(isOn: Binding(get: { isOn(result.name) }, set: { _ in toggle(result.name) })) {
                                Text("\(result.name) (\(result.count))")
                            }
                            .toggleStyle(.checkbox)
                            .padding(.leading, 4)
                        }
                    }
                }
            }
        }
        .onAppear { isExpanded = hasActiveSelection }
    }

    private func performSearch(query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2, let facetController else {
            searchResults = []
            return
        }
        searchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: LibrarySuggestionProvider.debounceNanoseconds)
            guard !Task.isCancelled else { return }
            let fandoms = Array(state.includedFandoms)
            let results = await facetController.searchTags(
                query: trimmed, field: field, fandomContext: fandoms, limit: 10
            )
            guard !Task.isCancelled else { return }
            self.searchResults = results
        }
    }
}

// MARK: - DirectionalEnumFacetSection
//
// Same shape as DirectionalTagFacetSection, but for a fixed
// `RawRepresentable & CaseIterable` vocabulary (AO3Warning/AO3Category),
// scoped to a single direction's `Set` binding.

struct DirectionalEnumFacetSection<T: RawRepresentable & CaseIterable & Hashable>: View where T.RawValue == String, T.AllCases: RandomAccessCollection {
    let title: String
    let direction: FilterDirection
    let allCases: T.AllCases
    let selected: Set<T>
    let counts: (T) -> Int
    let onSelect: (T, Bool) -> Void
    @State private var isExpanded = false

    var body: some View {
        AccordionSection(title: title, isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(allCases), id: \.self) { value in
                    Toggle(isOn: Binding(
                        get: { selected.contains(value) },
                        set: { isOn in onSelect(value, isOn) }
                    )) {
                        Text("\(value.rawValue) (\(counts(value)))")
                    }
                    .toggleStyle(.checkbox)
                }
            }
        }
        .onAppear { isExpanded = !selected.isEmpty }
    }
}

// MARK: - RatingDirectionalSection
//
// Include side is a radio group (AO3 only uses a radio when there's more
// than one rating option to include); Exclude side is independent checkboxes
// per rating -- matching AO3's own asymmetry, now split across the two
// top-level sections rather than living in one combined row.

struct RatingDirectionalSection: View {
    let direction: FilterDirection
    let entries: [(name: String, count: Int)]
    @Bindable var state: AO3FilterPopupState
    let onToggle: () -> Void
    @State private var isExpanded = false

    private func count(for rating: AO3Rating) -> Int {
        entries.first { $0.name == rating.rawValue }?.count ?? 0
    }

    var body: some View {
        AccordionSection(title: "Rating", isExpanded: $isExpanded) {
            switch direction {
            case .include:
                VStack(alignment: .leading, spacing: 2) {
                    RadioRow(label: "Any", isSelected: state.includedRating == nil) {
                        selectIncluded(nil)
                    }
                    ForEach(AO3Rating.allCases, id: \.self) { rating in
                        RadioRow(label: "\(rating.rawValue) (\(count(for: rating)))", isSelected: state.includedRating == rating) {
                            selectIncluded(rating)
                        }
                    }
                }
            case .exclude:
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(AO3Rating.allCases, id: \.self) { rating in
                        Toggle(isOn: excludeBinding(rating)) {
                            Text("\(rating.rawValue) (\(count(for: rating)))")
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
        }
        .onAppear {
            isExpanded = direction == .include ? state.includedRating != nil : !state.excludedRatings.isEmpty
        }
    }

    private func selectIncluded(_ newValue: AO3Rating?) {
        state.includedRating = newValue
        if let newValue { state.excludedRatings.remove(newValue) }
        onToggle()
    }

    private func excludeBinding(_ rating: AO3Rating) -> Binding<Bool> {
        Binding(
            get: { state.excludedRatings.contains(rating) },
            set: { isOn in
                if isOn {
                    state.excludedRatings.insert(rating)
                    if state.includedRating == rating { state.includedRating = nil }
                } else {
                    state.excludedRatings.remove(rating)
                }
                onToggle()
            }
        )
    }
}

// MARK: - TriStateSection
//
// A 3-radio-button group directly matching AO3's blank/"F"/"T" markup for
// Crossovers and Completion Status.

struct TriStateSection: View {
    let title: String
    @Binding var selection: AO3FilterPopupState.TriState
    let onChange: () -> Void
    let anyLabel: String
    let excludeLabel: String
    let includeOnlyLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline)
            RadioRow(label: anyLabel, isSelected: selection == .any) { select(.any) }
            RadioRow(label: excludeLabel, isSelected: selection == .excludeOnly) { select(.excludeOnly) }
            RadioRow(label: includeOnlyLabel, isSelected: selection == .includeOnly) { select(.includeOnly) }
        }
        .padding(.vertical, 2)
    }

    private func select(_ newValue: AO3FilterPopupState.TriState) {
        selection = newValue
        onChange()
    }
}

// MARK: - SortSection

struct SortSection: View {
    @Binding var sortField: SortField
    @Binding var ascending: Bool
    @Environment(LibrarySession.self) private var session: LibrarySession?

    private var hasKudos: Bool {
        session?.hasKudosData ?? AppDelegate.shared?.session.hasKudosData ?? false
    }

    var body: some View {
        HStack {
            Text("Sort by")
            Picker("Sort by", selection: $sortField) {
                ForEach(SortField.userFacingCases) { field in
                    if field == .kudos && !hasKudos {
                        Text("\(field.label) (unavailable)")
                            .tag(field)
                    } else {
                        Text(field.label).tag(field)
                    }
                }
            }
            .labelsHidden()
            Toggle("Ascending", isOn: $ascending)
                .disabled(sortField == .random)
        }
    }
}
