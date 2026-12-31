// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Unified AO3 tag role classification used across suggestion snapshots,
/// pill badges, color resolution, and filter fields.
public enum AO3TagRole: UInt8, Sendable, CaseIterable, Hashable {
    case unknown = 0
    case relationship = 1
    case character = 2
    case fandom = 3
    case freeform = 4
    case rating = 5
    case warning = 6
    case category = 7
    case platonicRelationship = 8

    /// Converts a raw string (e.g. from `book_tags.tag_type`) into `AO3TagRole`.
    public static func from(rawType: String) -> AO3TagRole {
        switch rawType.lowercased() {
        case "relationship": return .relationship
        case "character":    return .character
        case "fandom":       return .fandom
        case "freeform":     return .freeform
        case "rating":       return .rating
        case "warning":      return .warning
        case "category":     return .category
        default:             return .unknown
        }
    }

    /// Single-bit mask for compact multi-role bitmask storage in `SuggestionSnapshot`.
    public var bitMask: UInt8 {
        rawValue == 0 ? 0 : (1 << (rawValue - 1))
    }

    /// True when this role has no dedicated semantic category color (freeform/unknown).
    public var isNeutralRole: Bool {
        self == .freeform || self == .unknown
    }

    /// User-facing descriptive label for accessibility.
    public var accessibilityLabel: String {
        switch self {
        case .unknown:      return "Tag"
        case .relationship: return "Relationship tag"
        case .character:    return "Character tag"
        case .fandom:       return "Fandom tag"
        case .freeform:     return "Freeform tag"
        case .rating:       return "Rating tag"
        case .warning:      return "Warning tag"
        case .category:     return "Category tag"
        case .platonicRelationship: return "Platonic relationship tag"
        }
    }

    /// The `FilterField` corresponding to this tag role.
    public var filterField: FilterField {
        switch self {
        case .rating:   return .rating
        case .category: return .category
        case .warning:  return .warning
        case .unknown, .relationship, .platonicRelationship, .character, .fandom, .freeform:
            return .tag
        }
    }
}
