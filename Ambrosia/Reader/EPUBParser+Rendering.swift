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
    func html(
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
    func mergedBodySections(
        ao3Record: AO3MetadataRecord? = nil,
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

    func mergedHTML(
        userCSS: String,
        ao3Record: AO3MetadataRecord? = nil,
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
    static func resolvedHTMLLang(opfLanguage: String?, ao3Language: String?) -> String {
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
    func rawXHTML(for item: SpineItem, archive: Archive) throws -> String {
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
    func plainText(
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
    static func plainText(fromXHTML raw: String, options: DOMTransformOptions? = nil) -> String {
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

    // MARK: - Sanitisation & Body extraction (package-internal for unit testing)

    /// Strip all active content and publisher CSS (link/style/style= attributes/script) using SwiftSoup,
    /// and inject userCSS before </head>. Sets window.currentSpineIndex for JS.
    static func sanitise(
        _ xhtml: String,
        userCSS: String,
        spineIndex: Int,
        isFirstSpineItem: Bool? = nil,
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true,
        ao3Record: AO3MetadataRecord? = nil,
        seriesNavigation: [AO3SeriesNavigationEntry] = []
    ) -> String {
        let effectiveFirstSpine = isFirstSpineItem ?? (spineIndex == 0)
        guard let doc = parseDocument(xhtml) else {
            return fallbackSanitise(
                xhtml,
                userCSS: userCSS,
                spineIndex: spineIndex,
                isFirstSpineItem: effectiveFirstSpine,
                removeParagraphIndents: removeParagraphIndents
            )
        }

        applyDOMTransforms(
            to: doc,
            options: DOMTransformOptions(
                isFirstSpineItem: isFirstSpineItem ?? (spineIndex == 0),
                removeParagraphIndents: removeParagraphIndents,
                collapseSpacerParagraphs: collapseSpacerParagraphs,
                ao3Order: ao3Order,
                hideStandardAO3Afterword: hideStandardAO3Afterword,
                showChapterCommentLinks: showChapterCommentLinks,
                ao3Record: ao3Record,
                seriesNavigation: seriesNavigation
            )
        )

        // Inject user CSS + spine index tracker into head
        let head = doc.head() ?? {
            let newHead = Element(Tag("head"), "")
            _ = try? doc.children().first()?.prependChild(newHead)
            return newHead
        }()

        let styleElement = Element(Tag("style"), "")
        _ = try? styleElement.appendChild(DataNode(Array(userCSS.utf8), []))
        _ = try? head.appendChild(styleElement)

        let scriptElement = Element(Tag("script"), "")
        let scriptText = "window.currentSpineIndex = \(spineIndex);"
        _ = try? scriptElement.appendChild(DataNode(Array(scriptText.utf8), []))
        _ = try? head.appendChild(scriptElement)

        if let html = try? doc.outerHtml() {
            return html
        }
        return fallbackSanitise(
            xhtml,
            userCSS: userCSS,
            spineIndex: spineIndex,
            isFirstSpineItem: effectiveFirstSpine,
            removeParagraphIndents: removeParagraphIndents
        )
    }

    /// Extracts the content between <body> and </body> tags, or the whole string if not found,
    /// after stripping publisher CSS, styles, and active content.
    static func extractBodyContent(
        from xhtml: String,
        isFirstSpineItem: Bool,
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true,
        ao3Record: AO3MetadataRecord? = nil,
        seriesNavigation: [AO3SeriesNavigationEntry] = []
    ) -> String {
        guard let doc = parseDocument(xhtml) else {
            return fallbackExtractBodyContent(
                from: xhtml,
                isFirstSpineItem: isFirstSpineItem,
                removeParagraphIndents: removeParagraphIndents
            )
        }

        applyDOMTransforms(
            to: doc,
            options: DOMTransformOptions(
                isFirstSpineItem: isFirstSpineItem,
                removeParagraphIndents: removeParagraphIndents,
                collapseSpacerParagraphs: collapseSpacerParagraphs,
                ao3Order: ao3Order,
                hideStandardAO3Afterword: hideStandardAO3Afterword,
                showChapterCommentLinks: showChapterCommentLinks,
                ao3Record: ao3Record,
                seriesNavigation: seriesNavigation
            )
        )

        if let body = doc.body() {
            return (try? body.html()) ?? ""
        }
        return (try? doc.html()) ?? ""
    }

    struct DOMTransformOptions: Sendable {
        let isFirstSpineItem: Bool
        let removeParagraphIndents: Bool
        let collapseSpacerParagraphs: Bool
        let ao3Order: AO3WorkLayoutOrder
        let hideStandardAO3Afterword: Bool
        let showChapterCommentLinks: Bool
        let ao3Record: AO3MetadataRecord?
        let seriesNavigation: [AO3SeriesNavigationEntry]

        init(
            isFirstSpineItem: Bool = false,
            removeParagraphIndents: Bool = false,
            collapseSpacerParagraphs: Bool = false,
            ao3Order: AO3WorkLayoutOrder = .ao3Web,
            hideStandardAO3Afterword: Bool = false,
            showChapterCommentLinks: Bool = true,
            ao3Record: AO3MetadataRecord? = nil,
            seriesNavigation: [AO3SeriesNavigationEntry] = []
        ) {
            self.isFirstSpineItem = isFirstSpineItem
            self.removeParagraphIndents = removeParagraphIndents
            self.collapseSpacerParagraphs = collapseSpacerParagraphs
            self.ao3Order = ao3Order
            self.hideStandardAO3Afterword = hideStandardAO3Afterword
            self.showChapterCommentLinks = showChapterCommentLinks
            self.ao3Record = ao3Record
            self.seriesNavigation = seriesNavigation
        }
    }

    /// Normalizes an AO3 chapter href (`/works/<workID>/chapters/<chapterID>`)
    /// into a canonical `#comments` URL for per-chapter comment boxes.
    static func chapterCommentURL(fromHref rawHref: String?) -> String? {
        guard let raw = rawHref?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let host = url.host,
              AO3LinkParser.isAO3Host(host) else {
            return nil
        }
        let pattern = #"/works/(\d+)/chapters/(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: url.path, range: NSRange(url.path.startIndex..., in: url.path)),
              let workRange = Range(match.range(at: 1), in: url.path),
              let chapterRange = Range(match.range(at: 2), in: url.path) else {
            return nil
        }
        let workID = url.path[workRange]
        let chapterID = url.path[chapterRange]
        return "https://archiveofourown.org/works/\(workID)/chapters/\(chapterID)?show_comments=true#comments"
    }

    /// Shared DOM cleanup and AO3 preface/afterword formatting used by both paginated and scroll rendering.
    private static func applyDOMTransforms(to doc: Document, options: DOMTransformOptions) {
        cleanDOM(
            doc,
            removeParagraphIndents: options.removeParagraphIndents,
            collapseSpacerParagraphs: options.collapseSpacerParagraphs
        )
        formatAO3AfterwordDOM(in: doc, hideStandardInvitation: options.hideStandardAO3Afterword)

        if options.isFirstSpineItem {
            normalizeNonAO3PrefaceDOM(in: doc, ao3Record: options.ao3Record, seriesNavigation: options.seriesNavigation)
            stripPrefaceHeadingDOM(in: doc)
            formatAO3PrefaceCardDOM(in: doc, order: options.ao3Order)
        } else {
            _ = replaceAO3TitlePageDOM(in: doc, order: options.ao3Order)
            if options.showChapterCommentLinks {
                injectChapterCommentBoxDOM(in: doc)
            }
        }
    }

    /// Appends a per-chapter AO3 comment box at the end of a chapter spine item
    /// when the chapter heading links to an AO3 `/works/<id>/chapters/<cid>` URL.
    private static func injectChapterCommentBoxDOM(in doc: Document) {
        guard let body = doc.body() else { return }
        if (try? body.select(".ao3-chapter-comment-box, .ao3ChapterCommentBox").first()) != nil {
            return
        }
        if (try? body.select("#preface, #afterword").first()) != nil {
            return
        }
        guard let links = try? body.select("h1 a[href], h2 a[href], h3 a[href], .heading a[href], .meta a[href]") else {
            return
        }
        var foundURL: String?
        var chapterNumber: String?
        for link in links.array() {
            guard let href = try? link.attr("href"),
                  let commentURL = chapterCommentURL(fromHref: href) else {
                continue
            }
            foundURL = commentURL
            let headingText = (try? link.parent()?.text()) ?? (try? link.text()) ?? ""
            if let numRegex = try? NSRegularExpression(pattern: #"(?i)\bchapter\s+(\d+)\b"#),
               let match = numRegex.firstMatch(in: headingText, range: NSRange(headingText.startIndex..., in: headingText)),
               let numRange = Range(match.range(at: 1), in: headingText) {
                chapterNumber = String(headingText[numRange])
            }
            break
        }
        guard let commentURL = foundURL else { return }
        let label = chapterNumber.map { "Leave a comment on Chapter \($0)" } ?? "Leave a comment on this chapter"
        let boxHTML = "<div class=\"ao3-chapter-comment-box\"><a href=\"\(xmlEscape(commentURL))\">\(xmlEscape(label))</a></div>"
        _ = try? body.append(boxHTML)
    }

    /// Normalizes non-AO3 generated EPUB frontmatter (FanFicFare, FicLab, FicHub, Nectar `dl.tags-dl`,
    /// Ambrosia `#imprint`) into the canonical `#preface` + `dl.tags` card structure.
    private static func normalizeNonAO3PrefaceDOM(
        in doc: Document,
        ao3Record: AO3MetadataRecord?,
        seriesNavigation: [AO3SeriesNavigationEntry] = []
    ) {
        // Native AO3 EPUB already has #preface with dl.tags.
        if (try? doc.select("#preface dl.tags").first()) != nil {
            return
        }

        // Nectar EPUB uses section#preface + dl.tags-dl: normalize class so AO3 CSS and card formatter apply.
        if let nectarDL = try? doc.select("#preface dl.tags-dl").first() {
            _ = try? nectarDL.addClass("tags")
            return
        }

        // Ambrosia exported imprint uses section#imprint + dl.tags: promote to #preface.
        if let imprint = try? doc.select("section#imprint").first(),
           (try? imprint.select("dl.tags").first()) != nil {
            _ = try? imprint.attr("id", "preface")
            return
        }

        guard let record = ao3Record, let body = doc.body() else { return }

        let extractedTitle = (try? doc.select("h1, h2").first()?.text())
            ?? (try? doc.title())
        let summaryHTML = (try? doc.select(".summary blockquote, .fff_summary, div.summary").first()?.html())
        let syntheticHTML = AO3PrefaceCardBuilder.buildPrefaceHTML(
            record: record,
            title: extractedTitle,
            summaryHTML: summaryHTML,
            seriesNavigation: seriesNavigation
        )

        if AO3PrefaceCardBuilder.isRecognizedNonAO3Frontmatter(in: doc) {
            _ = try? body.html(syntheticHTML)
        } else if (try? doc.select("#preface").first()) == nil {
            _ = try? body.prepend(syntheticHTML)
        }
    }

    /// Parses XHTML/HTML using SwiftSoup XML parser first, falling back to HTML parser.
    private static func parseDocument(_ xhtml: String) -> Document? {
        if let doc = try? Parser.xmlParser().parseInput(xhtml, "") {
            _ = doc.outputSettings().prettyPrint(pretty: false).syntax(syntax: .html).charset(.utf8)
            return doc
        }
        if let doc = try? Parser.htmlParser().parseInput(xhtml, "") {
            _ = doc.outputSettings().prettyPrint(pretty: false).syntax(syntax: .html).charset(.utf8)
            return doc
        }
        return nil
    }

    /// Single-pass DOM cleaning: strips stylesheet links, style blocks, inline styles, scripts,
    /// and active attributes (event handlers, javascript: URLs).
    private static func cleanDOM(_ doc: Document, removeParagraphIndents: Bool, collapseSpacerParagraphs: Bool) {
        // 1. Remove active and styling elements
        let selector = "link[rel*='stylesheet'], link[rel*='Stylesheet'], style, script, iframe, "
            + "object, embed, base, meta[http-equiv], form, noscript, template"
        if let elementsToRemove = try? doc.select(selector) {
            for el in elementsToRemove {
                _ = try? el.remove()
            }
        }

        // 2. Remove inline style attributes, event handlers, and unsafe URL schemes
        if let allElements = try? doc.getAllElements() {
            let urlAttrs: Set<String> = ["href", "src", "xlink:href", "action", "formaction", "data"]
            for el in allElements {
                if el.hasAttr("style") {
                    _ = try? el.removeAttr("style")
                }
                let tagName = el.tagName().lowercased()
                guard let attrs = el.getAttributes() else { continue }
                for attr in attrs.asList() {
                    let key = attr.getKey()
                    let lower = key.lowercased()
                    if lower.hasPrefix("on") || lower == "srcdoc" {
                        _ = try? el.removeAttr(key)
                        continue
                    }
                    if urlAttrs.contains(lower) {
                        if !isSafeURLAttributeValue(attr.getValue(), tagName: tagName, attrName: lower) {
                            _ = try? el.removeAttr(key)
                        }
                    }
                }
            }
        }

        // 3. Strip leading indentation whitespace if requested
        if removeParagraphIndents {
            stripLeadingIndentWhitespaceDOM(in: doc)
        }

        // 4. Tag blank spacer paragraphs (class only; no text is changed)
        if collapseSpacerParagraphs {
            markSpacerParagraphsDOM(in: doc)
        }
    }

    /// Styles actual end-note headings and, when requested, removes the stock
    /// Afterword title and invitation while preserving end notes and custom text.
    private static func formatAO3AfterwordDOM(in doc: Document, hideStandardInvitation: Bool) {
        guard let afterword = try? doc.select("#afterword").first() else { return }
        let stockInvitations = [
            "please drop by the archive and comment to let the creator know if you enjoyed their work",
            "please drop by the archive and comment to let the author know if you enjoyed their work"
        ]

        if let headings = try? afterword.select("h1, h2, h3, h4, h5, h6, p, .message, blockquote") {
            for heading in headings {
                guard let rawText = try? heading.text() else { continue }
                let text = rawText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let normalizedText = text.trimmingCharacters(in: CharacterSet(charactersIn: ".!? ")).lowercased()

                if ["chapter end notes", "end notes", "endnotes"].contains(normalizedText) {
                    _ = try? heading.addClass("ambrosia-afterword-endnotes-heading")
                }
                if hideStandardInvitation && normalizedText == "afterword" && heading.tagName().lowercased().hasPrefix("h") {
                    _ = try? heading.remove()
                }
                if hideStandardInvitation && stockInvitations.contains(normalizedText) {
                    _ = try? heading.remove()
                }
            }
        }

        if hideStandardInvitation {
            if let hrs = try? afterword.select("hr") {
                for hrElement in hrs {
                    let prevIsHR = (try? hrElement.previousElementSibling())?.tagName().lowercased() == "hr"
                    let isLeading = (try? hrElement.previousElementSibling()) == nil
                    let isTrailing = (try? hrElement.nextElementSibling()) == nil
                    if prevIsHR || isLeading || isTrailing {
                        _ = try? hrElement.remove()
                    }
                }
            }
            let remainingText = ((try? afterword.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if remainingText.isEmpty {
                _ = try? afterword.remove()
            }
        }
    }

    /// CSS class given to blank spacer paragraphs; the rule lives in
    /// `ReaderPreferences.css(paginated:)`.
    static let spacerParagraphClass = "ambrosia-spacer"

    private static let blankInlineWrappers: Set<String> = [
        "span", "em", "i", "strong", "b", "u", "s", "small", "sub", "sup", "font", "a"
    ]

    /// True when `element` is empty `<p></p>` or contains only whitespace-only text nodes
    /// (`&nbsp;` counts, it is category Zs), `<br>`, or inline wrappers around those.
    static func isBlankBlock(_ element: Element) -> Bool {
        let nodes = element.getChildNodes()
        if nodes.isEmpty {
            return element.tagName().lowercased() == "p"
        }
        for node in nodes {
            if let textNode = node as? TextNode {
                if !textNode.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return false
                }
            } else if let child = node as? Element {
                let tag = child.tagName().lowercased()
                if tag == "br" {
                    continue
                }
                if blankInlineWrappers.contains(tag) && isBlankInlineElement(child) {
                    continue
                }
                return false
            } else {
                return false
            }
        }
        return true
    }

    private static func isBlankInlineElement(_ element: Element) -> Bool {
        for node in element.getChildNodes() {
            if let textNode = node as? TextNode {
                if !textNode.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return false
                }
            } else if let child = node as? Element {
                let tag = child.tagName().lowercased()
                if tag == "br" {
                    continue
                }
                if blankInlineWrappers.contains(tag) && isBlankInlineElement(child) {
                    continue
                }
                return false
            } else {
                return false
            }
        }
        return true
    }

    private static let blockChildTagNames: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6",
        "blockquote", "ul", "ol", "li", "table", "hr", "section", "article"
    ]

    private static func hasBlockDescendant(_ element: Element) -> Bool {
        for child in element.children().array() {
            if blockChildTagNames.contains(child.tagName().lowercased()) {
                return true
            }
            if hasBlockDescendant(child) {
                return true
            }
        }
        return false
    }

    /// Adds `spacerParagraphClass` to every blank `<p>` and non-structural leaf spacer `<div>`.
    private static func markSpacerParagraphsDOM(in doc: Document) {
        guard let allElements = try? doc.getAllElements() else { return }
        for element in allElements.array() {
            let tag = element.tagName().lowercased()
            if tag == "p" {
                if isBlankBlock(element) {
                    _ = try? element.addClass(spacerParagraphClass)
                }
            } else if tag == "div" {
                let divID = element.id()
                if divID == "preface" || divID == "afterword" { continue }
                if element.hasClass("ambrosia-series-break") || element.hasClass("ao3-title-divider") { continue }
                guard !element.getChildNodes().isEmpty else { continue }
                if hasBlockDescendant(element) { continue }
                if isBlankBlock(element) {
                    _ = try? element.addClass(spacerParagraphClass)
                }
            }
        }
    }

    /// Characters treated as faked indentation at the start of a block: ASCII
    /// space and tab, plus the non-collapsing spaces converters use (NBSP,
    /// en space, em space, ideographic space). HTML already collapses ASCII
    /// space and tab at the start of a line, so the non-ASCII ones are what
    /// make this toggle visible.
    private static let indentWhitespace: Set<Character> = [" ", "\t", "\u{00A0}", "\u{2002}", "\u{2003}", "\u{3000}"]

    /// Strips leading indentation whitespace inside paragraph-like elements.
    /// Blank elements (whitespace and `<br>` only) are left alone so blank
    /// lines, and the spacer paragraph toggle, keep working. This deletes
    /// text, so it shifts character offsets (see docs/reader.md).
    static func stripLeadingIndentWhitespaceDOM(in doc: Document) {
        guard let elements = try? doc.select("p, div, li, h1, h2, h3, h4, h5, h6, blockquote, td, th") else { return }
        for el in elements {
            guard let firstNode = el.getChildNodes().first as? TextNode, !isBlankBlock(el) else { continue }
            let whole = firstNode.getWholeText()
            let trimmed = String(whole.drop(while: { indentWhitespace.contains($0) }))
            if trimmed.count != whole.count {
                firstNode.text(trimmed)
            }
        }
    }

    /// Strips redundant "Preface" heading from the first spine item.
    private static func stripPrefaceHeadingDOM(in doc: Document) {
        guard let headings = try? doc.select("h1, h2, h3, h4, h5, h6") else { return }
        for heading in headings {
            let text = (try? heading.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.caseInsensitiveCompare("Preface") == .orderedSame {
                _ = try? heading.remove()
            }
        }
    }

    /// Styles the AO3 preface metadata block as a card, adding .ao3-preface-card to #preface
    /// and .wide to multiline/long tag categories (Fandoms, Relationships, Characters, Tags).
    private static func formatAO3PrefaceCardDOM(
        in doc: Document,
        order: AO3WorkLayoutOrder
    ) {
        guard let preface = try? doc.select("#preface").first() else { return }
        _ = try? preface.addClass("ao3-preface-card")

        var extractedTitle: String?
        var extractedBylineHTML: String?

        if let titleEl = try? preface.select("h1, h2, h3, p.message b, p.message a").first() {
            let text = (try? titleEl.text())?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let text, !text.isEmpty { extractedTitle = text }
        }

        if let bylineEl = try? preface.select("div.byline, p.byline").first() {
            extractedBylineHTML = try? bylineEl.html()
        } else if let msg = try? preface.select("p.message").first() {
            let html = (try? msg.html()) ?? ""
            if let byRange = html.range(of: "by ", options: .caseInsensitive) {
                let rest = html[byRange.lowerBound...]
                let bylinePart = rest.components(separatedBy: "<br>").first ?? String(rest)
                extractedBylineHTML = bylinePart
            }
        }

        switch order {
        case .ao3Web:
            removePrefaceHeaderElements(from: preface)

        case .titleFirst:
            removePrefaceHeaderElements(from: preface)
            let titleText = xmlEscape(extractedTitle ?? "Work")
            let bylineHTML = extractedBylineHTML ?? ""
            let titleBlock = """
            <div class="ao3-title-page ao3-title-first-header">
                <h1 class="ao3-work-title">\(titleText)</h1>
                \(bylineHTML.isEmpty ? "" : "<div class=\"ao3-work-byline\">\(bylineHTML)</div>")
                <div class="ao3-title-divider"></div>
            </div>
            """
            _ = try? preface.before(titleBlock)

        case .ao3EPUB:
            break
        }

        guard let tags = try? doc.select("#preface dl.tags").first(),
              let dtElements = try? tags.select("dt") else { return }

        let wideLabels: Set<String> = [
            "fandom", "relationship", "relationships", "character", "characters",
            "additional tags", "freeform", "archive warning", "archive warnings",
            "warning", "warnings", "series", "collections", "collection"
        ]

        for dt in dtElements {
            let text = ((try? dt.text()) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: ":"))
                .lowercased()

            if wideLabels.contains(text) || wideLabels.contains(where: { text.hasPrefix($0) }) {
                _ = try? dt.addClass("wide")
                if let next = try? dt.nextElementSibling(), next.tagName().lowercased() == "dd" {
                    _ = try? next.addClass("wide")
                }
            }
        }
    }

    private static func removePrefaceHeaderElements(from preface: Element) {
        if let elements = try? preface.select("h1, h2, h3, h4, div.byline, p.byline, p.message, p:has(a[href*='archiveofourown.org'])") {
            for el in elements {
                _ = try? el.remove()
            }
        }
    }

    /// Replaces Calibre's raw second spine item (the AO3 title page) with a clean,
    /// styled title page matching the Reversi/Nectar layout (centered title, author byline,
    /// and formatted summary/notes blocks).
    @discardableResult
    private static func replaceAO3TitlePageDOM(
        in doc: Document,
        order: AO3WorkLayoutOrder
    ) -> Bool {
        guard let preface = try? doc.select("#preface").first(),
              let byline = try? preface.select("div.byline").first() else { return false }
        if (try? doc.select("dl.tags").first()) != nil { return false }

        // Chapter XHTML often has an h2 and uses `div.byline` for a visual
        // scene break. Requiring both title and byline inside the explicit
        // #preface container avoids replacing a chapter's entire body.
        guard let titleEl = try? preface.select("h1").first() else { return false }
        let titleText = xmlEscape((try? titleEl.text()) ?? "")
        let bylineHTML = (try? byline.html()) ?? ""

        var summaryHTML: String?
        var notesHTML: String?

        if let paragraphs = try? doc.select("p, h2, h3, h4") {
            for para in paragraphs {
                let text = ((try? para.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if text.caseInsensitiveCompare("Summary") == .orderedSame {
                    if let next = try? para.nextElementSibling(), next.tagName().lowercased() == "blockquote" {
                        summaryHTML = try? next.html()
                    }
                } else if text.caseInsensitiveCompare("Notes") == .orderedSame {
                    if let next = try? para.nextElementSibling(), next.tagName().lowercased() == "blockquote" {
                        notesHTML = try? next.html()
                    }
                }
            }
        }

        var replacement = "<div class=\"ao3-title-page\">\n"

        if order != .titleFirst {
            replacement += """
                <h1 class="ao3-work-title">\(titleText)</h1>
                <div class="ao3-work-byline">\(bylineHTML)</div>
            """
            if summaryHTML != nil || notesHTML != nil {
                replacement += "\n    <div class=\"ao3-title-divider\"></div>\n"
            }
        }

        if let summaryHTML {
            replacement += """
            <div class="ao3-work-summary">
                <h3 class="ao3-section-heading">Summary</h3>
                <blockquote class="userstuff">\(summaryHTML)</blockquote>
            </div>
            """
        }

        if let notesHTML {
            replacement += """
            <div class="ao3-work-notes">
                <h3 class="ao3-section-heading">Notes</h3>
                <blockquote class="userstuff">\(notesHTML)</blockquote>
            </div>
            """
        }

        replacement += "\n</div>"

        if let body = doc.body() {
            _ = try? body.html(replacement)
            return true
        }
        return false
    }

    /// Validates URL attribute values after stripping ASCII control characters and whitespace
    /// that HTML/WebKit URL parsers ignore before scheme resolution.
    private static func isSafeURLAttributeValue(_ raw: String, tagName: String, attrName: String) -> Bool {
        let stripped = String(raw.unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7F }).lowercased()
        if stripped.isEmpty { return true }
        // Relative URLs and fragment links have no ':' before '/', '?', or '#'.
        if let colonIdx = stripped.firstIndex(of: ":") {
            let prefix = stripped[..<colonIdx]
            let isRelative = prefix.contains("/") || prefix.contains("?") || prefix.contains("#")
            if !isRelative {
                if prefix == "http" || prefix == "https" || prefix == "mailto" {
                    return true
                }
                if prefix == "data" && tagName == "img" && attrName == "src" {
                    let allowedDataImages = [
                        "data:image/png;", "data:image/jpeg;", "data:image/jpg;",
                        "data:image/gif;", "data:image/webp;", "data:image/avif;"
                    ]
                    return allowedDataImages.contains { stripped.hasPrefix($0) }
                }
                return false
            }
        }
        return true
    }

    /// Shared regex-based cleanup applied by both paginated and scroll fallback paths.
    static func applyFallbackBodyTransforms(
        _ html: String,
        isFirstSpineItem: Bool,
        removeParagraphIndents: Bool
    ) -> String {
        var result = html
        if removeParagraphIndents {
            result = result.replacingOccurrences(
                of: "(?i)(<(?:p|div|li|h[1-6]|blockquote|td|th)[^>]*>)[ \\t\u{00A0}\u{2002}\u{2003}\u{3000}]+",
                with: "$1",
                options: .regularExpression
            )
        }
        if isFirstSpineItem {
            result = stripPrefaceHeading(result)
        }
        return result
    }

    /// Fail-closed fallback when SwiftSoup parsing fails on severely malformed markup.
    /// Never passes untrusted raw HTML into WKWebView via regex sanitisation.
    static func fallbackSanitise(
        _ xhtml: String,
        userCSS: String,
        spineIndex: Int,
        isFirstSpineItem: Bool,
        removeParagraphIndents: Bool
    ) -> String {
        _ = xhtml
        _ = isFirstSpineItem
        _ = removeParagraphIndents
        let notice = "This chapter could not be safely rendered because its HTML markup is malformed."
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
        \(userCSS)
        </style>
        <script>window.currentSpineIndex = \(spineIndex);</script>
        </head>
        <body>
        <p class="ambrosia-fallback-notice">\(notice)</p>
        </body>
        </html>
        """
    }

    /// Fallback body extraction using regular expressions if SwiftSoup parsing fails.
    private static func fallbackExtractBodyContent(
        from xhtml: String,
        isFirstSpineItem: Bool,
        removeParagraphIndents: Bool
    ) -> String {
        let html = fallbackSanitise(
            xhtml,
            userCSS: "",
            spineIndex: 0,
            isFirstSpineItem: isFirstSpineItem,
            removeParagraphIndents: removeParagraphIndents
        )
        if let bodyStart = html.range(of: "<body", options: .caseInsensitive),
           let bodyTagEnd = html[bodyStart.lowerBound...].range(of: ">"),
           let bodyClose  = html.range(of: "</body>", options: .caseInsensitive) {
            return String(html[bodyTagEnd.upperBound..<bodyClose.lowerBound])
        }
        return html
    }

    /// Strips a redundant "Preface" heading (AO3 uses <h2 class="toc-heading">
    /// in practice, but the level varies; match h1-h6 with a backreference so
    /// only the matching close tag is eaten). Shared by fallbackExtractBodyContent
    /// and html(for:) so there is a single copy of this regex.
    private static func stripPrefaceHeading(_ html: String) -> String {
        html.replacingOccurrences(
            of: #"<(h[1-6])[^>]*>\s*[Pp]reface\s*</\1>"#,
            with: "", options: .regularExpression)
    }

    /// Builds the end-of-book AO3 endmatter: work URL, comment link, series links.
    /// Appended after the last spine item when an AO3MetadataRecord is available.
    static func buildAO3Endmatter(
        record: AO3MetadataRecord,
        workURL: String,
        seriesNavigation: [AO3SeriesNavigationEntry] = []
    ) -> String {
        var lines: [String] = ["<section class=\"ao3-endmatter\">"]
        let escapedWorkURL = xmlEscape(workURL)
        let escapedCommentsURL = xmlEscape("\(workURL)?show_comments=true#comments")
        lines.append("<p><a href=\"\(escapedWorkURL)\">Read on AO3</a> • <a href=\"\(escapedCommentsURL)\">Comment On AO3</a></p>")

        if !seriesNavigation.isEmpty {
            lines.append(AO3PrefaceCardBuilder.buildSeriesNavigationHTML(entries: seriesNavigation))
        } else {
            for entry in record.series {
                guard let ao3ID = entry.ao3ID else { continue }
                let seriesURL = xmlEscape("https://archiveofourown.org/series/\(ao3ID)")
                let seriesName = xmlEscape(entry.name)
                lines.append("<p>Part \(entry.index) of <a href=\"\(seriesURL)\">\(seriesName)</a></p>")
            }
        }

        lines.append("</section>")
        return lines.joined(separator: "\n")
    }

    /// Strips all HTML tags, returning raw text content only.
    /// Used for UTF-16 offset arithmetic — must match JS TreeWalker text-node iteration.
    private static func stripAllTags(from html: String) -> String {
        html.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    }
}
