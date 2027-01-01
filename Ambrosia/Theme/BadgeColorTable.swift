// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import AppKit
import SwiftUI

/// Centralized pill & badge color resolution across List View, Series Rows,
/// Email Sidebar/Detail, and Activity Feed, driven by `BadgeColorPalette`,
/// `BadgePillStyle`, and the active OKLCH surface.
enum BadgeColorTable {

    struct ResolvedColors: Equatable {
        let background: Color
        let foreground: Color
        let border: Color?
        let nsBackground: NSColor
        let nsForeground: NSColor
        let foregroundHex: String
        let solidBackgroundHex: String?
    }

    // MARK: - Category-Based Default Palette

    private static func defaultBaseHex(for role: AO3TagRole) -> String {
        switch role {
        case .rating:               return "#C46D1B"
        case .warning:              return "#C23B3B"
        case .category:             return "#2F6DB5"
        case .fandom:               return "#7552B8"
        case .relationship:         return "#C4457A"
        case .platonicRelationship: return "#2F8096"
        case .character:            return "#288476"
        case .freeform, .unknown:   return "#6E6E73"
        }
    }

    // MARK: - Value-Based Semantic Palette

    private static let semanticRatingHex: [String: String] = [
        "General Audiences": "#3A874D",
        "Teen And Up Audiences": "#B5841A",
        "Mature": "#C96824",
        "Explicit": "#C23B3B"
    ]

    private static let semanticCategoryHex: [String: String] = [
        "Gen": "#567799",
        "F/M": "#38807C",
        "F/F": "#9E4F84",
        "M/M": "#5A5FA8",
        "Multi": "#7A60A8"
    ]

    private static let semanticWarningHex: [String: String] = [
        "Creator Chose Not To Use Archive Warnings": "#48855D",
        "No Archive Warnings Apply": "#48855D",
        "Graphic Depictions Of Violence": "#C23B3B",
        "Major Character Death": "#C23B3B",
        "Rape/Non-Con": "#C23B3B",
        "Underage": "#C23B3B"
    ]

    private static func semanticBaseHex(for label: String, role: AO3TagRole) -> String {
        switch role {
        case .rating:
            return semanticRatingHex[label] ?? "#C46D1B"
        case .category:
            return semanticCategoryHex[label] ?? "#567799"
        case .warning:
            return semanticWarningHex[label] ?? "#C23B3B"
        case .fandom:
            return "#646B96"
        case .relationship:
            return "#A65375"
        case .platonicRelationship:
            return "#467E8C"
        case .character:
            return "#477D74"
        case .freeform, .unknown:
            return "#6E6E73"
        }
    }

    // MARK: - Editorial Palette

    private static func editorialBaseHex(for role: AO3TagRole) -> String {
        switch role {
        case .rating:               return "#8B5E3C"
        case .warning:              return "#9E4747"
        case .category:             return "#54708F"
        case .fandom:               return "#6F5F90"
        case .relationship:         return "#A85C6B"
        case .platonicRelationship: return "#4C7A85"
        case .character:            return "#4D7C73"
        case .freeform, .unknown:   return "#6E6E73"
        }
    }

    // MARK: - Surface Harmony (Accent) Palette

    private static func surfaceHarmonyBaseHex(
        for role: AO3TagRole,
        accent: AppAccentPalette,
        surface: OKLCHDerivedSurface,
        isDark: Bool
    ) -> String {
        let seedHex = accent.primaryHex ?? surface.accent
        let baseHue = hueDegrees(of: seedHex)

        let offset: Double
        switch role {
        case .rating:               offset = 0
        case .warning:              offset = 175
        case .category:             offset = 38
        case .fandom:               offset = 85
        case .relationship:         offset = 135
        case .platonicRelationship: offset = 215
        case .character:            offset = 265
        case .freeform, .unknown:   return surface.secondaryText
        }

        let targetHue = OKLCHColorEngine.normalizeHue(baseHue + offset)
        return OKLCHColorEngine.oklchToHex(
            lightness: isDark ? 0.62 : 0.48,
            chroma: 0.135,
            hueDegrees: targetHue
        )
    }

    // MARK: - Memoization Cache

    private struct CacheKey: Hashable {
        let role: AO3TagRole
        let semanticKey: String
        let palette: BadgeColorPalette
        let accent: AppAccentPalette
        let isSelected: Bool
        let pillStyle: BadgePillStyle
        let isDark: Bool
        let surfaceCard: String
        let surfaceText: String
        let surfaceSecondaryText: String
        let surfaceAccent: String
    }

    private final class ColorCache: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [CacheKey: ResolvedColors] = [:]
        private let maxEntries = 512

        func get(_ key: CacheKey) -> ResolvedColors? {
            lock.lock()
            defer { lock.unlock() }
            return storage[key]
        }

        func set(_ value: ResolvedColors, for key: CacheKey) {
            lock.lock()
            defer { lock.unlock() }
            if storage.count >= maxEntries {
                storage.removeAll(keepingCapacity: true)
            }
            storage[key] = value
        }

        func clear() {
            lock.lock()
            defer { lock.unlock() }
            storage.removeAll(keepingCapacity: false)
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return storage.count
        }
    }

    private static let cache = ColorCache()

    /// Clears resolved badge color entries and releases backing storage.
    static func clearCache() {
        cache.clear()
    }

    private static let defaultLightSurface = OKLCHColorEngine.deriveSurface(
        hue: 245,
        tintStrength: 0,
        harmony: .matched,
        isDark: false
    )

    private static let defaultDarkSurface = OKLCHColorEngine.deriveSurface(
        hue: 245,
        tintStrength: 0,
        harmony: .matched,
        isDark: true
    )

    static func clearCacheForTesting() {
        cache.clear()
    }

    static var cacheCountForTesting: Int {
        cache.count
    }

    private static func semanticCacheKey(for label: String, role: AO3TagRole, palette: BadgeColorPalette) -> String {
        guard palette == .semantic else { return "" }
        switch role {
        case .rating:
            return semanticRatingHex[label] != nil ? label : ""
        case .category:
            return semanticCategoryHex[label] != nil ? label : ""
        case .warning:
            return semanticWarningHex[label] != nil ? label : ""
        default:
            return ""
        }
    }

    // MARK: - Resolution

    static func colors(
        for label: String,
        role: AO3TagRole,
        palette: BadgeColorPalette,
        accent: AppAccentPalette,
        isSelected: Bool = false,
        pillStyle: BadgePillStyle = .tinted,
        isDark: Bool = false,
        surface: OKLCHDerivedSurface? = nil,
        distinguishPlatonic: Bool = true
    ) -> ResolvedColors {
        let activeSurface = surface ?? (isDark ? defaultDarkSurface : defaultLightSurface)
        let effectiveRole: AO3TagRole = (role == .platonicRelationship && !distinguishPlatonic)
            ? .relationship
            : role

        let key = CacheKey(
            role: effectiveRole,
            semanticKey: semanticCacheKey(for: label, role: effectiveRole, palette: palette),
            palette: palette,
            accent: accent,
            isSelected: isSelected,
            pillStyle: pillStyle,
            isDark: isDark,
            surfaceCard: activeSurface.card,
            surfaceText: activeSurface.text,
            surfaceSecondaryText: activeSurface.secondaryText,
            surfaceAccent: activeSurface.accent
        )
        if let cached = cache.get(key) {
            return cached
        }

        let resolved = computeColors(for: label, key: key, activeSurface: activeSurface)
        cache.set(resolved, for: key)
        return resolved
    }

    private static func computeColors(
        for label: String,
        key: CacheKey,
        activeSurface: OKLCHDerivedSurface
    ) -> ResolvedColors {
        let effectiveRole = key.role
        let palette = key.palette
        let accent = key.accent
        let isSelected = key.isSelected
        let pillStyle = key.pillStyle
        let isDark = key.isDark

        // Neutral/freeform and Monochrome pills use surface-matched translucent fills
        // rather than opaque system controlBackgroundColor boxes.
        if effectiveRole.isNeutralRole || (palette == .monochrome && pillStyle != .solid) {
            let textColor = Color(hex: activeSurface.text) ?? .primary
            let secondaryColor = Color(hex: activeSurface.secondaryText) ?? .secondary
            let textNS = NSColor(cssHex: activeSurface.text) ?? .labelColor
            let secondaryNS = NSColor(cssHex: activeSurface.secondaryText) ?? .secondaryLabelColor
            let fillAlpha: Double = isSelected ? 0.24 : (isDark ? 0.13 : 0.08)
            let fgHex = isSelected ? activeSurface.text : activeSurface.secondaryText
            return ResolvedColors(
                background: textColor.opacity(fillAlpha),
                foreground: isSelected ? textColor : secondaryColor,
                border: pillStyle == .outline ? secondaryColor.opacity(0.35) : nil,
                nsBackground: textNS.withAlphaComponent(fillAlpha),
                nsForeground: isSelected ? textNS : secondaryNS,
                foregroundHex: fgHex,
                solidBackgroundHex: nil
            )
        }

        let baseHex: String
        switch palette {
        case .monochrome:
            baseHex = activeSurface.secondaryText
        case .default:
            baseHex = defaultBaseHex(for: effectiveRole)
        case .semantic:
            baseHex = semanticBaseHex(for: label, role: effectiveRole)
        case .accent:
            baseHex = surfaceHarmonyBaseHex(for: effectiveRole, accent: accent, surface: activeSurface, isDark: isDark)
        case .editorial:
            baseHex = editorialBaseHex(for: effectiveRole)
        }

        let nsBase = NSColor(cssHex: baseHex) ?? .secondaryLabelColor
        let swiftBase = Color(nsColor: nsBase)

        switch pillStyle {
        case .solid:
            let hue = hueDegrees(of: baseHex)
            let targetChroma: Double = palette == .monochrome ? 0.0 : (isDark ? 0.16 : 0.14)
            let baseMeetsWhiteContrast = OKLCHColorEngine.wcagContrastRatio("#FFFFFF", baseHex) >= 4.5
            let baseSeparatesFromCard = !isDark || OKLCHColorEngine.wcagContrastRatio(baseHex, activeSurface.card) >= 1.35
            let solidBgHex = (baseMeetsWhiteContrast && baseSeparatesFromCard)
                ? baseHex
                : OKLCHColorEngine.solveAccessibleAccent(
                    hue: hue,
                    baseChroma: targetChroma,
                    cardHex: "#FFFFFF",
                    isDark: false,
                    minContrast: 4.5
                )
            let solidBgNS = NSColor(cssHex: solidBgHex) ?? nsBase
            let solidBgSwift = Color(nsColor: solidBgNS)
            let onHex = "#FFFFFF"
            let onNS = NSColor(cssHex: onHex) ?? .white
            let onSwift = Color(nsColor: onNS)
            return ResolvedColors(
                background: isSelected ? solidBgSwift.opacity(0.88) : solidBgSwift,
                foreground: onSwift,
                border: nil,
                nsBackground: solidBgNS,
                nsForeground: onNS,
                foregroundHex: onHex,
                solidBackgroundHex: solidBgHex
            )

        case .tinted:
            let hue = hueDegrees(of: baseHex)
            let accessibleTextHex = OKLCHColorEngine.solveAccessibleAccent(
                hue: hue,
                baseChroma: isDark ? 0.13 : 0.14,
                cardHex: activeSurface.card,
                isDark: isDark,
                minContrast: 4.6
            )
            let nsFg = NSColor(cssHex: accessibleTextHex) ?? nsBase
            let swiftFg = Color(nsColor: nsFg)
            let washAlpha: Double = isSelected ? 0.30 : (isDark ? 0.22 : 0.14)
            return ResolvedColors(
                background: swiftBase.opacity(washAlpha),
                foreground: swiftFg,
                border: nil,
                nsBackground: nsBase.withAlphaComponent(washAlpha),
                nsForeground: nsFg,
                foregroundHex: accessibleTextHex,
                solidBackgroundHex: nil
            )

        case .outline:
            let hue = hueDegrees(of: baseHex)
            let accessibleTextHex = OKLCHColorEngine.solveAccessibleAccent(
                hue: hue,
                baseChroma: isDark ? 0.13 : 0.14,
                cardHex: activeSurface.card,
                isDark: isDark,
                minContrast: 4.6
            )
            let nsFg = NSColor(cssHex: accessibleTextHex) ?? nsBase
            let swiftFg = Color(nsColor: nsFg)
            return ResolvedColors(
                background: isSelected ? swiftBase.opacity(0.18) : .clear,
                foreground: swiftFg,
                border: swiftFg.opacity(isSelected ? 0.85 : 0.55),
                nsBackground: isSelected ? nsBase.withAlphaComponent(0.18) : .clear,
                nsForeground: nsFg,
                foregroundHex: accessibleTextHex,
                solidBackgroundHex: nil
            )
        }
    }

    // MARK: - Helpers

    private static func hueDegrees(of hex: String) -> Double {
        guard let nsColor = NSColor(cssHex: hex)?.usingColorSpace(.sRGB) else {
            return 245.0
        }
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        nsColor.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Double(hue) * 360.0
    }
}
