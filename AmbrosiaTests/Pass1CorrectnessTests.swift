// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

@MainActor
final class Pass1CorrectnessTests: XCTestCase {

    func testReaderThemeCurrentIgnoresRetiredThemes() {
        let paperDark = ReaderTheme.paper.dark
        let resolved = ReaderTheme.current(bg: paperDark.background, fg: paperDark.text)
        XCTAssertEqual(resolved, .paper)
        XCTAssertNotEqual(resolved, .night)
        XCTAssertNotEqual(resolved, .dark)
    }

    func testThreadSafeDerivedSurfaceMatchesSharedStore() {
        let store = ThemePaletteStore.shared
        let originalHue = store.seedHue
        let originalTint = store.tintStrength
        defer {
            store.seedHue = originalHue
            store.tintStrength = originalTint
        }

        store.seedHue = 140
        store.tintStrength = 50
        let expectedLight = store.resolvedDerivedSurface(isDark: false)
        let expectedDark = store.resolvedDerivedSurface(isDark: true)

        XCTAssertEqual(ThemePaletteStore.threadSafeDerivedSurface(isDark: false).card, expectedLight.card)
        XCTAssertEqual(ThemePaletteStore.threadSafeDerivedSurface(isDark: true).card, expectedDark.card)
    }

    func testSolidBadgeContrastInDarkMode() {
        let darkSurface = OKLCHColorEngine.deriveSurface(hue: 235, tintStrength: 45, harmony: .matched, isDark: true)
        for palette in BadgeColorPalette.allCases {
            let resolved = BadgeColorTable.colors(
                for: "Explicit",
                role: .rating,
                palette: palette,
                accent: .rosePine,
                pillStyle: .solid,
                isDark: true,
                surface: darkSurface
            )
            XCTAssertEqual(resolved.foregroundHex, "#FFFFFF")
            if let solidBg = resolved.solidBackgroundHex {
                XCTAssertGreaterThanOrEqual(OKLCHColorEngine.wcagContrastRatio("#FFFFFF", solidBg), 4.5)
            } else {
                XCTFail("Expected solidBackgroundHex for solid pill style")
            }
        }
    }
}
