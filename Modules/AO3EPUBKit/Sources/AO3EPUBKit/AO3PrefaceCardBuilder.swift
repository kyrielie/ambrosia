// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SwiftSoup

/// Synthesizes canonical AO3-style `#preface` HTML cards from `EPUBWorkMetadata`
/// so non-AO3 generated EPUBs (FanFicFare, FicLab, FicHub, Nectar, Calibre) render
/// identically to native AO3 EPUBs in the reader, with clickable AO3 tag links.
public enum AO3PrefaceCardBuilder {

    public static func isRecognizedNonAO3Frontmatter(in doc: Document) -> Bool {
        let selectors = [
            "body.fff_titlepage",
            "table.fff_table",
            "body.fl-summary",
            "table.fl-metadata",
            "div.fl-frontmatter",
            "a[href*='fichub.net']",
            "dl.tags-dl",
            "div.stats-block",
            "section#imprint"
        ]
        return selectors.contains { selector in
            (try? doc.select(selector).first()) != nil
        }
    }

    public static func buildPrefaceHTML(
        record: EPUBWorkMetadata,
        title: String?,
        summaryHTML: String? = nil,
        seriesNavigation: [AO3SeriesNavigationEntry] = []
    ) -> String {
        var rows: [String] = []

        if let rating = record.rating, !rating.isEmpty {
            rows.append(tagRow(label: "Rating", tags: [rating], isWide: false))
        }
        if !record.warnings.isEmpty {
            rows.append(tagRow(label: "Archive Warning", tags: record.warnings, isWide: true))
        }
        if !record.categories.isEmpty {
            rows.append(tagRow(label: "Category", tags: record.categories, isWide: false))
        }
        if !record.fandoms.isEmpty {
            rows.append(tagRow(label: "Fandom", tags: record.fandoms, isWide: true))
        }
        if !record.relationships.isEmpty {
            rows.append(tagRow(label: "Relationships", tags: record.relationships, isWide: true))
        }
        if !record.characters.isEmpty {
            rows.append(tagRow(label: "Characters", tags: record.characters, isWide: true))
        }
        if !record.additionalTags.isEmpty {
            rows.append(tagRow(label: "Additional Tags", tags: record.additionalTags, isWide: true))
        }
        if let language = record.language, !language.isEmpty {
            rows.append("<dt>Language:</dt><dd>\(xmlEscape(language))</dd>")
        }
        if !seriesNavigation.isEmpty {
            let navHTML = buildSeriesNavigationHTML(entries: seriesNavigation)
            rows.append("<dt class=\"wide\">Series:</dt><dd class=\"wide\">\(navHTML)</dd>")
        } else if !record.series.isEmpty {
            let seriesItems = record.series.map { entry -> String in
                let escapedName = xmlEscape(entry.name)
                if let ao3ID = entry.ao3ID, !ao3ID.isEmpty {
                    let href = xmlEscape("https://archiveofourown.org/series/\(ao3ID)")
                    return "Part \(entry.index) of <a href=\"\(href)\">\(escapedName)</a>"
                }
                return "Part \(entry.index) of \(escapedName)"
            }
            rows.append("<dt class=\"wide\">Series:</dt><dd class=\"wide\">\(seriesItems.joined(separator: ", "))</dd>")
        }
        if !record.ao3Collections.isEmpty {
            let links = record.ao3Collections.map { col -> String in
                let escaped = xmlEscape(col)
                if let url = AO3LinkParser.collectionURL(for: col) {
                    return "<a href=\"\(xmlEscape(url.absoluteString))\">\(escaped)</a>"
                }
                return escaped
            }
            rows.append("<dt class=\"wide\">Collections:</dt><dd class=\"wide\">\(links.joined(separator: ", "))</dd>")
        }

        let statsLine = buildStatsText(from: record)
        if !statsLine.isEmpty {
            rows.append("<dt>Stats:</dt><dd>\(xmlEscape(statsLine))</dd>")
        }

        var parts: [String] = ["<div id=\"preface\" class=\"ao3-preface-card\">"]
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("<h1>\(xmlEscape(title.trimmingCharacters(in: .whitespacesAndNewlines)))</h1>")
        }
        let byline = buildBylineHTML(authors: record.authors)
        if !byline.isEmpty {
            parts.append("<div class=\"byline\">by \(byline)</div>")
        }
        if !rows.isEmpty {
            parts.append("<dl class=\"tags\">\n\(rows.joined(separator: "\n"))\n</dl>")
        }
        if let summaryHTML, !summaryHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("<div class=\"summary\"><p>Summary</p><blockquote class=\"userstuff\">\(summaryHTML)</blockquote></div>")
        }
        parts.append("</div>")
        return parts.joined(separator: "\n")
    }

    private static func tagRow(label: String, tags: [String], isWide: Bool) -> String {
        let links = tags.map { tag -> String in
            let escaped = xmlEscape(tag)
            if let url = AO3LinkParser.tagURL(for: tag) {
                return "<a href=\"\(xmlEscape(url.absoluteString))\">\(escaped)</a>"
            }
            return escaped
        }.joined(separator: ", ")
        let cls = isWide ? " class=\"wide\"" : ""
        return "<dt\(cls)>\(xmlEscape(label)):</dt><dd\(cls)>\(links)</dd>"
    }

    private static func buildBylineHTML(authors: [EPUBAuthorEntry]) -> String {
        authors.map { author -> String in
            let display = author.pseud ?? author.username
            let escapedDisplay = xmlEscape(display)
            let trimmedUser = author.username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedUser.isEmpty,
               trimmedUser.lowercased() != "anonymous",
               trimmedUser.lowercased() != "orphan_account",
               let encodedUser = trimmedUser.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
                let href = xmlEscape("https://archiveofourown.org/users/\(encodedUser)/works")
                return "<a rel=\"author\" href=\"\(href)\">\(escapedDisplay)</a>"
            }
            return escapedDisplay
        }.joined(separator: ", ")
    }

    private static func buildStatsText(from record: EPUBWorkMetadata) -> String {
        var items: [String] = []
        if let published = record.publishedDate, !published.isEmpty {
            items.append("Published: \(published)")
        }
        if let updated = record.updatedDate, !updated.isEmpty {
            let label = record.isComplete ? "Completed" : "Updated"
            items.append("\(label): \(updated)")
        }
        if let words = record.wordCount {
            items.append("Words: \(words.formatted(.number))")
        }
        if let current = record.chapterCurrent {
            let total = record.chapterTotal.map(String.init) ?? "?"
            items.append("Chapters: \(current)/\(total)")
        }
        return items.joined(separator: "  ")
    }

    /// Renders per-series inline navigation rows (`Previous` / `Part N of Series` / `Next`)
    /// shared by both the AO3 Preface Card and the end-of-work Endmatter section.
    public static func buildSeriesNavigationHTML(
        entries: [AO3SeriesNavigationEntry],
        bookLinkBuilder: (AO3SeriesAdjacentWork) -> String = { "ambrosia://book/\($0.calibreID)" }
    ) -> String {
        guard !entries.isEmpty else { return "" }
        let rows = entries.map { entry -> String in
            var segments: [String] = []
            if let prev = entry.previousWork {
                let prevTitle = xmlEscape(prev.title)
                segments.append(
                    "<a class=\"ao3-series-nav-link\" href=\"\(xmlEscape(bookLinkBuilder(prev)))\" "
                    + "title=\"\(prevTitle)\">&larr; Previous (Part \(prev.partIndex))</a>"
                )
            }
            let escapedName = xmlEscape(entry.seriesName)
            let centerText: String
            if let ao3ID = entry.ao3SeriesID, !ao3ID.isEmpty,
               let url = AO3LinkParser.seriesURL(id: ao3ID) {
                centerText = "Part \(entry.currentPartIndex) of <a href=\"\(xmlEscape(url.absoluteString))\">\(escapedName)</a>"
            } else {
                centerText = "Part \(entry.currentPartIndex) of \(escapedName)"
            }
            segments.append("<span class=\"ao3-series-nav-center\">\(centerText)</span>")
            if let next = entry.nextWork {
                let nextTitle = xmlEscape(next.title)
                segments.append(
                    "<a class=\"ao3-series-nav-link\" href=\"\(xmlEscape(bookLinkBuilder(next)))\" "
                    + "title=\"\(nextTitle)\">Next (Part \(next.partIndex)) &rarr;</a>"
                )
            }
            return "<div class=\"ao3-series-nav-row\">\(segments.joined(separator: " &middot; "))</div>"
        }
        return "<div class=\"ao3-series-nav\">\(rows.joined(separator: "\n"))</div>"
    }
}
