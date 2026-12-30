import Foundation

// MARK: - Sort field

enum SortField: String, CaseIterable, Identifiable {
    case title
    case author
    case wordCount
    case kudos
    case published      // Unified published date (archive metadata -> Calibre pubdate)
    case updated        // Unified updated date (archive updated -> archive published -> Calibre pubdate)
    case random         // Seeded random order
    case relevance      // Contextual relevance rank for search and filter results

    var id: String { rawValue }

    var label: String {
        switch self {
        case .title:     return "Title"
        case .author:    return "Author"
        case .wordCount: return "Word Count"
        case .kudos:     return "Kudos"
        case .published: return "Date Published"
        case .updated:   return "Date Updated"
        case .random:    return "Random"
        case .relevance: return "Relevance"
        }
    }

    /// User-facing active cases presented in UI sort pickers and menus.
    static var userFacingCases: [SortField] {
        [.relevance, .title, .author, .wordCount, .kudos, .published, .updated, .random]
    }
}
