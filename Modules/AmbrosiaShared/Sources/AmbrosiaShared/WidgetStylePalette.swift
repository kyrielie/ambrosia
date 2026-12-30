// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

public enum WidgetRenderModeKind: Equatable, Sendable {
    case fullColor
    case accented
    case vibrant

    public var isFullColor: Bool { self == .fullColor }
}

/// Pure-Swift/SwiftUI visual token resolver for all 4 widget styles across
/// Light, Dark, and macOS Accented/Vibrant rendering modes.
public struct WidgetStylePalette: Equatable, Sendable {
    public let style: WidgetStyle
    public let isDark: Bool
    public let renderMode: WidgetRenderModeKind

    public let isOpaqueCanvas: Bool
    public let canvasBackgroundHex: String
    public let canvasGradientHexes: [String]
    public let usesMaterialCanvas: Bool

    public let wellBackgroundHex: String
    public let wellOpacity: Double
    public let borderHex: String
    public let borderOpacity: Double

    public let primaryTextHex: String
    public let secondaryTextHex: String
    public let accentHex: String
    public let secondaryAccentHex: String

    public let progressTrackHex: String
    public let progressTrackOpacity: Double
    public let progressHeight: CGFloat

    public let pillBackgroundHex: String
    public let pillBackgroundOpacity: Double
    public let pillTextHex: String

    public let readerBackgroundHex: String
    public let readerForegroundHex: String
    public let readerFontFamily: String
    public let badgeRoleHexes: [String: String]
    public let badgeStyleIsTinted: Bool
    public let badgePillStyleRaw: Int
    public let likedHex: String
    public let readLaterHex: String

    public static func resolve(
        style: WidgetStyle,
        colorScheme: ColorScheme,
        renderMode: WidgetRenderModeKind,
        theme: WidgetThemeSnapshot
    ) -> WidgetStylePalette {
        let isDark = colorScheme == .dark
        let fullColor = renderMode.isFullColor

        let gradient = vibrantGradient(for: theme.vibrantPaletteKey, isDark: isDark)

        switch style {
        case .modern:
            let bgHex = isDark ? theme.surfaceDarkHex : theme.surfaceLightHex
            return WidgetStylePalette(
                style: .modern,
                isDark: isDark,
                renderMode: renderMode,
                isOpaqueCanvas: fullColor,
                canvasBackgroundHex: bgHex,
                canvasGradientHexes: [],
                usesMaterialCanvas: false,
                wellBackgroundHex: isDark ? "#FFFFFF" : "#000000",
                wellOpacity: fullColor ? (isDark ? 0.06 : 0.04) : 0.08,
                borderHex: isDark ? "#FFFFFF" : "#000000",
                borderOpacity: fullColor ? 0.08 : 0.16,
                primaryTextHex: isDark ? "#F5F5F7" : "#1D1D1F",
                secondaryTextHex: isDark ? "#A1A1A6" : "#6E6E73",
                accentHex: theme.accentPrimaryHex,
                secondaryAccentHex: theme.accentSecondaryHex,
                progressTrackHex: isDark ? "#FFFFFF" : "#000000",
                progressTrackOpacity: 0.12,
                progressHeight: 4,
                pillBackgroundHex: theme.accentPrimaryHex,
                pillBackgroundOpacity: 0.14,
                pillTextHex: theme.accentPrimaryHex,
                readerBackgroundHex: isDark ? theme.readerBgDarkHex : theme.readerBgLightHex,
                readerForegroundHex: isDark ? theme.readerFgDarkHex : theme.readerFgLightHex,
                readerFontFamily: theme.readerFontFamily,
                badgeRoleHexes: isDark ? theme.badgeRoleHexesDark : theme.badgeRoleHexes,
                badgeStyleIsTinted: theme.badgeStyleIsTinted,
                badgePillStyleRaw: theme.badgePillStyleRaw,
                likedHex: theme.likedHex,
                readLaterHex: theme.readLaterHex
            )

        case .ao3:
            // Light: warm AO3 paper; Dark: Nectar Reversi (#333333 / #2A2A2A / #222222 / #5998D6)
            return WidgetStylePalette(
                style: .ao3,
                isDark: isDark,
                renderMode: renderMode,
                isOpaqueCanvas: fullColor,
                canvasBackgroundHex: isDark ? "#333333" : "#F9F9F9",
                canvasGradientHexes: fullColor ? (isDark ? ["#333333", "#2A2A2A"] : ["#FFFDF6", "#F5F2EA"]) : [],
                usesMaterialCanvas: false,
                wellBackgroundHex: isDark ? "#222222" : "#EFECE4",
                wellOpacity: fullColor ? 1.0 : 0.12,
                borderHex: isDark ? "#4A4A4A" : "#CCCCCC",
                borderOpacity: fullColor ? 1.0 : 0.25,
                primaryTextHex: isDark ? "#EEEEEE" : "#1A1A1A",
                secondaryTextHex: isDark ? "#AAAAAA" : "#555555",
                accentHex: isDark ? "#5998D6" : "#990000",
                secondaryAccentHex: isDark ? "#990000" : "#5998D6",
                progressTrackHex: isDark ? "#1C1C1C" : "#DDD8CE",
                progressTrackOpacity: fullColor ? 1.0 : 0.18,
                progressHeight: 7,
                pillBackgroundHex: isDark ? "#2A2A2A" : "#EAE6DC",
                pillBackgroundOpacity: fullColor ? 1.0 : 0.16,
                pillTextHex: isDark ? "#EEEEEE" : "#333333",
                readerBackgroundHex: isDark ? "#333333" : "#FFFDF6",
                readerForegroundHex: isDark ? "#EEEEEE" : "#1A1A1A",
                readerFontFamily: theme.readerFontFamily,
                badgeRoleHexes: isDark ? theme.badgeRoleHexesDark : theme.badgeRoleHexes,
                badgeStyleIsTinted: theme.badgeStyleIsTinted,
                badgePillStyleRaw: theme.badgePillStyleRaw,
                likedHex: theme.likedHex,
                readLaterHex: theme.readLaterHex
            )

        case .glassy:
            return WidgetStylePalette(
                style: .glassy,
                isDark: isDark,
                renderMode: renderMode,
                isOpaqueCanvas: false,
                canvasBackgroundHex: theme.accentPrimaryHex,
                canvasGradientHexes: [],
                usesMaterialCanvas: fullColor,
                wellBackgroundHex: "#FFFFFF",
                wellOpacity: isDark ? 0.10 : 0.28,
                borderHex: "#FFFFFF",
                borderOpacity: fullColor ? 0.30 : 0.18,
                primaryTextHex: isDark ? "#FFFFFF" : "#111111",
                secondaryTextHex: isDark ? "#D1D1D6" : "#48484A",
                accentHex: theme.accentPrimaryHex,
                secondaryAccentHex: theme.accentSecondaryHex,
                progressTrackHex: isDark ? "#FFFFFF" : "#000000",
                progressTrackOpacity: isDark ? 0.20 : 0.12,
                progressHeight: 5,
                pillBackgroundHex: "#FFFFFF",
                pillBackgroundOpacity: isDark ? 0.16 : 0.35,
                pillTextHex: isDark ? "#FFFFFF" : "#1D1D1F",
                readerBackgroundHex: isDark ? theme.readerBgDarkHex : theme.readerBgLightHex,
                readerForegroundHex: isDark ? "#FFFFFF" : "#111111",
                readerFontFamily: theme.readerFontFamily,
                badgeRoleHexes: isDark ? theme.badgeRoleHexesDark : theme.badgeRoleHexes,
                badgeStyleIsTinted: theme.badgeStyleIsTinted,
                badgePillStyleRaw: theme.badgePillStyleRaw,
                likedHex: theme.likedHex,
                readLaterHex: theme.readLaterHex
            )

        case .vibrant:
            return WidgetStylePalette(
                style: .vibrant,
                isDark: isDark,
                renderMode: renderMode,
                isOpaqueCanvas: fullColor,
                canvasBackgroundHex: gradient.first ?? "#2563EB",
                canvasGradientHexes: fullColor ? gradient : [],
                usesMaterialCanvas: false,
                wellBackgroundHex: "#FFFFFF",
                wellOpacity: fullColor ? 0.14 : 0.10,
                borderHex: "#FFFFFF",
                borderOpacity: fullColor ? 0.18 : 0.16,
                primaryTextHex: fullColor ? "#FFFFFF" : (isDark ? "#FFFFFF" : "#1D1D1F"),
                secondaryTextHex: fullColor ? "#F5F5F7" : (isDark ? "#C7C7CC" : "#48484A"),
                accentHex: fullColor ? "#FFFFFF" : theme.accentPrimaryHex,
                secondaryAccentHex: fullColor ? "#FFE5EC" : theme.accentSecondaryHex,
                progressTrackHex: "#FFFFFF",
                progressTrackOpacity: fullColor ? 0.24 : 0.16,
                progressHeight: 6,
                pillBackgroundHex: "#FFFFFF",
                pillBackgroundOpacity: fullColor ? 0.20 : 0.14,
                pillTextHex: fullColor ? "#FFFFFF" : (isDark ? "#FFFFFF" : "#1D1D1F"),
                readerBackgroundHex: gradient.first ?? "#2563EB",
                readerForegroundHex: fullColor ? "#FFFFFF" : (isDark ? "#FFFFFF" : "#1D1D1F"),
                readerFontFamily: theme.readerFontFamily,
                badgeRoleHexes: isDark ? theme.badgeRoleHexesDark : theme.badgeRoleHexes,
                badgeStyleIsTinted: theme.badgeStyleIsTinted,
                badgePillStyleRaw: theme.badgePillStyleRaw,
                likedHex: theme.likedHex,
                readLaterHex: theme.readLaterHex
            )
        }
    }

    /// Maps all 13 `AppAccentPalette` keys to 6 curated non-muddy gradients.
    public static func vibrantGradient(for paletteKey: String, isDark: Bool) -> [String] {
        switch paletteKey {
        case "crimson", "berry":
            return isDark ? ["#7E1326", "#B62B49", "#D35345"] : ["#9E1B32", "#D9385A", "#F26D5B"]
        case "forest", "teal":
            return isDark ? ["#0E3A2E", "#17624E", "#2D8A6D"] : ["#144D3E", "#1F7A63", "#3AA685"]
        case "ocean", "rosePine", "slate":
            return isDark ? ["#102A50", "#1D4ED8", "#0284C7"] : ["#163A6B", "#2563EB", "#38BDF8"]
        case "lavender":
            return isDark ? ["#3B1578", "#7E22CE", "#DB2777"] : ["#4C1D95", "#9333EA", "#EC4899"]
        case "amber", "sepia", "sunset":
            return isDark ? ["#5C200C", "#9A3412", "#D97706"] : ["#7C2D12", "#C2410C", "#F59E0B"]
        default: // default, graphite
            return isDark ? ["#17153B", "#2E2787", "#4F46E5"] : ["#1E1B4B", "#3730A3", "#6366F1"]
        }
    }
}

public extension Color {
    /// Parses a 3- or 6-digit hex color string (with optional `#`).
    /// Intentionally falls back to solid black (`#000000`) on malformed input
    /// so broken palette data is visually obvious.
    init(widgetHex: String) {
        var cleaned = widgetHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        if cleaned.count == 3 { cleaned = cleaned.map { "\($0)\($0)" }.joined() }
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            self.init(.sRGB, red: 0.0, green: 0.0, blue: 0.0, opacity: 1.0)
            return
        }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: 1.0)
    }
}

public enum WidgetResolvedFont: Equatable, Sendable {
    case custom(String)
    case system(Font.Design)

    public func swiftUIFont(size: CGFloat) -> Font {
        switch self {
        case .custom(let name):
            return .custom(name, size: size)
        case .system(let design):
            return .system(size: size, design: design)
        }
    }
}

public extension WidgetStylePalette {
    static func resolveReaderFont(from cssStack: String) -> WidgetResolvedFont {
        let quoteAndSpace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"\'"))
        let tokens = cssStack
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: quoteAndSpace) }
            .filter { !$0.isEmpty }

        guard let primary = tokens.first else {
            return .system(.serif)
        }

        switch primary.lowercased() {
        case "serif", "ui-serif":
            return .system(.serif)
        case "monospace", "ui-monospace":
            return .system(.monospaced)
        case "rounded", "ui-rounded":
            return .system(.rounded)
        case "sans-serif", "system-ui", "-apple-system", "blinkmacsystemfont", "ui-sans-serif":
            return .system(.default)
        default:
            return .custom(primary)
        }
    }

    var resolvedReaderFont: WidgetResolvedFont {
        Self.resolveReaderFont(from: readerFontFamily)
    }

    var usesAdaptiveReaderInk: Bool {
        !renderMode.isFullColor
    }

    var readerForegroundColor: Color {
        renderMode.isFullColor ? Color(widgetHex: readerForegroundHex) : .primary
    }

    var secondaryTextColor: Color {
        renderMode.isFullColor ? Color(widgetHex: secondaryTextHex) : .secondary
    }
}

public struct WidgetSentencePaperAppearance: Equatable, Sendable {
    public let isReaderPaper: Bool
    public let backgroundOverrideHex: String?
    public let foregroundHex: String
    public let secondaryHex: String

    public init(
        isReaderPaper: Bool,
        backgroundOverrideHex: String?,
        foregroundHex: String,
        secondaryHex: String
    ) {
        self.isReaderPaper = isReaderPaper
        self.backgroundOverrideHex = backgroundOverrideHex
        self.foregroundHex = foregroundHex
        self.secondaryHex = secondaryHex
    }
}

public extension WidgetStylePalette {
    static func resolveSentenceFont(
        style: WidgetSentenceFontStyle,
        readerFontFamily: String
    ) -> WidgetResolvedFont {
        switch style {
        case .matchReader: return resolveReaderFont(from: readerFontFamily)
        case .serif:       return .system(.serif)
        case .sansSerif:   return .system(.default)
        case .georgia:     return .custom("Georgia")
        case .palatino:    return .custom("Palatino")
        case .monospaced:  return .system(.monospaced)
        }
    }

    static func resolveSentencePaper(
        style: WidgetSentencePaperStyle,
        palette: WidgetStylePalette
    ) -> WidgetSentencePaperAppearance {
        switch style {
        case .matchReader:
            return WidgetSentencePaperAppearance(
                isReaderPaper: true,
                backgroundOverrideHex: nil,
                foregroundHex: palette.readerForegroundHex,
                secondaryHex: palette.secondaryTextHex
            )
        case .paper:
            return WidgetSentencePaperAppearance(
                isReaderPaper: true,
                backgroundOverrideHex: palette.isDark ? "#262421" : "#FFFDF6",
                foregroundHex: palette.isDark ? "#EDE6DA" : "#1A1A1A",
                secondaryHex: palette.isDark ? "#A89F91" : "#5C5852"
            )
        case .sepia:
            return WidgetSentencePaperAppearance(
                isReaderPaper: true,
                backgroundOverrideHex: palette.isDark ? "#2C241B" : "#F4ECD8",
                foregroundHex: palette.isDark ? "#E8DCC6" : "#3B2F23",
                secondaryHex: palette.isDark ? "#B09E84" : "#6E5D4B"
            )
        case .charcoal:
            return WidgetSentencePaperAppearance(
                isReaderPaper: true,
                backgroundOverrideHex: "#1E1E22",
                foregroundHex: "#EAEAEF",
                secondaryHex: "#A1A1AA"
            )
        case .widgetStyle:
            return WidgetSentencePaperAppearance(
                isReaderPaper: false,
                backgroundOverrideHex: nil,
                foregroundHex: palette.primaryTextHex,
                secondaryHex: palette.secondaryTextHex
            )
        }
    }
}
