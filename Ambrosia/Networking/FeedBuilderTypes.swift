import Foundation
import SwiftSoup

/// Pair of a Calibre book, its associated AO3 metadata (if any), and its series cache entries.
typealias FeedBookPair = (book: CalibreBook, ao3: AO3MetadataRecord?, seriesEntries: [SeriesCacheEntry])

/// Controls whether a feed embeds inline book HTML (`full`) or omits bodies (`summary`).
enum FeedBodyMode: String, Sendable {
    case full
    case summary

    static func parse(_ rawValue: String?) -> FeedBodyMode {
        guard let raw = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return .full
        }
        return raw == "summary" ? .summary : .full
    }
}

/// Computes a fast deterministic file fingerprint for an EPUB on disk.
enum FeedContentFingerprint {
    static func compute(for epubURL: URL?) -> String? {
        guard let epubURL,
              let values = try? epubURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let mtime = values.contentModificationDate,
              let fileSize = values.fileSize else {
            return nil
        }
        return "v1:\(Int(mtime.timeIntervalSince1970)):\(fileSize)"
    }
}

/// Strips non-semantic HTML bloat for `mode=full` feeds while preserving semantic
/// prose markup (`<p>`, `<em>`, `<strong>`, `<h2>`, `<blockquote>`, `<hr>`).
enum FeedHTMLSanitizer {
    private static let forbiddenTags: Set<String> = [
        "script", "style", "iframe", "object", "embed", "svg", "form", "base", "meta", "link"
    ]
    private static let safeURLSchemes: Set<String> = ["http", "https", "mailto"]

    static func stripBloat(_ html: String) -> String {
        guard !html.isEmpty else { return html }
        guard let doc = try? SwiftSoup.parseBodyFragment(html),
              let body = doc.body() else {
            return ""
        }
        doc.outputSettings().prettyPrint(pretty: false)
        if let allElements = try? body.getAllElements().array() {
            for el in allElements {
                if el === body { continue }
                let tag = el.tagName().lowercased()
                if forbiddenTags.contains(tag) {
                    try? el.remove()
                    continue
                }
                if tag == "img",
                   let src = try? el.attr("src").trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   src.hasPrefix("data:image/") {
                    try? el.remove()
                    continue
                }
                if let attrs = el.getAttributes() {
                    for attr in attrs.asList() {
                        let key = attr.getKey()
                        let lowerKey = key.lowercased()
                        if lowerKey.hasPrefix("on") || lowerKey == "style" || lowerKey == "class"
                            || lowerKey == "id" || lowerKey == "srcdoc" || lowerKey == "formaction" {
                            _ = try? el.removeAttr(key)
                            continue
                        }
                        if lowerKey == "href" || lowerKey == "src" || lowerKey == "xlink:href" {
                            let val = attr.getValue().trimmingCharacters(in: .whitespacesAndNewlines)
                            if let colonIdx = val.firstIndex(of: ":") {
                                let scheme = val[..<colonIdx].lowercased()
                                if scheme.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }),
                                   !safeURLSchemes.contains(scheme) {
                                    _ = try? el.removeAttr(key)
                                }
                            }
                        }
                    }
                }
            }
        }
        return (try? body.html()) ?? ""
    }
}

/// Order-preserving dedup for feed metadata arrays (fandoms, relationships,
/// characters, warnings, categories, freeform tags). Used across all feed formats
/// so every metadata array field goes through the same pass.
func dedupPreservingOrder(_ values: [String]) -> [String] {
    var seen = Set<String>()
    return values.filter { seen.insert($0).inserted }
}

/// Date formatting utilities shared across RSS, JSON Feed, and OPDS generation.
enum FeedDateFormatter {
    /// Calibre's null-pubdate sentinel: 2000-12-31 00:00:00 UTC.
    static let calibrePubdateSentinel: Date = {
        var components = DateComponents()
        components.year = 2000; components.month = 12; components.day = 31
        components.hour = 0; components.minute = 0; components.second = 0
        components.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: components) ?? .distantPast
    }()

    private final class LockedDateFormatters: @unchecked Sendable {
        private let lock = NSLock()
        private let fallbackDateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            return formatter
        }()
        private let rfc822Formatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            return formatter
        }()

        func parseFallbackDate(_ value: String) -> Date? {
            lock.lock()
            defer { lock.unlock() }
            return fallbackDateFormatter.date(from: value)
        }

        func formatRFC822(_ date: Date) -> String {
            lock.lock()
            defer { lock.unlock() }
            return rfc822Formatter.string(from: date)
        }
    }

    private static let dateFormatters = LockedDateFormatters()

    /// Tries ISO 8601 with fractional seconds, then without, then a bare
    /// yyyy-MM-dd date.
    static func parseFlexibleDate(_ isoString: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(isoString) {
            return date
        }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(isoString) {
            return date
        }
        return dateFormatters.parseFallbackDate(isoString)
    }

    static func rfc822Date(from isoString: String) -> String {
        rfc822Date(from: parseFlexibleDate(isoString) ?? Date.distantPast)
    }

    static func rfc822Date(from date: Date) -> String {
        dateFormatters.formatRFC822(date)
    }

    static func iso8601DateString(from isoString: String) -> String {
        iso8601DateString(from: parseFlexibleDate(isoString) ?? Date.distantPast)
    }

    static func iso8601DateString(from date: Date) -> String {
        date.formatted(.iso8601)
    }
}

/// The `series_cache` row to treat as "the series this book is" for read-state
/// identity purposes on pre-existing Calibre EPUB-merge books.
func anthologySeriesEntry(for book: CalibreBook, seriesEntries: [SeriesCacheEntry]) -> SeriesCacheEntry? {
    guard book.isDescriptionAnthology else { return nil }
    let sorted = seriesEntries.sorted { $0.seriesIndex < $1.seriesIndex }
    if sorted.count > 1 {
        #if DEBUG
        AmbrosiaLog.debug("[LocalFeedServer] anthology book \(book.id) has \(sorted.count) series_cache rows; using \(sorted[0].seriesName)")
        #endif
    }
    return sorted.first
}
