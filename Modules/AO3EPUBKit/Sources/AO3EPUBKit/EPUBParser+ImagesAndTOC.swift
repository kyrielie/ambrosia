import CryptoKit
import Foundation
import SwiftSoup
@preconcurrency import ZIPFoundation

// MARK: - EPUBParser image extraction & TOC parsing
//
// Split out of EPUBParser.swift to stay under SwiftLint's file_length limit.
extension EPUBParser {

    // MARK: - Image extraction

    /// Extracts all image files from the EPUB archive into a per-book temp directory.
    /// Returns the URL of that directory to pass as baseURL to WKWebView.loadHTMLString.
    ///
    /// Temp path: <tmpDir>/ambrosia/<calibreID>/
    /// Cleaned up in AppDelegate.applicationWillTerminate.
    private static let maxSingleImageBytes: UInt64 = 50 * 1024 * 1024   // 50 MB per image
    private static let maxBookImagesBytes: UInt64 = 250 * 1024 * 1024   // 250 MB per book

    @discardableResult
    public static func extractImages(from epubURL: URL, calibreID: Int) throws -> URL {
        let stdPath = epubURL.standardizedFileURL.path
        let attrs = try? FileManager.default.attributesOfItem(atPath: stdPath)
        let fileSize = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        let modTime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let fingerprintInput = "\(stdPath)|\(fileSize)|\(Int64(modTime))"
        let digest = SHA256.hash(data: Data(fingerprintInput.utf8))
        let shortHash = digest.prefix(8).map { String(format: "%02x", $0) }.joined()

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia")
            .appendingPathComponent("\(calibreID)-\(shortHash)")
        let sentinelURL = tmp.appendingPathComponent(".ambrosia-images-complete")
        if FileManager.default.fileExists(atPath: sentinelURL.path) {
            return tmp
        }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "svg", "webp", "bmp", "avif"]
        let archive = try Archive(url: epubURL, accessMode: .read)

        let tmpStandardized = tmp.standardizedFileURL.path
        var cumulativeBytes: UInt64 = 0
        for entry in archive {
            guard entry.type == .file else { continue }
            let ext = (entry.path as NSString).pathExtension.lowercased()
            guard imageExtensions.contains(ext) else { continue }
            guard entry.uncompressedSize <= maxSingleImageBytes else { continue }
            guard cumulativeBytes + entry.uncompressedSize <= maxBookImagesBytes else { break }

            // Preserve relative paths from OPF base so src= attributes resolve correctly.
            let dest = tmp.appendingPathComponent(entry.path)
            guard dest.standardizedFileURL.path.hasPrefix(tmpStandardized + "/") else { continue }
            try FileManager.default.createDirectory(
                at: dest.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: dest.path) {
                let existingSize = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.uint64Value
                    ?? entry.uncompressedSize
                cumulativeBytes += existingSize
                continue
            }
            guard let written = try extractImageEntryStreaming(
                entry,
                from: archive,
                to: dest,
                maxSingleBytes: maxSingleImageBytes,
                remainingBookBytes: maxBookImagesBytes - cumulativeBytes
            ) else {
                continue
            }
            cumulativeBytes += written
        }
        FileManager.default.createFile(atPath: sentinelURL.path, contents: Data())
        return tmp
    }

    private enum ImageExtractionLimitError: Error {
        case exceededLimit
    }

    /// Streams an image entry to disk while enforcing per-file and remaining-book byte caps
    /// on actual decompressed bytes rather than trusting ZIP header `uncompressedSize`.
    private static func extractImageEntryStreaming(
        _ entry: Entry,
        from archive: Archive,
        to destinationURL: URL,
        maxSingleBytes: UInt64,
        remainingBookBytes: UInt64
    ) throws -> UInt64? {
        let fm = FileManager.default
        let maxAllowed = min(maxSingleBytes, remainingBookBytes)
        guard fm.createFile(atPath: destinationURL.path, contents: nil) else {
            return nil
        }
        let handle = try FileHandle(forWritingTo: destinationURL)
        var writtenBytes: UInt64 = 0
        do {
            _ = try archive.extract(entry) { chunk in
                let chunkSize = UInt64(chunk.count)
                if chunkSize > maxAllowed || writtenBytes > maxAllowed - chunkSize {
                    throw ImageExtractionLimitError.exceededLimit
                }
                try handle.write(contentsOf: chunk)
                writtenBytes += chunkSize
            }
            try handle.close()
            return writtenBytes
        } catch ImageExtractionLimitError.exceededLimit {
            try? handle.close()
            try? fm.removeItem(at: destinationURL)
            return nil
        } catch {
            try? handle.close()
            try? fm.removeItem(at: destinationURL)
            throw error
        }
    }

    /// Rewrites `<img src="...">` and `<image xlink:href="...">` references to
    /// absolute `file://` URLs under `imageBaseURL`, for use in the merged
    /// multi-work document where a single relative baseURL can no longer resolve
    /// every work's images (each work has its own extracted image directory).
    /// Deliberately does not touch `<a href="...">` — in-book link resolution
    /// is handled separately by navigateToInternalLink and must keep seeing the
    /// original relative hrefs.
    ///
    /// Not private: called from EPUBParser+Rendering.swift's mergedHTML(...).
    private static let imageRewriteRegexes: [NSRegularExpression] = [
        #"(<img[^>]+src\s*=\s*")(?!file://|https?://|data:)([^"]+)(")"#,
        #"(<img[^>]+src\s*=\s*')(?!file://|https?://|data:)([^']+)(')"#,
        #"(<image[^>]+xlink:href\s*=\s*")(?!file://|https?://|data:)([^"]+)(")"#,
        #"(<image[^>]+xlink:href\s*=\s*')(?!file://|https?://|data:)([^']+)(')"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    public static func rewriteImageReferences(in html: String, imageBaseURL: URL) -> String {
        guard html.range(of: "<img", options: .caseInsensitive) != nil
                || html.range(of: "<image", options: .caseInsensitive) != nil else {
            return html
        }
        let stdBase = imageBaseURL.standardizedFileURL.path
        let basePrefix = stdBase.hasSuffix("/") ? stdBase : stdBase + "/"
        var result = html
        for regex in imageRewriteRegexes {
            let nsResult = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: nsResult.length))
            guard !matches.isEmpty else { continue }
            var rebuilt = result
            for match in matches.reversed() {
                guard match.numberOfRanges == 4,
                      let fullRange = Range(match.range(at: 0), in: rebuilt),
                      let prefixRange = Range(match.range(at: 1), in: rebuilt),
                      let pathRange = Range(match.range(at: 2), in: rebuilt),
                      let suffixRange = Range(match.range(at: 3), in: rebuilt) else { continue }
                let relPath = String(rebuilt[pathRange])
                let decodedRel = relPath.removingPercentEncoding ?? relPath
                let candidate = imageBaseURL.appendingPathComponent(decodedRel).standardizedFileURL
                guard candidate.path.hasPrefix(basePrefix) else {
                    rebuilt.replaceSubrange(fullRange, with: String(rebuilt[prefixRange]) + String(rebuilt[suffixRange]))
                    continue
                }
                rebuilt.replaceSubrange(
                    fullRange,
                    with: String(rebuilt[prefixRange]) + candidate.absoluteString + String(rebuilt[suffixRange])
                )
            }
            result = rebuilt
        }
        return result
    }

    // MARK: - TOC parsing

    /// Synthesizes a chapter list when the EPUB has no usable navigation map.
    /// The provider returns the raw XHTML for a local spine index.
    public static func synthesizedTOC(
        spine: [SpineItem],
        rawHTMLForSpineIndex: (Int) -> String?
    ) -> [TOCEntry] {
        var parsedDocuments: [Int: Document] = [:]
        var attemptedParse = Set<Int>()
        func parsedDocument(at index: Int) -> Document? {
            if attemptedParse.contains(index) { return parsedDocuments[index] }
            attemptedParse.insert(index)
            guard let raw = rawHTMLForSpineIndex(index) else { return nil }
            guard let doc = try? SwiftSoup.parse(raw) else { return nil }
            parsedDocuments[index] = doc
            return doc
        }
        func isTitleCard(at index: Int) -> Bool {
            guard let doc = parsedDocument(at: index) else { return false }
            return Self.isAO3TitleCard(doc)
        }
        func firstHeading(at index: Int) -> String? {
            guard let doc = parsedDocument(at: index),
                  let heading = try? doc.select("h1, h2, h3, h4, h5, h6").first(),
                  let text = try? heading.text() else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        var chapterNumber = 0
        var entries: [TOCEntry] = []
        for (index, item) in spine.enumerated() {
            if isTitleCard(at: index) { continue }
            let hrefLower = item.href.lowercased()
            let heading = firstHeading(at: index)
            let normalizedHeading = heading?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isAfterwordHeading = normalizedHeading.map {
                ["afterword", "notes", "end notes", "chapter end notes", "endnotes"].contains($0)
            } ?? false
            let title: String
            if index == 0 && (hrefLower.contains("preface") || hrefLower.contains("split_000") || normalizedHeading == "preface") {
                title = "Preface"
            } else if index == spine.count - 1 && (
                hrefLower.contains("afterword") || hrefLower.contains("notes")
                    || isAfterwordHeading
            ) {
                title = "Afterword"
            } else {
                chapterNumber += 1
                title = heading ?? "Chapter \(chapterNumber)"
            }
            entries.append(TOCEntry(id: item.id, title: title, spineIndex: item.index, depth: 0))
        }
        return entries
    }

    /// Resolution order: EPUB3 nav document, then EPUB2 NCX, then a synthesized
    /// one-entry-per-spine-item fallback. If a TOC entry's href cannot be matched
    /// to a spine item, that entry is dropped rather than defaulted to index 0 —
    /// a silently-wrong jump target is worse than a visibly-missing entry.
    ///
    /// Not private: called from EPUBParser.swift's parse().
    public static func parseTOC(archive: Archive, opfParser: FullOPFParser, spine: [SpineItem], opfBasePath: String) -> [TOCEntry] {
        var spineIndexByDecodedHref: [String: Int] = Dictionary(minimumCapacity: spine.count)
        for item in spine {
            let decodedHref = item.href.removingPercentEncoding ?? item.href
            if spineIndexByDecodedHref[decodedHref] == nil {
                spineIndexByDecodedHref[decodedHref] = item.index
            }
        }
        func resolvedPath(_ href: String) -> String {
            opfBasePath.isEmpty ? href : "\(opfBasePath)/\(href)"
        }
        func spineIndex(forHref href: String) -> Int? {
            let stripped = href.components(separatedBy: "#").first ?? href
            let decoded = stripped.removingPercentEncoding ?? stripped
            let resolved = resolvedPath(decoded)
            return spineIndexByDecodedHref[resolved]
        }
        var rawHTMLCache: [Int: String] = [:]
        func rawHTML(at index: Int) -> String? {
            if let cached = rawHTMLCache[index] { return cached }
            guard spine.indices.contains(index),
                  let entry = archive[spine[index].href],
                  let data = Self.extract(entry, from: archive) else { return nil }
            let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
            rawHTMLCache[index] = raw
            return raw
        }
        var titleCardCache: [Int: Bool] = [:]
        func isTitleCard(at index: Int) -> Bool {
            guard index <= 2 else { return false }
            if let cached = titleCardCache[index] { return cached }
            guard let raw = rawHTML(at: index) else { return false }
            let isTitleCard = Self.isAO3TitleCard(raw)
            titleCardCache[index] = isTitleCard
            return isTitleCard
        }
        // EPUB3 nav document
        if let navID = opfParser.manifestProperties.first(where: { _, value in
            value.split(separator: " ").map(String.init).contains("nav")
        })?.key, let navHref = opfParser.manifest[navID] {
            let navPath = resolvedPath(navHref)
            if let entry = archive[navPath], let data = Self.extract(entry, from: archive) {
                let navBasePath = (navPath as NSString).deletingLastPathComponent
                let delegate = NavTOCParser()
                let xmlParser = XMLParser(data: data)
                xmlParser.delegate = delegate
                xmlParser.parse()
                var entries: [TOCEntry] = []
                for item in delegate.entries {
                    let hrefRelativeToOPF = navBasePath.isEmpty ? item.href : "\(navBasePath)/\(item.href)"
                    // hrefRelativeToOPF may still contain "../" segments; standardize.
                    let standardized = URL(fileURLWithPath: "/\(hrefRelativeToOPF)").standardizedFileURL.path
                    let strippedForMatch = String(standardized.dropFirst())
                    let stripped = strippedForMatch.components(separatedBy: "#").first ?? strippedForMatch
                    let decoded = stripped.removingPercentEncoding ?? stripped
                    guard let idx = spineIndexByDecodedHref[decoded],
                          !isTitleCard(at: idx) else { continue }
                    let rawFrag = item.href.components(separatedBy: "#").dropFirst().first
                    let frag = (rawFrag?.isEmpty == false) ? rawFrag : nil
                    entries.append(TOCEntry(id: item.id, title: item.title, spineIndex: idx, depth: item.depth, fragment: frag))
                }
                if !entries.isEmpty { return entries }
            }
        }

        // EPUB2 NCX fallback
        if let ncxID = opfParser.manifestMediaTypes.first(where: { $0.value == "application/x-dtbncx+xml" })?.key,
           let ncxHref = opfParser.manifest[ncxID] {
            let ncxPath = resolvedPath(ncxHref)
            if let entry = archive[ncxPath], let data = Self.extract(entry, from: archive) {
                let delegate = NCXParser()
                let xmlParser = XMLParser(data: data)
                xmlParser.delegate = delegate
                xmlParser.parse()
                var entries: [TOCEntry] = []
                for item in delegate.entries {
                    guard let idx = spineIndex(forHref: item.href),
                          !isTitleCard(at: idx) else { continue }
                    let rawFrag = item.href.components(separatedBy: "#").dropFirst().first
                    let frag = (rawFrag?.isEmpty == false) ? rawFrag : nil
                    entries.append(TOCEntry(id: item.id, title: item.title, spineIndex: idx, depth: item.depth, fragment: frag))
                }
                if !entries.isEmpty { return entries }
            }
        }

        // Fallback uses headings from content spines, skips Calibre title cards,
        // and numbers only actual chapter entries.
        return synthesizedTOC(spine: spine, rawHTMLForSpineIndex: rawHTML)
    }

    private static func isAO3TitleCard(_ rawHTML: String) -> Bool {
        guard rawHTML.contains("preface"), rawHTML.contains("byline") else { return false }
        guard let doc = try? SwiftSoup.parse(rawHTML) else { return false }
        return isAO3TitleCard(doc)
    }

    private static func isAO3TitleCard(_ doc: Document) -> Bool {
        guard let title = try? doc.select("#preface h1").first(),
              let byline = try? doc.select("#preface .byline").first() else { return false }
        _ = title
        _ = byline
        if let chapters = try? doc.select("#chapters").first(),
           let chapterText = try? chapters.text(),
           !chapterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        return true
    }
}
