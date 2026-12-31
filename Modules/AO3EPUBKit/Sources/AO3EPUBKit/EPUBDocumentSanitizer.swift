import Foundation
import OSLog
@preconcurrency import SwiftSoup

// MARK: - EPUBDocumentSanitizer (DOM stripping, AO3 transforms & fallback sanitization)
extension EPUBParser {

    // MARK: - Sanitisation & Body extraction (package-internal for unit testing)

    /// Strip all active content and publisher CSS (link/style/style= attributes/script) using SwiftSoup,
    /// and inject userCSS before </head>. Sets window.currentSpineIndex for JS.
    public static func sanitise(
        _ xhtml: String,
        userCSS: String,
        spineIndex: Int,
        isFirstSpineItem: Bool? = nil,
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true,
        ao3Record: EPUBWorkMetadata? = nil,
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
    public static func extractBodyContent(
        from xhtml: String,
        isFirstSpineItem: Bool,
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true,
        ao3Record: EPUBWorkMetadata? = nil,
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

    public struct DOMTransformOptions: Sendable {
        public let isFirstSpineItem: Bool
        public let removeParagraphIndents: Bool
        public let collapseSpacerParagraphs: Bool
        public let ao3Order: AO3WorkLayoutOrder
        public let hideStandardAO3Afterword: Bool
        public let showChapterCommentLinks: Bool
        public let ao3Record: EPUBWorkMetadata?
        public let seriesNavigation: [AO3SeriesNavigationEntry]

        public init(
            isFirstSpineItem: Bool = false,
            removeParagraphIndents: Bool = false,
            collapseSpacerParagraphs: Bool = false,
            ao3Order: AO3WorkLayoutOrder = .ao3Web,
            hideStandardAO3Afterword: Bool = false,
            showChapterCommentLinks: Bool = true,
            ao3Record: EPUBWorkMetadata? = nil,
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
    public static func chapterCommentURL(fromHref rawHref: String?) -> String? {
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
    public static func applyDOMTransforms(to doc: Document, options: DOMTransformOptions) {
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
        ao3Record: EPUBWorkMetadata?,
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
    public static func parseDocument(_ xhtml: String) -> Document? {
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
    public static func cleanDOM(_ doc: Document, removeParagraphIndents: Bool, collapseSpacerParagraphs: Bool) {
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
    public static let spacerParagraphClass = "ambrosia-spacer"

    private static let blankInlineWrappers: Set<String> = [
        "span", "em", "i", "strong", "b", "u", "s", "small", "sub", "sup", "font", "a"
    ]

    /// True when `element` is empty `<p></p>` or contains only whitespace-only text nodes
    /// (`&nbsp;` counts, it is category Zs), `<br>`, or inline wrappers around those.
    public static func isBlankBlock(_ element: Element) -> Bool {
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
    public static func stripLeadingIndentWhitespaceDOM(in doc: Document) {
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
    public static func applyFallbackBodyTransforms(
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
    public static func fallbackSanitise(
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
    /// Appended after the last spine item when an EPUBWorkMetadata is available.
    public static func buildAO3Endmatter(
        record: EPUBWorkMetadata,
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
    public static func stripAllTags(from html: String) -> String {
        html.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    }
}
