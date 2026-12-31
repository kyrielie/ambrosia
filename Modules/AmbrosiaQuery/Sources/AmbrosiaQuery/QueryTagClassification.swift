// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure AO3 closed-enum tag classifier used by `SearchQuery` to route
/// rating, archive warning, and category tags to their dedicated `FilterField`.
public enum QueryTagClassification: Equatable, Sendable {
    case rating
    case warning
    case category
    case regular

    public var filterField: FilterField {
        switch self {
        case .rating:   return .rating
        case .warning:  return .warning
        case .category: return .category
        case .regular:  return .tag
        }
    }

    private static let ratingTags: Set<String> = [
        "general audiences",
        "teen and up audiences",
        "mature",
        "explicit",
        "not rated"
    ]

    private static let warningTags: Set<String> = [
        "creator chose not to use archive warnings",
        "choose not to use archive warnings",
        "graphic depictions of violence",
        "major character death",
        "no archive warnings apply",
        "rape/non-con",
        "underage",
        "underage sex"
    ]

    private static let categoryTags: Set<String> = [
        "f/f", "f/m", "gen", "m/m", "multi", "other"
    ]

    public static func classify(_ tag: String) -> QueryTagClassification {
        let lower = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ratingTags.contains(lower) { return .rating }
        if warningTags.contains(lower) { return .warning }
        if categoryTags.contains(lower) { return .category }
        return .regular
    }
}
