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

    public init(name: String, index: Int) {
        self.name = name
        self.index = index
    }
}

/// App-agnostic work metadata DTO decoupled from Ambrosia's `AO3MetadataRecord`
/// so EPUB 3 builders can live in `AO3EPUBKit` and be shared with Honeycrisp.
public struct EPUBWorkMetadata: Sendable, Equatable {
    public let publishedDate: String?
    public let updatedDate: String?
    public let rating: String?
    public let warnings: [String]
    public let fandoms: [String]
    public let relationships: [String]
    public let characters: [String]
    public let additionalTags: [String]
    public let series: [EPUBSeriesReference]
    public let wordCount: Int?
    public let chapterCurrent: Int?
    public let chapterTotal: Int?
    public let storyURL: String?

    public init(
        publishedDate: String? = nil,
        updatedDate: String? = nil,
        rating: String? = nil,
        warnings: [String] = [],
        fandoms: [String] = [],
        relationships: [String] = [],
        characters: [String] = [],
        additionalTags: [String] = [],
        series: [EPUBSeriesReference] = [],
        wordCount: Int? = nil,
        chapterCurrent: Int? = nil,
        chapterTotal: Int? = nil,
        storyURL: String? = nil
    ) {
        self.publishedDate = publishedDate
        self.updatedDate = updatedDate
        self.rating = rating
        self.warnings = warnings
        self.fandoms = fandoms
        self.relationships = relationships
        self.characters = characters
        self.additionalTags = additionalTags
        self.series = series
        self.wordCount = wordCount
        self.chapterCurrent = chapterCurrent
        self.chapterTotal = chapterTotal
        self.storyURL = storyURL
    }
}
