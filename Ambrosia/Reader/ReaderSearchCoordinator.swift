// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure in-work search, snippet parsing, literal match counting, and
/// jump/highlight JS builders extracted from `ReaderViewController+Search.swift`.
enum ReaderSearchCoordinator {

    static func extractSnippetTerm(snippetText: String, fallbackQuery: String?) -> String {
        let cleanSnippet = snippetText.replacingOccurrences(of: "\u{1D}", with: "")
        let components = snippetText.components(separatedBy: "\u{1D}")
        let matchedTerm = components.count >= 3 ? components[1] : ""
        return !matchedTerm.isEmpty ? matchedTerm : (fallbackQuery ?? cleanSnippet)
    }

    static func normalizedSnippetFraction(approximatePercent: Double) -> Double {
        let normalizedPct = approximatePercent > 1.0 ? approximatePercent / 100.0 : approximatePercent
        return min(max(normalizedPct, 0.0), 1.0)
    }

    static func targetSpineIndex(forFraction fraction: Double, totalSpines: Int) -> Int {
        let clampedTotal = max(1, totalSpines)
        let clampedFraction = min(max(fraction, 0.0), 1.0)
        return min(clampedTotal - 1, max(0, Int((Double(clampedTotal) * clampedFraction).rounded(.down))))
    }

    static func paginatedPassageJumpScript(offset: Int, length: Int, anchorLiteral: String) -> String {
        """
        if (window.ambrosiaNavigateToOffset) { window.ambrosiaNavigateToOffset(\(offset)); }
        if (window.ambrosiaGlowPassage) { window.ambrosiaGlowPassage(\(offset), \(length), \(anchorLiteral)); }
        """
    }

    static func scrollPassageGlowScript(
        offset: Int,
        length: Int,
        anchorLiteral: String,
        spineIndex: Int
    ) -> String {
        """
        if (window.ambrosiaGlowPassage) { window.ambrosiaGlowPassage(\(offset), \(length), \(anchorLiteral), \(spineIndex)); }
        """
    }

    static func paginatedAnnotationJumpScript(offset: Int) -> String {
        """
        if (window.ambrosiaNavigateToOffset) { window.ambrosiaNavigateToOffset(\(offset)); }
        if (window.ambrosiaHighlight) { window.ambrosiaHighlight(\(offset)); }
        """
    }

    static func scrollToCharOffsetScript(
        offset: Int,
        workCalibreID: Int? = nil,
        spineIndex: Int? = nil
    ) -> String {
        let workRootJS: String
        if let spineIndex {
            workRootJS = "document.querySelector('section[data-spine-index=\"\(spineIndex)\"]') || document.body"
        } else if let workCalibreID {
            workRootJS = "document.querySelector('[data-work-calibre-id=\"\(workCalibreID)\"]') || document.body"
        } else {
            workRootJS = "document.body"
        }
        return """
        (function() {
            var target = \(offset);
            var workRoot = \(workRootJS);
            var nodes;
            if (window.ambrosiaAnnotationEngine && window.ambrosiaAnnotationEngine.buildTextIndex) {
                nodes = window.ambrosiaAnnotationEngine.buildTextIndex(workRoot).nodes;
            } else {
                nodes = [];
                var walker = document.createTreeWalker(workRoot, NodeFilter.SHOW_TEXT, null);
                var wNode;
                while ((wNode = walker.nextNode()) !== null) nodes.push(wNode);
            }
            var remaining = target;
            for (var i = 0; i < nodes.length; i++) {
                var node = nodes[i];
                if (remaining <= node.length) {
                    var range = document.createRange();
                    range.setStart(node, remaining);
                    range.collapse(true);
                    var marker = document.createElement('span');
                    marker.style.cssText = 'display:inline;font-size:0;line-height:0;';
                    range.insertNode(marker);
                    var rect = marker.getBoundingClientRect();
                    var y = rect.top + window.scrollY - 80;
                    marker.parentNode.removeChild(marker);
                    window.scrollTo({ top: Math.max(0, y), behavior: 'smooth' });
                    return;
                }
                remaining -= node.length;
            }
        })();
        """
    }

    static func highlightCharOffsetScript(offset: Int, spineIndex: Int? = nil) -> String {
        let spineLiteral = spineIndex.map(String.init) ?? "null"
        return "if (window.ambrosiaHighlight) window.ambrosiaHighlight(\(offset), \(spineLiteral));"
    }

    static let snapFoundSelectionToColumnScript = """
    (function() {
        var sel = window.getSelection();
        if (!sel || sel.rangeCount === 0) return -1;
        var rect = sel.getRangeAt(0).getBoundingClientRect();
        var docX = rect.left + window.scrollX;
        return window._colAndGap > 0 ? Math.max(0, Math.floor(docX / window._colAndGap)) : -1;
    })()
    """

    static func literalMatchCountScript(query: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [query]),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return """
        (() => {
            const query = \(json)[0].toLocaleLowerCase();
            if (!query) return 0;
            const text = (document.body ? document.body.textContent : document.documentElement.textContent || '').toLocaleLowerCase();
            let count = 0;
            let index = 0;
            while ((index = text.indexOf(query, index)) !== -1) {
                count += 1;
                index += Math.max(query.length, 1);
            }
            return count;
        })();
        """
    }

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

enum ReaderSearchExcerpt {
    static func make(text: String, matchRange: NSRange) -> (excerpt: String, matchRangeInExcerpt: NSRange) {
        let nsText = text as NSString
        guard matchRange.location != NSNotFound, NSMaxRange(matchRange) <= nsText.length else {
            return ("", NSRange(location: NSNotFound, length: 0))
        }

        var before = max(0, matchRange.location - 26)
        if before > 0 {
            let searchLimit = min(matchRange.location, before + 10)
            var snapped = before
            while snapped < searchLimit {
                let scalar = nsText.character(at: snapped)
                if let uni = UnicodeScalar(scalar), CharacterSet.whitespacesAndNewlines.contains(uni) {
                    snapped += 1
                    break
                }
                snapped += 1
            }
            if snapped < matchRange.location {
                before = snapped
            }
        }

        var after = min(nsText.length, NSMaxRange(matchRange) + 60)
        if after < nsText.length {
            let searchLimit = max(NSMaxRange(matchRange), after - 10)
            var snapped = after
            while snapped > searchLimit {
                let scalar = nsText.character(at: snapped - 1)
                if let uni = UnicodeScalar(scalar), CharacterSet.whitespacesAndNewlines.contains(uni) {
                    snapped -= 1
                    break
                }
                snapped -= 1
            }
            if snapped > NSMaxRange(matchRange) {
                after = snapped
            }
        }

        let prefixRaw = nsText.substring(with: NSRange(location: before, length: matchRange.location - before))
        let matchRaw = nsText.substring(with: matchRange)
        let suffixRaw = nsText.substring(with: NSRange(location: NSMaxRange(matchRange), length: after - NSMaxRange(matchRange)))

        func collapseSpaces(_ text: String) -> String {
            text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        }

        var normalizedPrefix = collapseSpaces(prefixRaw)
        normalizedPrefix = normalizedPrefix.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression)
        if before > 0 {
            normalizedPrefix = "…" + normalizedPrefix
        }

        let normalizedMatch = collapseSpaces(matchRaw)
        var normalizedSuffix = collapseSpaces(suffixRaw)
        normalizedSuffix = normalizedSuffix.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        if after < nsText.length {
            normalizedSuffix += "…"
        }

        let finalExcerpt = normalizedPrefix + normalizedMatch + normalizedSuffix
        let matchLoc = (normalizedPrefix as NSString).length
        let matchLen = (normalizedMatch as NSString).length
        return (finalExcerpt, NSRange(location: matchLoc, length: matchLen))
    }
}
