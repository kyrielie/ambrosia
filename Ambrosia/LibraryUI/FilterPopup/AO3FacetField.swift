import Foundation

/// The seven AO3 tag types reproduced by the filter popup, minus rating
/// (handled separately - it's a single TEXT column, not a JSON array).
/// Order matches AO3's own `_filters.html.erb`:
/// rating, archive_warning, category, fandom, character, relationship, freeform.
enum AO3FacetField: String, CaseIterable {
    case fandom
    case relationship
    case character
    case freeform
    case warning
    case category
    case author

    /// The `ao3_metadata` JSON-array column this facet is aggregated over.
    var jsonColumn: String {
        switch self {
        case .fandom:       return "fandoms_json"
        case .relationship: return "relationships_json"
        case .character:    return "characters_json"
        case .freeform:     return "additional_tags_json"
        case .warning:      return "warnings_json"
        case .category:     return "category_json"
        case .author:       return "author_names_json"
        }
    }

    /// The `book_tags.tag_type` corresponding to this facet field, or nil if not stored in `book_tags`.
    var tagType: String? {
        switch self {
        case .fandom:       return "fandom"
        case .relationship: return "relationship"
        case .character:    return "character"
        case .freeform:     return "freeform"
        case .warning:      return "warning"
        case .category:     return "category"
        case .author:       return nil
        }
    }

    /// The `AO3TagRole` corresponding to this facet field, or nil for non-tag facets like `.author`.
    var tagRole: AO3TagRole? {
        switch self {
        case .fandom:       return .fandom
        case .relationship: return .relationship
        case .character:    return .character
        case .freeform:     return .freeform
        case .warning:      return .warning
        case .category:     return .category
        case .author:       return nil
        }
    }

    /// The `FilterRule.field` this facet's checkboxes translate to on Apply.
    var filterField: FilterField {
        switch self {
        case .fandom, .relationship, .character, .freeform: return .tag
        case .warning: return .warning
        case .category: return .category
        case .author: return .authorName
        }
    }

    var sectionLabel: String {
        switch self {
        case .fandom:       return "Fandoms"
        case .relationship: return "Relationships"
        case .character:    return "Characters"
        case .freeform:     return "Additional Tags"
        case .warning:      return "Archive Warnings"
        case .category:     return "Categories"
        case .author:       return "Authors"
        }
    }
}

/// Primary sort dimension for paginated library facet browsing.
enum FacetSortField: String, CaseIterable, Identifiable, Sendable {
    case count
    case name

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .count: return "Count"
        case .name:  return "Name"
        }
    }

    var defaultOrder: FacetSortOrder {
        switch self {
        case .count: return .mostCommon
        case .name:  return .alphabetical
        }
    }
}

/// Shared sort ordering for paginated library facet browsing.
enum FacetSortOrder: String, CaseIterable, Identifiable, Sendable {
    case mostCommon
    case leastCommon
    case alphabetical
    case reverseAlphabetical

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mostCommon:          return "Most Common"
        case .leastCommon:         return "Least Common"
        case .alphabetical:        return "A to Z"
        case .reverseAlphabetical: return "Z to A"
        }
    }

    var field: FacetSortField {
        switch self {
        case .mostCommon, .leastCommon:         return .count
        case .alphabetical, .reverseAlphabetical: return .name
        }
    }

    var isAscending: Bool {
        switch self {
        case .mostCommon, .reverseAlphabetical: return false
        case .leastCommon, .alphabetical:       return true
        }
    }

    func toggledDirection() -> FacetSortOrder {
        switch self {
        case .mostCommon:          return .leastCommon
        case .leastCommon:         return .mostCommon
        case .alphabetical:        return .reverseAlphabetical
        case .reverseAlphabetical: return .alphabetical
        }
    }

    func toggled(for targetField: FacetSortField) -> FacetSortOrder {
        if field == targetField {
            return toggledDirection()
        }
        return targetField.defaultOrder
    }

    var sqlOrderClause: String {
        switch self {
        case .mostCommon:          return "cnt DESC, name COLLATE NOCASE ASC"
        case .leastCommon:         return "cnt ASC, name COLLATE NOCASE ASC"
        case .alphabetical:        return "name COLLATE NOCASE ASC, cnt DESC"
        case .reverseAlphabetical: return "name COLLATE NOCASE DESC, cnt DESC"
        }
    }
}

/// Single value + work count returned by `AmbrosiaMetaDB.browseFacets`.
struct FacetItem: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let count: Int
}

/// Paginated facet slice with exact `hasMore` lookahead for Load More UIs.
struct FacetPage: Equatable, Sendable {
    let items: [FacetItem]
    let hasMore: Bool

    static let empty = FacetPage(items: [], hasMore: false)
}
