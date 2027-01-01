// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import AppKit
import Foundation

extension ReaderPreferences {

    // MARK: - CSS (reader only)

    typealias CSSRuleGate = ReaderCSSRuleGate

    /// Builds a pure `ReaderStyleSnapshot` from the current live preferences
    /// so `ReaderCSSGenerator` can render CSS without AppKit or singleton state.
    var styleSnapshot: ReaderStyleSnapshot {
        let theme = activeTheme ?? (ReaderTheme.current(bg: readerBackgroundColor, fg: readerTextColor) ?? .parchment)
        let isDark = effectiveIsDark
        let colorSet: ThemeColorSet
        if theme == .matchLibrary && Thread.isMainThread {
            colorSet = MainActor.assumeIsolated {
                theme.resolvedColorSet(isDark: isDark)
            }
        } else {
            colorSet = theme.colorSet(for: isDark)
        }
        let hlHexSet = highlightPalette.hexSet(isDark: isDark)
        return ReaderStyleSnapshot(
            fontFamily: fontFamily,
            fontSize: fontSize,
            lineHeight: lineHeight,
            paragraphSpacing: paragraphSpacing,
            textAlignmentCSS: textAlignment.cssValue,
            usesCustomAlignment: textAlignment != .book,
            usesAutoHyphens: textAlignment == .justify,
            paragraphIndent: paragraphIndent,
            paddingH: paddingH,
            paddingV: paddingV,
            maxWidth: maxWidth,
            allowReaderLinkClicks: allowReaderLinkClicks,
            readerBackgroundColor: readerBackgroundColor,
            readerTextColor: readerTextColor,
            fallbackBackgroundColor: colorSet.background,
            fallbackTextColor: colorSet.text,
            prefaceBorderColor: colorSet.prefaceBorder,
            prefaceBackgroundColor: colorSet.prefaceBackground,
            prefaceLabelColor: colorSet.prefaceLabel,
            highlightYellow: hlHexSet.yellow,
            highlightRed: hlHexSet.red,
            highlightGreen: hlHexSet.green,
            highlightBlue: hlHexSet.blue,
            highlightPurple: hlHexSet.purple,
            highlightOpacity: isDark ? "82%" : "72%",
            colsPerScreen: colsPerScreen.rawValue
        )
    }

    /// The gate `css(paginated:)` would emit for the current preferences.
    var cssRuleGate: CSSRuleGate {
        CSSRuleGate(customAlignment: textAlignment != .book, customIndent: paragraphIndent != nil)
    }

    var css: String {
        css(paginated: false)
    }

    /// Emits just the contents of the `:root { ... }` block (no braces) for
    /// cosmetic CSS variables updated live via `<style id="ambrosia-vars">`.
    var cssVariableDeclarations: String {
        ReaderCSSGenerator.variableDeclarations(for: styleSnapshot)
    }

    /// - Parameter paginated: When true, omits body padding because paginated
    ///   mode applies its own page-margin padding via `paginatedColumnCSS`.
    func css(paginated: Bool) -> String {
        ReaderCSSGenerator.stylesheet(for: styleSnapshot, paginated: paginated)
    }

    func paginatedColumnCSS(viewportWidth: CGFloat, viewportHeight: CGFloat) -> String {
        ReaderCSSGenerator.paginatedColumnCSS(
            for: styleSnapshot,
            viewportWidth: Double(viewportWidth),
            viewportHeight: Double(viewportHeight)
        )
    }

    static func sanitizedCSSColor(_ raw: String, fallback: String) -> String {
        ReaderCSSGenerator.sanitizedCSSColor(raw, fallback: fallback)
    }

    static func sanitizedCSSFontFamily(_ raw: String) -> String {
        ReaderCSSGenerator.sanitizedCSSFontFamily(raw)
    }
}
