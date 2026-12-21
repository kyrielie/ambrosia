// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Metadata categories supported by the shared paginated library facet browser.
enum FacetBrowseCategory: String, CaseIterable, Identifiable, Sendable {
    case fandoms
    case relationships
    case characters
    case additionalTags
    case ratings
    case warnings
    case categories
    case authors
    case series
    case titleKeywords

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fandoms:        return "Fandoms"
        case .relationships:  return "Relationships"
        case .characters:     return "Characters"
        case .additionalTags: return "Additional Tags"
        case .ratings:        return "Ratings"
        case .warnings:       return "Archive Warnings"
        case .categories:     return "Categories"
        case .authors:        return "Authors"
        case .series:         return "Series"
        case .titleKeywords:  return "Title Keywords"
        }
    }

    var singularName: String {
        switch self {
        case .fandoms:        return "fandom"
        case .relationships:  return "relationship"
        case .characters:     return "character"
        case .additionalTags: return "additional tag"
        case .ratings:        return "rating"
        case .warnings:       return "archive warning"
        case .categories:     return "category"
        case .authors:        return "author"
        case .series:         return "series"
        case .titleKeywords:  return "title keyword"
        }
    }

    var searchPlaceholder: String {
        switch self {
        case .titleKeywords:
            return "Enter title keyword (e.g. podfic, [art])…"
        default:
            return "Filter \(displayName.lowercased()) in your library…"
        }
    }

    var facetField: AO3FacetField? {
        switch self {
        case .fandoms:        return .fandom
        case .relationships:  return .relationship
        case .characters:     return .character
        case .additionalTags: return .freeform
        case .warnings:       return .warning
        case .categories:     return .category
        case .authors:        return .author
        case .ratings, .series, .titleKeywords:
            return nil
        }
    }

    var visibilityField: VisibilityRuleField {
        switch self {
        case .fandoms, .relationships, .characters, .additionalTags, .categories:
            return .tag
        case .ratings:       return .rating
        case .warnings:      return .warning
        case .authors:       return .author
        case .series:        return .series
        case .titleKeywords: return .title
        }
    }

    var defaultMatchMode: VisibilityMatchMode {
        self == .titleKeywords ? .contains : .exact
    }

    var quickPresets: [String] {
        self == .titleKeywords ? VisibilityRuleFilterBridge.commonTitlePresets : []
    }

    var supportsLibraryBrowse: Bool {
        self != .titleKeywords
    }

    /// Maps an `AO3TagRole` (from `book_tags`) to its corresponding category.
    static func from(tagRole: AO3TagRole) -> FacetBrowseCategory {
        switch tagRole {
        case .fandom:       return .fandoms
        case .relationship, .platonicRelationship: return .relationships
        case .character:    return .characters
        case .category:     return .categories
        case .warning:      return .warnings
        case .rating:       return .ratings
        case .freeform, .unknown:
            return .additionalTags
        }
    }

    /// Browsable facet categories available for a given `FilterField` in `FilterValueTextField`.
    static func categories(for filterField: FilterField) -> [FacetBrowseCategory] {
        switch filterField {
        case .tag:
            return [.fandoms, .relationships, .characters, .additionalTags, .categories]
        case .firstRelationship:
            return [.relationships]
        case .firstCharacter:
            return [.characters]
        case .authorName:
            return [.authors]
        case .series:
            return [.series]
        default:
            return []
        }
    }
}

/// Reusable paginated library facet browser backed by `AmbrosiaMetaDB.browseFacets`.
/// Shared so Visibility Rules and future filter consolidation use one facet query path
/// with search, Most Common / Least Common / A to Z / Z to A sorting, and explicit "Load More" pagination.
struct LibraryFacetBrowserView: View {
    let category: FacetBrowseCategory
    let metaDB: AmbrosiaMetaDB?
    var pageSize: Int = 50
    let activeBadge: (String) -> (label: String, tint: Color)?
    let customActionLabel: (String) -> String
    let onSelectValue: (String) -> Void
    let onAddCustomValue: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var searchText: String = ""
    @State private var sortOrder: FacetSortOrder = .mostCommon

    private var resolvedAccent: Color {
        ThemePaletteStore.shared.resolvedAccentColor(isDark: colorScheme == .dark)
    }

    private var sortFieldBinding: Binding<FacetSortField> {
        Binding(
            get: { sortOrder.field },
            set: { newField in
                guard newField != sortOrder.field else { return }
                sortOrder = newField.defaultOrder
            }
        )
    }
    @State private var currentLimit: Int = 50
    @State private var page: FacetPage = .empty
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false

    private struct QueryKey: Equatable {
        let category: FacetBrowseCategory
        let query: String
        let sortOrder: FacetSortOrder
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var shouldShowCustomAction: Bool {
        guard !trimmedSearch.isEmpty else { return false }
        if !category.supportsLibraryBrowse { return true }
        return !page.items.contains { $0.name.caseInsensitiveCompare(trimmedSearch) == .orderedSame }
    }

    var body: some View {
        VStack(spacing: 10) {
            searchAndSortBar

            if !category.quickPresets.isEmpty {
                presetsCard
            }

            if shouldShowCustomAction {
                customValueButton
            }

            if category.supportsLibraryBrowse {
                facetListCard
            } else {
                Spacer(minLength: 0)
            }
        }
        .onChange(of: category) { _, _ in
            searchText = ""
            currentLimit = pageSize
        }
        .task(id: QueryKey(category: category, query: trimmedSearch, sortOrder: sortOrder)) {
            currentLimit = pageSize
            if !trimmedSearch.isEmpty {
                try? await Task.sleep(nanoseconds: LibrarySuggestionProvider.debounceNanoseconds)
                guard !Task.isCancelled else { return }
            }
            await fetchPage(limit: pageSize, isLoadMore: false)
        }
    }

    private var searchAndSortBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(category.searchPlaceholder, text: $searchText)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        if !trimmedSearch.isEmpty {
                            onAddCustomValue(trimmedSearch)
                            searchText = ""
                        }
                    }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear search")
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: DesignTokens.Radius.sm))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)
            )

            if category.supportsLibraryBrowse {
                HStack(spacing: 4) {
                    Picker("Sort By", selection: sortFieldBinding) {
                        ForEach(FacetSortField.allCases) { field in
                            Text(field.displayName).tag(field)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 84)

                    Button {
                        sortOrder = sortOrder.toggledDirection()
                    } label: {
                        Image(systemName: sortOrder.isAscending ? "arrow.up" : "arrow.down")
                            .font(.caption.weight(.semibold))
                            .frame(width: 24, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Sort direction: \(sortOrder.displayName) (click to reverse)")
                    .accessibilityLabel("Reverse sort direction, currently \(sortOrder.displayName)")
                }
            }
        }
    }

    private var presetsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("COMMON TITLE FILTERS")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            FlowLayout(spacing: 6) {
                ForEach(category.quickPresets, id: \.self) { preset in
                    let badge = activeBadge(preset)
                    Button {
                        onSelectValue(preset)
                    } label: {
                        HStack(spacing: 4) {
                            Text(preset)
                                .font(.caption)
                            if let badge {
                                Text(badge.label)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(badge.tint)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            (badge?.tint ?? Color.secondary).opacity(badge == nil ? 0.10 : 0.14),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke((badge?.tint ?? Color.primary).opacity(0.18), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var customValueButton: some View {
        Button {
            let value = trimmedSearch
            onAddCustomValue(value)
            searchText = ""
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle.fill")
                    .foregroundStyle(resolvedAccent)
                Text(customActionLabel(trimmedSearch))
                    .font(.callout.weight(.medium))
                Spacer()
                Text("Return")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(resolvedAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: DesignTokens.Radius.md))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.md)
                    .stroke(resolvedAccent.opacity(0.24), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var facetListCard: some View {
        VStack(spacing: 0) {
            HStack {
                Text("LIBRARY \(category.displayName.uppercased())")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("WORKS")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.03))

            Divider()

            if isLoading && page.items.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading \(category.displayName.lowercased())…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else if page.items.isEmpty {
                ContentUnavailableView(
                    trimmedSearch.isEmpty
                        ? "No \(category.displayName) Found"
                        : "No Matches for \"\(trimmedSearch)\"",
                    systemImage: "tag.slash",
                    description: Text(
                        trimmedSearch.isEmpty
                            ? "Your library does not have indexed \(category.displayName.lowercased()) yet."
                            : "Use the button above to add an exact rule anyway."
                    )
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(page.items) { item in
                            facetRow(item)
                            Divider().padding(.leading, 12)
                        }

                        if page.hasMore {
                            loadMoreFooter
                        }
                    }
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func facetRow(_ item: FacetItem) -> some View {
        let badge = activeBadge(item.name)
        return Button {
            onSelectValue(item.name)
        } label: {
            HStack(spacing: 8) {
                Text(item.name)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 8)

                if let badge {
                    Text(badge.label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(badge.tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(badge.tint.opacity(0.14), in: Capsule())
                }

                Text("\(item.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 28, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var loadMoreFooter: some View {
        HStack {
            Spacer()
            Button {
                let nextLimit = currentLimit + pageSize
                currentLimit = nextLimit
                Task {
                    await fetchPage(limit: nextLimit, isLoadMore: true)
                }
            } label: {
                HStack(spacing: 6) {
                    if isLoadingMore {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isLoadingMore ? "Loading More…" : "Load More (showing \(page.items.count))")
                        .font(.callout.weight(.medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isLoadingMore)
            Spacer()
        }
        .padding(.vertical, 10)
    }

    @MainActor
    private func fetchPage(limit: Int, isLoadMore: Bool) async {
        guard category.supportsLibraryBrowse, let metaDB else {
            page = .empty
            isLoading = false
            isLoadingMore = false
            return
        }
        if isLoadMore {
            isLoadingMore = true
        } else {
            isLoading = true
        }
        defer {
            isLoading = false
            isLoadingMore = false
        }

        let query = trimmedSearch
        let order = sortOrder
        let result: FacetPage
        switch category {
        case .ratings:
            result = await metaDB.browseRatingFacets(query: query, sortOrder: order)
        case .series:
            result = await metaDB.browseSeriesFacets(query: query, sortOrder: order, limit: limit)
        case .titleKeywords:
            result = .empty
        default:
            if let field = category.facetField {
                result = await metaDB.browseFacets(for: field, query: query, sortOrder: order, limit: limit)
            } else {
                result = .empty
            }
        }
        guard !Task.isCancelled else { return }
        page = result
    }
}
