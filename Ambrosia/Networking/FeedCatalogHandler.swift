import CryptoKit
import FlyingFox
import Foundation

// MARK: - FeedCatalogHandler
//
// Handles /, /feeds.opml, /feed/collection/<id>.{xml,json}, /feed/search.{xml,json},
// and /feed/random-daily.{xml,json}.
//
// Individual works only (server-side series omnibus bundling has been retired).
// Supports:
//   - mode=full (default): inline semantic HTML (bloat-stripped), capped by
//     30 books per page AND a 6 MB uncompressed byte budget per page.
//   - mode=summary: metadata + links only, zero EPUBParser calls, emits
//     _ambrosia v3 (calibre_id, content_url, content_hash).
//   - include_content_url=false: omits content_url for pure metadata+AO3-link lists.

extension LocalFeedServer {

    static let jsonFeedMaxBooksPerPage = 30
    static let fullModePageByteBudget = 6_000_000

    func handleIndex() async throws -> HTTPResponse {
        let ud = Self.preferencesDefaults
        let excluded = excludedCollectionIDs()
        let dailyEnabledKey = "rp.feedServerEnableDailyStory.\(libraryNamespace)"
        let dailyEnabled = ud.object(forKey: dailyEnabledKey).flatMap { _ in ud.bool(forKey: dailyEnabledKey) as Bool? } ?? false

        let collections = ((try? await collectionStore?.collections()) ?? [])
            .filter { !excluded.contains($0.id) }
        var links = collections.map { col in
            let encodedID = xmlEscape(col.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? col.id)
            return "<li><a href=\"/feed/collection/\(encodedID).xml\">\(xmlEscape(col.name))</a> " +
                "(<a href=\"/feed/collection/\(encodedID).json\">JSON Full</a> · " +
                "<a href=\"/feed/collection/\(encodedID).json?mode=summary\">JSON Summary</a>)</li>"
        }.joined(separator: "\n")

        if dailyEnabled {
            links += "\n<li><a href=\"/feed/random-daily.xml\">Daily Story</a> " +
                "(<a href=\"/feed/random-daily.json\">JSON</a>)</li>"
        }

        if let snapshot = CurrentSearchSnapshot.load(libraryHash: libraryNamespace) {
            links += "\n<li><a href=\"/feed/search.xml\">Current Search: \(xmlEscape(snapshot.label))</a> " +
                "(<a href=\"/feed/search.json\">JSON Full</a> · " +
                "<a href=\"/feed/search.json?mode=summary\">JSON Summary</a>)</li>"
        }

        let html = """
        <!DOCTYPE html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Ambrosia Feeds</title></head>
        <body>
        <h1>Ambrosia Library Feeds</h1>
        <ul>
        \(links)
        </ul>
        <p><a href="/feeds.opml">Export all feeds as OPML (RSS)</a> · <a href="/feeds.opml?format=json&amp;mode=summary">OPML for Nectar (JSON Summary)</a></p>
        <p><a href="/export/nectar-backup.zip">Bulk Transfer for Nectar (.zip)</a></p>
        <p><a href="/opds">OPDS 1.2 Catalog (KOReader, MapleRead, e-readers)</a></p>
        </body>
        </html>
        """
        return HTTPResponse(
            statusCode: .ok,
            headers: [
                .contentType: "text/html; charset=utf-8",
                HTTPHeader("Cache-Control"): "no-store"
            ],
            body: Data(html.utf8)
        )
    }

    func excludedCollectionIDs() -> Set<String> {
        let excludedRaw = Self.preferencesDefaults.string(forKey: "rp.feedServerExcludedCollectionIDs.\(libraryNamespace)") ?? ""
        return excludedRaw.isEmpty ? Set<String>() : Set(excludedRaw.split(separator: ",").map(String.init))
    }

    func includeContentURL(for request: HTTPRequest) -> Bool {
        if let raw = request.query["include_content_url"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            return raw != "false" && raw != "0"
        }
        return true
    }

    /// Parses `/feed/collection/<encoded-id>.(xml|json)` and percent-decodes the collection ID.
    static func parseCollectionFeedPath(_ path: String) -> (collectionID: String, format: FeedFormat)? {
        guard path.hasPrefix("/feed/collection/") else {
            return nil
        }
        let suffix = String(path.dropFirst("/feed/collection/".count))
        let format: FeedFormat
        let rawID: String
        if suffix.hasSuffix(".json") {
            format = .json
            rawID = String(suffix.dropLast(5))
        } else if suffix.hasSuffix(".xml") {
            format = .rss
            rawID = String(suffix.dropLast(4))
        } else {
            format = .rss
            rawID = suffix
        }
        let decodedID = rawID.removingPercentEncoding ?? rawID
        guard !decodedID.isEmpty else {
            return nil
        }
        return (decodedID, format)
    }

    func handleCollectionFeed(request: HTTPRequest) async throws -> HTTPResponse {
        guard let parsed = Self.parseCollectionFeedPath(request.path) else {
            return HTTPResponse(statusCode: .notFound)
        }
        let collectionID = parsed.collectionID
        let format = parsed.format

        let collections = (try? await collectionStore?.collections()) ?? []
        guard let collection = collections.first(where: { $0.id == collectionID }) else {
            return HTTPResponse(statusCode: .notFound)
        }
        guard !excludedCollectionIDs().contains(collectionID) else {
            return HTTPResponse(statusCode: .notFound)
        }

        let memberIDs = (try? await collectionStore?.members(of: collectionID)) ?? []
        let mode = FeedBodyMode.parse(request.query["mode"])
        let includeBodyURL = includeContentURL(for: request)
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        let encodedID = collectionID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? collectionID

        switch format {
        case .rss:
            let result = try await buildRSSFeed(.init(
                title: collection.name,
                feedDescription: "Books in the \(collection.name) collection",
                calibreIDs: memberIDs,
                baseURL: baseURL,
                mode: mode,
                includeContentURL: includeBodyURL,
                ifNoneMatch: ifNoneMatchHeader(request)
            ))
            return await httpResponse(for: result, request: request, contentType: "application/rss+xml; charset=utf-8") { Data($0.utf8) }
        case .json:
            let page = request.query["page"].flatMap { Int($0) } ?? 1
            let result = try await buildJSONFeed(.init(
                title: collection.name,
                feedDescription: "Books in the \(collection.name) collection",
                calibreIDs: memberIDs,
                baseURL: baseURL,
                feedURL: "\(baseURL)/feed/collection/\(encodedID).json",
                page: page,
                mode: mode,
                includeContentURL: includeBodyURL,
                ifNoneMatch: ifNoneMatchHeader(request)
            ))
            return await httpResponse(for: result, request: request, contentType: "application/feed+json; charset=utf-8") { $0 }
        }
    }

    func handleSearchFeed(format: FeedFormat, request: HTTPRequest) async throws -> HTTPResponse {
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        guard let snapshot = CurrentSearchSnapshot.load(libraryHash: libraryNamespace) else {
            switch format {
            case .rss:
                let empty = RSSFeedBuilder.buildEmptyFeed(
                    title: "Current Search",
                    message: "No search has been published yet."
                )
                return HTTPResponse(
                    statusCode: .ok,
                    headers: [.contentType: "application/rss+xml; charset=utf-8"],
                    body: Data(empty.utf8)
                )
            case .json:
                let empty = JSONFeedBuilder.buildEmptyJSONFeed(
                    title: "Current Search",
                    feedDescription: "No search has been published yet.",
                    feedURL: "\(baseURL)/feed/search.json"
                )
                return HTTPResponse(
                    statusCode: .ok,
                    headers: [.contentType: "application/feed+json; charset=utf-8"],
                    body: empty
                )
            }
        }

        let mode = FeedBodyMode.parse(request.query["mode"])
        let includeBodyURL = includeContentURL(for: request)

        switch format {
        case .rss:
            let result = try await buildRSSFeed(.init(
                title: snapshot.label,
                feedDescription: "Published search snapshot from \(snapshot.publishedAt)",
                calibreIDs: snapshot.calibreIDs,
                baseURL: baseURL,
                mode: mode,
                includeContentURL: includeBodyURL,
                ifNoneMatch: ifNoneMatchHeader(request)
            ))
            return await httpResponse(for: result, request: request, contentType: "application/rss+xml; charset=utf-8") { Data($0.utf8) }
        case .json:
            let page = request.query["page"].flatMap { Int($0) } ?? 1
            let result = try await buildJSONFeed(.init(
                title: snapshot.label,
                feedDescription: "Published search snapshot from \(snapshot.publishedAt)",
                calibreIDs: snapshot.calibreIDs,
                baseURL: baseURL,
                feedURL: "\(baseURL)/feed/search.json",
                page: page,
                mode: mode,
                includeContentURL: includeBodyURL,
                ifNoneMatch: ifNoneMatchHeader(request)
            ))
            return await httpResponse(for: result, request: request, contentType: "application/feed+json; charset=utf-8") { $0 }
        }
    }

    func handleRandomDailyFeed(format: FeedFormat, request: HTTPRequest) async throws -> HTTPResponse {
        let ud = Self.preferencesDefaults
        let dailyEnabledKey = "rp.feedServerEnableDailyStory.\(libraryNamespace)"
        let dailyEnabled = ud.object(forKey: dailyEnabledKey).flatMap { _ in ud.bool(forKey: dailyEnabledKey) as Bool? } ?? false
        guard dailyEnabled else {
            return HTTPResponse(statusCode: .notFound)
        }
        guard let library else {
            return HTTPResponse(statusCode: .serviceUnavailable)
        }
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        let allIDs: [Int]
        do {
            allIDs = try await library.tryAllBookIDs()
        } catch {
            return HTTPResponse(statusCode: .serviceUnavailable)
        }
        guard !allIDs.isEmpty else {
            switch format {
            case .rss:
                return HTTPResponse(
                    statusCode: .ok,
                    headers: [.contentType: "application/rss+xml; charset=utf-8"],
                    body: Data(RSSFeedBuilder.buildEmptyFeed(title: "Daily Story", message: "No books in library.").utf8)
                )
            case .json:
                let empty = JSONFeedBuilder.buildEmptyJSONFeed(
                    title: "Daily Story",
                    feedDescription: "No books in library.",
                    feedURL: "\(baseURL)/feed/random-daily.json"
                )
                return HTTPResponse(
                    statusCode: .ok,
                    headers: [.contentType: "application/feed+json; charset=utf-8"],
                    body: empty
                )
            }
        }

        let seed = Int(floor(Date().timeIntervalSince1970 / 86400))
        let picked = allIDs[Self.dailyIndex(seed: seed, count: allIDs.count)]
        let mode = FeedBodyMode.parse(request.query["mode"])
        let includeBodyURL = includeContentURL(for: request)

        switch format {
        case .rss:
            let result = try await buildRSSFeed(.init(
                title: "Daily Story",
                feedDescription: "A random story from your library, refreshed each day.",
                calibreIDs: [picked],
                baseURL: baseURL,
                mode: mode,
                includeContentURL: includeBodyURL,
                ifNoneMatch: ifNoneMatchHeader(request)
            ))
            return await httpResponse(for: result, request: request, contentType: "application/rss+xml; charset=utf-8") { Data($0.utf8) }
        case .json:
            let result = try await buildJSONFeed(.init(
                title: "Daily Story",
                feedDescription: "A random story from your library, refreshed each day.",
                calibreIDs: [picked],
                baseURL: baseURL,
                feedURL: "\(baseURL)/feed/random-daily.json",
                page: 1,
                mode: mode,
                includeContentURL: includeBodyURL,
                ifNoneMatch: ifNoneMatchHeader(request)
            ))
            return await httpResponse(for: result, request: request, contentType: "application/feed+json; charset=utf-8") { $0 }
        }
    }

    func generateOPML(baseURL: String, feedExtension: String = "xml", querySuffix: String = "") async -> String {
        let ud = Self.preferencesDefaults
        let excluded = excludedCollectionIDs()
        let dailyEnabledKey = "rp.feedServerEnableDailyStory.\(libraryNamespace)"
        let dailyEnabled = ud.object(forKey: dailyEnabledKey).flatMap { _ in ud.bool(forKey: dailyEnabledKey) as Bool? } ?? false

        let collections = ((try? await collectionStore?.collections()) ?? [])
            .filter { !excluded.contains($0.id) }
        let snapshot = CurrentSearchSnapshot.load(libraryHash: libraryNamespace)

        return OPMLFeedBuilder.buildOPML(
            collections: collections,
            dailyEnabled: dailyEnabled,
            searchSnapshot: snapshot,
            baseURL: baseURL,
            feedExtension: feedExtension,
            querySuffix: querySuffix
        )
    }

    func handleOPML(request: HTTPRequest) async throws -> HTTPResponse {
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        let formatParam = request.query["format"]?.lowercased()
        let feedExtension = formatParam == "json" ? "json" : "xml"
        let mode = FeedBodyMode.parse(request.query["mode"])
        let querySuffix = mode == .summary ? "?mode=summary" : ""
        let opml = await generateOPML(baseURL: baseURL, feedExtension: feedExtension, querySuffix: querySuffix)
        return HTTPResponse(
            statusCode: .ok,
            headers: [.contentType: "text/x-opml; charset=utf-8"],
            body: Data(opml.utf8)
        )
    }

    // MARK: - Shared visibility-filtered book fetch

    func fetchFeedBooks(calibreIDs: [Int], context: String) async -> [FeedBookPair] {
        guard let library, let metaDB, !calibreIDs.isEmpty else { return [] }
        let skippedIDs = Set((try? await collectionStore?.members(of: SystemCollectionID.skipped)) ?? [])
        let prefsSnapshot: FeedVisibilityPreferencesSnapshot
        if let visibilitySnapshotProvider {
            prefsSnapshot = await visibilitySnapshotProvider(library)
        } else {
            prefsSnapshot = await MainActor.run {
                let sessionBlocked = (LibraryRouter.shared.session?.library === library)
                    ? (LibraryRouter.shared.session?.cachedBlockedIDs ?? [])
                    : []
                return FeedVisibilityPreferencesSnapshot(
                    showSkipped: ReaderPreferences.shared.showSkippedCollection,
                    hideNonAO3: ReaderPreferences.shared.hideNonAO3PublisherBooks,
                    hideAnthology: ReaderPreferences.shared.hideAnthologyBooks,
                    hideDuplicates: ReaderPreferences.shared.hideDuplicateBooks,
                    sessionBlocked: sessionBlocked
                )
            }
        }
        let policy = LibraryVisibilityPolicy(
            showSkippedCollection: prefsSnapshot.showSkipped,
            shouldGroupSeriesRows: false,
            hideNonAO3PublisherBooks: prefsSnapshot.hideNonAO3,
            hideAnthologyBooks: prefsSnapshot.hideAnthology,
            hideDuplicateBooks: prefsSnapshot.hideDuplicates,
            skippedIDs: skippedIDs,
            seriesOrMergedIDs: [],
            ao3PublisherIDs: await library.ao3PublisherBookIDs(),
            anthologyIDs: await library.anthologyBookIDs(),
            duplicateLoserIDs: await library.duplicateLoserBookIDs(),
            blockedIDs: explicitBlockedIDs.union(prefsSnapshot.sessionBlocked)
        )
        let effectiveIDs = policy.filter(calibreIDs)
        guard !effectiveIDs.isEmpty else { return [] }
        let ao3Map = (try? await metaDB.ao3Metadata(for: effectiveIDs)) ?? [:]
        let seriesRows = (try? await metaDB.seriesEntries(for: effectiveIDs)) ?? []
        let seriesByBook = Dictionary(grouping: seriesRows, by: \.calibreID)
        let books = await library.books(
            ids: effectiveIDs,
            offset: 0,
            limit: effectiveIDs.count,
            sort: .title,
            ascending: true,
            context: context
        )
        return books.map { ($0, ao3Map[$0.id], seriesByBook[$0.id] ?? []) }
    }

    func computeFeedETag(pairs: [FeedBookPair], extra: String) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(extra.utf8))
        for pair in pairs {
            let fingerprint = "\(pair.book.id):\(pair.book.title):\(pair.book.publishedDate?.timeIntervalSince1970 ?? 0):\(pair.ao3?.updatedDate ?? "")|"
            hasher.update(data: Data(fingerprint.utf8))
        }
        let digest = hasher.finalize()
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return "\"\(hex)\""
    }

    static func safePageRange(totalCount: Int, page: Int, maxPerPage: Int) -> (range: Range<Int>, hasMore: Bool) {
        guard totalCount > 0, maxPerPage > 0 else { return (0..<0, false) }
        let index = max(page, 1) - 1
        let (start, overflow) = index.multipliedReportingOverflow(by: maxPerPage)
        guard !overflow, start < totalCount else { return (0..<0, false) }
        let (endCandidate, endOverflow) = start.addingReportingOverflow(maxPerPage)
        let end = endOverflow ? totalCount : min(endCandidate, totalCount)
        return (start..<end, end < totalCount)
    }

    private struct FeedBuildRequest {
        let title: String
        let feedDescription: String
        let calibreIDs: [Int]
        let baseURL: String
        var feedURL: String = ""
        var page: Int = 1
        let mode: FeedBodyMode
        let includeContentURL: Bool
        let ifNoneMatch: String?
    }

    // MARK: - RSS 2.0 builder

    private func buildRSSFeed(_ req: FeedBuildRequest) async throws -> FeedBuildResult<String> {
        guard let library else {
            return .body(etag: "\"empty\"", data: RSSFeedBuilder.buildEmptyFeed(title: req.title, message: "No library open."))
        }

        let pairs = await fetchFeedBooks(calibreIDs: req.calibreIDs, context: "feed:rss")
        let etag = computeFeedETag(pairs: pairs, extra: "rss:\(req.mode.rawValue):\(req.includeContentURL)")
        if let ifNoneMatch = req.ifNoneMatch, ifNoneMatch == etag {
            return .notModified(etag: etag)
        }

        var items: [String] = []
        if req.mode == .summary {
            for pair in pairs {
                let bodyURL = req.includeContentURL ? "\(req.baseURL)/book/\(pair.book.id).html" : nil
                items.append(RSSFeedBuilder.buildRSSItem(
                    book: pair.book,
                    ao3: pair.ao3,
                    seriesEntries: pair.seriesEntries,
                    contentEncoded: nil,
                    contentURL: bodyURL
                ))
            }
        } else {
            let prefsSnapshot = await currentReaderPrefsSnapshot()
            let limited = Array(pairs.prefix(Self.jsonFeedMaxBooksPerPage))
            var cumulativeBytes = 0
            for pair in limited {
                let rawHTML = await cachedMergedHTML(book: pair.book, library: library, prefsSnapshot: prefsSnapshot)
                let cleanedHTML = FeedHTMLSanitizer.stripBloat(rawHTML)
                let htmlBytes = cleanedHTML.utf8.count
                if !items.isEmpty && cumulativeBytes + htmlBytes > Self.fullModePageByteBudget {
                    break
                }
                cumulativeBytes += htmlBytes
                let bodyURL = req.includeContentURL ? "\(req.baseURL)/book/\(pair.book.id).html" : nil
                items.append(RSSFeedBuilder.buildRSSItem(
                    book: pair.book,
                    ao3: pair.ao3,
                    seriesEntries: pair.seriesEntries,
                    contentEncoded: cleanedHTML,
                    contentURL: bodyURL
                ))
            }
        }

        let xml = RSSFeedBuilder.buildFeed(title: req.title, feedDescription: req.feedDescription, items: items)
        return .body(etag: etag, data: xml)
    }

    // MARK: - JSON Feed 1.1 builder

    private func buildJSONFeed(_ req: FeedBuildRequest) async throws -> FeedBuildResult<Data> {
        guard let library else {
            return .body(
                etag: "\"empty\"",
                data: JSONFeedBuilder.buildEmptyJSONFeed(title: req.title, feedDescription: "No library open.", feedURL: req.feedURL)
            )
        }

        let allPairs = await fetchFeedBooks(calibreIDs: req.calibreIDs, context: "feed:json")
        let clampedPage = max(req.page, 1)

        if req.mode == .summary {
            // Summary mode performs zero EPUBParser work and returns the entire
            // collection in one fast response (no pagination walk needed).
            let etag = computeFeedETag(pairs: allPairs, extra: "json:summary:\(req.includeContentURL):\(allPairs.count)")
            if let ifNoneMatch = req.ifNoneMatch, ifNoneMatch == etag {
                return .notModified(etag: etag)
            }
            let items: [JSONFeedItem] = allPairs.map { pair in
                let epubURL = pair.book.epubURL(libraryRoot: library.root)
                let hash = FeedContentFingerprint.compute(for: epubURL)
                let bodyURL = req.includeContentURL ? "\(req.baseURL)/book/\(pair.book.id).html" : nil
                return JSONFeedBuilder.buildJSONFeedItem(
                    book: pair.book,
                    ao3: pair.ao3,
                    seriesEntries: pair.seriesEntries,
                    contentHTML: nil,
                    contentURL: bodyURL,
                    contentHash: hash
                )
            }
            let doc = JSONFeedBuilder.buildJSONFeedDocument(
                title: req.title,
                feedDescription: req.feedDescription,
                feedURL: "\(req.feedURL)?mode=summary",
                nextURL: nil,
                items: items
            )
            let data = JSONFeedBuilder.encode(doc)
                ?? JSONFeedBuilder.buildEmptyJSONFeed(title: req.title, feedDescription: req.feedDescription, feedURL: req.feedURL)
            return .body(etag: etag, data: data)
        }

        // Full mode: bounded by 30 books per page AND 6 MB cumulative uncompressed body budget.
        let (range, rangeHasMore) = Self.safePageRange(
            totalCount: allPairs.count,
            page: clampedPage,
            maxPerPage: Self.jsonFeedMaxBooksPerPage
        )
        let pagePairs = Array(allPairs[range])
        let etag = computeFeedETag(pairs: pagePairs, extra: "json:full:\(allPairs.count):\(clampedPage):\(rangeHasMore):\(req.includeContentURL)")
        if let ifNoneMatch = req.ifNoneMatch, ifNoneMatch == etag {
            return .notModified(etag: etag)
        }

        let prefsSnapshot = await currentReaderPrefsSnapshot()
        let indexedHTML = await withTaskGroup(of: (Int, String, String?).self) { group in
            for (index, pair) in pagePairs.enumerated() {
                group.addTask {
                    let rawHTML = await self.cachedMergedHTML(book: pair.book, library: library, prefsSnapshot: prefsSnapshot)
                    let cleanedHTML = FeedHTMLSanitizer.stripBloat(rawHTML)
                    let hash = FeedContentFingerprint.compute(for: pair.book.epubURL(libraryRoot: library.root))
                    return (index, cleanedHTML, hash)
                }
            }
            var results: [(Int, String, String?)] = []
            for await item in group {
                results.append(item)
            }
            return results.sorted { $0.0 < $1.0 }
        }

        var items: [JSONFeedItem] = []
        var cumulativeBytes = 0
        var truncatedByByteBudget = false
        for (index, cleanedHTML, hash) in indexedHTML {
            let pair = pagePairs[index]
            let htmlBytes = cleanedHTML.utf8.count
            if !items.isEmpty && cumulativeBytes + htmlBytes > Self.fullModePageByteBudget {
                truncatedByByteBudget = true
                break
            }
            cumulativeBytes += htmlBytes
            let bodyURL = req.includeContentURL ? "\(req.baseURL)/book/\(pair.book.id).html" : nil
            items.append(JSONFeedBuilder.buildJSONFeedItem(
                book: pair.book,
                ao3: pair.ao3,
                seriesEntries: pair.seriesEntries,
                contentHTML: cleanedHTML,
                contentURL: bodyURL,
                contentHash: hash
            ))
        }

        let hasMore = rangeHasMore || truncatedByByteBudget
        let nextURL: String? = hasMore ? "\(req.feedURL)?page=\(clampedPage + 1)" : nil

        let doc = JSONFeedBuilder.buildJSONFeedDocument(
            title: req.title,
            feedDescription: req.feedDescription,
            feedURL: req.feedURL,
            nextURL: nextURL,
            items: items
        )
        let data = JSONFeedBuilder.encode(doc)
            ?? JSONFeedBuilder.buildEmptyJSONFeed(title: req.title, feedDescription: req.feedDescription, feedURL: req.feedURL)
        return .body(etag: etag, data: data)
    }
}
