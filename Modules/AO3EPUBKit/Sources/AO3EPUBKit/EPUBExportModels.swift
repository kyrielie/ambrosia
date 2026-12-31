// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// App-agnostic author descriptor for EPUB 3 package and imprint generation.
public struct EPUBAuthorEntry: Sendable, Equatable, Hashable {
    public let username: String
    public let pseud: String?

    public init(username: String, pseud: String? = nil) {
        self.username = username
        self.pseud = pseud
    }

    public var displayName: String {
        pseud ?? username
    }
}

/// App-agnostic series membership entry for EPUB 3 metadata generation.
public struct EPUBSeriesReference: Sendable, Equatable, Hashable {
    public let name: String
    public let index: Int
    public let ao3ID: String?

    public init(name: String, index: Int, ao3ID: String? = nil) {
        self.name = name
        self.index = index
        self.ao3ID = ao3ID
    }
}

/// App-agnostic work metadata DTO decoupled from Ambrosia's `AO3MetadataRecord`
/// so EPUB parsing, sanitization, preface generation, and export can live in
/// `AO3EPUBKit` and be shared with Honeycrisp.
public struct EPUBWorkMetadata: Sendable, Equatable {
    public let authors: [EPUBAuthorEntry]
    public let publishedDate: String?
    public let updatedDate: String?
    public let rating: String?
    public let warnings: [String]
    public let categories: [String]
    public let fandoms: [String]
    public let relationships: [String]
    public let characters: [String]
    public let additionalTags: [String]
    public let ao3Collections: [String]
    public let language: String?
    public let isComplete: Bool
    public let series: [EPUBSeriesReference]
    public let wordCount: Int?
    public let chapterCurrent: Int?
    public let chapterTotal: Int?
    public let workID: String?
    public let storyURL: String?

    public init(
        authors: [EPUBAuthorEntry] = [],
        publishedDate: String? = nil,
        updatedDate: String? = nil,
        rating: String? = nil,
        warnings: [String] = [],
        categories: [String] = [],
        fandoms: [String] = [],
        relationships: [String] = [],
        characters: [String] = [],
        additionalTags: [String] = [],
        ao3Collections: [String] = [],
        language: String? = nil,
        isComplete: Bool = false,
        series: [EPUBSeriesReference] = [],
        wordCount: Int? = nil,
        chapterCurrent: Int? = nil,
        chapterTotal: Int? = nil,
        workID: String? = nil,
        storyURL: String? = nil
    ) {
        self.authors = authors
        self.publishedDate = publishedDate
        self.updatedDate = updatedDate
        self.rating = rating
        self.warnings = warnings
        self.categories = categories
        self.fandoms = fandoms
        self.relationships = relationships
        self.characters = characters
        self.additionalTags = additionalTags
        self.ao3Collections = ao3Collections
        self.language = language
        self.isComplete = isComplete
        self.series = series
        self.wordCount = wordCount
        self.chapterCurrent = chapterCurrent
        self.chapterTotal = chapterTotal
        self.workID = workID
        self.storyURL = storyURL
    }
}

/// A local library work adjacent to the currently open work within a single series.
public struct AO3SeriesAdjacentWork: Equatable, Sendable {
    public let calibreID: Int
    public let title: String
    public let partIndex: Int

    public init(calibreID: Int, title: String, partIndex: Int) {
        self.calibreID = calibreID
        self.title = title
        self.partIndex = partIndex
    }
}

/// Resolved inline navigation links for one series membership of the current work.
/// Works belonging to multiple series receive one entry per membership.
public struct AO3SeriesNavigationEntry: Equatable, Sendable {
    public let seriesName: String
    public let ao3SeriesID: String?
    public let currentPartIndex: Int
    public let totalLocalParts: Int
    public let previousWork: AO3SeriesAdjacentWork?
    public let nextWork: AO3SeriesAdjacentWork?
    public let firstWork: AO3SeriesAdjacentWork?
    public let hasGapBefore: Bool
    public let hasGapAfter: Bool

    public init(
        seriesName: String,
        ao3SeriesID: String?,
        currentPartIndex: Int,
        totalLocalParts: Int,
        previousWork: AO3SeriesAdjacentWork?,
        nextWork: AO3SeriesAdjacentWork?,
        firstWork: AO3SeriesAdjacentWork?,
        hasGapBefore: Bool,
        hasGapAfter: Bool
    ) {
        self.seriesName = seriesName
        self.ao3SeriesID = ao3SeriesID
        self.currentPartIndex = currentPartIndex
        self.totalLocalParts = totalLocalParts
        self.previousWork = previousWork
        self.nextWork = nextWork
        self.firstWork = firstWork
        self.hasGapBefore = hasGapBefore
        self.hasGapAfter = hasGapAfter
    }
}

/// App-agnostic single work entry for omnibus compilation.
public struct EPUBSeriesWorkInput: Sendable, Equatable {
    public let id: Int
    public let displayTitle: String
    public let epubURL: URL?
    public let metadata: EPUBWorkMetadata?

    public init(
        id: Int,
        displayTitle: String,
        epubURL: URL?,
        metadata: EPUBWorkMetadata? = nil
    ) {
        self.id = id
        self.displayTitle = displayTitle
        self.epubURL = epubURL
        self.metadata = metadata
    }
}

/// App-agnostic series input DTO for omnibus EPUB 3 compilation.
public struct EPUBSeriesInput: Sendable, Equatable {
    public let seriesName: String
    public let isComplete: Bool
    public let ao3SeriesID: String?
    public let allAuthors: [String]
    public let allFandoms: [String]
    public let allRelationships: [String]
    public let allCharacters: [String]
    public let totalWordCount: Int
    public let presentIndices: [Int]
    public let missingIndices: [Int]
    public let hiddenIndices: [Int]
    public let totalKnownParts: Int
    public let works: [EPUBSeriesWorkInput]

    public init(
        seriesName: String,
        isComplete: Bool,
        ao3SeriesID: String? = nil,
        allAuthors: [String] = [],
        allFandoms: [String] = [],
        allRelationships: [String] = [],
        allCharacters: [String] = [],
        totalWordCount: Int = 0,
        presentIndices: [Int] = [],
        missingIndices: [Int] = [],
        hiddenIndices: [Int] = [],
        totalKnownParts: Int = 0,
        works: [EPUBSeriesWorkInput] = []
    ) {
        self.seriesName = seriesName
        self.isComplete = isComplete
        self.ao3SeriesID = ao3SeriesID
        self.allAuthors = allAuthors
        self.allFandoms = allFandoms
        self.allRelationships = allRelationships
        self.allCharacters = allCharacters
        self.totalWordCount = totalWordCount
        self.presentIndices = presentIndices
        self.missingIndices = missingIndices
        self.hiddenIndices = hiddenIndices
        self.totalKnownParts = totalKnownParts
        self.works = works
    }
}

/// Ordering of AO3 work header elements (title, tags, summary) in reader rendering.
public enum AO3WorkLayoutOrder: String, CaseIterable, Identifiable, Sendable {
    case ao3Web
    case titleFirst
    case ao3EPUB

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .ao3Web: return "Tags Before Title (AO3 Web Order)"
        case .titleFirst: return "Title First (Title, Tags, Summary)"
        case .ao3EPUB: return "AO3 EPUB Order (Title, Link, Tags, Title)"
        }
    }
}
