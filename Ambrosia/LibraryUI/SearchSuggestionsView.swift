import SwiftUI

// MARK: - SuggestionKind

enum SuggestionKind {
    case tag, author, title, series, status, fulltext, semantic

    var icon: String {
        switch self {
        case .tag:    return "tag"
        case .author: return "person"
        case .title:  return "book"
        case .series: return "books.vertical"
        case .status: return "checkmark.circle"
        case .fulltext: return "doc.text.magnifyingglass"
        case .semantic: return "sparkles"
        }
    }

    var label: String {
        switch self {
        case .tag:    return "Tag"
        case .author: return "Author"
        case .title:  return "Title"
        case .series: return "Series"
        case .status: return "Status"
        case .fulltext: return "Full Text"
        case .semantic: return "Semantic"
        }
    }

    var prefixString: String {
        switch self {
        case .tag:    return "tag:"
        case .author: return "author:"
        case .title:  return "title:"
        case .series: return "series:"
        case .status: return "status:"
        case .fulltext: return "fulltext:"
        case .semantic: return "semantic:"
        }
    }

    /// The FilterField this suggestion kind maps to when committed, or nil for
    /// query-only suggestion kinds (`.semantic`) that commit directly to searchText.
    var filterField: FilterField? {
        switch self {
        case .tag:      return .tag      // may be overridden to .rating by asFilterRule
        case .author:   return .authorName
        case .title:    return .title
        case .series:   return .series
        case .status:   return .status
        case .fulltext: return .fulltext
        case .semantic: return nil
        }
    }

    /// The FilterOperator to use when creating a rule from this suggestion.
    /// Tags are classified through AO3TagKind so rating tags default to .ratingAtMost.
    func filterOperator(for value: String) -> FilterOperator {
        switch self {
        case .tag:
            // AO3 rating tags get ratingAtMost as the default — "show me books
            // rated at most X" is almost always what the user wants when they
            // pick a rating from suggestions.
            if case .rating = AO3TagKind.classify(value) { return .ratingAtMost }
            return .equals
        case .author, .status:
            return .equals
        case .title, .series, .fulltext, .semantic:
            return .contains
        }
    }
}

enum FilterRuleFactory {
    /// Formats a `.semantic` suggestion as a `semantic:` query string, quoting phrases
    /// containing whitespace so both `parse` and `parseMultiToken` keep the phrase intact.
    static func semanticQueryString(for value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(where: \.isWhitespace) {
            return "semantic:\"\(trimmed)\""
        }
        return "semantic:\(trimmed)"
    }

    static func rule(for suggestion: SearchSuggestion) -> FilterRule? {
        rule(kind: suggestion.kind, value: suggestion.value)
    }

    /// Async variant for tag suggestions: resolves the canonical term via
    /// `AmbrosiaMetaDB` (Invariant 10) before building the rule.
    static func rule(for suggestion: SearchSuggestion, metaDB: AmbrosiaMetaDB?) async -> FilterRule? {
        if suggestion.kind == .tag, let metaDB {
            let resolved = await metaDB.ao3MetadataStore.canonicalTerm(for: suggestion.value)
            return rule(kind: .tag, value: suggestion.value, resolvedTagValue: resolved)
        }
        return rule(kind: suggestion.kind, value: suggestion.value)
    }

    static func tagPillRule(label: String, field: FilterField) -> FilterRule {
        if field == .tag, let tagRule = rule(kind: .tag, value: label) {
            return tagRule
        }
        let op: FilterOperator = field == .rating ? .ratingAtMost : .equals
        return FilterRule(field: field, op: op, value: label)
    }

    private static func rule(kind: SuggestionKind, value: String, resolvedTagValue: String? = nil) -> FilterRule? {
        guard kind != .semantic else { return nil }
        let resolvedValue: String
        switch kind {
        case .tag:
            // Canonical term resolution is done asynchronously by the caller via
            // AmbrosiaMetaDB.canonicalTerm (Invariant 10). Use the pre-resolved
            // value when provided; fall back to the raw value when seeds are off
            // or metaDB is unavailable.
            resolvedValue = resolvedTagValue ?? value
        case .status:
            resolvedValue = AO3CompletionStatus(userValue: value)?.rawValue ?? value
        default:
            resolvedValue = value
        }

        let op = kind.filterOperator(for: resolvedValue)
        let field: FilterField
        switch kind {
        case .tag:
            field = AO3TagKind.classify(resolvedValue).filterField
        case .status:
            field = .status
        case .fulltext:
            field = .fulltext
        default:
            guard let mapped = kind.filterField else { return nil }
            field = mapped
        }
        return FilterRule(field: field, op: op, value: resolvedValue)
    }
}

// MARK: - SearchSuggestion

struct SearchSuggestion: Identifiable {
    let id = UUID()
    let kind: SuggestionKind
    let value: String
    var tagType: AO3TagRole?
    var matchClass: SuggestionMatchClass

    init(
        kind: SuggestionKind,
        value: String,
        tagType: AO3TagRole? = nil,
        matchClass: SuggestionMatchClass = .substring
    ) {
        self.kind = kind
        self.value = value
        self.tagType = tagType
        self.matchClass = matchClass
    }

    /// The FilterRule this suggestion produces when committed.
    var asFilterRule: FilterRule? {
        FilterRuleFactory.rule(for: self)
    }
}

// MARK: - SuggestionRowView

/// Individual row with macOS-native hover highlight.
private struct SuggestionRowView: View {
    let suggestion: SearchSuggestion
    var isHighlighted: Bool = false
    let onSelect: (SearchSuggestion) -> Void
    @State private var isHovered = false

    var body: some View {
        Button {
            onSelect(suggestion)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: suggestion.kind.icon)
                    .foregroundStyle(iconColor)
                    .frame(width: 16, alignment: .center)
                Text(suggestion.value)
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                isHighlighted
                    ? Color(NSColor.selectedContentBackgroundColor).opacity(0.24)
                    : (isHovered ? Color(NSColor.selectedContentBackgroundColor).opacity(0.15) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var iconColor: Color {
        guard suggestion.kind == .tag, let type = suggestion.tagType else {
            return .secondary
        }
        let store = ThemePaletteStore.shared
        return BadgeColorTable.colors(
            for: suggestion.value,
            role: type,
            palette: store.badgeColorPalette,
            accent: store.appAccentPalette
        ).foreground
    }

    private var accessibilityText: String {
        if suggestion.kind == .tag, let type = suggestion.tagType {
            return "\(type.accessibilityLabel): \(suggestion.value)"
        }
        return "\(suggestion.kind.label): \(suggestion.value)"
    }
}

// MARK: - SuggestionSection

struct SuggestionSection: Identifiable {
    let id          = UUID()
    let kind: SuggestionKind
    let suggestions: [SearchSuggestion]
}

// MARK: - SearchSuggestionsView

/// Sectioned suggestion list rendered inside a non-activating NSPanel.
/// Carries its own .regularMaterial background so the panel window can be
/// fully transparent — the same approach used by Spotlight and Xcode Quick Open.
struct SearchSuggestionsView: View {
    let sections: [SuggestionSection]
    let showsTrailingPrefixWarning: Bool
    var selectedIndex: Int?
    let onSelect: (SearchSuggestion) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var themeStore = ThemePaletteStore.shared
    @Bindable private var prefs = ReaderPreferences.shared

    private var effectiveIsDark: Bool {
        _ = prefs.libraryAppearanceMode
        return AmbrosiaAppearanceScope.library.isDark(systemColorScheme: colorScheme)
    }

    private var flatIndices: [UUID: Int] {
        var map: [UUID: Int] = [:]
        var cursor = 0
        for section in sections {
            for suggestion in section.suggestions {
                map[suggestion.id] = cursor
                cursor += 1
            }
        }
        return map
    }

    var body: some View {
        let indexMap = flatIndices
        VStack(alignment: .leading, spacing: 0) {
            if showsTrailingPrefixWarning {
                trailingPrefixWarningBanner
            }
            ForEach(sections) { section in
                if !section.suggestions.isEmpty {
                    sectionHeader(section.kind)
                    ForEach(Array(section.suggestions.enumerated()), id: \.element.id) { idx, suggestion in
                        suggestionRow(suggestion, isHighlighted: selectedIndex != nil && indexMap[suggestion.id] == selectedIndex)
                        if idx < section.suggestions.count - 1 {
                            Divider().padding(.leading, 34)
                        }
                    }
                }
            }
        }
        .frame(minWidth: 280, maxWidth: 400)
        .padding(.vertical, 4)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.regularMaterial)
                if themeStore.hasCustomSurface {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(themeStore.resolvedWindowBackground(isDark: effectiveIsDark).opacity(0.72))
                }
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
        )
        .appAccentTint()
        .preferredColorScheme(prefs.resolvedLibraryColorScheme)
    }

    private var trailingPrefixWarningBanner: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                Text("Only the first prefix is used; the rest is treated as plain text.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
        }
    }

    private func sectionHeader(_ kind: SuggestionKind) -> some View {
        HStack(spacing: 6) {
            Image(systemName: kind.icon)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Text(kind.label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Spacer()
            Text(kind == .fulltext ? "searches body" : (kind == .semantic ? "searches meaning" : "adds filter"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 3)
    }

    private func suggestionRow(_ suggestion: SearchSuggestion, isHighlighted: Bool) -> some View {
        SuggestionRowView(suggestion: suggestion, isHighlighted: isHighlighted, onSelect: onSelect)
    }
}

// MARK: - Suggestion computation

/// Computes sectioned suggestions for the current raw search text.
/// Detects whether a prefix is active and narrows accordingly.
func computeSectionedSuggestions(for searchText: String,
                                 library: CalibreLibrary,
                                 hasFulltext: Bool = true,
                                 hasSemantic: Bool = false) async -> [SuggestionSection] {
    let text = searchText.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return [] }

    // author: prefix -> author completions only
    if let prefix = text.activePrefixValue(for: "author:") {
        guard !prefix.isEmpty else { return [] }
        let matches = await LibrarySuggestionProvider.matches(query: prefix, scope: .authors, library: library)
        let suggestions = matches.map { SearchSuggestion(kind: .author, value: $0.value, matchClass: $0.matchClass) }
        return suggestions.isEmpty ? [] : [SuggestionSection(kind: .author, suggestions: suggestions)]
    }

    // series: prefix -> series completions only
    if let prefix = text.activePrefixValue(for: "series:") {
        guard !prefix.isEmpty else { return [] }
        let matches = await LibrarySuggestionProvider.matches(query: prefix, scope: .series, library: library)
        let suggestions = matches.map { SearchSuggestion(kind: .series, value: $0.value, matchClass: $0.matchClass) }
        return suggestions.isEmpty ? [] : [SuggestionSection(kind: .series, suggestions: suggestions)]
    }

    // title: prefix -> title completions only
    if let prefix = text.activePrefixValue(for: "title:") {
        guard !prefix.isEmpty else { return [] }
        let matches = await LibrarySuggestionProvider.matches(query: prefix, scope: .titles, library: library)
        let suggestions = matches.map { SearchSuggestion(kind: .title, value: $0.value, matchClass: $0.matchClass) }
        return suggestions.isEmpty ? [] : [SuggestionSection(kind: .title, suggestions: suggestions)]
    }

    // tag: prefix -> tag completions only
    if let prefix = text.activePrefixValue(for: "tag:") {
        guard !prefix.isEmpty else { return [] }
        let matches = await LibrarySuggestionProvider.matches(query: prefix, scope: .tags(), library: library)
        let suggestions = matches.map {
            SearchSuggestion(kind: .tag, value: $0.value, tagType: $0.tagType, matchClass: $0.matchClass)
        }
        return suggestions.isEmpty ? [] : [SuggestionSection(kind: .tag, suggestions: suggestions)]
    }

    // status: prefix → fixed AO3 completion statuses only
    if let prefix = text.activePrefixValue(for: "status:") {
        let suggestions = statusSuggestions(prefix: prefix)
        return suggestions.isEmpty ? [] : [SuggestionSection(kind: .status, suggestions: suggestions)]
    }

    // fulltext: and semantic: prefixes are accepted as-is and intentionally have no completions.
    if text.activePrefixValue(for: "fulltext:") != nil || text.activePrefixValue(for: "semantic:") != nil {
        return []
    }

    // Plain text (≥ 2 chars) → multi-section: semantic, fulltext, titles, authors, tags, series, status
    guard text.count >= 2 else { return [] }

    async let titlesFuture = LibrarySuggestionProvider.matches(query: text, scope: .titles, library: library, limit: 3)
    async let authorsFuture = LibrarySuggestionProvider.matches(query: text, scope: .authors, library: library, limit: 3)
    async let tagsFuture = LibrarySuggestionProvider.matches(query: text, scope: .tags(), library: library, limit: 4)
    async let seriesFuture = LibrarySuggestionProvider.matches(query: text, scope: .series, library: library, limit: 3)

    let (titleMatches, authorMatches, tagMatches, seriesMatches) = await (titlesFuture, authorsFuture, tagsFuture, seriesFuture)

    let titleSugs = titleMatches.map { SearchSuggestion(kind: .title, value: $0.value, matchClass: $0.matchClass) }
    let authorSugs = authorMatches.map { SearchSuggestion(kind: .author, value: $0.value, matchClass: $0.matchClass) }
    let tagSugs = tagMatches.map {
        SearchSuggestion(kind: .tag, value: $0.value, tagType: $0.tagType, matchClass: $0.matchClass)
    }
    let seriesSugs = seriesMatches.map { SearchSuggestion(kind: .series, value: $0.value, matchClass: $0.matchClass) }
    let statusSugs = statusSuggestions(prefix: text)
    let semanticSugs = hasSemantic ? [SearchSuggestion(kind: .semantic, value: text)] : []
    let fulltextSugs = hasFulltext ? [SearchSuggestion(kind: .fulltext, value: text)] : []

    return [
        SuggestionSection(kind: .semantic, suggestions: semanticSugs),
        SuggestionSection(kind: .fulltext, suggestions: fulltextSugs),
        SuggestionSection(kind: .title, suggestions: titleSugs),
        SuggestionSection(kind: .author, suggestions: authorSugs),
        SuggestionSection(kind: .tag, suggestions: tagSugs),
        SuggestionSection(kind: .series, suggestions: seriesSugs),
        SuggestionSection(kind: .status, suggestions: statusSugs)
    ].filter { !$0.suggestions.isEmpty }
}

private func statusSuggestions(prefix: String) -> [SearchSuggestion] {
    let needle = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !needle.isEmpty else {
        return AO3CompletionStatus.allCases.map { SearchSuggestion(kind: .status, value: $0.rawValue) }
    }
    return AO3CompletionStatus.allCases
        .filter { status in
            let value = status.rawValue.lowercased()
            return value.hasPrefix(needle)
        }
        .map { SearchSuggestion(kind: .status, value: $0.rawValue) }
}
