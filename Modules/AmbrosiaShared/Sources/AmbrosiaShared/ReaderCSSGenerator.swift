// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Which optional rules `ReaderCSSGenerator.stylesheet(for:paginated:)` emits
/// into a built document.
///
/// The stylesheet only writes `p { text-align }` and `p { text-indent }` when
/// the preference is non-default (`customAlignment`, `customIndent`). The live
/// cosmetic update path can only rewrite `:root` variables, so toggling either
/// gate requires a full document reload while changing values within the same
/// gate stays on the live path.
public struct ReaderCSSRuleGate: Equatable, Sendable {
    public var customAlignment: Bool
    public var customIndent: Bool

    public init(customAlignment: Bool, customIndent: Bool) {
        self.customAlignment = customAlignment
        self.customIndent = customIndent
    }
}

/// Pure, immutable value snapshot of all resolved reader styling inputs needed
/// to generate CSS variables, the full reader stylesheet, and paginated column
/// layout CSS without touching `AppKit` or `ReaderPreferences`.
public struct ReaderStyleSnapshot: Equatable, Sendable {
    public var fontFamily: String
    public var fontSize: Int
    public var lineHeight: Double
    public var paragraphSpacing: Double
    public var textAlignmentCSS: String
    public var usesCustomAlignment: Bool
    public var usesAutoHyphens: Bool
    public var paragraphIndent: Double?
    public var paddingH: Int
    public var paddingV: Int
    public var maxWidth: Int
    public var allowReaderLinkClicks: Bool
    public var readerBackgroundColor: String
    public var readerTextColor: String
    public var fallbackBackgroundColor: String
    public var fallbackTextColor: String
    public var prefaceBorderColor: String
    public var prefaceBackgroundColor: String
    public var prefaceLabelColor: String
    public var highlightYellow: String
    public var highlightRed: String
    public var highlightGreen: String
    public var highlightBlue: String
    public var highlightPurple: String
    public var highlightOpacity: String
    public var colsPerScreen: Int

    public init(
        fontFamily: String,
        fontSize: Int,
        lineHeight: Double,
        paragraphSpacing: Double,
        textAlignmentCSS: String,
        usesCustomAlignment: Bool,
        usesAutoHyphens: Bool,
        paragraphIndent: Double?,
        paddingH: Int,
        paddingV: Int,
        maxWidth: Int,
        allowReaderLinkClicks: Bool,
        readerBackgroundColor: String,
        readerTextColor: String,
        fallbackBackgroundColor: String,
        fallbackTextColor: String,
        prefaceBorderColor: String,
        prefaceBackgroundColor: String,
        prefaceLabelColor: String,
        highlightYellow: String,
        highlightRed: String,
        highlightGreen: String,
        highlightBlue: String,
        highlightPurple: String,
        highlightOpacity: String,
        colsPerScreen: Int
    ) {
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.lineHeight = lineHeight
        self.paragraphSpacing = paragraphSpacing
        self.textAlignmentCSS = textAlignmentCSS
        self.usesCustomAlignment = usesCustomAlignment
        self.usesAutoHyphens = usesAutoHyphens
        self.paragraphIndent = paragraphIndent
        self.paddingH = paddingH
        self.paddingV = paddingV
        self.maxWidth = maxWidth
        self.allowReaderLinkClicks = allowReaderLinkClicks
        self.readerBackgroundColor = readerBackgroundColor
        self.readerTextColor = readerTextColor
        self.fallbackBackgroundColor = fallbackBackgroundColor
        self.fallbackTextColor = fallbackTextColor
        self.prefaceBorderColor = prefaceBorderColor
        self.prefaceBackgroundColor = prefaceBackgroundColor
        self.prefaceLabelColor = prefaceLabelColor
        self.highlightYellow = highlightYellow
        self.highlightRed = highlightRed
        self.highlightGreen = highlightGreen
        self.highlightBlue = highlightBlue
        self.highlightPurple = highlightPurple
        self.highlightOpacity = highlightOpacity
        self.colsPerScreen = colsPerScreen
    }

    public var cssRuleGate: ReaderCSSRuleGate {
        ReaderCSSRuleGate(
            customAlignment: usesCustomAlignment,
            customIndent: paragraphIndent != nil
        )
    }
}

/// Pure, hostless CSS generator for Ambrosia's WebKit reader.
public enum ReaderCSSGenerator {

    /// Emits just the contents of the `:root { ... }` block (no braces) for
    /// cosmetic CSS custom properties updated live via `<style id="ambrosia-vars">`.
    public static func variableDeclarations(for style: ReaderStyleSnapshot) -> String {
        let paragraphIndentVar = style.paragraphIndent.map { "--ambrosia-paragraph-indent: \($0)em;" } ?? ""
        let safeFontFamily = sanitizedCSSFontFamily(style.fontFamily)
        let safeBg = sanitizedCSSColor(style.readerBackgroundColor, fallback: style.fallbackBackgroundColor)
        let safeText = sanitizedCSSColor(style.readerTextColor, fallback: style.fallbackTextColor)
        return """
        --ambrosia-font-family: \(safeFontFamily);
        --ambrosia-font-size: \(style.fontSize)px;
        --ambrosia-line-height: \(style.lineHeight);
        --ambrosia-paragraph-spacing: \(style.paragraphSpacing)em;
        --ambrosia-bg: \(safeBg);
        --ambrosia-text: \(safeText);
        --ambrosia-text-align: \(style.textAlignmentCSS);
        --ambrosia-hyphens: \(style.usesAutoHyphens ? "auto" : "manual");
        \(paragraphIndentVar)
        --ambrosia-padding-h: \(style.paddingH)px;
        --ambrosia-padding-v: \(style.paddingV)px;
        --ambrosia-max-width: \(style.maxWidth)px;
        --ambrosia-link-pointer-events: \(style.allowReaderLinkClicks ? "auto" : "none");
        --ao3-preface-border-color: \(style.prefaceBorderColor);
        --ao3-preface-background-color: \(style.prefaceBackgroundColor);
        --ao3-preface-text-color: \(style.readerTextColor);
        --ao3-preface-label-color: \(style.prefaceLabelColor);
        --ambrosia-hl-yellow: \(style.highlightYellow);
        --ambrosia-hl-red: \(style.highlightRed);
        --ambrosia-hl-green: \(style.highlightGreen);
        --ambrosia-hl-blue: \(style.highlightBlue);
        --ambrosia-hl-purple: \(style.highlightPurple);
        --ambrosia-hl-opacity: \(style.highlightOpacity);
        """
    }

    /// Generates the full reader stylesheet.
    /// - Parameters:
    ///   - style: Resolved reader styling snapshot.
    ///   - paginated: When true, omits body padding because paginated mode
    ///     applies its own page-margin padding via `paginatedColumnCSS`.
    public static func stylesheet(for style: ReaderStyleSnapshot, paginated: Bool) -> String { // swiftlint:disable:this function_body_length
        let bodyPadding = paginated ? "0" : "var(--ambrosia-padding-v) var(--ambrosia-padding-h)"
        let textAlignRule = style.usesCustomAlignment
            ? "text-align: var(--ambrosia-text-align); -webkit-text-align: var(--ambrosia-text-align); text-justify: inter-word;"
            : ""
        let textIndentRule = style.paragraphIndent != nil
            ? "text-indent: var(--ambrosia-paragraph-indent);"
            : ""
        let declarations = variableDeclarations(for: style)
        return """
        /* === Ambrosia user preferences === */
        :root {
            \(declarations)
        }
        html, body {
            background-color: var(--ambrosia-bg);
            color: var(--ambrosia-text);
        }
        body {
            font-family: var(--ambrosia-font-family);
            font-size: var(--ambrosia-font-size);
            line-height: var(--ambrosia-line-height);
            max-width: var(--ambrosia-max-width);
            margin: 0 auto;
            padding: \(bodyPadding);
            -webkit-font-smoothing: antialiased;
            word-wrap: break-word;
        }
        img  { max-width: 100%; height: auto; display: block; margin: 1em auto; }
        p {
            margin-top: 0;
            margin-bottom: var(--ambrosia-paragraph-spacing);
            text-wrap: pretty;
            hanging-punctuation: first allow-end last;
            -webkit-hyphens: var(--ambrosia-hyphens);
            hyphens: var(--ambrosia-hyphens);
            -webkit-hyphenate-limit-before: 3;
            -webkit-hyphenate-limit-after: 3;
            -webkit-hyphenate-limit-lines: 2;
            hyphenate-limit-chars: 6 3 3;
            \(textAlignRule)
            \(textIndentRule)
        }
        p.ambrosia-spacer, div.ambrosia-spacer {
            margin-top: 0 !important;
            margin-bottom: 0 !important;
            padding-top: 0 !important;
            padding-bottom: 0 !important;
            height: 0 !important;
            min-height: 0 !important;
            line-height: 0 !important;
            font-size: 0 !important;
            overflow: hidden !important;
        }
        a    { color: inherit; text-decoration: underline; pointer-events: var(--ambrosia-link-pointer-events); cursor: pointer; }
        em, i { font-style: italic; }
        strong, b { font-weight: bold; }
        h1, h2, h3, h4, h5, h6 { font-weight: bold; margin: 1em 0 0.5em; line-height: 1.2; }
        mark.ambrosia-highlight {
            background-color: color-mix(in srgb,
                var(--ambrosia-hl-yellow, #FFCC00) var(--ambrosia-hl-opacity, 72%),
                var(--ambrosia-hl-surface, var(--ambrosia-bg))
            );
            color: inherit;
            border-radius: 0.15em;
            padding: min(0.1em, max(0em, (var(--ambrosia-line-height, 1.4) - 1.2) * 0.5em)) 0;
            -webkit-box-decoration-break: clone;
            box-decoration-break: clone;
            line-height: inherit;
            cursor: pointer;
        }
        mark.ambrosia-highlight[data-annotation-color="yellow"] {
            background-color: color-mix(in srgb,
                var(--ambrosia-hl-yellow, #FFCC00) var(--ambrosia-hl-opacity, 72%),
                var(--ambrosia-hl-surface, var(--ambrosia-bg))
            );
        }
        mark.ambrosia-highlight[data-annotation-color="red"] {
            background-color: color-mix(in srgb,
                var(--ambrosia-hl-red, #FF3B30) var(--ambrosia-hl-opacity, 72%),
                var(--ambrosia-hl-surface, var(--ambrosia-bg))
            );
        }
        mark.ambrosia-highlight[data-annotation-color="green"] {
            background-color: color-mix(in srgb,
                var(--ambrosia-hl-green, #34C759) var(--ambrosia-hl-opacity, 72%),
                var(--ambrosia-hl-surface, var(--ambrosia-bg))
            );
        }
        mark.ambrosia-highlight[data-annotation-color="blue"] {
            background-color: color-mix(in srgb,
                var(--ambrosia-hl-blue, #007AFF) var(--ambrosia-hl-opacity, 72%),
                var(--ambrosia-hl-surface, var(--ambrosia-bg))
            );
        }
        mark.ambrosia-highlight[data-annotation-color="purple"] {
            background-color: color-mix(in srgb,
                var(--ambrosia-hl-purple, #AF52DE) var(--ambrosia-hl-opacity, 72%),
                var(--ambrosia-hl-surface, var(--ambrosia-bg))
            );
        }
        mark.ambrosia-highlight[data-overlap="underline"] {
            background-color: transparent !important;
            padding: 0;
            text-decoration: underline;
            text-decoration-thickness: 2px;
            text-underline-offset: 2px;
            text-decoration-color: var(--ambrosia-hl-yellow, #FFCC00);
        }
        mark.ambrosia-highlight[data-overlap="underline"][data-annotation-color="red"] {
            text-decoration-color: var(--ambrosia-hl-red, #FF3B30);
        }
        mark.ambrosia-highlight[data-overlap="underline"][data-annotation-color="green"] {
            text-decoration-color: var(--ambrosia-hl-green, #34C759);
        }
        mark.ambrosia-highlight[data-overlap="underline"][data-annotation-color="blue"] {
            text-decoration-color: var(--ambrosia-hl-blue, #007AFF);
        }
        mark.ambrosia-highlight[data-overlap="underline"][data-annotation-color="purple"] {
            text-decoration-color: var(--ambrosia-hl-purple, #AF52DE);
        }
        /* Prevent nested highlights from stacking alpha and becoming more opaque. */
        mark.ambrosia-highlight:not([data-overlap="underline"]) mark.ambrosia-highlight {
            background-color: transparent !important;
        }
        @keyframes ambrosia-highlight-flash {
            0% { box-shadow: 0 0 0 3px rgba(10, 132, 255, 0.6); }
            100% { box-shadow: 0 0 0 3px transparent; }
        }
        mark.ambrosia-highlight.ambrosia-highlight-flash,
        span.ambrosia-edit-only.ambrosia-highlight-flash {
            animation: ambrosia-highlight-flash 1.5s ease-out;
        }
        span.ambrosia-edit-only {
            cursor: pointer;
        }
        h1 { font-size: 1.6em; } h2 { font-size: 1.4em; } h3 { font-size: 1.2em; }
        table { border-collapse: collapse; width: 100%; margin: 1em 0; }
        td, th { border: 1px solid currentColor; padding: 0.4em 0.6em; }
        hr { border: none; border-top: 1px solid currentColor; opacity: 0.3; margin: 1.5em 0; }
        code, pre { font-family: "SF Mono", Menlo, monospace; font-size: 0.9em; }
        pre { overflow-x: auto; padding: 1em; background: rgba(128,128,128,0.1); border-radius: 4px; }
        div, section, article { float: none !important; position: static !important; }
        nav[epub\\:type="toc"], nav[epub\\:type="landmarks"] { display: none; }

        /* === AO3 & Calibre tailored styling (Reversi style) === */
        body[class] {
            margin-left: auto;
            margin-right: auto;
        }

        /* AO3 Preface Metadata Card */
        #preface,
        #preface.ao3-preface-card,
        #ao3Preface,
        #ao3SyntheticPreface {
            display: block;
            margin: 0 0 2em 0;
            padding: 1.25em 1.25em 0.8em;
            border: 1px solid var(--ao3-preface-border-color);
            border-radius: 6px;
            box-shadow: 1px 1px 4px rgba(0, 0, 0, 0.08);
            background-color: var(--ao3-preface-background-color);
            --ambrosia-hl-surface: var(--ao3-preface-background-color);
            color: var(--ao3-preface-text-color);
            font-size: 0.95em;
            line-height: 1.5;
        }

        #preface .message,
        #preface.ao3-preface-card .message {
            margin: 0 0 1em 0;
            padding-bottom: 0.75em;
            border-bottom: 1px solid var(--ao3-preface-border-color);
            font-size: 1.05em;
            line-height: 1.4;
        }

        #preface .message b,
        #preface.ao3-preface-card .message b {
            display: block;
            font-size: 1.3em;
            font-weight: 700;
            line-height: 1.25;
            margin-bottom: 0.3em;
        }

        #preface dl.tags,
        #preface.ao3-preface-card dl.tags {
            display: block;
            margin: 0;
            line-height: 1.5;
        }

        #preface dt,
        #preface.ao3-preface-card dt {
            font-weight: 700;
            color: var(--ao3-preface-label-color);
            display: inline;
            margin-right: 0.35em;
        }

        #preface dd,
        #preface.ao3-preface-card dd {
            display: inline;
            margin: 0 1em 0 0;
        }

        #preface dd:not(.wide),
        #preface.ao3-preface-card dd:not(.wide) {
            display: inline-block;
            max-width: 100%;
            vertical-align: top;
        }

        #preface dd:not(.wide)::after,
        #preface.ao3-preface-card dd:not(.wide)::after {
            content: "\\200B";
        }

        #preface dt.wide,
        #preface.ao3-preface-card dt.wide {
            display: block;
            margin-top: 0.7em;
            margin-bottom: 0.15em;
        }

        #preface dd.wide,
        #preface.ao3-preface-card dd.wide {
            display: block;
            margin: 0 0 0.7em 0;
        }

        #preface dl.tags > :first-child,
        #preface.ao3-preface-card dl.tags > :first-child {
            margin-top: 0;
        }

        /* AO3 Replacement Title Page (Spine 1) */
        .ao3-title-page {
            margin: 2em auto;
            max-width: 44em;
            padding: 0 0.5em;
        }

        .ao3-title-page .ao3-work-title {
            font-size: 2em;
            font-weight: 600;
            line-height: 1.2;
            text-align: center;
            margin: 0.5em 0 0.25em;
            border: none;
        }

        .ao3-title-page .ao3-work-byline {
            font-size: 1.15em;
            font-weight: 700;
            text-align: center;
            margin: 0 0 1.8em;
            opacity: 0.9;
        }

        .ao3-title-page .ao3-work-byline a {
            text-decoration: underline;
            text-underline-offset: 0.15em;
        }

        .ao3-title-page .ao3-title-divider {
            border-bottom: 1px solid var(--ao3-preface-border-color);
            margin: 1.5em auto;
            width: 60%;
        }

        .ao3-title-page .ao3-section-heading {
            font-size: 1.15em;
            font-weight: 700;
            margin: 1.2em 0 0.4em;
            padding-bottom: 0.25em;
            border-bottom: 1px solid var(--ao3-preface-border-color);
            line-height: 1.2;
        }

        .ao3-title-page blockquote.userstuff {
            margin: 0.6em 0 1.2em;
            padding: 0.3em 1em;
            border-left: 3px solid var(--ao3-preface-border-color);
            font-style: normal;
            background-color: transparent;
            border-radius: 0 4px 4px 0;
        }

        .ao3-work-summary blockquote.userstuff,
        .ao3-work-notes blockquote.userstuff {
            border-left: 0;
        }

        blockquote, .summary, .notes, .chapter-notes, .endnotes, #endnotes {
            margin: 1.1em 0;
            padding: 0.65em 1em;
            border-left: 3px solid var(--ao3-preface-border-color);
            opacity: 0.95;
            background: transparent;
            border-radius: 0 4px 4px 0;
        }

        /* Avoid double border, double padding, and double vertical margins when
           AO3 chapter notes or afterword wrap blockquote.userstuff inside a note container. */
        .summary blockquote,
        .notes blockquote,
        .chapter-notes blockquote,
        .endnotes blockquote,
        #endnotes blockquote,
        #afterword blockquote,
        div.meta blockquote {
            margin: 0.35em 0 0;
            padding: 0;
            border-left: 0;
            border-radius: 0;
            opacity: 1;
        }

        blockquote p:first-child,
        .summary p:first-child,
        .notes p:first-child,
        .chapter-notes p:first-child,
        .endnotes p:first-child,
        #endnotes p:first-child,
        #afterword p:first-child {
            margin-top: 0;
        }

        blockquote p:last-child,
        .summary p:last-child,
        .notes p:last-child,
        .chapter-notes p:last-child,
        .endnotes p:last-child,
        #endnotes p:last-child,
        #afterword p:last-child {
            margin-bottom: 0;
        }

        /* Consistent vertical rhythm between chapter notes boilerplate and chapter body text. */
        div.meta {
            margin: 0 0 1.4em;
        }
        div.meta + div.userstuff,
        .notes + .userstuff,
        .chapter-notes + .userstuff {
            margin-top: 1.25em;
        }
        .userstuff + .endnotes,
        .userstuff + #endnotes,
        .userstuff + #afterword,
        .userstuff + .notes {
            margin-top: 1.6em;
        }

        #afterword {
            margin-top: 1.6em;
        }
        #afterword hr {
            margin: 1em 0;
        }
        #afterword .ambrosia-afterword-endnotes-heading {
            font-size: 1.25em;
            font-weight: 700;
            margin: 0.9em 0 0.45em;
            line-height: 1.2;
        }

        .ao3-endmatter {
            margin-top: 2em;
            padding-top: 1.2em;
            opacity: 0.85;
            font-size: 0.95em;
        }

        .ao3-series-nav {
            display: flex;
            flex-direction: column;
            gap: 0.35em;
            margin-top: 0.4em;
        }

        .ao3-series-nav-row {
            line-height: 1.45;
        }

        .ao3-series-nav-link {
            font-weight: 500;
            text-decoration: none;
        }

        .ao3-series-nav-link:hover {
            text-decoration: underline;
        }
        .ao3-chapter-comment-box {
            margin: 1.5em 0 0.75em 0;
            padding: 0.55em 0.85em;
            background-color: rgba(127, 127, 127, 0.08);
            border-radius: 0.4em;
            font-size: 0.9em;
            text-align: center;
        }
        .ao3-chapter-comment-box a {
            font-weight: 500;
            pointer-events: auto;
        }

        /* In grouped reading, the next work begins with a clear separator.
           The previous work's endmatter no longer draws a second competing rule. */
        .ambrosia-series-break + .ambrosia-work {
            border-top: 2px solid currentColor;
            margin-top: 2.5em;
            padding-top: 1.5em;
        }
        .ambrosia-series-break:first-child + .ambrosia-work {
            border-top: 0;
            margin-top: 0;
            padding-top: 0;
        }
        """
    }

    /// Generates paginated multi-column layout CSS injected into the HTML
    /// before `loadHTMLString`.
    public static func paginatedColumnCSS(
        for style: ReaderStyleSnapshot,
        viewportWidth: Double,
        viewportHeight: Double
    ) -> String {
        let colsPerScreen = style.colsPerScreen
        let vw = Int(viewportWidth.rounded())
        let vh = Int(viewportHeight.rounded())
        let marginHInt = style.paddingH
        let marginVInt = style.paddingV
        let availableWidth = vw - 2 * marginHInt

        let colGap: Int
        let colWidth: Int
        if colsPerScreen <= 1 {
            colGap = 0
            colWidth = vw
        } else {
            let overhang = vw % colsPerScreen
            colGap = overhang
            colWidth = (vw - overhang) / colsPerScreen
        }

        let capSingleColumn = colsPerScreen <= 1 && style.maxWidth < availableWidth
        let bodyWidthCSS = capSingleColumn
            ? "max-width: \(style.maxWidth + 2 * marginHInt)px !important; margin: 0 auto !important;"
            : "max-width: none !important; margin: 0 !important;"

        #if DEBUG
        let colTotal = colWidth * colsPerScreen + colGap * (colsPerScreen - 1)
        let pitch = colWidth + colGap
        print("""
        [Pagination] requested: vw=\(vw) vh=\(vh) marginH=\(marginHInt) \
        availableWidth=\(availableWidth) colsPerScreen=\(colsPerScreen) \
        colWidth=\(colWidth) colGap=\(colGap) colTotal=\(colTotal) pitch=\(pitch) \
        capSingleColumn=\(capSingleColumn) maxWidth=\(style.maxWidth)
        """)
        #endif

        return """
        /* === Ambrosia paginated layout === */
        html {
            width: \(vw)px !important;
            height: \(vh)px !important;
            max-width: \(vw)px !important;
            max-height: \(vh)px !important;
            min-width: \(vw)px !important;
            min-height: \(vh)px !important;
            padding-left: 0px !important;
            padding-right: 0px !important;
            padding-top: \(marginVInt)px !important;
            padding-bottom: \(marginVInt)px !important;
            column-width: \(colWidth)px !important;
            column-gap: \(colGap)px !important;
            column-fill: auto !important;
            overflow-x: scroll !important;
            overflow-y: hidden !important;
            scrollbar-width: none !important;
            box-sizing: border-box !important;
        }
        html::-webkit-scrollbar { display: none !important; }
        body {
            width: 100% !important;
            \(bodyWidthCSS)
            padding: 0 \(marginHInt)px !important;
            height: auto !important;
            overflow: visible !important;
            box-sizing: border-box !important;
        }
        /* Prevent the first element from creating a blank leading column */
        body > *:first-child,
        body > div:first-child > *:first-child {
            break-before: avoid !important;
        }
        body {
            overflow-wrap: break-word !important;
            word-break: break-word !important;
            white-space: normal !important;
        }
        pre, code {
            white-space: pre-wrap !important;
        }
        img, svg, video, table, pre, figure {
            max-width: 100% !important;
        }
        table {
            table-layout: fixed !important;
            width: 100% !important;
        }
        """
    }

    public static func sanitizedCSSColor(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$"#, options: .regularExpression) != nil {
            return trimmed
        }
        return fallback
    }

    public static func sanitizedCSSFontFamily(_ raw: String) -> String {
        let stripped = raw.unicodeScalars.filter { scalar in
            !CharacterSet(charactersIn: ";{}<>\r\n").contains(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(stripped)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Georgia, serif" : cleaned
    }
}
