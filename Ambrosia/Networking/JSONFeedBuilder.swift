import Foundation

// MARK: - JSON Feed 1.1 model types

struct JSONFeedAuthor: Codable, Equatable {
    var name: String?
    var url: String?
}

struct JSONFeedSeriesEntry: Codable, Equatable {
    var name: String
    var index: Int
    var ao3ID: String?

    enum CodingKeys: String, CodingKey {
        case name, index
        case ao3ID = "ao3_id"
    }
}

/// Ambrosia-specific metadata that has no JSON Feed 1.1 field of its own.
struct JSONFeedAmbrosiaExtension: Codable, Equatable {
    var ambrosiaVersion: Int?
    var calibreID: Int?
    var contentURL: String?
    var contentHash: String?
    var wordCount: Int?
    var chapterCurrent: Int?
    var chapterTotal: Int?
    var isComplete: Bool?
    var fandoms: [String]?
    var relationships: [String]?
    var characters: [String]?
    var ratings: [String]?
    var warnings: [String]?
    var categories: [String]?
    var series: [JSONFeedSeriesEntry]?
    var dateModified: String?
    var ao3WorkID: String?
    var isAnthology: Bool?
    var ao3SeriesID: String?
    var seriesName: String?
    var ao3Language: String?
    var collections: [String]?
    var kudos: Int?
    var additionalTags: [String]?
    var isRestricted: Bool?

    enum CodingKeys: String, CodingKey {
        case ambrosiaVersion = "_ambrosia_version"
        case calibreID = "calibre_id"
        case contentURL = "content_url"
        case contentHash = "content_hash"
        case wordCount = "word_count"
        case chapterCurrent = "chapter_current"
        case chapterTotal = "chapter_total"
        case isComplete = "is_complete"
        case fandoms, relationships, characters, ratings, warnings, categories, series
        case dateModified = "date_modified"
        case ao3WorkID = "ao3_work_id"
        case isAnthology = "is_anthology"
        case ao3SeriesID = "ao3_series_id"
        case seriesName = "series_name"
        case ao3Language = "ao3_language"
        case collections, kudos
        case additionalTags = "additional_tags"
        case isRestricted = "is_restricted"
    }
}

struct JSONFeedItem: Codable, Equatable {
    var id: String
    var url: String?
    var externalURL: String?
    var title: String?
    var contentHTML: String?
    var summary: String?
    var datePublished: String?
    var authors: [JSONFeedAuthor]?
    var tags: [String]?
    var ambrosiaExtension: JSONFeedAmbrosiaExtension?

    enum CodingKeys: String, CodingKey {
        case id, url, title, summary, authors, tags
        case externalURL = "external_url"
        case contentHTML = "content_html"
        case datePublished = "date_published"
        case ambrosiaExtension = "_ambrosia"
    }
}

struct JSONFeedDocument: Codable, Equatable {
    var version = "https://jsonfeed.org/version/1.1"
    var title: String
    var description: String?
    var homePageURL: String?
    var feedURL: String?
    var nextURL: String?
    var items: [JSONFeedItem]

    enum CodingKeys: String, CodingKey {
        case version, title, description, items
        case homePageURL = "home_page_url"
        case feedURL = "feed_url"
        case nextURL = "next_url"
    }
}

// MARK: - JSONFeedBuilder

enum JSONFeedBuilder {
    static let currentExtensionVersion = 3

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        return encoder
    }()

    static func buildJSONFeedItem(
        book: CalibreBook,
        ao3: AO3MetadataRecord?,
        seriesEntries: [SeriesCacheEntry],
        contentHTML: String?,
        contentURL: String? = nil,
        contentHash: String? = nil
    ) -> JSONFeedItem {
        let summary = book.comment.map { HTMLStripper.strip($0) } ?? ""

        let datePublished: String?
        if let ao3Date = ao3?.publishedDate, !ao3Date.isEmpty {
            datePublished = FeedDateFormatter.iso8601DateString(from: ao3Date)
        } else if let calibreDate = book.publishedDate,
                  calibreDate > FeedDateFormatter.calibrePubdateSentinel {
            datePublished = FeedDateFormatter.iso8601DateString(from: calibreDate)
        } else {
            datePublished = nil
        }

        let authors: [JSONFeedAuthor]? = book.authors.isEmpty ? nil : book.authors.map { name in
            let url = (book.authors.count == 1 && ao3?.authors.count == 1)
                ? ao3?.authors.first?.profileURL : nil
            return JSONFeedAuthor(name: name, url: url)
        }

        let buckets = AO3TagBuckets.from(tags: book.tags)
        var seenTags = Set<String>()
        var tags: [String] = []
        for tag in buckets.regular + (ao3?.additionalTags ?? []) where seenTags.insert(tag).inserted {
            tags.append(tag)
        }

        let fandoms = dedupPreservingOrder(ao3?.fandoms.compactMap { $0.isEmpty ? nil : $0 } ?? [])
        let relationships = dedupPreservingOrder(ao3?.relationships.compactMap { $0.isEmpty ? nil : $0 } ?? [])
        let characters = dedupPreservingOrder(ao3?.characters.compactMap { $0.isEmpty ? nil : $0 } ?? [])
        let categories = dedupPreservingOrder(buckets.categories + (ao3?.categories ?? []))
        let warnings = dedupPreservingOrder(buckets.warnings)

        let dateModified = ao3?.updatedDate.flatMap { $0.isEmpty ? nil : FeedDateFormatter.iso8601DateString(from: $0) }
        let anthologyEntry = anthologySeriesEntry(for: book, seriesEntries: seriesEntries)

        let additionalTags = dedupPreservingOrder(ao3?.additionalTags.compactMap { $0.isEmpty ? nil : $0 } ?? [])
        let collections = dedupPreservingOrder(ao3?.ao3Collections.compactMap { $0.isEmpty ? nil : $0 } ?? [])

        let ambrosiaExtensionValue = JSONFeedAmbrosiaExtension(
            ambrosiaVersion: currentExtensionVersion,
            calibreID: book.id,
            contentURL: contentURL,
            contentHash: contentHash,
            wordCount: ao3?.wordCount ?? book.wordCount,
            chapterCurrent: ao3?.chapterCurrent,
            chapterTotal: ao3?.chapterTotal,
            isComplete: ao3?.isComplete,
            fandoms: fandoms.isEmpty ? nil : fandoms,
            relationships: relationships.isEmpty ? nil : relationships,
            characters: characters.isEmpty ? nil : characters,
            ratings: AO3Rating.highest(among: book.tags).map { [$0.rawValue] },
            warnings: warnings.isEmpty ? nil : warnings,
            categories: categories.isEmpty ? nil : categories,
            series: ao3?.series.map { JSONFeedSeriesEntry(name: $0.name, index: $0.index, ao3ID: $0.ao3ID) },
            dateModified: dateModified,
            ao3WorkID: ao3?.workID.flatMap { $0.isEmpty ? nil : $0 },
            isAnthology: anthologyEntry != nil ? true : nil,
            ao3SeriesID: anthologyEntry?.ao3SeriesID,
            seriesName: anthologyEntry != nil && (anthologyEntry?.ao3SeriesID?.isEmpty ?? true) ? anthologyEntry?.seriesName : nil,
            ao3Language: ao3?.language.flatMap { $0.isEmpty ? nil : $0 },
            collections: collections.isEmpty ? nil : collections,
            kudos: ao3?.kudosCount ?? book.kudos,
            additionalTags: additionalTags.isEmpty ? nil : additionalTags,
            isRestricted: ao3?.isRestricted
        )

        let primaryURL = ao3?.storyURL ?? contentURL
        let resolvedExternalURL = (ao3?.storyURL != nil) ? contentURL : nil
        let resolvedBody = contentHTML.flatMap { $0.isEmpty ? nil : $0 }

        return JSONFeedItem(
            id: "ambrosia-book-\(book.id)",
            url: primaryURL,
            externalURL: resolvedExternalURL,
            title: book.displayTitle,
            contentHTML: resolvedBody,
            summary: summary.isEmpty ? nil : summary,
            datePublished: datePublished,
            authors: authors,
            tags: tags.isEmpty ? nil : tags,
            ambrosiaExtension: ambrosiaExtensionValue
        )
    }

    static func buildJSONFeedDocument(
        title: String,
        feedDescription: String,
        feedURL: String,
        nextURL: String? = nil,
        items: [JSONFeedItem]
    ) -> JSONFeedDocument {
        JSONFeedDocument(
            title: title,
            description: feedDescription,
            homePageURL: nil,
            feedURL: feedURL,
            nextURL: nextURL,
            items: items
        )
    }

    static func buildEmptyJSONFeed(
        title: String,
        feedDescription: String,
        feedURL: String
    ) -> Data {
        let doc = buildJSONFeedDocument(title: title, feedDescription: feedDescription, feedURL: feedURL, items: [])
        return encode(doc) ?? Data("{}".utf8)
    }

    static func encode(_ document: JSONFeedDocument) -> Data? {
        try? encoder.encode(document)
    }
}
