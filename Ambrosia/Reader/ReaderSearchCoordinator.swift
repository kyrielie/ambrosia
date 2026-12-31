// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure in-work search and literal match-counting collaborator extracted from
/// `ReaderViewController+Search.swift`.
enum ReaderSearchCoordinator {

    static func countLiteralMatches(of query: String, in text: String) -> Int {
        guard !query.isEmpty, !text.isEmpty else { return 0 }
        let nsText = text as NSString
        var count = 0
        var searchRange = NSRange(location: 0, length: nsText.length)
        while searchRange.length > 0 {
            let match = nsText.range(
                of: query,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: searchRange
            )
            guard match.location != NSNotFound, match.length > 0 else { break }
            count += 1
            let nextLocation = NSMaxRange(match)
            searchRange = NSRange(location: nextLocation, length: nsText.length - nextLocation)
        }
        return count
    }

    static func collectWorkSearchResults(
        for query: String,
        limit: Int,
        parsers: [EPUBParser],
        spineMap: SeriesSpineMap,
        cachedPlainText: [String: String],
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true
    ) -> ([BookSearchResult], [String: String]) {
        var results: [BookSearchResult] = []
        var newlyCached: [String: String] = [:]
        for (workIndex, parser) in parsers.enumerated() {
            if Task.isCancelled { return ([], newlyCached) }
            let workID = spineMap.workIDs.indices.contains(workIndex) ? spineMap.workIDs[workIndex] : workIndex
            let openedArchive = try? parser.openArchive()
            for item in parser.spine {
                if Task.isCancelled { return ([], newlyCached) }
                guard let globalIdx = spineMap.globalIndex(workIndex: workIndex, localIndex: item.index) else { continue }
                let cacheKey = "\(workID):\(item.index)"
                let text: String
                if let cached = cachedPlainText[cacheKey] {
                    text = cached
                } else {
                    let opts = EPUBParser.DOMTransformOptions(
                        isFirstSpineItem: item.index == 0,
                        removeParagraphIndents: removeParagraphIndents,
                        collapseSpacerParagraphs: collapseSpacerParagraphs,
                        ao3Order: ao3Order,
                        hideStandardAO3Afterword: hideStandardAO3Afterword,
                        showChapterCommentLinks: showChapterCommentLinks,
                        ao3Record: parser.ao3Record,
                        seriesNavigation: parser.seriesNavigation
                    )
                    if let extracted = try? parser.plainText(for: item, options: opts, archive: openedArchive) {
                        text = extracted
                        newlyCached[cacheKey] = extracted
                    } else {
                        continue
                    }
                }
                let nsText = text as NSString
                var searchRange = NSRange(location: 0, length: nsText.length)
                while searchRange.length > 0 && results.count < limit {
                    let match = nsText.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange)
                    guard match.location != NSNotFound, match.length > 0 else { break }
                    let nextLocation = NSMaxRange(match)
                    searchRange = NSRange(location: nextLocation, length: nsText.length - nextLocation)

                    let built = ReaderSearchExcerpt.make(text: text, matchRange: match)
                    results.append(BookSearchResult(
                        spineIndex: globalIdx,
                        characterOffset: match.location,
                        excerpt: built.excerpt,
                        matchRangeInExcerpt: built.matchRangeInExcerpt
                    ))
                }
                if results.count >= limit { break }
            }
            if results.count >= limit { break }
        }
        return (results, newlyCached)
    }
}
