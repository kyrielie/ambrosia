import FlyingFox
import Foundation

// MARK: - OPDSFeedBuilder (OPDS 1.2 Atom XML)
//
// Pure Atom XML builders for OPDS 1.2 navigation feeds, acquisition feeds,
// OpenSearch descriptor, and front-loaded AO3 summary headers.

enum OPDSFeedBuilder {
    private static func isSafeHTTPURL(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }

    static let navigationContentType = "application/atom+xml;profile=opds-catalog;kind=navigation;charset=utf-8"
    static let acquisitionContentType = "application/atom+xml;profile=opds-catalog;kind=acquisition;charset=utf-8"
    static let openSearchContentType = "application/opensearchdescription+xml;charset=utf-8"

    struct NavEntry: Sendable {
        let id: String
        let title: String
        let subtitle: String
        let href: String
        let kind: String // "navigation" or "acquisition"
    }

    static func openSearchDescription(baseURL: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
          <ShortName>Ambrosia Library</ShortName>
          <Description>Search books, authors, fandoms, and tags in Ambrosia</Description>
          <InputEncoding>UTF-8</InputEncoding>
          <OutputEncoding>UTF-8</OutputEncoding>
          <Url type="\(acquisitionContentType)" template="\(xmlEscape("\(baseURL)/opds/search?q={searchTerms}"))"/>
        </OpenSearchDescription>
        """
    }

    static func navigationFeed(
        id: String,
        title: String,
        selfURL: String,
        baseURL: String,
        entries: [NavEntry],
        updated: Date = Date()
    ) -> String {
        let updatedISO = FeedDateFormatter.iso8601DateString(from: updated)
        let entryXML = entries.map { entry in
            let typeAttr = entry.kind == "navigation" ? navigationContentType : acquisitionContentType
            return """
              <entry>
                <id>\(xmlEscape(entry.id))</id>
                <title>\(xmlEscape(entry.title))</title>
                <updated>\(updatedISO)</updated>
                <content type="text">\(xmlEscape(entry.subtitle))</content>
                <link rel="subsection" href="\(xmlEscape(entry.href))" type="\(typeAttr)"/>
              </entry>
            """
        }.joined(separator: "\n")

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:opds="http://opds-spec.org/2010/catalog">
          <id>\(xmlEscape(id))</id>
          <title>\(xmlEscape(title))</title>
          <updated>\(updatedISO)</updated>
          <author><name>Ambrosia</name></author>
          <link rel="self" href="\(xmlEscape(selfURL))" type="\(navigationContentType)"/>
          <link rel="start" href="\(xmlEscape("\(baseURL)/opds"))" type="\(navigationContentType)"/>
          <link rel="search" href="\(xmlEscape("\(baseURL)/opds/search.xml"))" type="\(openSearchContentType)"/>
        \(entryXML)
        </feed>
        """
    }

    struct AcquisitionFeedSpec {
        let id: String
        let title: String
        let selfURL: String
        let nextURL: String?
        let baseURL: String
        let pairs: [FeedBookPair]
        let libraryRoot: URL?
        var updated: Date = Date()
    }

    static func acquisitionFeed(_ spec: AcquisitionFeedSpec) -> String {
        let updatedISO = FeedDateFormatter.iso8601DateString(from: spec.updated)
        var links = """
          <link rel="self" href="\(xmlEscape(spec.selfURL))" type="\(acquisitionContentType)"/>
          <link rel="start" href="\(xmlEscape("\(spec.baseURL)/opds"))" type="\(navigationContentType)"/>
          <link rel="search" href="\(xmlEscape("\(spec.baseURL)/opds/search.xml"))" type="\(openSearchContentType)"/>
        """
        if let nextURL = spec.nextURL {
            links += "\n  <link rel=\"next\" href=\"\(xmlEscape(nextURL))\" type=\"\(acquisitionContentType)\"/>"
        }

        let entriesXML = spec.pairs.map { pair in
            acquisitionEntry(
                pair: pair,
                baseURL: spec.baseURL,
                libraryRoot: spec.libraryRoot,
                fallbackUpdated: updatedISO
            )
        }.joined(separator: "\n")

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/terms/" xmlns:opds="http://opds-spec.org/2010/catalog">
          <id>\(xmlEscape(spec.id))</id>
          <title>\(xmlEscape(spec.title))</title>
          <updated>\(updatedISO)</updated>
          <author><name>Ambrosia</name></author>
        \(links)
        \(entriesXML)
        </feed>
        """
    }

    static func formattedSummary(book: CalibreBook, ao3: AO3MetadataRecord?) -> String {
        var headerParts: [String] = []
        if let ao3 {
            headerParts.append(ao3.isComplete ? "Complete" : "In Progress")
            if let current = ao3.chapterCurrent {
                let total = ao3.chapterTotal.map(String.init) ?? "?"
                headerParts.append("\(current)/\(total) ch")
            }
        }
        if let words = ao3?.wordCount ?? book.wordCount, words > 0 {
            headerParts.append("\(words.formatted(.number)) words")
        }
        if let rating = ao3?.rating ?? AO3Rating.highest(among: book.tags)?.rawValue, !rating.isEmpty {
            headerParts.append(rating)
        }
        if let categories = ao3?.categories, !categories.isEmpty {
            headerParts.append(categories.joined(separator: ", "))
        }
        if let pub = ao3?.publishedDate, !pub.isEmpty {
            headerParts.append("Published \(pub)")
        }
        if let upd = ao3?.updatedDate, !upd.isEmpty, upd != ao3?.publishedDate {
            headerParts.append("Updated \(upd)")
        }

        var lines: [String] = []
        if !headerParts.isEmpty {
            lines.append("[\(headerParts.joined(separator: " · "))]")
        }
        if let fandoms = ao3?.fandoms, !fandoms.isEmpty {
            lines.append("Fandom: \(fandoms.prefix(3).joined(separator: ", "))")
        }
        if let relationships = ao3?.relationships, !relationships.isEmpty {
            lines.append("Ships: \(relationships.prefix(4).joined(separator: ", "))")
        }
        if let series = ao3?.series, !series.isEmpty {
            let seriesText = series.map { "Part \($0.index) of \($0.name)" }.joined(separator: "; ")
            lines.append("Series: \(seriesText)")
        }
        if let rawComment = book.comment, !rawComment.isEmpty {
            let stripped = HTMLStripper.strip(rawComment).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                lines.append("")
                lines.append(stripped)
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func acquisitionEntry(
        pair: FeedBookPair,
        baseURL: String,
        libraryRoot: URL?,
        fallbackUpdated: String
    ) -> String {
        let book = pair.book
        let ao3 = pair.ao3
        let entryUpdated: String
        if let upd = ao3?.updatedDate, !upd.isEmpty {
            entryUpdated = FeedDateFormatter.iso8601DateString(from: upd)
        } else if let pub = ao3?.publishedDate, !pub.isEmpty {
            entryUpdated = FeedDateFormatter.iso8601DateString(from: pub)
        } else {
            entryUpdated = fallbackUpdated
        }

        let authorsXML = book.authors.isEmpty
            ? "    <author><name>Unknown Author</name></author>"
            : book.authors.map { "    <author><name>\(xmlEscape($0))</name></author>" }.joined(separator: "\n")

        var categoriesXML: [String] = []
        for fandom in dedupPreservingOrder(ao3?.fandoms ?? []) {
            categoriesXML.append("    <category scheme=\"https://ambrosia.local/fandom\" term=\"\(xmlEscape(fandom))\" label=\"\(xmlEscape(fandom))\"/>")
        }
        if let rating = ao3?.rating ?? AO3Rating.highest(among: book.tags)?.rawValue, !rating.isEmpty {
            categoriesXML.append("    <category scheme=\"https://ambrosia.local/rating\" term=\"\(xmlEscape(rating))\" label=\"\(xmlEscape(rating))\"/>")
        }
        for ship in dedupPreservingOrder(ao3?.relationships ?? []).prefix(5) {
            categoriesXML.append("    <category scheme=\"https://ambrosia.local/relationship\" term=\"\(xmlEscape(ship))\" label=\"\(xmlEscape(ship))\"/>")
        }
        for tag in dedupPreservingOrder(ao3?.additionalTags ?? []).prefix(10) {
            categoriesXML.append("    <category scheme=\"https://ambrosia.local/tag\" term=\"\(xmlEscape(tag))\" label=\"\(xmlEscape(tag))\"/>")
        }

        var extraMeta = ""
        if let lang = ao3?.language, !lang.isEmpty {
            extraMeta += "\n    <dc:language>\(xmlEscape(lang))</dc:language>"
        }
        if let pub = ao3?.publishedDate, !pub.isEmpty {
            extraMeta += "\n    <dc:issued>\(xmlEscape(pub))</dc:issued>"
        }
        if let storyURL = ao3?.storyURL, !storyURL.isEmpty, Self.isSafeHTTPURL(storyURL) {
            extraMeta += "\n    <link rel=\"alternate\" href=\"\(xmlEscape(storyURL))\" type=\"text/html\"/>"
        }
        if let libraryRoot,
           let coverURL = book.coverURL(libraryRoot: libraryRoot),
           FileManager.default.fileExists(atPath: coverURL.path) {
            let coverHref = "\(baseURL)/opds/cover/\(book.id).jpg"
            extraMeta += "\n    <link rel=\"http://opds-spec.org/image\" href=\"\(xmlEscape(coverHref))\" type=\"image/jpeg\"/>"
            extraMeta += "\n    <link rel=\"http://opds-spec.org/image/thumbnail\" href=\"\(xmlEscape(coverHref))\" type=\"image/jpeg\"/>"
        }

        let summary = formattedSummary(book: book, ao3: ao3)
        let epubHref = "\(baseURL)/opds/book/\(book.id).epub"

        return """
          <entry>
            <id>urn:ambrosia:book:\(book.id)</id>
            <title>\(xmlEscape(book.displayTitle))</title>
            <updated>\(entryUpdated)</updated>
        \(authorsXML)
        \(categoriesXML.joined(separator: "\n"))
            <summary type="text">\(xmlEscape(summary))</summary>\(extraMeta)
            <link rel="http://opds-spec.org/acquisition" href="\(xmlEscape(epubHref))" type="application/epub+zip"/>
          </entry>
        """
    }
}

// MARK: - LocalFeedServer OPDS 1.2 routes

extension LocalFeedServer {
    private static let opdsQueryValueAllowed: CharacterSet = {
        var cs = CharacterSet.alphanumerics
        cs.insert(charactersIn: "-._~")
        return cs
    }()

    private static func encodeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: opdsQueryValueAllowed) ?? value
    }

    static let opdsPageSize = 50

    func handleOPDSRoot(request: HTTPRequest) async throws -> HTTPResponse {
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        var entries: [OPDSFeedBuilder.NavEntry] = [
            .init(
                id: "urn:ambrosia:opds:recent",
                title: "Recently Added",
                subtitle: "Newest works in your library",
                href: "\(baseURL)/opds/recent",
                kind: "acquisition"
            ),
            .init(
                id: "urn:ambrosia:opds:all",
                title: "All Books",
                subtitle: "Browse every visible work alphabetically",
                href: "\(baseURL)/opds/all",
                kind: "acquisition"
            ),
            .init(
                id: "urn:ambrosia:opds:collections",
                title: "Collections",
                subtitle: "Browse your Ambrosia collections and shelves",
                href: "\(baseURL)/opds/collections",
                kind: "navigation"
            ),
            .init(
                id: "urn:ambrosia:opds:completed",
                title: "Completed Works",
                subtitle: "Finished works only",
                href: "\(baseURL)/opds/completed",
                kind: "acquisition"
            ),
            .init(
                id: "urn:ambrosia:opds:in-progress",
                title: "In Progress",
                subtitle: "Ongoing works and WIPs",
                href: "\(baseURL)/opds/in-progress",
                kind: "acquisition"
            ),
            .init(
                id: "urn:ambrosia:opds:fandoms",
                title: "By Fandom",
                subtitle: "Browse library grouped by fandom",
                href: "\(baseURL)/opds/fandoms",
                kind: "navigation"
            ),
            .init(
                id: "urn:ambrosia:opds:series",
                title: "By Series",
                subtitle: "Browse works belonging to a series",
                href: "\(baseURL)/opds/series",
                kind: "navigation"
            )
        ]

        if let snapshot = CurrentSearchSnapshot.load(libraryHash: libraryNamespace) {
            entries.insert(
                .init(
                    id: "urn:ambrosia:opds:saved-search",
                    title: "Saved Search: \(snapshot.label)",
                    subtitle: "Published search snapshot (\(snapshot.calibreIDs.count) works)",
                    href: "\(baseURL)/opds/saved-search",
                    kind: "acquisition"
                ),
                at: 3
            )
        }

        let xml = OPDSFeedBuilder.navigationFeed(
            id: "urn:ambrosia:opds:root",
            title: "Ambrosia Library",
            selfURL: "\(baseURL)/opds",
            baseURL: baseURL,
            entries: entries
        )
        return HTTPResponse(
            statusCode: .ok,
            headers: [.contentType: OPDSFeedBuilder.navigationContentType],
            body: Data(xml.utf8)
        )
    }

    func handleOPDSSearchDescriptor() async throws -> HTTPResponse {
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        let xml = OPDSFeedBuilder.openSearchDescription(baseURL: baseURL)
        return HTTPResponse(
            statusCode: .ok,
            headers: [.contentType: OPDSFeedBuilder.openSearchContentType],
            body: Data(xml.utf8)
        )
    }

    func handleOPDSCollections(request: HTTPRequest) async throws -> HTTPResponse {
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        let excluded = excludedCollectionIDs()
        let collections = ((try? await collectionStore?.collections()) ?? [])
            .filter { !excluded.contains($0.id) }

        let entries = collections.map { col -> OPDSFeedBuilder.NavEntry in
            let encoded = col.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? col.id
            return OPDSFeedBuilder.NavEntry(
                id: "urn:ambrosia:opds:collection:\(col.id)",
                title: col.name,
                subtitle: "Collection",
                href: "\(baseURL)/opds/collection/\(encoded)",
                kind: "acquisition"
            )
        }
        let xml = OPDSFeedBuilder.navigationFeed(
            id: "urn:ambrosia:opds:collections",
            title: "Collections",
            selfURL: "\(baseURL)/opds/collections",
            baseURL: baseURL,
            entries: entries
        )
        return HTTPResponse(
            statusCode: .ok,
            headers: [.contentType: OPDSFeedBuilder.navigationContentType],
            body: Data(xml.utf8)
        )
    }

    func handleOPDSFandoms(request: HTTPRequest) async throws -> HTTPResponse {
        guard let library else { return HTTPResponse(statusCode: .serviceUnavailable) }
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        guard let allIDs = try? await library.tryAllBookIDs() else {
            return HTTPResponse(statusCode: .serviceUnavailable)
        }
        let pairs = await fetchFeedBooks(calibreIDs: allIDs, context: "opds:fandoms")

        var counts: [String: Int] = [:]
        for pair in pairs {
            for fandom in dedupPreservingOrder(pair.ao3?.fandoms ?? []) where !fandom.isEmpty {
                counts[fandom, default: 0] += 1
            }
        }
        let sorted = counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
        let entries = sorted.map { fandom, count -> OPDSFeedBuilder.NavEntry in
            let encoded = Self.encodeQueryValue(fandom)
            return OPDSFeedBuilder.NavEntry(
                id: "urn:ambrosia:opds:fandom:\(fandom)",
                title: fandom,
                subtitle: "\(count) \(count == 1 ? "work" : "works")",
                href: "\(baseURL)/opds/fandom?name=\(encoded)",
                kind: "acquisition"
            )
        }
        let xml = OPDSFeedBuilder.navigationFeed(
            id: "urn:ambrosia:opds:fandoms",
            title: "By Fandom",
            selfURL: "\(baseURL)/opds/fandoms",
            baseURL: baseURL,
            entries: entries
        )
        return HTTPResponse(
            statusCode: .ok,
            headers: [.contentType: OPDSFeedBuilder.navigationContentType],
            body: Data(xml.utf8)
        )
    }

    func handleOPDSSeriesList(request: HTTPRequest) async throws -> HTTPResponse {
        guard let library else { return HTTPResponse(statusCode: .serviceUnavailable) }
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        guard let allIDs = try? await library.tryAllBookIDs() else {
            return HTTPResponse(statusCode: .serviceUnavailable)
        }
        let pairs = await fetchFeedBooks(calibreIDs: allIDs, context: "opds:series")

        var counts: [String: Int] = [:]
        for pair in pairs {
            for entry in pair.ao3?.series ?? [] where !entry.name.isEmpty {
                counts[entry.name, default: 0] += 1
            }
        }
        let sorted = counts.sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
        let entries = sorted.map { name, count -> OPDSFeedBuilder.NavEntry in
            let encoded = Self.encodeQueryValue(name)
            return OPDSFeedBuilder.NavEntry(
                id: "urn:ambrosia:opds:series:\(name)",
                title: name,
                subtitle: "\(count) \(count == 1 ? "part" : "parts")",
                href: "\(baseURL)/opds/series-items?name=\(encoded)",
                kind: "acquisition"
            )
        }
        let xml = OPDSFeedBuilder.navigationFeed(
            id: "urn:ambrosia:opds:series",
            title: "By Series",
            selfURL: "\(baseURL)/opds/series",
            baseURL: baseURL,
            entries: entries
        )
        return HTTPResponse(
            statusCode: .ok,
            headers: [.contentType: OPDSFeedBuilder.navigationContentType],
            body: Data(xml.utf8)
        )
    }

    func handleOPDSAcquisition(kind: String, request: HTTPRequest) async throws -> HTTPResponse {
        guard let library else { return HTTPResponse(statusCode: .serviceUnavailable) }
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        let page = max(request.query["page"].flatMap { Int($0) } ?? 1, 1)

        var title = "All Books"
        var feedID = "urn:ambrosia:opds:\(kind)"
        var selfPath = "/opds/\(kind)"
        var pairs: [FeedBookPair] = []

        switch kind {
        case "all":
            let allIDs = await library.allBookIDs()
            pairs = await fetchFeedBooks(calibreIDs: allIDs, context: "opds:all")
        case "recent":
            title = "Recently Added"
            let allIDs = await library.allBookIDs()
            pairs = await fetchFeedBooks(calibreIDs: allIDs, context: "opds:recent")
                .sorted { $0.book.id > $1.book.id }
        case "completed":
            title = "Completed Works"
            let allIDs = await library.allBookIDs()
            pairs = await fetchFeedBooks(calibreIDs: allIDs, context: "opds:completed")
                .filter { $0.ao3?.isComplete == true }
        case "in-progress":
            title = "In Progress"
            let allIDs = await library.allBookIDs()
            pairs = await fetchFeedBooks(calibreIDs: allIDs, context: "opds:wip")
                .filter { $0.ao3?.isComplete == false }
        case "saved-search":
            if let snapshot = CurrentSearchSnapshot.load(libraryHash: libraryNamespace) {
                title = "Saved Search: \(snapshot.label)"
                pairs = await fetchFeedBooks(calibreIDs: snapshot.calibreIDs, context: "opds:saved-search")
            } else {
                title = "Saved Search"
            }
        case "collection":
            let suffix = String(request.path.dropFirst("/opds/collection/".count))
            let colID = suffix.removingPercentEncoding ?? suffix
            guard !colID.isEmpty, !excludedCollectionIDs().contains(colID),
                  let col = ((try? await collectionStore?.collections()) ?? []).first(where: { $0.id == colID }) else {
                return HTTPResponse(statusCode: .notFound)
            }
            title = col.name
            feedID = "urn:ambrosia:opds:collection:\(col.id)"
            selfPath = "/opds/collection/\(suffix)"
            let ids = (try? await collectionStore?.members(of: col.id)) ?? []
            pairs = await fetchFeedBooks(calibreIDs: ids, context: "opds:collection")
        case "fandom":
            let name = request.query["name"] ?? ""
            title = name.isEmpty ? "Fandom" : name
            let encoded = Self.encodeQueryValue(name)
            selfPath = "/opds/fandom?name=\(encoded)"
            let allIDs = await library.allBookIDs()
            pairs = await fetchFeedBooks(calibreIDs: allIDs, context: "opds:fandom")
                .filter { $0.ao3?.fandoms.contains(name) == true }
        case "series-items":
            let name = request.query["name"] ?? ""
            title = name.isEmpty ? "Series" : name
            let encoded = Self.encodeQueryValue(name)
            selfPath = "/opds/series-items?name=\(encoded)"
            let allIDs = await library.allBookIDs()
            pairs = await fetchFeedBooks(calibreIDs: allIDs, context: "opds:series-items")
                .filter { $0.ao3?.series.contains(where: { $0.name == name }) == true }
                .sorted { lhs, rhs in
                    let li = lhs.ao3?.series.first(where: { $0.name == name })?.index ?? Int.max
                    let ri = rhs.ao3?.series.first(where: { $0.name == name })?.index ?? Int.max
                    return li < ri
                }
        case "search":
            let query = (request.query["q"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            title = query.isEmpty ? "Search" : "Search: \(query)"
            let encoded = Self.encodeQueryValue(query)
            selfPath = "/opds/search?q=\(encoded)"
            if !query.isEmpty {
                let needle = query.lowercased()
                let allIDs = await library.allBookIDs()
                pairs = await fetchFeedBooks(calibreIDs: allIDs, context: "opds:search").filter { pair in
                    pair.book.displayTitle.lowercased().contains(needle)
                        || pair.book.authors.contains(where: { $0.lowercased().contains(needle) })
                        || (pair.ao3?.fandoms.contains(where: { $0.lowercased().contains(needle) }) ?? false)
                        || (pair.ao3?.relationships.contains(where: { $0.lowercased().contains(needle) }) ?? false)
                        || (pair.ao3?.additionalTags.contains(where: { $0.lowercased().contains(needle) }) ?? false)
                }
            }
        default:
            return HTTPResponse(statusCode: .notFound)
        }

        let (range, hasMore) = Self.safePageRange(totalCount: pairs.count, page: page, maxPerPage: Self.opdsPageSize)
        let pagePairs = Array(pairs[range])
        let separator = selfPath.contains("?") ? "&" : "?"
        let selfURL = "\(baseURL)\(selfPath)"
        let nextURL = hasMore ? "\(selfURL)\(separator)page=\(page + 1)" : nil

        let xml = OPDSFeedBuilder.acquisitionFeed(.init(
            id: feedID,
            title: title,
            selfURL: selfURL,
            nextURL: nextURL,
            baseURL: baseURL,
            pairs: pagePairs,
            libraryRoot: library.root
        ))
        return HTTPResponse(
            statusCode: .ok,
            headers: [.contentType: OPDSFeedBuilder.acquisitionContentType],
            body: Data(xml.utf8)
        )
    }

    func handleOPDSBookEPUB(request: HTTPRequest) async throws -> HTTPResponse {
        let path = request.path
        guard path.hasPrefix("/opds/book/") else {
            return HTTPResponse(statusCode: .notFound)
        }
        var suffix = String(path.dropFirst("/opds/book/".count))
        if suffix.hasSuffix(".epub") {
            suffix = String(suffix.dropLast(5))
        }
        guard let calibreID = Int(suffix) else {
            return HTTPResponse(statusCode: .notFound)
        }
        guard let library else {
            return HTTPResponse(statusCode: .serviceUnavailable)
        }

        // Enforce LibraryVisibilityPolicy so hidden books return 404.
        let pairs = await fetchFeedBooks(calibreIDs: [calibreID], context: "opds:epub")
        guard let pair = pairs.first else {
            return HTTPResponse(statusCode: .notFound)
        }
        guard let epubURL = pair.book.epubURL(libraryRoot: library.root),
              FileManager.default.fileExists(atPath: epubURL.path) else {
            return HTTPResponse(statusCode: .gone)
        }

        let contentHash = FeedContentFingerprint.compute(for: epubURL) ?? "v1:0:0"
        let etag = "\"\(contentHash)\""
        if let ifNoneMatch = ifNoneMatchHeader(request), ifNoneMatch == etag {
            return HTTPResponse(statusCode: .notModified, headers: [HTTPHeader("ETag"): etag])
        }

        let epubData = try Data(contentsOf: epubURL, options: .mappedIfSafe)
        let safeFileName = String(
            pair.book.displayTitle
                .replacingOccurrences(of: "\"", with: "")
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: "\\", with: "-")
                .unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
        )
        return HTTPResponse(
            statusCode: .ok,
            headers: [
                .contentType: "application/epub+zip",
                HTTPHeader("ETag"): etag,
                HTTPHeader("Content-Disposition"): "attachment; filename=\"\(safeFileName).epub\"",
                HTTPHeader("Content-Length"): "\(epubData.count)"
            ],
            body: epubData
        )
    }

    func handleOPDSCover(request: HTTPRequest) async throws -> HTTPResponse {
        let path = request.path
        guard path.hasPrefix("/opds/cover/") else {
            return HTTPResponse(statusCode: .notFound)
        }
        var suffix = String(path.dropFirst("/opds/cover/".count))
        if suffix.hasSuffix(".jpg") {
            suffix = String(suffix.dropLast(4))
        }
        guard let calibreID = Int(suffix), let library else {
            return HTTPResponse(statusCode: .notFound)
        }
        let pairs = await fetchFeedBooks(calibreIDs: [calibreID], context: "opds:cover")
        guard let pair = pairs.first,
              let coverURL = pair.book.coverURL(libraryRoot: library.root),
              FileManager.default.fileExists(atPath: coverURL.path),
              let data = try? Data(contentsOf: coverURL) else {
            return HTTPResponse(statusCode: .notFound)
        }
        return HTTPResponse(
            statusCode: .ok,
            headers: [
                .contentType: "image/jpeg",
                HTTPHeader("Cache-Control"): "max-age=3600"
            ],
            body: data
        )
    }
}
