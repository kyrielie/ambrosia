// SPDX-License-Identifier: GPL-3.0-only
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

/// App-wide accent hue (Nectar parity: 10 curated presets + System Default).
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
}

// MARK: - SurfacePalette

/// Coordinated chrome surface palettes (Nectar parity: Default + Slate, Sepia, Forest, Berry)
/// with explicit container vs. card contrast in both light and dark appearances.
public enum SurfacePalette: Int, CaseIterable, Codable, Identifiable, Sendable {
    case `default` = 0
    case slate = 1
    case sepia = 2
    case forest = 3
    case berry = 4

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .default: return "System Default"
        case .slate:   return "Slate"
        case .sepia:   return "Sepia"
        case .forest:  return "Forest"
        case .berry:   return "Berry"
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
                vibrantText: "#20242B"
            )
        case .sepia:
            return HexSet(
                windowBackground: "#E3D7BF",
                sidebarBackground: "#EDE4D3",
                listBackground: "#E3D7BF",
                cardBackground: "#F7EFDE",
                searchFieldBackground: "#EDE4D3",
                toolbarBackground: "#EDE4D3",
                vibrantText: "#3A2E1D"
            )
        case .forest:
            return HexSet(
                windowBackground: "#D6E0D1",
                sidebarBackground: "#E2E8DE",
                listBackground: "#D6E0D1",
                cardBackground: "#EEF3EA",
                searchFieldBackground: "#E2E8DE",
                toolbarBackground: "#E2E8DE",
                vibrantText: "#22301F"
            )
        case .berry:
            return HexSet(
                windowBackground: "#E2D2DA",
                sidebarBackground: "#EDE1E6",
                listBackground: "#E2D2DA",
                cardBackground: "#F5EAEF",
                searchFieldBackground: "#EDE1E6",
                toolbarBackground: "#EDE1E6",
                vibrantText: "#3D2030"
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
                vibrantText: "#F5F6F8"
            )
        case .sepia:
            return HexSet(
                windowBackground: "#1E1810",
                sidebarBackground: "#2B2318",
                listBackground: "#1E1810",
                cardBackground: "#332A1D",
                searchFieldBackground: "#2B2318",
                toolbarBackground: "#2B2318",
                vibrantText: "#F3E7CE"
            )
        case .forest:
            return HexSet(
                windowBackground: "#162014",
                sidebarBackground: "#22301F",
                listBackground: "#162014",
                cardBackground: "#26331F",
                searchFieldBackground: "#22301F",
                toolbarBackground: "#22301F",
                vibrantText: "#EAF1E5"
            )
        case .berry:
            return HexSet(
                windowBackground: "#1E1119",
                sidebarBackground: "#3D2030",
                listBackground: "#1E1119",
                cardBackground: "#32202A",
                searchFieldBackground: "#3D2030",
                toolbarBackground: "#3D2030",
                vibrantText: "#F3E2EA"
            )
        }
    }

    public func hexSet(isDark: Bool) -> HexSet? {
        isDark ? darkHexSet : lightHexSet
    }
}

// MARK: - BadgeColorPalette

/// Pill & badge color modes (Nectar parity: Monochrome, Default, Semantic, Tinted, Accent).
public enum BadgeColorPalette: Int, CaseIterable, Codable, Identifiable, Sendable {
    case monochrome = 1
    case `default` = 2
    case semantic = 3
    case tinted = 4
    case accent = 5

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .monochrome: return "Monochrome"
        case .default:    return "Default"
        case .semantic:   return "Semantic"
        case .tinted:     return "Tinted"
        case .accent:     return "Accent"
        }
    }

    public var summaryDescription: String {
        switch self {
        case .monochrome:
            return "Neutral grayscale pills with minimal visual distraction."
        case .default:
            return "Classic color-coded hues per AO3 tag category."
        case .semantic:
            return "Traffic-light severity for ratings & warnings; cool tones for categories."
        case .tinted:
            return "Translucent outline wash with crisp colored text."
        case .accent:
            return "Harmonic hues derived dynamically from your active Accent Color."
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
    case glossy = 3
    case toolbarMatch = 4

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .standard:     return "Default"
        case .deep:         return "Deep Contrast"
        case .glass:        return "Glassy"
        case .glossy:       return "Glossy (Lickable)"
        case .toolbarMatch: return "Match Toolbar"
        }
    }

    public var summaryDescription: String {
        switch self {
        case .standard:
            return "Distinct header strip separated from the book list by a crisp hairline."
        case .deep:
            return "Higher-contrast surface that anchors the filter ribbon above the rows."
        case .glass:
            return "Translucent frosted glass material that softly blends underlying tones."
        case .glossy:
            return "Aqua-inspired glossy sheen with top highlight and subtle depth gradient."
        case .toolbarMatch:
            return "Matches the window toolbar surface for a unified top chrome plane."
        }
    }
}
