// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure CSV and AO3 link-list export builders for Library Health reports.
enum LibraryHealthExportBuilder {

    static func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    static func formatISODate(_ date: Date?) -> String {
        guard let date else { return "" }
        return date.formatted(
            Date.ISO8601FormatStyle(timeZone: TimeZone(secondsFromGMT: 0) ?? .gmt)
                .year()
                .month()
                .day()
        )
    }

    static func formatYearsSince(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let seconds = max(0, now.timeIntervalSince(date))
        let years = seconds / (365.25 * 86_400)
        return String(format: "%.1f", years)
    }

    static func gapTypeLabel(for report: SeriesGapReport) -> String {
        let minPresent = report.presentIndices.min() ?? 1
        let hasPrefix = report.missingIndices.contains { $0 < minPresent }
        let hasInfix = report.missingIndices.contains { $0 > minPresent }
        if hasPrefix && hasInfix { return "prefix_and_infix" }
        if hasPrefix { return "prefix" }
        return "infix"
    }

    static func buildStaleWIPsCSV(items: [StaleWIPItem], now: Date = Date()) -> String {
        var lines: [String] = [
            "title,authors,work_id,work_url,series_name,series_url,chapters_current,"
                + "chapters_total,word_count,ao3_updated,years_since_update,date_added,"
                + "missing_metadata_fields,started_or_read_later,skipped"
        ]
        for item in items {
            let workID = item.workID ?? ""
            let workURL = workID.isEmpty ? "" : "https://archiveofourown.org/works/\(workID)"
            let primarySeries = item.seriesEntries.first
            let seriesName = primarySeries?.name ?? ""
            let seriesURL: String
            if let sid = primarySeries?.ao3ID, !sid.isEmpty {
                seriesURL = "https://archiveofourown.org/series/\(sid)"
            } else {
                seriesURL = ""
            }
            let updatedRef = item.updatedDate ?? item.publishedDate
            let fields: [String] = [
                csvEscape(item.title),
                csvEscape(item.authors.joined(separator: "; ")),
                csvEscape(workID),
                csvEscape(workURL),
                csvEscape(seriesName),
                csvEscape(seriesURL),
                item.chapterCurrent.map(String.init) ?? "",
                item.chapterTotal.map(String.init) ?? "",
                item.wordCount.map(String.init) ?? "",
                formatISODate(updatedRef),
                formatYearsSince(updatedRef, now: now),
                formatISODate(item.dateAdded),
                String(item.missingMetadataFieldCount),
                (item.isReadLater || item.readPercent > 0) ? "true" : "false",
                item.isSkipped ? "true" : "false"
            ]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func buildStaleWIPsSeriesLinks(items: [StaleWIPItem]) -> (header: String, lines: [String], uniqueCount: Int) {
        var seenSeriesIDs: Set<String> = []
        var lines: [String] = []
        for item in items {
            for entry in item.seriesEntries {
                guard let sid = entry.ao3ID, !sid.isEmpty, !seenSeriesIDs.contains(sid) else { continue }
                seenSeriesIDs.insert(sid)
                let updatedText = formatISODate(item.updatedDate ?? item.publishedDate)
                let suffix = updatedText.isEmpty ? "" : ", updated \(updatedText)"
                lines.append("# \(entry.name) (from \(item.title)\(suffix))")
                lines.append("https://archiveofourown.org/series/\(sid)")
            }
        }
        let header = "# Stale WIPs Series Listing Links (\(seenSeriesIDs.count) unique series)"
        return (header, lines, seenSeriesIDs.count)
    }

    static func buildSeriesGapsCSV(
        reports: [SeriesGapReport],
        gapExportMetaByKey: [String: SeriesGapExportMeta],
        now: Date = Date()
    ) -> String {
        var lines: [String] = [
            "series_name,authors,ao3_series_id,series_url,gap_type,local_parts_count,"
                + "expected_parts_count,missing_count,missing_parts,latest_ao3_updated,"
                + "years_since_update,latest_date_added,total_words"
        ]
        for report in reports {
            let sid = report.ao3SeriesID ?? ""
            let seriesURL = sid.isEmpty ? "" : "https://archiveofourown.org/series/\(sid)"
            let meta = gapExportMetaByKey[report.seriesKey]
            let fallbackWords = report.items.compactMap(\.wordCount).reduce(0, +)
            let totalWords = meta?.totalWords ?? fallbackWords
            let missingParts = report.missingIndices.map(String.init).joined(separator: ";")
            let fields: [String] = [
                csvEscape(report.seriesName),
                csvEscape(report.authors.joined(separator: "; ")),
                csvEscape(sid),
                csvEscape(seriesURL),
                gapTypeLabel(for: report),
                String(report.presentIndices.count),
                String(report.totalKnownParts),
                String(report.missingIndices.count),
                csvEscape(missingParts),
                formatISODate(meta?.latestUpdatedDate),
                formatYearsSince(meta?.latestUpdatedDate, now: now),
                formatISODate(meta?.latestDateAdded),
                String(totalWords)
            ]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func buildSequelChecksCSV(items: [SequelCheckSeriesItem], now: Date = Date()) -> String {
        var lines: [String] = [
            "series_name,authors,ao3_series_id,series_url,local_parts,latest_title,"
                + "latest_work_id,latest_ao3_updated,years_since_update,finished_reading,latest_complete"
        ]
        for item in items {
            let seriesURL = item.ao3SeriesID.isEmpty ? "" : "https://archiveofourown.org/series/\(item.ao3SeriesID)"
            let latestWorkID = item.presentWorkIDs.last ?? ""
            let fields: [String] = [
                csvEscape(item.seriesName),
                csvEscape(item.authors.joined(separator: "; ")),
                csvEscape(item.ao3SeriesID),
                csvEscape(seriesURL),
                String(item.presentCount),
                csvEscape(item.latestTitle),
                csvEscape(latestWorkID),
                formatISODate(item.latestUpdatedDate),
                formatYearsSince(item.latestUpdatedDate, now: now),
                item.isFinishedReading ? "true" : "false",
                item.isLatestComplete ? "true" : "false"
            ]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
