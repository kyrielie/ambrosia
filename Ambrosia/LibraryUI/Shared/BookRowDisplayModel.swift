// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import AppKit
import SwiftUI

/// Click-count policy for controls inside a row (title, tag pills, authors).
///
/// A control acts on the first click of a multi-click only. After that first
/// click the list may reload and re-lay out, so a second click can land on a
/// different element; ignoring repeat clicks makes a double-click on a pill
/// apply its filter exactly once and a double-click on the title open once.
enum RowClickPolicy {
    /// Pure rule, unit tested: only a first click is handled.
    static func shouldHandle(clickCount: Int) -> Bool { clickCount <= 1 }

    /// True when the click being delivered is a first click (or no event is
    /// available, for example when invoked from a context menu or VoiceOver).
    @MainActor
    static var shouldHandleCurrentClick: Bool {
        shouldHandle(clickCount: NSApp.currentEvent?.clickCount ?? 1)
    }
}

/// Shared pure-data presentation model for library book rows.
/// Consumed by both List mode (`BookListRow`) and Email mode (`EmailBookCellView`)
/// without altering either mode's native layout or styling.
struct BookRowDisplayModel: Equatable, Sendable {
    let stats: LibraryStats
    let cappedPills: [TagPillDisplay]
    let hiddenPillCount: Int
    let hiddenPillsTooltip: String
    let description: RowDescriptionContent?

    static func build(
        book: CalibreBook,
        ao3Metadata: AO3MetadataRecord?,
        hideFanworksTagPill: Bool
    ) -> BookRowDisplayModel {
        let pills = TagPillDisplay.make(
            calibreTags: book.tags,
            ao3Metadata: ao3Metadata,
            hideFanworks: hideFanworksTagPill
        )
        let capped = TagPillDisplay.capped(pills)
        let tooltip = capped.hiddenCount > 0
            ? pills.dropFirst(capped.shown.count).map(\.label).joined(separator: ", ")
            : ""
        let stats = Self.makeStats(book: book, ao3Metadata: ao3Metadata)
        let description: RowDescriptionContent?
        if let comment = book.displayComment, !comment.isEmpty {
            description = .single(comment)
        } else {
            description = nil
        }
        return BookRowDisplayModel(
            stats: stats,
            cappedPills: capped.shown,
            hiddenPillCount: capped.hiddenCount,
            hiddenPillsTooltip: tooltip,
            description: description
        )
    }

    static func makeStats(book: CalibreBook, ao3Metadata: AO3MetadataRecord?) -> LibraryStats {
        LibraryStats(
            chapterText: ao3Metadata.flatMap(Self.chapterText),
            isComplete: ao3Metadata?.isComplete == true,
            wordText: (ao3Metadata?.wordCount ?? book.wordCount).map(WordCountFormatting.label),
            publishedText: Self.nonEmpty(ao3Metadata?.publishedDate),
            updatedText: Self.nonEmpty(ao3Metadata?.updatedDate)
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func chapterText(_ metadata: AO3MetadataRecord) -> String? {
        guard let current = metadata.chapterCurrent else { return nil }
        if let total = metadata.chapterTotal {
            return "\(current)/\(total) ch"
        }
        return "\(current)/? ch"
    }
}

/// Single icon + text descriptor for a library row stat chip.
struct LibraryStatChipItem: Equatable, Sendable {
    let label: String
    let systemImage: String
}

struct LibraryStats: Equatable, Sendable {
    let chapterText: String?
    let isComplete: Bool
    let wordText: String?
    let publishedText: String?
    let updatedText: String?

    var isEmpty: Bool {
        chapterText == nil && wordText == nil && publishedText == nil && normalizedUpdatedText == nil
    }

    var normalizedUpdatedText: String? {
        guard let updatedText, !updatedText.isEmpty, updatedText != publishedText else { return nil }
        return updatedText
    }

    /// Canonical ordered stat chip items shared by `LibraryStatsRow` (SwiftUI)
    /// and `EmailBookCellView` (AppKit).
    var chipItems: [LibraryStatChipItem] {
        var items: [LibraryStatChipItem] = []
        items.reserveCapacity(4)
        if let chapterText {
            items.append(LibraryStatChipItem(
                label: chapterText,
                systemImage: isComplete ? "checkmark.circle" : "clock"
            ))
        }
        if let wordText {
            items.append(LibraryStatChipItem(label: wordText, systemImage: "text.word.spacing"))
        }
        if let publishedText {
            items.append(LibraryStatChipItem(label: "Pub \(publishedText)", systemImage: "calendar"))
        }
        if let updatedText = normalizedUpdatedText {
            items.append(LibraryStatChipItem(label: "Upd \(updatedText)", systemImage: "arrow.triangle.2.circlepath"))
        }
        return items
    }
}

struct TagPillDisplay: Identifiable, Equatable, Sendable {
    let label: String
    let field: FilterField
    let role: AO3TagRole
    var isFirstListed: Bool = false

    var id: String { "\(role.rawValue)-\(label)" }

    var color: Color? {
        switch role {
        case .rating:       return .orange
        case .fandom:       return .purple
        case .relationship: return .pink
        case .platonicRelationship: return .cyan
        case .character:    return .teal
        case .category:     return .blue
        case .warning:      return .red
        case .freeform, .unknown:
            return nil
        }
    }

    /// Classifies an AO3 relationship tag as platonic (`&` only) vs. romantic (`/` or mixed).
    static func relationshipRole(for tag: String) -> AO3TagRole {
        if tag.contains(" & ") && !tag.contains("/") {
            return .platonicRelationship
        }
        return .relationship
    }

    static func make(
        calibreTags: [String],
        ao3Metadata: AO3MetadataRecord?,
        hideFanworks: Bool
    ) -> [TagPillDisplay] {
        var seen = Set<String>()
        var pills: [TagPillDisplay] = []
        let firstRelationship = ao3Metadata?.relationships.first
        let firstCharacter = ao3Metadata?.characters.first

        func append(_ tags: [String], role: AO3TagRole, field: FilterField = .tag) {
            for tag in tags where shouldShow(tag, hideFanworks: hideFanworks) {
                guard seen.insert(tag).inserted else { continue }
                let resolvedRole = (role == .relationship) ? Self.relationshipRole(for: tag) : role
                let isFirst = (role == .relationship && tag == firstRelationship)
                    || (role == .character && tag == firstCharacter)
                pills.append(TagPillDisplay(label: tag, field: field, role: resolvedRole, isFirstListed: isFirst))
            }
        }

        let buckets = AO3TagBuckets.from(tags: calibreTags)
        append(buckets.ratings, role: .rating, field: .rating)

        if let ao3Metadata {
            append(ao3Metadata.fandoms, role: .fandom)
            append(ao3Metadata.relationships, role: .relationship)
            append(ao3Metadata.characters, role: .character)
            append(ao3Metadata.categories, role: .category, field: .category)
            append(buckets.categories, role: .category, field: .category)
            append(buckets.warnings, role: .warning, field: .warning)
            append(ao3Metadata.additionalTags, role: .freeform)
        } else {
            append(buckets.categories, role: .category, field: .category)
            append(buckets.warnings, role: .warning, field: .warning)
        }

        append(buckets.regular, role: .freeform)
        return pills
    }

    /// The AO3 tag-facet arrays needed by `makeForSeries`, grouped together
    /// since they're always looked up and passed together at the one call
    /// site (all sourced from the same `SeriesGroup`'s `all*` accessors).
    struct SeriesTagFacets {
        var fandoms: [String]
        var relationships: [String]
        var characters: [String]
        var categories: [String]
        var warnings: [String]
        var ratings: [String]
        var additionalTags: [String]
        var tags: [String]
    }

    static func makeForSeries(
        _ facets: SeriesTagFacets,
        hideFanworks: Bool
    ) -> [TagPillDisplay] {
        let fandoms = facets.fandoms
        let relationships = facets.relationships
        let characters = facets.characters
        let categories = facets.categories
        let warnings = facets.warnings
        let ratings = facets.ratings
        let additionalTags = facets.additionalTags
        let tags = facets.tags
        let buckets = AO3TagBuckets.from(tags: tags)
        let additionalSet = Set(additionalTags)
        let fandomSet = Set(fandoms)
        let relationshipSet = Set(relationships)
        let characterSet = Set(characters)
        let regularTags = buckets.regular.filter { tag in
            !additionalSet.contains(tag) &&
                !fandomSet.contains(tag) &&
                !relationshipSet.contains(tag) &&
                !characterSet.contains(tag)
        }
        var seen = Set<String>()
        var pills: [TagPillDisplay] = []

        func append(_ values: [String], role: AO3TagRole, field: FilterField = .tag) {
            for value in values where shouldShow(value, hideFanworks: hideFanworks) {
                guard seen.insert(value).inserted else { continue }
                let resolvedRole = (role == .relationship) ? Self.relationshipRole(for: value) : role
                pills.append(TagPillDisplay(label: value, field: field, role: resolvedRole))
            }
        }

        append(ratings + buckets.ratings, role: .rating, field: .rating)
        append(fandoms, role: .fandom)
        append(relationships, role: .relationship)
        append(characters, role: .character)
        append(categories + buckets.categories, role: .category, field: .category)
        append(warnings + buckets.warnings, role: .warning, field: .warning)
        append(additionalTags, role: .freeform)
        append(regularTags, role: .freeform)
        return pills
    }

    private static func shouldShow(_ tag: String, hideFanworks: Bool) -> Bool {
        !(hideFanworks && tag == "Fanworks")
    }
}

extension TagPillDisplay {
    /// Pills rendered per book row before collapsing the rest into a "+N" pill.
    /// AO3 allows 75 fandom/character/relationship/additional tags per work
    /// (mean 17, mode 11, under 0.5% above 75), plus rating/category/warning
    /// pills, so 30 trims only the long tail. Set to `Int.max` to disable.
    static let maxVisible = 30

    /// Same, for series rows. A series row shows the union of tags across all
    /// its works, so it reaches far higher pill counts than a single book and
    /// is the main layout cost. Tune separately from `maxVisible`.
    static let maxVisibleSeries = 30

    /// Returns the pills to render and how many were dropped. Order is
    /// preserved, so the first `max` (rating, fandom, relationship, ...) win.
    static func capped(_ pills: [TagPillDisplay], max: Int = maxVisible)
        -> (shown: [TagPillDisplay], hiddenCount: Int) {
        guard max > 0 else { return ([], pills.count) }
        guard pills.count > max else { return (pills, 0) }
        return (Array(pills.prefix(max)), pills.count - max)
    }
}

/// Row description bounds. See docs/library-ui.md "Row height bounds".
enum RowDescriptionLimit {
    static let characters = 1_500
    static let lines = 10

    /// O(limit), not O(n): never counts the whole string.
    static func capped(_ text: String, limit: Int = characters) -> String {
        guard limit > 0 else { return "" }
        let head = text.prefix(limit + 1)
        guard head.count > limit else { return text }
        return String(head.prefix(limit - 1))
            .trimmingCharacters(in: .whitespacesAndNewlines) + "\u{2026}"
    }
}

struct RowDescriptionContent: Equatable, Sendable {
    struct Section: Equatable, Sendable {
        let title: String?
        let text: String
    }

    static let perWorkCharacterLimit = 400

    let sections: [Section]
    let fullText: String
    let previewText: String
    let isCharacterTruncated: Bool

    init(sections: [Section], perSectionCharacterLimit: Int? = nil) {
        let visibleSections = sections.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        self.sections = visibleSections
        self.fullText = Self.render(visibleSections, characterLimit: nil)
        self.previewText = RowDescriptionLimit.capped(
            Self.render(visibleSections, characterLimit: perSectionCharacterLimit)
        )
        self.isCharacterTruncated = self.previewText != self.fullText
    }

    static func single(_ text: String) -> RowDescriptionContent {
        RowDescriptionContent(sections: [Section(title: nil, text: text)])
    }

    static func series(works: [CalibreBook]) -> RowDescriptionContent {
        RowDescriptionContent(
            sections: works.compactMap { work in
                guard let text = work.displayComment else { return nil }
                return Section(title: work.displayTitle, text: text)
            },
            perSectionCharacterLimit: perWorkCharacterLimit
        )
    }

    private static func render(_ sections: [Section], characterLimit: Int?) -> String {
        sections.map { section in
            let text: String
            if let characterLimit {
                text = RowDescriptionLimit.capped(section.text, limit: characterLimit)
            } else {
                text = section.text
            }
            if let title = section.title {
                return "\(title)\n\(text)"
            }
            return text
        }
        .joined(separator: "\n\n")
    }
}
