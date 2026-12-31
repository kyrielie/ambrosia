// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Parsed destination for an Archive of Our Own URL.
public enum AO3LinkDestination: Equatable, Sendable {
    case work(id: String, chapterID: String?)
    case series(id: String)
    case tag(name: String)
    case author(name: String)
    case collection(name: String)
}

/// Centralized AO3 URL parser and tag-URL encoder modeled on Nectar's `AO3Link`.
public enum AO3LinkParser {

    public static let recognizedHosts: Set<String> = [
        "archiveofourown.org",
        "www.archiveofourown.org",
        "download.archiveofourown.org",
        "insecure.archiveofourown.org",
        "secure.archiveofourown.org",
        "ao3.org",
        "www.ao3.org",
        "archiveofourown.com",
        "www.archiveofourown.com",
        "archiveofourown.net",
        "www.archiveofourown.net",
        "archiveofourown.gay",
        "www.archiveofourown.gay",
        "archive.transformativeworks.org",
        "www.archive.transformativeworks.org",
        "104.153.64.122",
        "208.85.241.152",
        "208.85.241.157"
    ]

    public static func isAO3Host(_ host: String) -> Bool {
        recognizedHosts.contains(host.lowercased())
    }

    public static func isAO3URL(_ url: URL) -> Bool {
        guard let host = url.host else { return false }
        return isAO3Host(host)
    }

    /// Parses an AO3 URL into an in-app routable destination.
    /// Returns `nil` for non-AO3 hosts, explicit comment links (`#comments` / `show_comments=true`),
    /// or unrecognized AO3 paths.
    public static func parse(_ url: URL) -> AO3LinkDestination? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              isAO3Host(host) else {
            return nil
        }

        if let fragment = url.fragment?.lowercased(),
           fragment == "comments" || fragment == "add_comment" || fragment.hasPrefix("comment_") {
            return nil
        }
        if let query = url.query?.lowercased(),
           query.contains("show_comments=true") || query.contains("add_comment") {
            return nil
        }

        let rawSegments = url.path
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }
        guard rawSegments.count >= 2 else { return nil }
        if rawSegments.contains(where: { $0.lowercased() == "comments" }) {
            return nil
        }

        let first = rawSegments[0].lowercased()

        // /works/<id> or /works/<id>/chapters/<cid>
        if first == "works" {
            guard let workID = leadingASCIIID(rawSegments[1]) else { return nil }
            var chapterID: String?
            if rawSegments.count >= 4, rawSegments[2].lowercased() == "chapters" {
                chapterID = leadingASCIIID(rawSegments[3])
            }
            return .work(id: workID, chapterID: chapterID)
        }

        // /collections/<name>/works/<id> or /collections/<name>
        if first == "collections" {
            if rawSegments.count >= 4, rawSegments[2].lowercased() == "works",
               let workID = leadingASCIIID(rawSegments[3]) {
                var chapterID: String?
                if rawSegments.count >= 6, rawSegments[4].lowercased() == "chapters" {
                    chapterID = leadingASCIIID(rawSegments[5])
                }
                return .work(id: workID, chapterID: chapterID)
            }
            let decoded = rawSegments[1].removingPercentEncoding ?? rawSegments[1]
            return decoded.isEmpty ? nil : .collection(name: decoded)
        }

        // /series/<id>
        if first == "series" {
            guard let seriesID = leadingASCIIID(rawSegments[1]) else { return nil }
            return .series(id: seriesID)
        }

        // /tags/<encoded> or /tags/<encoded>/works
        if first == "tags" {
            let decoded = decodeAO3TagSegment(rawSegments[1])
            return decoded.isEmpty ? nil : .tag(name: decoded)
        }

        // /users/<name> or /users/<name>/works or /users/<name>/pseuds/<pseud>
        if first == "users" {
            let rawName: String
            if rawSegments.count >= 4, rawSegments[2].lowercased() == "pseuds" {
                rawName = rawSegments[3]
            } else {
                rawName = rawSegments[1]
            }
            let decoded = (rawName.removingPercentEncoding ?? rawName)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return decoded.isEmpty ? nil : .author(name: decoded)
        }

        return nil
    }

    /// Encodes a canonical AO3 tag name into its standard AO3 tag works URL.
    public static func tagURL(for tag: String) -> URL? {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var encoded = trimmed.replacingOccurrences(of: "/", with: "*s*")
        encoded = encoded.replacingOccurrences(of: "&", with: "*a*")
        encoded = encoded.replacingOccurrences(of: ".", with: "*d*")
        encoded = encoded.replacingOccurrences(of: "?", with: "*q*")
        encoded = encoded.replacingOccurrences(of: "#", with: "*h*")
        let percentEncoded = encoded.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? encoded
        return URL(string: "https://archiveofourown.org/tags/\(percentEncoded)/works")
    }

    public static func collectionURL(for collection: String) -> URL? {
        let percentEncoded = collection.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? collection
        return URL(string: "https://archiveofourown.org/collections/\(percentEncoded)")
    }

    /// Decodes AO3's path escaping (`*s*`, `*a*`, `*d*`, `*q*`, `*h*`) and percent-encoding.
    public static func decodeAO3TagSegment(_ segment: String) -> String {
        let percentDecoded = segment.removingPercentEncoding ?? segment
        return percentDecoded
            .replacingOccurrences(of: "*s*", with: "/")
            .replacingOccurrences(of: "*a*", with: "&")
            .replacingOccurrences(of: "*d*", with: ".")
            .replacingOccurrences(of: "*q*", with: "?")
            .replacingOccurrences(of: "*h*", with: "#")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func workURL(id: String, chapterID: String? = nil) -> URL? {
        guard let cleanID = leadingASCIIID(id) else { return nil }
        if let chapterID, let cleanChapter = leadingASCIIID(chapterID) {
            return URL(string: "https://archiveofourown.org/works/\(cleanID)/chapters/\(cleanChapter)")
        }
        return URL(string: "https://archiveofourown.org/works/\(cleanID)")
    }

    public static func workURLString(id: String, chapterID: String? = nil) -> String? {
        workURL(id: id, chapterID: chapterID)?.absoluteString
    }

    public static func seriesURL(id: String) -> URL? {
        guard let cleanID = leadingASCIIID(id) else { return nil }
        return URL(string: "https://archiveofourown.org/series/\(cleanID)")
    }

    public static func seriesURLString(id: String) -> String? {
        seriesURL(id: id)?.absoluteString
    }

    /// Selects the preferred local Calibre book ID for an AO3 work ID.
    /// Returns `nil` when the work matches `currentCalibreID` (so "Read on AO3"
    /// on the currently open work passes through to the external browser) or
    /// when no local copy exists. Prefers non-duplicate-loser IDs deterministically.
    public static func preferredLocalCalibreID(
        forWorkID workID: String,
        currentCalibreID: Int?,
        workIDMap: [Int: String],
        duplicateLosers: Set<Int>
    ) -> Int? {
        if let currentCalibreID, workIDMap[currentCalibreID] == workID {
            return nil
        }
        let matchingIDs = workIDMap.compactMap { calibreID, storedID in
            storedID == workID ? calibreID : nil
        }.sorted()
        return matchingIDs.first(where: { !duplicateLosers.contains($0) }) ?? matchingIDs.first
    }

    private static func leadingASCIIID(_ segment: String) -> String? {
        let digits = segment.prefix { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? nil : String(digits)
    }
}
