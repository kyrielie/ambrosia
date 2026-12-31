import Foundation
import OSLog
@preconcurrency import SwiftSoup
@preconcurrency import ZIPFoundation

// MARK: - EPUBParser rendering (html/mergedHTML/plainText)
//
// Split out of EPUBParser.swift to stay under SwiftLint's file_length limit.
// See EPUBParser.swift for the core type and its shared archive helpers
// (openArchive(), extract(_:from:)) that the methods below call into.
extension EPUBParser {
    private static let renderLogger = Logger(subsystem: "com.kyrielie.ambrosia", category: "EPUBRendering")

    // MARK: - html(for:userCSS:)

    /// Returns sanitised HTML for a single spine item, with publisher CSS stripped
    /// and userCSS injected before </head>.
    /// - Parameter globalSpineIndex: The value written into `window.currentSpineIndex`
    ///   (via `sanitise`). Defaults to `item.index` (this work's own local
    ///   index), matching prior single-book behavior exactly. A multi-work
    ///   series read passes the series-wide global index instead (see
    ///   `GlobalSpineRef`), so `window.currentSpineIndex` agrees with the
    ///   globally-unique `data-spine-index` values scroll mode's merged HTML
    ///   already emits — required so JS-side spine resolution (annotation
    ///   capture, link navigation) is consistent between paginated and
    ///   scroll mode. This does not affect `item.index`, which still governs
    ///   this work's own preface/endmatter checks below.
    /// - Parameter removeParagraphIndents: When true, strips leading space/tab
    ///   runs at the start of paragraph-like elements' text. Publisher CSS is
    ///   already stripped unconditionally by `sanitise`, so a CSS-only
    ///   `text-indent: 0` override (as the in-app reader stylesheet used to
    ///   rely on) has nothing left to override here — this handles the case
    ///   CSS never could: books that fake first-line indentation with literal
    ///   whitespace characters in the text itself.
    /// - Parameter collapseSpacerParagraphs: When true, blank `<p>` elements
    ///   (whitespace, `&nbsp;` or `<br>` only) get the `ambrosia-spacer`
    ///   class; the user stylesheet collapses them to zero height. Text is
    ///   not modified, so character offsets do not change.
    public func html(
        for item: SpineItem,
        userCSS: String,
        globalSpineIndex: Int? = nil,
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true,
        archive preopenedArchive: Archive? = nil
    ) throws -> String {
        let archive = try preopenedArchive ?? openArchive()
        guard let entry = archive[item.href],
              let data  = Self.extract(entry, from: archive)
        else { throw EPUBError.missingSpineItem(item.href) }

        let raw = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        var html = Self.sanitise(
            raw,
            userCSS: userCSS,
            spineIndex: globalSpineIndex ?? item.index,
            isFirstSpineItem: item.index == 0,
            removeParagraphIndents: removeParagraphIndents,
            collapseSpacerParagraphs: collapseSpacerParagraphs,
            ao3Order: ao3Order,
            hideStandardAO3Afterword: hideStandardAO3Afterword,
            showChapterCommentLinks: showChapterCommentLinks,
            ao3Record: ao3Record,
            seriesNavigation: seriesNavigation
        )

        // Append AO3 endmatter on the last spine item, when available.
        if item.index == spine.count - 1,
           let record = ao3Record, let workURL = record.storyURL {
            let endmatter = Self.buildAO3Endmatter(
                record: record,
                workURL: workURL,
                seriesNavigation: seriesNavigation
            )
            if let bodyClose = html.range(of: "</body>", options: .caseInsensitive) {
                html.insert(contentsOf: endmatter, at: bodyClose.lowerBound)
            } else {
                html += endmatter
            }
        }

        return html
    }

    // MARK: - mergedHTML(userCSS:)

    /// Returns a single HTML document concatenating all spine items.
    /// Each item's <body> content is wrapped in a <section> with a
    /// data-spine-index attribute for JS reference. userCSS is injected once.
    /// - Parameter spineIndexOffset: Added to each item's own `index` when emitting
    ///   `data-spine-index`. Single-book reads always pass 0, so `data-spine-index`
    ///   matches `item.index` exactly as before. Multi-work series reads pass the
    ///   running count of spine items already emitted by prior works, so the merged
    ///   document's `data-spine-index` values are unique across the whole series
    ///   rather than colliding at each work's own 0-based index. This does not
    ///   change `item.index` itself or anything keyed off it internally (e.g.
    ///   `isFirstSpineItem`); it only affects the attribute written into the HTML,
    ///   which is what JS position/annotation code reads.
    /// - Parameter removeParagraphIndents: See `html(for:removeParagraphIndents:)`
    ///   — same literal-whitespace stripping, applied here so both the
    ///   scroll-mode reader and the RSS/JSON feed server (which both call
    ///   this via `mergedHTML`) respect the preference identically. Feeds
    ///   previously ignored it entirely, since it was only ever expressed as
    ///   reader CSS that never reached feed output.
    /// - Parameter collapseSpacerParagraphs: See `html(for:collapseSpacerParagraphs:)`.
    ///   The feed server does not pass it: feed consumers do not receive the
    ///   reader stylesheet, so the class would have no effect there.
    /// Returns just the concatenated body sections and optional AO3 endmatter
    /// without wrapping in an outer `<!DOCTYPE html><html><head><style>...` frame.
    /// Used by multi-work series loading so the whole series is wrapped in a single document.
    public func mergedBodySections(
        ao3Record: EPUBWorkMetadata? = nil,
        spineIndexOffset: Int = 0,
        imageBaseOverride: URL? = nil,
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true
    ) throws -> String {
        let archive = try openArchive()

        // 1. Read entries sequentially from archive (ZIP archive access is thread-confined)
        struct SpinePayload {
            let index: Int
            let id: String
            let rawHTML: String
        }

        var payloads: [SpinePayload] = []
        payloads.reserveCapacity(spine.count)

        for item in spine {
            guard let entry = archive[item.href],
                  let data  = Self.extract(entry, from: archive)
            else {
                Self.renderLogger.warning("Skipping unreadable or missing spine item \(item.href, privacy: .public)")
                continue
            }

            let raw = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
                ?? ""
            payloads.append(SpinePayload(index: item.index, id: item.id, rawHTML: raw))
        }

        // 2. Parallel SwiftSoup sanitization and extraction across multi-core CPU pool
        let count = payloads.count
        let resolvedSeriesNav = seriesNavigation
        var bodyChunks: [String]
        let renderSection: @Sendable (SpinePayload) -> String = { payload in
            var bodyContent = Self.extractBodyContent(
                from: payload.rawHTML,
                isFirstSpineItem: payload.index == 0,
                removeParagraphIndents: removeParagraphIndents,
                collapseSpacerParagraphs: collapseSpacerParagraphs,
                ao3Order: ao3Order,
                hideStandardAO3Afterword: hideStandardAO3Afterword,
                showChapterCommentLinks: showChapterCommentLinks,
                ao3Record: ao3Record,
                seriesNavigation: resolvedSeriesNav
            )
            if let imageBase = imageBaseOverride {
                bodyContent = Self.rewriteImageReferences(in: bodyContent, imageBaseURL: imageBase)
            }
            let globalSpineIndex = payload.index + spineIndexOffset
            let escapedID = xmlEscape(payload.id)
            return """
            <section data-spine-index="\(globalSpineIndex)" data-spine-id="\(escapedID)">
            \(bodyContent)
            </section>
            """
        }

        if count <= 1 {
            bodyChunks = payloads.map(renderSection)
        } else {
            let payloadsSnapshot = payloads
            nonisolated(unsafe) let buffer = UnsafeMutableBufferPointer<String>.allocate(capacity: count)
            buffer.initialize(repeating: "")
            defer {
                buffer.deinitialize()
                buffer.deallocate()
            }
            DispatchQueue.concurrentPerform(iterations: count) { index in
                buffer[index] = renderSection(payloadsSnapshot[index])
            }
            bodyChunks = Array(buffer)
        }

        if let record = ao3Record, let workURL = record.storyURL {
            bodyChunks.append(Self.buildAO3Endmatter(
                record: record,
                workURL: workURL,
                seriesNavigation: resolvedSeriesNav
            ))
        }

        return bodyChunks.joined(separator: "\n")
    }

    public func mergedHTML(
        userCSS: String,
        ao3Record: EPUBWorkMetadata? = nil,
        spineIndexOffset: Int = 0,
        imageBaseOverride: URL? = nil,
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true
    ) throws -> String {
        let merged = try mergedBodySections(
            ao3Record: ao3Record,
            spineIndexOffset: spineIndexOffset,
            imageBaseOverride: imageBaseOverride,
            removeParagraphIndents: removeParagraphIndents,
            collapseSpacerParagraphs: collapseSpacerParagraphs,
            ao3Order: ao3Order,
            hideStandardAO3Afterword: hideStandardAO3Afterword,
            showChapterCommentLinks: showChapterCommentLinks
        )

        // Build a full document with a valid lang attribute so WebKit loads
        // the appropriate hyphenation dictionary when justification is enabled.
        let htmlLang = Self.resolvedHTMLLang(opfLanguage: opfLanguage, ao3Language: ao3Record?.language)
        let html = """
        <!DOCTYPE html>
        <html lang="\(htmlLang)">
        <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
        \(userCSS)
        </style>
        </head>
        <body>
        \(merged)
        </body>
        </html>
        """
        return html
    }

    /// Resolves a normalized BCP-47 language tag for `<html lang="...">` from
    /// OPF `dc:language` or AO3 language metadata, falling back to `"en"`.
    public static func resolvedHTMLLang(opfLanguage: String?, ao3Language: String?) -> String {
        let candidates = [opfLanguage, ao3Language]
        let namedMap: [String: String] = [
            "english": "en",
            "french": "fr",
            "fran\u{00E7}ais": "fr",
            "spanish": "es",
            "espa\u{00F1}ol": "es",
            "german": "de",
            "deutsch": "de",
            "italian": "it",
            "italiano": "it",
            "portuguese": "pt",
            "portugu\u{00EA}s": "pt",
            "russian": "ru",
            "japanese": "ja",
            "chinese": "zh",
            "korean": "ko",
            "polish": "pl",
            "polski": "pl",
            "dutch": "nl",
            "nederlands": "nl",
            "swedish": "sv",
            "svenska": "sv"
        ]
        for raw in candidates {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else { continue }
            let lowered = trimmed.lowercased()
            if let mapped = namedMap[lowered] {
                return mapped
            }
            let normalized = trimmed.replacingOccurrences(of: "_", with: "-")
            if normalized.range(of: #"^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$"#, options: .regularExpression) != nil {
                return normalized
            }
        }
        return "en"
    }

    // MARK: - plainText(for:)

    /// Raw, unsanitised XHTML of a spine item, read from an archive the caller already
    /// opened. For metadata extraction only: it skips `sanitise`, which rewrites the
    /// preface and title page for display (removing `p.message`, headings and the
    /// `div.byline` wrapper depending on the AO3 layout preference). The reader keeps
    /// using `html(for:)`.
    public func rawXHTML(for item: SpineItem, archive: Archive) throws -> String {
        guard let entry = archive[item.href],
              let data  = Self.extract(entry, from: archive)
        else { throw EPUBError.missingSpineItem(item.href) }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
    }

    /// Returns the plain text (no HTML tags) of a spine item.
    /// Character lengths are UTF-16 code units, matching the JS TreeWalker
    /// counting convention in PaginationJS and HighlightBridge.
    /// Pass `options` to apply the same rendered DOM transforms used by
    /// `sanitise` / `extractBodyContent` so UTF-16 offsets stay aligned (Invariant 5).
    public func plainText(
        for item: SpineItem,
        options: DOMTransformOptions? = nil,
        archive preopenedArchive: Archive? = nil
    ) throws -> String {
        let archive = try preopenedArchive ?? openArchive()
        guard let entry = archive[item.href],
              let data  = Self.extract(entry, from: archive)
        else { throw EPUBError.missingSpineItem(item.href) }

        let raw = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        return Self.plainText(fromXHTML: raw, options: options)
    }

    /// Extracts UTF-16-aligned plain text from raw XHTML using optional rendered DOM transforms.
    public static func plainText(fromXHTML raw: String, options: DOMTransformOptions? = nil) -> String {
        guard let doc = Self.parseDocument(raw) else {
            return Self.stripAllTags(from: raw)
        }
        if let options {
            Self.applyDOMTransforms(to: doc, options: options)
        } else {
            Self.cleanDOM(doc, removeParagraphIndents: false, collapseSpacerParagraphs: false)
        }
        guard let body = doc.body() else { return "" }
        var parts: [String] = []
        func collectTextNodes(_ node: Node) {
            if let textNode = node as? TextNode {
                parts.append(textNode.getWholeText())
                return
            }
            for child in node.getChildNodes() {
                collectTextNodes(child)
            }
        }
        collectTextNodes(body)
        return parts.joined()
    }
}
