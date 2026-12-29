// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - Accent Harmony & Mood Pin Sets

/// Relationship between the OKLCH Surface Wheel hue and the derived accent hue.
public enum AccentHarmony: Int, CaseIterable, Codable, Identifiable, Sendable {
    case matched = 0
    case analogous = 1
    case complementary = 2

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .matched:       return "Matched"
        case .analogous:     return "Analogous"
        case .complementary: return "Contrast"
        }
    }

    public var hueOffsetDegrees: Double {
        switch self {
        case .matched:       return 0
        case .analogous:     return 35
        case .complementary: return 180
        }
    }
}

/// Switchable curated preset collections pinned onto the OKLCH Surface Wheel.
public enum MoodPinSet: Int, CaseIterable, Codable, Identifiable, Sendable {
    case everyday = 0
    case japanese = 1
    case cinema = 2

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .everyday: return "Everyday"
        case .japanese: return "Japanese"
        case .cinema:   return "Cinema"
        }
    }
}

/// A single curated point on the OKLCH Surface & Accent Wheel.
public struct MoodPin: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let hue: Double
    public let tint: Double
    public let harmony: AccentHarmony
    public let dotHex: String

    public init(
        id: String,
        label: String,
        hue: Double,
        tint: Double,
        harmony: AccentHarmony,
        dotHex: String
    ) {
        self.id = id
        self.label = label
        self.hue = hue
        self.tint = tint
        self.harmony = harmony
        self.dotHex = dotHex
    }
}

/// Complete set of WCAG-verified surface, text, hairline, and accent hex tokens
/// derived from a single `(hue, tintStrength, harmony)` tuple.
public struct OKLCHDerivedSurface: Equatable, Sendable {
    public let list: String
    public let card: String
    public let toolbar: String
    public let sidebar: String
    public let window: String
    public let text: String
    public let secondaryText: String
    public let hairline: String
    public let accent: String

    public init(
        list: String,
        card: String,
        toolbar: String,
        sidebar: String,
        window: String,
        text: String,
        secondaryText: String,
        hairline: String,
        accent: String
    ) {
        self.list = list
        self.card = card
        self.toolbar = toolbar
        self.sidebar = sidebar
        self.window = window
        self.text = text
        self.secondaryText = secondaryText
        self.hairline = hairline
        self.accent = accent
    }
}

// MARK: - OKLCHColorEngine

/// Pure-Swift, AppKit-free perceptual OKLCH surface generator and WCAG 2.1
/// contrast solver.
public enum OKLCHColorEngine {

    // MARK: Curated Mood Pin Collections

    public static func pins(for set: MoodPinSet) -> [MoodPin] {
        switch set {
        case .everyday:
            return [
                MoodPin(id: "everyday-slate", label: "Slate", hue: 235, tint: 36, harmony: .matched, dotHex: "#627D98"),
                MoodPin(id: "everyday-parchment", label: "Parchment", hue: 78, tint: 46, harmony: .matched, dotHex: "#B89A67"),
                MoodPin(id: "everyday-sage", label: "Sage", hue: 148, tint: 42, harmony: .matched, dotHex: "#658F73"),
                MoodPin(id: "everyday-berry", label: "Berry", hue: 348, tint: 44, harmony: .matched, dotHex: "#B55A7A"),
                MoodPin(id: "everyday-twilight", label: "Twilight", hue: 284, tint: 48, harmony: .analogous, dotHex: "#7E6BA8"),
                MoodPin(id: "everyday-fjord", label: "Fjord", hue: 205, tint: 44, harmony: .matched, dotHex: "#4E8399"),
                MoodPin(id: "everyday-terracotta", label: "Terracotta", hue: 42, tint: 52, harmony: .analogous, dotHex: "#C27252"),
                MoodPin(id: "everyday-ink", label: "Ink", hue: 255, tint: 16, harmony: .matched, dotHex: "#5A5F6E")
            ]
        case .japanese:
            return [
                MoodPin(id: "jp-matcha", label: "Matcha", hue: 132, tint: 48, harmony: .analogous, dotHex: "#7A9463"),
                MoodPin(id: "jp-indigo", label: "Aizome", hue: 252, tint: 54, harmony: .matched, dotHex: "#49658E"),
                MoodPin(id: "jp-sakura", label: "Sakura", hue: 12, tint: 34, harmony: .analogous, dotHex: "#C9898E"),
                MoodPin(id: "jp-washi", label: "Washi", hue: 88, tint: 32, harmony: .matched, dotHex: "#B5A888"),
                MoodPin(id: "jp-persimmon", label: "Kaki", hue: 38, tint: 58, harmony: .complementary, dotHex: "#C66B48"),
                MoodPin(id: "jp-cypress", label: "Hinoki", hue: 168, tint: 44, harmony: .matched, dotHex: "#568A7E"),
                MoodPin(id: "jp-wisteria", label: "Fuji", hue: 296, tint: 42, harmony: .analogous, dotHex: "#8D75A8"),
                MoodPin(id: "jp-sumi", label: "Sumi", hue: 240, tint: 18, harmony: .matched, dotHex: "#585C66")
            ]
        case .cinema:
            return [
                MoodPin(id: "cinema-amber", label: "35mm Amber", hue: 64, tint: 56, harmony: .complementary, dotHex: "#BD8A47"),
                MoodPin(id: "cinema-teal", label: "Noir Teal", hue: 196, tint: 54, harmony: .complementary, dotHex: "#447F8F"),
                MoodPin(id: "cinema-velvet", label: "Matinee", hue: 332, tint: 50, harmony: .analogous, dotHex: "#A85678"),
                MoodPin(id: "cinema-meadow", label: "Pastoral", hue: 140, tint: 46, harmony: .analogous, dotHex: "#648F6C"),
                MoodPin(id: "cinema-dusk", label: "Blue Hour", hue: 264, tint: 52, harmony: .matched, dotHex: "#5D6CA8"),
                MoodPin(id: "cinema-ochre", label: "Desert Sun", hue: 48, tint: 62, harmony: .matched, dotHex: "#C47D44"),
                MoodPin(id: "cinema-crimson", label: "Darkroom", hue: 20, tint: 54, harmony: .matched, dotHex: "#B5514A"),
                MoodPin(id: "cinema-silver", label: "Silver Print", hue: 220, tint: 14, harmony: .matched, dotHex: "#646B75")
            ]
        }
    }

    // MARK: Normalization & Polar Wheel Helpers

    public static func normalizeHue(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0.0 }
        let remainder = degrees.truncatingRemainder(dividingBy: 360.0)
        return remainder < 0 ? remainder + 360.0 : remainder
    }

    public static func clampTintStrength(_ tintStrength: Double) -> Double {
        guard tintStrength.isFinite else { return 0.0 }
        return min(max(tintStrength, 0.0), 100.0)
    }

    /// Converts wheel offset `(dx, dy)` from center into `(hue, tintStrength)`.
    public static func polarToWheel(dx: Double, dy: Double, radius: Double) -> (hue: Double, tintStrength: Double) {
        guard radius > 0 else { return (0, 0) }
        let distance = min(hypot(dx, dy), radius)
        let angleDegrees = normalizeHue(atan2(dy, dx) * 180.0 / .pi)
        let tint = clampTintStrength((distance / radius) * 100.0)
        return (angleDegrees, tint)
    }

    /// Converts `(hue, tintStrength)` into `(dx, dy)` offset from wheel center.
    public static func wheelToPolar(hue: Double, tintStrength: Double, radius: Double) -> (dx: Double, dy: Double) {
        guard radius > 0 else { return (0, 0) }
        let clampedTint = clampTintStrength(tintStrength)
        let wheelRadius = (clampedTint / 100.0) * radius
        let radians = normalizeHue(hue) * .pi / 180.0
        return (wheelRadius * cos(radians), wheelRadius * sin(radians))
    }

    // MARK: OKLCH -> sRGB Gamut-Clamped Conversion

    private static func linearSRGB(lightness: Double, chroma: Double, hueDegrees: Double) -> (r: Double, g: Double, b: Double) {
        let radians = normalizeHue(hueDegrees) * .pi / 180.0
        let axisA = chroma * cos(radians)
        let axisB = chroma * sin(radians)

        let lPrime = lightness + 0.3963377774 * axisA + 0.2158037573 * axisB
        let mPrime = lightness - 0.1055613458 * axisA - 0.0638541728 * axisB
        let sPrime = lightness - 0.0894841775 * axisA - 1.2914855480 * axisB

        let lCube = lPrime * lPrime * lPrime
        let mCube = mPrime * mPrime * mPrime
        let sCube = sPrime * sPrime * sPrime

        let rLin = +4.0767416621 * lCube - 3.3077115913 * mCube + 0.2309699292 * sCube
        let gLin = -1.2684380046 * lCube + 2.6097574011 * mCube - 0.3413193965 * sCube
        let bLin = -0.0041960863 * lCube - 0.7034186147 * mCube + 1.7076147010 * sCube
        return (rLin, gLin, bLin)
    }

    private static func isInSRGBGamut(_ rgb: (r: Double, g: Double, b: Double)) -> Bool {
        let eps = 1e-6
        return rgb.r >= -eps && rgb.r <= 1.0 + eps
            && rgb.g >= -eps && rgb.g <= 1.0 + eps
            && rgb.b >= -eps && rgb.b <= 1.0 + eps
    }

    private static func linearToSRGBChannel(_ value: Double) -> Double {
        let clamped = min(max(value, 0.0), 1.0)
        if clamped <= 0.0031308 {
            return 12.92 * clamped
        }
        return 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
    }

    private static func srgbToLinearChannel(_ value: Double) -> Double {
        let clamped = min(max(value, 0.0), 1.0)
        if clamped <= 0.04045 {
            return clamped / 12.92
        }
        return pow((clamped + 0.055) / 1.055, 2.4)
    }

    /// Converts OKLCH `(lightness 0...1, chroma >= 0, hueDegrees 0...360)` into a `#RRGGBB`
    /// hex string, clamping chroma via binary search to stay inside the sRGB gamut while
    /// preserving hue and perceptual lightness.
    public static func oklchToHex(lightness: Double, chroma: Double, hueDegrees: Double) -> String {
        let safeL = lightness.isFinite ? lightness : 0.5
        let safeC = chroma.isFinite ? chroma : 0.0
        let safeH = normalizeHue(hueDegrees)
        let clampedL = min(max(safeL, 0.0), 1.0)
        let targetC = max(safeC, 0.0)
        var rgb = linearSRGB(lightness: clampedL, chroma: targetC, hueDegrees: safeH)

        if !isInSRGBGamut(rgb) && targetC > 0 {
            var low = 0.0
            var high = targetC
            for _ in 0..<14 {
                let mid = (low + high) * 0.5
                let candidate = linearSRGB(lightness: clampedL, chroma: mid, hueDegrees: safeH)
                if isInSRGBGamut(candidate) {
                    low = mid
                    rgb = candidate
                } else {
                    high = mid
                }
            }
            if !isInSRGBGamut(rgb) {
                rgb = linearSRGB(lightness: clampedL, chroma: low, hueDegrees: safeH)
            }
        }

        let rCh = linearToSRGBChannel(rgb.r.isFinite ? rgb.r : 0.0)
        let gCh = linearToSRGBChannel(rgb.g.isFinite ? rgb.g : 0.0)
        let bCh = linearToSRGBChannel(rgb.b.isFinite ? rgb.b : 0.0)
        let r8 = Int(round(min(max(rCh.isFinite ? rCh : 0.0, 0.0), 1.0) * 255.0))
        let g8 = Int(round(min(max(gCh.isFinite ? gCh : 0.0, 0.0), 1.0) * 255.0))
        let b8 = Int(round(min(max(bCh.isFinite ? bCh : 0.0, 0.0), 1.0) * 255.0))
        return String(format: "#%02X%02X%02X", r8, g8, b8)
    }

    // MARK: WCAG 2.1 Contrast & Accessible Accent Solver

    public static func parseHexRGB(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        return (red, green, blue)
    }

    public static func relativeLuminance(of hex: String) -> Double {
        guard let rgb = parseHexRGB(hex) else { return 0.5 }
        return 0.2126 * srgbToLinearChannel(rgb.r)
            + 0.7152 * srgbToLinearChannel(rgb.g)
            + 0.0722 * srgbToLinearChannel(rgb.b)
    }

    /// Standard WCAG 2.1 contrast ratio (`1.0...21.0`) between two `#RRGGBB` hex colors.
    public static func wcagContrastRatio(_ hexA: String, _ hexB: String) -> Double {
        let l1 = relativeLuminance(of: hexA)
        let l2 = relativeLuminance(of: hexB)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// Picks `#FFFFFF` or `#141416` for maximum contrast on a solid pill or badge background.
    public static func bestOnColor(for backgroundHex: String) -> String {
        let whiteContrast = wcagContrastRatio("#FFFFFF", backgroundHex)
        let inkContrast = wcagContrastRatio("#141416", backgroundHex)
        return whiteContrast >= inkContrast ? "#FFFFFF" : "#141416"
    }

    /// Adjusts OKLCH lightness (and gently reduces chroma only if needed) until the
    /// resulting color meets `minContrast` against `cardHex`.
    public static func solveAccessibleAccent(
        hue: Double,
        baseChroma: Double,
        cardHex: String,
        isDark: Bool,
        minContrast: Double = 4.85
    ) -> String {
        let normalizedHue = normalizeHue(hue)
        var lightness = isDark ? 0.74 : 0.48
        var chroma = max(baseChroma, 0.0)
        var candidate = oklchToHex(lightness: lightness, chroma: chroma, hueDegrees: normalizedHue)

        if wcagContrastRatio(candidate, cardHex) >= minContrast {
            return candidate
        }

        let step = isDark ? 0.015 : -0.015
        for _ in 0..<40 {
            lightness = min(max(lightness + step, 0.08), 0.96)
            candidate = oklchToHex(lightness: lightness, chroma: chroma, hueDegrees: normalizedHue)
            if wcagContrastRatio(candidate, cardHex) >= minContrast {
                return candidate
            }
            if (isDark && lightness >= 0.95) || (!isDark && lightness <= 0.12) {
                chroma *= 0.82
            }
        }

        return isDark ? "#F4F4F6" : "#1C1C1E"
    }

    // MARK: Parametric Surface Derivation

    /// Derives a complete, WCAG-verified surface palette from `(hue, tintStrength, harmony)`.
    /// Returns neutral system-matched defaults when `tintStrength <= 1.0`.
    public static func deriveSurface(
        hue: Double,
        tintStrength: Double,
        harmony: AccentHarmony,
        isDark: Bool
    ) -> OKLCHDerivedSurface {
        let clampedTint = clampTintStrength(tintStrength)
        if clampedTint <= 1.0 {
            if isDark {
                return OKLCHDerivedSurface(
                    list: "#141416",
                    card: "#1E1E22",
                    toolbar: "#1A1A1E",
                    sidebar: "#18181B",
                    window: "#161619",
                    text: "#F4F4F6",
                    secondaryText: "#A4A4AE",
                    hairline: "#2E2E34",
                    accent: "#58A6FF"
                )
            } else {
                return OKLCHDerivedSurface(
                    list: "#F2F2F5",
                    card: "#FFFFFF",
                    toolbar: "#EBEBEF",
                    sidebar: "#EAEAEF",
                    window: "#ECECF0",
                    text: "#1C1C1E",
                    secondaryText: "#5C5C62",
                    hairline: "#D6D6DC",
                    accent: "#0066CC"
                )
            }
        }

        let normalizedHue = normalizeHue(hue)
        let tintFactor = clampedTint / 100.0
        let accentHue = normalizeHue(normalizedHue + harmony.hueOffsetDegrees)

        if isDark {
            let list = oklchToHex(
                lightness: 0.175 + 0.020 * tintFactor,
                chroma: 0.008 + 0.028 * tintFactor,
                hueDegrees: normalizedHue
            )
            let card = oklchToHex(
                lightness: 0.228 + 0.022 * tintFactor,
                chroma: 0.009 + 0.030 * tintFactor,
                hueDegrees: normalizedHue
            )
            let toolbar = oklchToHex(
                lightness: 0.198 + 0.020 * tintFactor,
                chroma: 0.008 + 0.026 * tintFactor,
                hueDegrees: normalizedHue
            )
            let sidebar = oklchToHex(
                lightness: 0.188 + 0.020 * tintFactor,
                chroma: 0.008 + 0.026 * tintFactor,
                hueDegrees: normalizedHue
            )
            let window = oklchToHex(
                lightness: 0.165 + 0.018 * tintFactor,
                chroma: 0.007 + 0.024 * tintFactor,
                hueDegrees: normalizedHue
            )
            let text = solveAccessibleAccent(
                hue: normalizedHue,
                baseChroma: min(0.014 * tintFactor, 0.014),
                cardHex: card,
                isDark: true,
                minContrast: 11.0
            )
            let secondaryText = solveAccessibleAccent(
                hue: normalizedHue,
                baseChroma: min(0.024 * tintFactor, 0.022),
                cardHex: card,
                isDark: true,
                minContrast: 5.5
            )
            let hairline = oklchToHex(
                lightness: 0.320 + 0.025 * tintFactor,
                chroma: 0.010 + 0.024 * tintFactor,
                hueDegrees: normalizedHue
            )
            let accent = solveAccessibleAccent(
                hue: accentHue,
                baseChroma: 0.140,
                cardHex: card,
                isDark: true,
                minContrast: 4.85
            )
            return OKLCHDerivedSurface(
                list: list,
                card: card,
                toolbar: toolbar,
                sidebar: sidebar,
                window: window,
                text: text,
                secondaryText: secondaryText,
                hairline: hairline,
                accent: accent
            )
        } else {
            let list = oklchToHex(
                lightness: 0.942 - 0.032 * tintFactor,
                chroma: 0.008 + 0.032 * tintFactor,
                hueDegrees: normalizedHue
            )
            let card = oklchToHex(
                lightness: 0.985 - 0.014 * tintFactor,
                chroma: 0.004 + 0.016 * tintFactor,
                hueDegrees: normalizedHue
            )
            let toolbar = oklchToHex(
                lightness: 0.930 - 0.028 * tintFactor,
                chroma: 0.007 + 0.026 * tintFactor,
                hueDegrees: normalizedHue
            )
            let sidebar = oklchToHex(
                lightness: 0.922 - 0.030 * tintFactor,
                chroma: 0.007 + 0.026 * tintFactor,
                hueDegrees: normalizedHue
            )
            let window = oklchToHex(
                lightness: 0.936 - 0.030 * tintFactor,
                chroma: 0.007 + 0.028 * tintFactor,
                hueDegrees: normalizedHue
            )
            let text = solveAccessibleAccent(
                hue: normalizedHue,
                baseChroma: min(0.020 * tintFactor, 0.020),
                cardHex: card,
                isDark: false,
                minContrast: 11.0
            )
            let secondaryText = solveAccessibleAccent(
                hue: normalizedHue,
                baseChroma: min(0.028 * tintFactor, 0.024),
                cardHex: card,
                isDark: false,
                minContrast: 5.5
            )
            let hairline = oklchToHex(
                lightness: 0.842 - 0.038 * tintFactor,
                chroma: 0.010 + 0.024 * tintFactor,
                hueDegrees: normalizedHue
            )
            let accent = solveAccessibleAccent(
                hue: accentHue,
                baseChroma: 0.160,
                cardHex: card,
                isDark: false,
                minContrast: 4.85
            )
            return OKLCHDerivedSurface(
                list: list,
                card: card,
                toolbar: toolbar,
                sidebar: sidebar,
                window: window,
                text: text,
                secondaryText: secondaryText,
                hairline: hairline,
                accent: accent
            )
        }
    }
}
