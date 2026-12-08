import AppKit
import XCTest
@testable import Ambrosia

@MainActor
final class ThemePalettesTests: XCTestCase {

    func testAllSurfacePaletteHexSetsParseAndDifferLightVsDark() {
        XCTAssertNil(SurfacePalette.default.lightHexSet)
        XCTAssertNil(SurfacePalette.default.darkHexSet)

        for palette in SurfacePalette.allCases where palette != .default {
            guard let light = palette.lightHexSet, let dark = palette.darkHexSet else {
                XCTFail("Expected light and dark HexSets for \(palette)")
                continue
            }
            XCTAssertNotEqual(light, dark, "\(palette) should have distinct light and dark palettes")
            XCTAssertNotEqual(light.listBackground, light.cardBackground, "\(palette) light container vs card must differ")
            XCTAssertNotEqual(dark.listBackground, dark.cardBackground, "\(palette) dark container vs card must differ")

            for hex in [
                light.windowBackground, light.sidebarBackground, light.listBackground,
                light.cardBackground, light.searchFieldBackground, light.toolbarBackground,
                light.vibrantText, light.secondaryText, light.hairline,
                dark.windowBackground, dark.sidebarBackground, dark.listBackground,
                dark.cardBackground, dark.searchFieldBackground, dark.toolbarBackground,
                dark.vibrantText, dark.secondaryText, dark.hairline
            ] {
                XCTAssertNotNil(NSColor(cssHex: hex), "Invalid hex \(hex) in \(palette)")
            }
        }
    }

    func testAllAccentPalettesParseCleanly() {
        XCTAssertNil(AppAccentPalette.default.primaryHex)
        XCTAssertNil(AppAccentPalette.default.secondaryHex)

        for accent in AppAccentPalette.allCases where accent != .default {
            XCTAssertNotNil(accent.primaryHex.flatMap { NSColor(cssHex: $0) }, "Invalid primary hex for \(accent)")
            XCTAssertNotNil(accent.secondaryHex.flatMap { NSColor(cssHex: $0) }, "Invalid secondary hex for \(accent)")
        }
    }

    func testBadgeColorTableCoversAllPalettesAndRoles() {
        let roles: [AO3TagRole] = [
            .rating, .fandom, .relationship, .character, .category, .warning, .freeform
        ]
        let sampleLabels: [AO3TagRole: String] = [
            .rating: "Explicit",
            .fandom: "Test Fandom",
            .relationship: "A/B",
            .character: "Character A",
            .category: "M/M",
            .warning: "Major Character Death",
            .freeform: "Angst"
        ]

        for palette in BadgeColorPalette.allCases {
            for role in roles {
                let label = sampleLabels[role] ?? "Tag"
                let resolved = BadgeColorTable.colors(
                    for: label,
                    role: role,
                    palette: palette,
                    accent: .rosePine
                )
                if palette == .tinted && !role.isNeutralRole {
                    XCTAssertNotNil(resolved.border, "Tinted non-regular pills should include a border")
                } else {
                    XCTAssertNil(resolved.border)
                }
            }
        }
    }

    func testThemePaletteStorePersistsAndResets() {
        let suiteName = "com.kyrielie.ambrosia.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create ephemeral UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ThemePaletteStore(userDefaults: defaults)
        XCTAssertEqual(store.appAccentPalette, .default)
        XCTAssertEqual(store.surfacePalette, .default)
        XCTAssertEqual(store.badgeColorPalette, .default)

        store.appAccentPalette = .berry
        store.surfacePalette = .slate
        store.badgeColorPalette = .semantic

        let reloaded = ThemePaletteStore(userDefaults: defaults)
        XCTAssertEqual(reloaded.appAccentPalette, .berry)
        XCTAssertEqual(reloaded.surfacePalette, .slate)
        XCTAssertEqual(reloaded.badgeColorPalette, .semantic)

        reloaded.resetToDefaults()
        XCTAssertEqual(reloaded.appAccentPalette, .default)
        XCTAssertEqual(reloaded.surfacePalette, .default)
        XCTAssertEqual(reloaded.badgeColorPalette, .default)
    }

    func testThemePaletteStoreFlagsToolbarStyleAndSurfaceResolution() {
        let suiteName = "com.kyrielie.ambrosia.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create ephemeral UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ThemePaletteStore(userDefaults: defaults)
        XCTAssertNil(store.resolvedSurfaceHexSet(isDark: false))
        XCTAssertNil(store.resolvedSurfaceHexSet(isDark: true))
        XCTAssertEqual(store.readerToolbarStyle, .default)
        XCTAssertEqual(store.filterBarStyle, .standard)
        XCTAssertFalse(store.tintLibraryTitlebar)
        XCTAssertTrue(store.showCardBorder)
        XCTAssertEqual(store.rowDensity, .comfortable)

        store.surfacePalette = .rosePine
        store.readerToolbarStyle = .tinted
        store.filterBarStyle = .glass
        store.useInsetCards = true
        store.tintLibraryTitlebar = true
        store.showCardBorder = false
        store.rowDensity = .compact

        let reloaded = ThemePaletteStore(userDefaults: defaults)
        XCTAssertEqual(reloaded.readerToolbarStyle, .tinted)
        XCTAssertEqual(reloaded.filterBarStyle, .glass)
        XCTAssertTrue(reloaded.useInsetCards)
        XCTAssertTrue(reloaded.tintLibraryTitlebar)
        XCTAssertFalse(reloaded.showCardBorder)
        XCTAssertEqual(reloaded.rowDensity, .compact)
        XCTAssertEqual(reloaded.resolvedSurfaceHexSet(isDark: false), SurfacePalette.rosePine.lightHexSet)
        XCTAssertEqual(reloaded.resolvedSurfaceHexSet(isDark: true), SurfacePalette.rosePine.darkHexSet)
        XCTAssertEqual(SurfacePalette.rosePine.matchingAccent, .rosePine)

        reloaded.resetToDefaults()
        XCTAssertEqual(reloaded.readerToolbarStyle, .default)
        XCTAssertEqual(reloaded.filterBarStyle, .standard)
        XCTAssertFalse(reloaded.useInsetCards)
        XCTAssertFalse(reloaded.tintLibraryTitlebar)
        XCTAssertTrue(reloaded.showCardBorder)
        XCTAssertEqual(reloaded.rowDensity, .comfortable)

        defaults.removeObject(forKey: "theme.filterBarStyle")
        defaults.set(true, forKey: "theme.useDeepFilterBar")
        let migrated = ThemePaletteStore(userDefaults: defaults)
        XCTAssertEqual(migrated.filterBarStyle, .deep)
    }
}
