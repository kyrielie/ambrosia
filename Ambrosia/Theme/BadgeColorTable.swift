// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

/// Centralized pill & badge color resolution across List View, Series Rows,
/// Email Sidebar/Detail, and Activity Feed, driven by `BadgeColorPalette`
/// and `AppAccentPalette`.
enum BadgeColorTable {

    struct ResolvedColors: Equatable {
        let background: Color
        let foreground: Color
        let border: Color?
        let nsBackground: NSColor
        let nsForeground: NSColor
    }

    // MARK: - Semantic Lookup Tables (Nectar parity)

    private static let semanticRatingHex: [String: String] = [
        "General Audiences": "#6fa971",
        "Teen And Up Audiences": "#d9a941",
        "Mature": "#d97f3f",
        "Explicit": "#c0483f"
    ]

    private static let semanticCategoryHex: [String: String] = [
        "Gen": "#6d8ba7",
        "F/M": "#4d8f8b",
        "F/F": "#a8618f",
        "M/M": "#6a6db0",
        "Multi": "#8d75b3"
    ]

    private static let semanticWarningHex: [String: String] = [
        "Creator Chose Not To Use Archive Warnings": "#6fa971",
        "No Archive Warnings Apply": "#6fa971",
        "Graphic Depictions Of Violence": "#c0483f",
        "Major Character Death": "#c0483f",
        "Rape/Non-Con": "#c0483f",
        "Underage": "#c0483f"
    ]

    // MARK: - Resolution

    static func colors(
        for label: String,
        role: TagPillDisplay.Role,
        palette: BadgeColorPalette,
        accent: AppAccentPalette,
        isSelected: Bool = false
    ) -> ResolvedColors {
        if palette == .monochrome || role == .regular {
            let bg = isSelected
                ? Color.secondary.opacity(0.28)
                : Color(nsColor: .controlBackgroundColor)
            let fg: Color = isSelected ? .primary : .secondary
            return ResolvedColors(
                background: bg,
                foreground: fg,
                border: nil,
                nsBackground: .quaternaryLabelColor,
                nsForeground: .secondaryLabelColor
            )
        }

        let nsHue: NSColor
        switch palette {
        case .monochrome:
            nsHue = .secondaryLabelColor
        case .default:
            nsHue = defaultNSColor(for: role)
        case .semantic, .tinted:
            nsHue = semanticNSColor(for: label, role: role)
        case .accent:
            nsHue = accentNSColor(for: role, accent: accent)
        case .editorial:
            nsHue = customNSColor(for: role, palette: .editorial)
        case .pastel:
            nsHue = customNSColor(for: role, palette: .pastel)
        case .vivid:
            nsHue = customNSColor(for: role, palette: .vivid)
        case .nordic:
            nsHue = customNSColor(for: role, palette: .nordic)
        case .vintage:
            nsHue = customNSColor(for: role, palette: .vintage)
        }

        let swiftHue = Color(nsColor: nsHue)

        if palette == .tinted {
            let bg = isSelected ? swiftHue.opacity(0.28) : swiftHue.opacity(0.10)
            let border = swiftHue.opacity(isSelected ? 0.45 : 0.24)
            return ResolvedColors(
                background: bg,
                foreground: isSelected ? .primary : swiftHue,
                border: border,
                nsBackground: nsHue.withAlphaComponent(0.10),
                nsForeground: nsHue
            )
        }

        // In `.semantic`, fandom/relationship/character stay neutral so severity tags pop
        if palette == .semantic && (role == .fandom || role == .relationship || role == .character) {
            return ResolvedColors(
                background: isSelected ? Color.secondary.opacity(0.28) : Color(nsColor: .controlBackgroundColor),
                foreground: isSelected ? .primary : .secondary,
                border: nil,
                nsBackground: .quaternaryLabelColor,
                nsForeground: .secondaryLabelColor
            )
        }

        return ResolvedColors(
            background: isSelected ? swiftHue.opacity(0.35) : swiftHue.opacity(0.18),
            foreground: isSelected ? .primary : swiftHue,
            border: nil,
            nsBackground: nsHue.withAlphaComponent(0.16),
            nsForeground: nsHue
        )
    }

    // MARK: - Helpers

    private static func defaultNSColor(for role: TagPillDisplay.Role) -> NSColor {
        switch role {
        case .rating:       return .systemOrange
        case .fandom:       return .systemPurple
        case .relationship: return .systemPink
        case .character:    return .systemTeal
        case .category:     return .systemBlue
        case .warning:      return .systemRed
        case .regular:      return .secondaryLabelColor
        }
    }

    private static func semanticNSColor(for label: String, role: TagPillDisplay.Role) -> NSColor {
        switch role {
        case .rating:
            return semanticRatingHex[label].flatMap { NSColor(cssHex: $0) } ?? .systemOrange
        case .category:
            return semanticCategoryHex[label].flatMap { NSColor(cssHex: $0) } ?? .systemBlue
        case .warning:
            return semanticWarningHex[label].flatMap { NSColor(cssHex: $0) } ?? .systemRed
        case .fandom:
            return .systemPurple
        case .relationship:
            return .systemPink
        case .character:
            return .systemTeal
        case .regular:
            return .secondaryLabelColor
        }
    }

    private static func accentNSColor(for role: TagPillDisplay.Role, accent: AppAccentPalette) -> NSColor {
        let baseHex = accent.primaryHex ?? "#3e8fb0"
        guard let base = NSColor(cssHex: baseHex)?.usingColorSpace(.sRGB) else {
            return defaultNSColor(for: role)
        }
        var hue: CGFloat = 0
        var sat: CGFloat = 0
        var bri: CGFloat = 0
        var alpha: CGFloat = 0
        base.getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)

        let offset: CGFloat
        switch role {
        case .rating:       offset = 0.0
        case .category:     offset = 0.12
        case .fandom:       offset = 0.25
        case .relationship: offset = 0.40
        case .character:    offset = 0.55
        case .warning:      offset = 0.50
        case .regular:      return .secondaryLabelColor
        }

        let rotated = (hue + offset).truncatingRemainder(dividingBy: 1.0)
        return NSColor(hue: rotated < 0 ? rotated + 1.0 : rotated, saturation: sat, brightness: bri, alpha: 1.0)
    }

    private static func customNSColor(for role: TagPillDisplay.Role, palette: BadgeColorPalette) -> NSColor {
        let hexMap: [TagPillDisplay.Role: String]
        switch palette {
        case .editorial:
            hexMap = [
                .rating: "#8b5e3c", .fandom: "#6f5f90", .relationship: "#a85c6b",
                .character: "#4d7c73", .category: "#54708f", .warning: "#9e4747"
            ]
        case .pastel:
            hexMap = [
                .rating: "#d9926b", .fandom: "#9d8cc7", .relationship: "#d484a3",
                .character: "#6fb3a6", .category: "#7ba5cf", .warning: "#d47272"
            ]
        case .vivid:
            hexMap = [
                .rating: "#e07a16", .fandom: "#8442d6", .relationship: "#d9327c",
                .character: "#129e8d", .category: "#2474db", .warning: "#d62839"
            ]
        case .nordic:
            hexMap = [
                .rating: "#b87a4b", .fandom: "#687099", .relationship: "#9e5a6f",
                .character: "#3b8280", .category: "#4a769e", .warning: "#a6444c"
            ]
        case .vintage:
            hexMap = [
                .rating: "#b57435", .fandom: "#6e5078", .relationship: "#9c4855",
                .character: "#5c7a52", .category: "#4c6482", .warning: "#8c3333"
            ]
        default:
            return defaultNSColor(for: role)
        }
        return hexMap[role].flatMap { NSColor(cssHex: $0) } ?? .secondaryLabelColor
    }
}
