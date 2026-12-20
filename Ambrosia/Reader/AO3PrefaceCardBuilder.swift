// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SwiftSoup

/// Synthesizes canonical AO3-style `#preface` HTML cards from `AO3MetadataRecord`
/// so non-AO3 generated EPUBs (FanFicFare, FicLab, FicHub, Nectar, Calibre) render
/// identically to native AO3 EPUBs in the reader, with clickable AO3 tag links.
enum AO3PrefaceCardBuilder {

    static func isRecognizedNonAO3Frontmatter(in doc: Document) -> Bool {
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
        for selector in selectors {
            if let match = try? doc.select(selector).first(), match != nil {
                return true
            }
        }
        return false
    }

    static func buildPrefaceHTML(
        record: AO3MetadataRecord,
        title: String?,
        summaryHTML: String? = nil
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
            rows.append(tagRow(label: "Relationship", tags: record.relationships, isWide: true))
        }
        if !record.characters.isEmpty {
            rows.append(tagRow(label: "Character", tags: record.characters, isWide: true))
        }
        if !record.additionalTags.isEmpty {
            rows.append(tagRow(label: "Additional Tags", tags: record.additionalTags, isWide: true))
        }
        if let language = record.language, !language.isEmpty {
            rows.append("<dt>Language:</dt><dd>\(xmlEscape(language))</dd>")
        }
        if !record.series.isEmpty {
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

    private static func buildBylineHTML(authors: [AO3AuthorEntry]) -> String {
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

    private static func buildStatsText(from record: AO3MetadataRecord) -> String {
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
}
