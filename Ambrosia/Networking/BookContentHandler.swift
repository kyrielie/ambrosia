import FlyingFox
import Foundation

// MARK: - BookContentHandler
//
// Serves on-demand rendered book HTML at GET /book/<calibreID>.html for Job 1
// (Nectar lazy stub fetch and LAN prefetch), plus shared per-book merged HTML
// caching with single-flight deduplication under EPUBParseGovernor.

extension LocalFeedServer {

    func handleBookHTML(request: HTTPRequest) async throws -> HTTPResponse {
        let path = request.path
        guard path.hasPrefix("/book/") else {
            return HTTPResponse(statusCode: .notFound)
        }
        var suffix = String(path.dropFirst("/book/".count))
        if suffix.hasSuffix(".html") {
            suffix = String(suffix.dropLast(5))
        }
        guard let calibreID = Int(suffix) else {
            return HTTPResponse(statusCode: .notFound)
        }
        guard let library else {
            return HTTPResponse(
                statusCode: .serviceUnavailable,
                headers: [HTTPHeader("Retry-After"): "5"]
            )
        }

        // Enforce LibraryVisibilityPolicy via fetchFeedBooks so hidden/blocked/skipped
        // books consistently return 404.
        let pairs = await fetchFeedBooks(calibreIDs: [calibreID], context: "book:html")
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
            return HTTPResponse(
                statusCode: .notModified,
                headers: [
                    HTTPHeader("ETag"): etag,
                    HTTPHeader("X-Ambrosia-Content-Hash"): contentHash,
                    HTTPHeader("X-Ambrosia-Calibre-ID"): "\(calibreID)"
                ]
            )
        }

        let prefsSnapshot = await currentReaderPrefsSnapshot()
        let mergedBody = await cachedMergedHTML(book: pair.book, library: library, prefsSnapshot: prefsSnapshot)
        guard !mergedBody.isEmpty else {
            return HTTPResponse(
                statusCode: .serviceUnavailable,
                headers: [HTTPHeader("Retry-After"): "5"]
            )
        }

        let lang = AO3LanguageMap.bcp47Tag(for: pair.ao3?.language)
        let documentHTML = """
        <!DOCTYPE html>
        <html lang="\(xmlEscape(lang))">
        <head>
          <meta charset="utf-8">
          <title>\(xmlEscape(pair.book.displayTitle))</title>
        </head>
        <body>
          <div class="ambrosia-book-body">\(mergedBody)</div>
        </body>
        </html>
        """

        var headers: [HTTPHeader: String] = [
            .contentType: "text/html; charset=utf-8",
            HTTPHeader("Content-Security-Policy"): "default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; sandbox",
            HTTPHeader("X-Content-Type-Options"): "nosniff",
            HTTPHeader("ETag"): etag,
            HTTPHeader("Vary"): "Accept-Encoding",
            HTTPHeader("X-Ambrosia-Content-Hash"): contentHash,
            HTTPHeader("X-Ambrosia-Calibre-ID"): "\(calibreID)"
        ]
        if let workID = pair.ao3?.workID, !workID.isEmpty {
            headers[HTTPHeader("X-Ambrosia-Work-ID")] = workID
        }

        let rawData = Data(documentHTML.utf8)
        let acceptEncoding = request.headers[HTTPHeader("Accept-Encoding")]
            ?? request.headers[HTTPHeader("accept-encoding")]
        if Self.acceptsGzip(acceptEncoding),
           let compressed = await Task.detached(priority: .utility, operation: {
               autoreleasepool { try? GzipEncoder.gzip(rawData) }
           }).value {
            headers[HTTPHeader("Content-Encoding")] = "gzip"
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders(headers), body: compressed)
        }

        return HTTPResponse(statusCode: .ok, headers: HTTPHeaders(headers), body: rawData)
    }

    // MARK: - Per-item HTML cache with single-flight deduplication

    func currentReaderPrefsSnapshot() async -> FeedReaderPrefsSnapshot {
        await MainActor.run {
            FeedReaderPrefsSnapshot(
                removeParagraphIndents: ReaderPreferences.shared.removeParagraphIndents,
                ao3Order: ReaderPreferences.shared.ao3WorkLayoutOrder
            )
        }
    }

    func cachedMergedHTML(
        book: CalibreBook,
        library: CalibreLibrary,
        prefsSnapshot: FeedReaderPrefsSnapshot? = nil
    ) async -> String {
        guard let epubURL = book.epubURL(libraryRoot: library.root) else { return "" }
        let mtime = (try? epubURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantPast
        let resolvedPrefs: FeedReaderPrefsSnapshot
        if let prefsSnapshot {
            resolvedPrefs = prefsSnapshot
        } else {
            resolvedPrefs = await currentReaderPrefsSnapshot()
        }
        let cacheKey = HTMLCacheKey(
            calibreID: book.id,
            epubMtime: mtime,
            removeParagraphIndents: resolvedPrefs.removeParagraphIndents,
            ao3Order: resolvedPrefs.ao3Order
        )

        if let cached = htmlCache[cacheKey] {
            if let idx = htmlCacheOrder.firstIndex(of: cacheKey), idx != htmlCacheOrder.count - 1 {
                htmlCacheOrder.remove(at: idx)
                htmlCacheOrder.append(cacheKey)
            }
            return cached
        }
        if let inFlightTask = htmlInFlight[cacheKey] {
            return await inFlightTask.value ?? ""
        }

        let generation = cacheGeneration
        let parseTask = Task<String?, Never> {
            let result = await EPUBParseGovernor.shared.run {
                await Task.detached(priority: .utility) { () -> String? in
                    autoreleasepool {
                        do {
                            var parser = EPUBParser(epubURL: epubURL)
                            try parser.parse()
                            return try parser.mergedHTML(
                                userCSS: "",
                                removeParagraphIndents: resolvedPrefs.removeParagraphIndents,
                                ao3Order: resolvedPrefs.ao3Order
                            )
                        } catch {
                            return nil
                        }
                    }
                }.value
            }
            return result.flatMap { $0 }
        }
        htmlInFlight[cacheKey] = parseTask
        let parsedHTML = await parseTask.value
        if generation == cacheGeneration {
            htmlInFlight.removeValue(forKey: cacheKey)
        }

        guard let html = parsedHTML else {
            return ""
        }
        guard generation == cacheGeneration else {
            return html
        }

        if let old = htmlCache.removeValue(forKey: cacheKey) {
            htmlCacheTotalBytes = max(0, htmlCacheTotalBytes - old.utf8.count)
            htmlCacheOrder.removeAll { $0 == cacheKey }
        }
        htmlCache[cacheKey] = html
        htmlCacheOrder.append(cacheKey)
        htmlCacheTotalBytes += html.utf8.count

        while htmlCacheTotalBytes > htmlCacheMaxBytes, !htmlCacheOrder.isEmpty {
            let evictKey = htmlCacheOrder.removeFirst()
            if let evicted = htmlCache.removeValue(forKey: evictKey) {
                htmlCacheTotalBytes = max(0, htmlCacheTotalBytes - evicted.utf8.count)
            }
        }

        return html
    }
}
