// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import AppKit
import SwiftUI

// MARK: - Notification Names

extension Notification.Name {
    static let appAccentDidChange = Notification.Name("AmbrosiaAppAccentDidChange")
    static let surfacePaletteDidChange = Notification.Name("AmbrosiaSurfacePaletteDidChange")
    static let badgePaletteDidChange = Notification.Name("AmbrosiaBadgePaletteDidChange")
    static let readerToolbarStyleDidChange = Notification.Name("AmbrosiaReaderToolbarStyleDidChange")
}

// MARK: - Color & Contrast Utilities

extension NSColor {
    /// Parses `#RRGGBB` or `RRGGBB` hex strings into an sRGB `NSColor`.
    convenience init?(cssHex: String) {
        var cleaned = cssHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let red = CGFloat((value >> 16) & 0xFF) / 255.0
        let green = CGFloat((value >> 8) & 0xFF) / 255.0
        let blue = CGFloat(value & 0xFF) / 255.0
        self.init(srgbRed: red, green: green, blue: blue, alpha: 1.0)
    }

    var cssHexString: String {
        guard let srgb = usingColorSpace(.sRGB) else { return "#8E8E93" }
        let red = Int(round(srgb.redComponent * 255))
        let green = Int(round(srgb.greenComponent * 255))
        let blue = Int(round(srgb.blueComponent * 255))
        return String(format: "#%02X%02X%02X", red, green, blue)
    }

    /// Relative WCAG luminance in `[0, 1]`.
    var relativeLuminance: CGFloat {
        guard let srgb = usingColorSpace(.sRGB) else { return 0.5 }
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? (component / 12.92) : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(srgb.redComponent)
            + 0.7152 * linear(srgb.greenComponent)
            + 0.0722 * linear(srgb.blueComponent)
    }

    /// WCAG contrast ratio (`>= 1.0`) against `other`.
    func contrastRatio(against other: NSColor) -> CGFloat {
        let lum1 = relativeLuminance
        let lum2 = other.relativeLuminance
        let lighter = max(lum1, lum2)
        let darker = min(lum1, lum2)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

// MARK: - AppAccentPalette

/// App-wide accent hue (12 curated presets + System Default).
public enum AppAccentPalette: Int, CaseIterable, Codable, Identifiable, Sendable {
    case `default` = 0
    case rosePine = 1
    case sepia = 2
    case forest = 3
    case slate = 4
    case berry = 5
    case ocean = 6
    case sunset = 7
    case lavender = 8
    case graphite = 9
    case crimson = 10
    case amber = 11
    case teal = 12

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .default:  return "System Default"
        case .rosePine: return "Rosé Pine"
        case .sepia:    return "Sepia"
        case .forest:   return "Forest"
        case .slate:    return "Slate"
        case .berry:    return "Berry"
        case .ocean:    return "Ocean"
        case .sunset:   return "Sunset"
        case .lavender: return "Lavender"
        case .graphite: return "Graphite"
        case .crimson:  return "Crimson"
        case .amber:    return "Amber"
        case .teal:     return "Teal"
        }
    }

    public var primaryHex: String? {
        switch self {
        case .default:  return nil
        case .rosePine: return "#3e8fb0"
        case .sepia:    return "#b5835a"
        case .forest:   return "#5a8a6b"
        case .slate:    return "#5f7a8a"
        case .berry:    return "#c4507a"
        case .ocean:    return "#2f6690"
        case .sunset:   return "#d9622b"
        case .lavender: return "#7c6bab"
        case .graphite: return "#6b6b6b"
        case .crimson:  return "#b23a3a"
        case .amber:    return "#c2821a"
        case .teal:     return "#2a857e"
        }
    }

    public var secondaryHex: String? {
        switch self {
        case .default:  return nil
        case .rosePine: return "#9ccfd8"
        case .sepia:    return "#d4a574"
        case .forest:   return "#8fb89c"
        case .slate:    return "#8ea3b0"
        case .berry:    return "#eb6f92"
        case .ocean:    return "#7ec8e3"
        case .sunset:   return "#f2a65a"
        case .lavender: return "#b8a9d9"
        case .graphite: return "#a8a8a8"
        case .crimson:  return "#d96b6b"
        case .amber:    return "#e5b55c"
        case .teal:     return "#6ec4bc"
        }
    }

    public var primaryColor: Color {
        primaryHex.flatMap { Color(hex: $0) } ?? .accentColor
    }

    public var secondaryColor: Color {
        secondaryHex.flatMap { Color(hex: $0) } ?? Color(nsColor: .controlAccentColor).opacity(0.65)
    }

    public var nsPrimaryColor: NSColor {
        primaryHex.flatMap { NSColor(cssHex: $0) } ?? .controlAccentColor
    }

    public struct ActionIconHexSet: Equatable, Sendable {
        public let liked: String
        public let readLater: String
    }

    /// Canonical semantic red for Heart (Liked) when not overridden by a theme palette.
    public static let defaultLikedHex = "#E11D48"
    /// Canonical semantic yellow for Save for Later (Read Later) when not overridden by a theme palette.
    public static let defaultReadLaterHex = "#EAB308"

    /// Coordinated per-palette icon tints used when `ThemePaletteStore.useThemeActionIconColors` is enabled.
    public var actionIconHexSet: ActionIconHexSet? {
        switch self {
        case .default:  return nil
        case .rosePine: return ActionIconHexSet(liked: "#EB6F92", readLater: "#F6C177")
        case .sepia:    return ActionIconHexSet(liked: "#A8503A", readLater: "#D4A574")
        case .forest:   return ActionIconHexSet(liked: "#C85A5A", readLater: "#D9B44A")
        case .slate:    return ActionIconHexSet(liked: "#D45D79", readLater: "#D9A94E")
        case .berry:    return ActionIconHexSet(liked: "#C0483F", readLater: "#E5A93C")
        case .ocean:    return ActionIconHexSet(liked: "#D94B64", readLater: "#E5B54C")
        case .sunset:   return ActionIconHexSet(liked: "#C9404A", readLater: "#F2B84B")
        case .lavender: return ActionIconHexSet(liked: "#D95D82", readLater: "#E5C158")
        case .graphite: return ActionIconHexSet(liked: "#C94A5A", readLater: "#D6A844")
        case .crimson:  return ActionIconHexSet(liked: "#B23A3A", readLater: "#D9A63A")
        case .amber:    return ActionIconHexSet(liked: "#C94A4A", readLater: "#C2821A")
        case .teal:     return ActionIconHexSet(liked: "#D14D66", readLater: "#E0B446")
        }
    }
}

// MARK: - SurfacePalette

/// Coordinated chrome surface palettes with explicit container vs. card contrast
/// in both light and dark appearances.
public enum SurfacePalette: Int, CaseIterable, Codable, Identifiable, Sendable {
    case `default` = 0
    case slate = 1
    case sepia = 2
    case forest = 3
    case berry = 4
    case rosePine = 5
    case monochromeInk = 9

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .default:       return "System Default"
        case .slate:         return "Slate"
        case .sepia:         return "Sepia"
        case .forest:        return "Forest"
        case .berry:         return "Berry"
        case .rosePine:      return "Rosé Pine"
        case .monochromeInk: return "Monochrome Ink"
        }
    }

    /// The curated `AppAccentPalette` that pairs with this surface palette.
    public var matchingAccent: AppAccentPalette {
        switch self {
        case .default:       return .default
        case .slate:         return .slate
        case .sepia:         return .sepia
        case .forest:        return .forest
        case .berry:         return .berry
        case .rosePine:      return .rosePine
        case .monochromeInk: return .graphite
        }
    }

    public struct HexSet: Equatable, Sendable {
        public let windowBackground: String
        public let sidebarBackground: String
        public let listBackground: String
        public let cardBackground: String
        public let searchFieldBackground: String
        public let toolbarBackground: String
        public let vibrantText: String
        public let secondaryText: String
        public let hairline: String
    }

    public var lightHexSet: HexSet? {
        switch self {
        case .default:
            return nil
        case .slate:
            return HexSet(
                windowBackground: "#DADFE6",
                sidebarBackground: "#E4E7EB",
                listBackground: "#DADFE6",
                cardBackground: "#F0F2F5",
                searchFieldBackground: "#E4E7EB",
                toolbarBackground: "#E4E7EB",
                vibrantText: "#20242B",
                secondaryText: "#4E5766",
                hairline: "#C2C9D4"
            )
        case .sepia:
            return HexSet(
                windowBackground: "#E3D7BF",
                sidebarBackground: "#EDE4D3",
                listBackground: "#E3D7BF",
                cardBackground: "#F7EFDE",
                searchFieldBackground: "#EDE4D3",
                toolbarBackground: "#EDE4D3",
                vibrantText: "#3A2E1D",
                secondaryText: "#6E5B42",
                hairline: "#CEBFA2"
            )
        case .forest:
            return HexSet(
                windowBackground: "#D6E0D1",
                sidebarBackground: "#E2E8DE",
                listBackground: "#D6E0D1",
                cardBackground: "#EEF3EA",
                searchFieldBackground: "#E2E8DE",
                toolbarBackground: "#E2E8DE",
                vibrantText: "#22301F",
                secondaryText: "#4D6048",
                hairline: "#BCCAB5"
            )
        case .berry:
            return HexSet(
                windowBackground: "#E2D2DA",
                sidebarBackground: "#EDE1E6",
                listBackground: "#E2D2DA",
                cardBackground: "#F5EAEF",
                searchFieldBackground: "#EDE1E6",
                toolbarBackground: "#EDE1E6",
                vibrantText: "#3D2030",
                secondaryText: "#6E495D",
                hairline: "#CBB4C0"
            )
        case .rosePine:
            return HexSet(
                windowBackground: "#F2E9E1",
                sidebarBackground: "#EAE0D5",
                listBackground: "#F2E9E1",
                cardBackground: "#FAF4ED",
                searchFieldBackground: "#EAE0D5",
                toolbarBackground: "#EAE0D5",
                vibrantText: "#575279",
                secondaryText: "#797593",
                hairline: "#DFD5CC"
            )
        case .monochromeInk:
            return HexSet(
                windowBackground: "#E8E8EA",
                sidebarBackground: "#F0F0F2",
                listBackground: "#E8E8EA",
                cardBackground: "#FAFAFC",
                searchFieldBackground: "#F0F0F2",
                toolbarBackground: "#F0F0F2",
                vibrantText: "#18181B",
                secondaryText: "#52525B",
                hairline: "#D0D0D5"
            )
        }
    }

    public var darkHexSet: HexSet? {
        switch self {
        case .default:
            return nil
        case .slate:
            return HexSet(
                windowBackground: "#16191E",
                sidebarBackground: "#20242B",
                listBackground: "#16191E",
                cardBackground: "#262B33",
                searchFieldBackground: "#20242B",
                toolbarBackground: "#20242B",
                vibrantText: "#F5F6F8",
                secondaryText: "#9CA5B4",
                hairline: "#343B46"
            )
        case .sepia:
            return HexSet(
                windowBackground: "#1E1810",
                sidebarBackground: "#2B2318",
                listBackground: "#1E1810",
                cardBackground: "#332A1D",
                searchFieldBackground: "#2B2318",
                toolbarBackground: "#2B2318",
                vibrantText: "#F3E7CE",
                secondaryText: "#B8A689",
                hairline: "#433726"
            )
        case .forest:
            return HexSet(
                windowBackground: "#162014",
                sidebarBackground: "#22301F",
                listBackground: "#162014",
                cardBackground: "#26331F",
                searchFieldBackground: "#22301F",
                toolbarBackground: "#22301F",
                vibrantText: "#EAF1E5",
                secondaryText: "#9CB096",
                hairline: "#33432B"
            )
        case .berry:
            return HexSet(
                windowBackground: "#1E1119",
                sidebarBackground: "#3D2030",
                listBackground: "#1E1119",
                cardBackground: "#32202A",
                searchFieldBackground: "#3D2030",
                toolbarBackground: "#3D2030",
                vibrantText: "#F3E2EA",
                secondaryText: "#B995A8",
                hairline: "#48303E"
            )
        case .rosePine:
            return HexSet(
                windowBackground: "#191724",
                sidebarBackground: "#1F1D2E",
                listBackground: "#191724",
                cardBackground: "#26233A",
                searchFieldBackground: "#1F1D2E",
                toolbarBackground: "#1F1D2E",
                vibrantText: "#E0DEF4",
                secondaryText: "#908CAA",
                hairline: "#393552"
            )
        case .monochromeInk:
            return HexSet(
                windowBackground: "#111113",
                sidebarBackground: "#18181B",
                listBackground: "#111113",
                cardBackground: "#222226",
                searchFieldBackground: "#18181B",
                toolbarBackground: "#18181B",
                vibrantText: "#F4F4F5",
                secondaryText: "#A1A1AA",
                hairline: "#303036"
            )
        }
    }

    public func hexSet(isDark: Bool) -> HexSet? {
        isDark ? darkHexSet : lightHexSet
    }

    public struct WheelSeed: Equatable, Sendable {
        public let hue: Double
        public let tintStrength: Double
        public let harmony: AccentHarmony

        public init(hue: Double, tintStrength: Double, harmony: AccentHarmony) {
            self.hue = hue
            self.tintStrength = tintStrength
            self.harmony = harmony
        }
    }

    /// Maps legacy discrete `SurfacePalette` values onto equivalent OKLCH wheel coordinates
    /// for first-launch UserDefaults and `SettingsSnapshot` migration.
    public var legacyWheelSeed: WheelSeed {
        switch self {
        case .default:       return WheelSeed(hue: 245, tintStrength: 0, harmony: .matched)
        case .slate:         return WheelSeed(hue: 235, tintStrength: 36, harmony: .matched)
        case .sepia:         return WheelSeed(hue: 78, tintStrength: 48, harmony: .matched)
        case .forest:        return WheelSeed(hue: 148, tintStrength: 42, harmony: .matched)
        case .berry:         return WheelSeed(hue: 348, tintStrength: 44, harmony: .matched)
        case .rosePine:      return WheelSeed(hue: 284, tintStrength: 48, harmony: .analogous)
        case .monochromeInk: return WheelSeed(hue: 255, tintStrength: 16, harmony: .matched)
        }
    }
}

// MARK: - BadgePillStyle & FirstShipMarkerStyle

/// Visual treatment for AO3 tag pills, decoupled from the color palette.
public enum BadgePillStyle: Int, CaseIterable, Codable, Identifiable, Sendable {
    case tinted = 2
    case solid = 0
    case outline = 3

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .tinted:  return "Tinted"
        case .solid:   return "Solid"
        case .outline: return "Outline"
        }
    }

    /// Maps persisted raw values to active styles, migrating removed raw value `1`
    /// (legacy Severity Focus) cleanly to `.tinted`.
    public static func fromStoredRawValue(_ raw: Int) -> BadgePillStyle {
        BadgePillStyle(rawValue: raw) ?? .tinted
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(Int.self)
        self = Self.fromStoredRawValue(raw)
    }
}

/// Visual emphasis applied to the first-listed relationship tag on a work row.
public enum FirstShipMarkerStyle: Int, CaseIterable, Codable, Identifiable, Sendable {
    case iconBold = 0
    case boldOnly = 1
    case off = 2

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .iconBold: return "Icon + Bold"
        case .boldOnly: return "Bold Only"
        case .off:      return "Off"
        }
    }
}

// MARK: - BadgeColorPalette

/// Streamlined pill & badge color modes (`Default`, `Semantic`, `Surface Harmony`, `Editorial`, `Monochrome`).
/// Preserves rawValue fallback mapping for legacy stored values (`4, 7, 8, 9, 10`).
public enum BadgeColorPalette: Int, CaseIterable, Codable, Identifiable, Sendable {
    case monochrome = 1
    case `default` = 2
    case semantic = 3
    case accent = 5
    case editorial = 6

    public var id: Int { rawValue }

    /// Display order for settings pickers.
    public static let pickerOrder: [BadgeColorPalette] = [
        .default, .semantic, .accent, .editorial, .monochrome
    ]

    /// Maps current and legacy raw values (`4` Tinted, `7` Pastel, `8` Vivid, `9` Nordic, `10` Vintage)
    /// into active `BadgeColorPalette` cases without failing.
    public static func fromStoredRawValue(_ rawValue: Int) -> BadgeColorPalette {
        if let direct = BadgeColorPalette(rawValue: rawValue) {
            return direct
        }
        switch rawValue {
        case 4:          return .semantic
        case 8:          return .default
        case 7, 9, 10:   return .editorial
        default:         return .default
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(Int.self)
        self = Self.fromStoredRawValue(raw)
    }

    public var displayName: String {
        switch self {
        case .monochrome: return "Monochrome"
        case .default:    return "Default"
        case .semantic:   return "Semantic"
        case .accent:     return "Surface Harmony"
        case .editorial:  return "Editorial"
        }
    }

    public var summaryDescription: String {
        switch self {
        case .monochrome:
            return "Neutral grayscale pills with minimal visual distraction."
        case .default:
            return "Uniform color-coded hues per AO3 tag category."
        case .semantic:
            return "Traffic-light severity for ratings and warnings; cool tones for metadata."
        case .accent:
            return "Harmonic hues derived dynamically from your active surface accent."
        case .editorial:
            return "Muted earth and mineral tones that harmonize with paper surfaces."
        }
    }
}

// MARK: - ReaderToolbarStyle

/// Controls how the Reader window's titlebar/toolbar is styled (Nectar `ToolbarStyle` parity).
public enum ReaderToolbarStyle: Int, CaseIterable, Codable, Identifiable, Sendable {
    case `default` = 0
    case blend = 1
    case tinted = 2

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .default: return "Default"
        case .blend:   return "Blend with Paper"
        case .tinted:  return "Tinted (Surface Palette)"
        }
    }

    public var summaryDescription: String {
        switch self {
        case .default:
            return "Uses standard macOS window chrome."
        case .blend:
            return "Blends the Reader titlebar into the current paper theme background."
        case .tinted:
            return "Tints the Reader titlebar using the active Surface Palette."
        }
    }
}

// MARK: - FilterBarStyle

/// Visual styling presets for the active filter ribbon above the library list.
public enum FilterBarStyle: Int, CaseIterable, Codable, Identifiable, Sendable {
    case standard = 0
    case deep = 1
    case glass = 2

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return "Default"
        case .deep:     return "Deep Contrast"
        case .glass:    return "Glassy"
        }
    }

    public var summaryDescription: String {
        switch self {
        case .standard:
            return "Clean header strip matched to the window toolbar surface."
        case .deep:
            return "Higher-contrast surface that anchors the filter ribbon above the rows."
        case .glass:
            return "Translucent frosted glass material that softly blends underlying tones."
        }
    }
}

// MARK: - RowDensity

/// Vertical padding and spacing density for library rows and the email sidebar.
public enum RowDensity: Int, CaseIterable, Codable, Identifiable, Sendable {
    case compact = 0
    case comfortable = 1

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .compact:     return "Compact"
        case .comfortable: return "Comfortable"
        }
    }

    public var rowVerticalPadding: CGFloat {
        switch self {
        case .compact:     return 6
        case .comfortable: return 10
        }
    }

    public var insetCardSpacing: CGFloat {
        switch self {
        case .compact:     return 5
        case .comfortable: return 8
        }
    }

    public var emailSidebarIntercellSpacing: CGFloat {
        switch self {
        case .compact:     return 0
        case .comfortable: return 3
        }
    }
}

/// Shared visual constants for inset cards and active filter ribbon pills.
enum ChromeStyleDefaults {
    static let insetCardCornerRadius: CGFloat = 10

    static func filterPillFillColor(accent: Color, isNegated: Bool) -> Color {
        (isNegated ? Color.red : accent).opacity(isNegated ? 0.22 : 0.28)
    }

    static func filterPillBorderColor(accent: Color, isNegated: Bool) -> Color {
        (isNegated ? Color.red : accent).opacity(0.60)
    }

    static let filterPillBorderWidth: CGFloat = 1.0
    static let filterPillPrimaryText: Color = .primary
    static let filterPillSecondaryText: Color = .secondary

    static func filterPillDismissIconColor(isNegated: Bool) -> Color {
        isNegated ? Color.red.opacity(0.8) : .secondary
    }
}
