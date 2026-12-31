import AppKit
import XCTest
@testable import Ambrosia

@MainActor
final class ThemePalettesTests: XCTestCase {

    func testOKLCHDerivedSurfaceHexSetsParseAndDifferLightVsDark() {
        for hue in stride(from: 0.0, through: 300.0, by: 60.0) {
            let light = OKLCHColorEngine.deriveSurface(hue: hue, tintStrength: 0.55, harmony: .matched, isDark: false)
            let dark = OKLCHColorEngine.deriveSurface(hue: hue, tintStrength: 0.55, harmony: .matched, isDark: true)
            XCTAssertNotEqual(light, dark)
            XCTAssertNotEqual(light.list, light.card)
            XCTAssertNotEqual(dark.list, dark.card)
            for hex in [light.window, light.sidebar, light.list, light.card, light.toolbar, light.text, light.secondaryText, light.hairline,
                        dark.window, dark.sidebar, dark.list, dark.card, dark.toolbar, dark.text, dark.secondaryText, dark.hairline] {
                XCTAssertNotNil(NSColor(cssHex: hex), "Invalid hex \(hex) at hue \(hue)")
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

    func testBadgeColorTableCoversAllPalettesStylesAndRoles() {
        let roles: [AO3TagRole] = [
            .rating, .fandom, .relationship, .platonicRelationship, .character, .category, .warning, .freeform
        ]
        let sampleLabels: [AO3TagRole: String] = [
            .rating: "Explicit",
            .fandom: "Test Fandom",
            .relationship: "A/B",
            .platonicRelationship: "A & B",
            .character: "Character A",
            .category: "M/M",
            .warning: "Major Character Death",
            .freeform: "Angst"
        ]

        for isDark in [false, true] {
            let surface = OKLCHColorEngine.deriveSurface(hue: 235, tintStrength: 45, harmony: .matched, isDark: isDark)
            for palette in BadgeColorPalette.allCases {
                for style in BadgePillStyle.allCases {
                    for role in roles {
                        let label = sampleLabels[role] ?? "Tag"
                        let resolved = BadgeColorTable.colors(
                            for: label,
                            role: role,
                            palette: palette,
                            accent: .rosePine,
                            pillStyle: style,
                            isDark: isDark,
                            surface: surface
                        )
                        if style == .outline {
                            XCTAssertNotNil(resolved.border, "Outline pills should include a border")
                        } else {
                            XCTAssertNil(resolved.border)
                        }
                        if let solidBg = resolved.solidBackgroundHex {
                            XCTAssertEqual(resolved.foregroundHex, "#FFFFFF", "Solid pills must use consistent white text")
                            let contrast = OKLCHColorEngine.wcagContrastRatio(resolved.foregroundHex, solidBg)
                            XCTAssertGreaterThanOrEqual(contrast, 4.5)
                        } else {
                            let contrast = OKLCHColorEngine.wcagContrastRatio(resolved.foregroundHex, surface.card)
                            XCTAssertGreaterThanOrEqual(
                                contrast,
                                4.5,
                                "Failed AA contrast for palette=\(palette) style=\(style) role=\(role) dark=\(isDark)"
                            )
                        }
                        if role.isNeutralRole {
                            XCTAssertNotEqual(resolved.nsBackground, .controlBackgroundColor)
                        }
                    }
                }
            }
        }
    }

    func testDefaultPaletteIsCategoryBasedAndSemanticPaletteIsValueBased() {
        let lightSurface = OKLCHColorEngine.deriveSurface(hue: 245, tintStrength: 0, harmony: .matched, isDark: false)
        let defaultGen = BadgeColorTable.colors(
            for: "General Audiences", role: .rating, palette: .default, accent: .default,
            pillStyle: .solid, isDark: false, surface: lightSurface
        )
        let defaultExp = BadgeColorTable.colors(
            for: "Explicit", role: .rating, palette: .default, accent: .default,
            pillStyle: .solid, isDark: false, surface: lightSurface
        )
        XCTAssertEqual(defaultGen.solidBackgroundHex, defaultExp.solidBackgroundHex)

        let semanticGen = BadgeColorTable.colors(
            for: "General Audiences", role: .rating, palette: .semantic, accent: .default,
            pillStyle: .solid, isDark: false, surface: lightSurface
        )
        let semanticExp = BadgeColorTable.colors(
            for: "Explicit", role: .rating, palette: .semantic, accent: .default,
            pillStyle: .solid, isDark: false, surface: lightSurface
        )
        XCTAssertNotEqual(semanticGen.solidBackgroundHex, semanticExp.solidBackgroundHex)

        XCTAssertEqual(BadgeColorPalette.fromStoredRawValue(4), .semantic)
        XCTAssertEqual(BadgeColorPalette.fromStoredRawValue(7), .editorial)
        XCTAssertEqual(BadgeColorPalette.fromStoredRawValue(8), .default)
        XCTAssertEqual(BadgeColorPalette.fromStoredRawValue(9), .editorial)
        XCTAssertEqual(BadgeColorPalette.fromStoredRawValue(10), .editorial)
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
        XCTAssertEqual(store.badgeColorPalette, .default)

        store.appAccentPalette = .berry
        store.setSeed(hue: 215, tintStrength: 0.45)
        store.badgeColorPalette = .semantic

        let reloaded = ThemePaletteStore(userDefaults: defaults)
        XCTAssertEqual(reloaded.appAccentPalette, .berry)
        XCTAssertEqual(reloaded.seedHue, 215, accuracy: 0.01)
        XCTAssertEqual(reloaded.tintStrength, 0.45, accuracy: 0.01)
        XCTAssertEqual(reloaded.badgeColorPalette, .semantic)

        reloaded.resetToDefaults()
        XCTAssertEqual(reloaded.appAccentPalette, .default)
        XCTAssertEqual(reloaded.tintStrength, 0.0, accuracy: 0.01)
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

        store.setSeed(hue: 350, tintStrength: 60)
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
        XCTAssertNotNil(reloaded.resolvedSurfaceHexSet(isDark: false))
        XCTAssertNotNil(reloaded.resolvedSurfaceHexSet(isDark: true))
        XCTAssertTrue(reloaded.hasCustomSurface)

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

    func testOKLCHDerivedSurfacesMeetWCAGContrastAcrossSweep() {
        let tintLevels: [Double] = [0, 25, 50, 75, 100]
        for isDark in [false, true] {
            for harmony in AccentHarmony.allCases {
                for hue in stride(from: 0.0, through: 350.0, by: 15.0) {
                    for tint in tintLevels {
                        let surface = OKLCHColorEngine.deriveSurface(
                            hue: hue,
                            tintStrength: tint,
                            harmony: harmony,
                            isDark: isDark
                        )
                        let textContrast = OKLCHColorEngine.wcagContrastRatio(surface.text, surface.card)
                        let secondaryContrast = OKLCHColorEngine.wcagContrastRatio(surface.secondaryText, surface.card)
                        let accentContrast = OKLCHColorEngine.wcagContrastRatio(surface.accent, surface.card)

                        XCTAssertGreaterThanOrEqual(
                            textContrast,
                            7.0,
                            "Text contrast failed for hue=\(hue) tint=\(tint) harmony=\(harmony) dark=\(isDark)"
                        )
                        XCTAssertGreaterThanOrEqual(
                            secondaryContrast,
                            4.5,
                            "Secondary contrast failed for hue=\(hue) tint=\(tint) harmony=\(harmony) dark=\(isDark)"
                        )
                        XCTAssertGreaterThanOrEqual(
                            accentContrast,
                            4.5,
                            "Accent contrast failed for hue=\(hue) tint=\(tint) harmony=\(harmony) dark=\(isDark)"
                        )
                        XCTAssertNotEqual(surface.list, surface.card)
                    }
                }
            }
        }
    }

    func testOKLCHSeedResetClearsCustomSurface() {
        let suiteName = "com.kyrielie.ambrosia.tests.oklch-reset.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create ephemeral UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ThemePaletteStore(userDefaults: defaults)
        store.setSeed(hue: 350, tintStrength: 60)
        store.accentHarmony = .complementary
        XCTAssertTrue(store.hasCustomSurface)
        XCTAssertNotNil(store.resolvedSurfaceHexSet(isDark: false))
        XCTAssertNotNil(store.resolvedSurfaceHexSet(isDark: true))

        store.resetSurfaceToDefault()
        XCTAssertFalse(store.hasCustomSurface)
        XCTAssertEqual(store.tintStrength, 0.0, accuracy: 0.01)
        XCTAssertEqual(store.accentHarmony, .matched)
        XCTAssertNil(store.resolvedSurfaceHexSet(isDark: false))
    }

    func testOKLCHPolarWheelCoordinateRoundTripAndClamping() {
        let radius = 80.0
        for hue in stride(from: 0.0, through: 330.0, by: 30.0) {
            for tint in [15.0, 50.0, 100.0] {
                let offset = OKLCHColorEngine.wheelToPolar(hue: hue, tintStrength: tint, radius: radius)
                let back = OKLCHColorEngine.polarToWheel(dx: offset.dx, dy: offset.dy, radius: radius)
                let hueDiff = abs(OKLCHColorEngine.normalizeHue(back.hue - hue))
                let shortest = min(hueDiff, 360.0 - hueDiff)
                XCTAssertLessThan(shortest, 0.01, "Hue round-trip mismatch at hue=\(hue) tint=\(tint)")
                XCTAssertEqual(back.tintStrength, tint, accuracy: 0.01)
            }
        }

        // Points beyond the wheel radius clamp to tintStrength 100.
        let clamped = OKLCHColorEngine.polarToWheel(dx: 250.0, dy: 0.0, radius: radius)
        XCTAssertEqual(clamped.hue, 0.0, accuracy: 0.01)
        XCTAssertEqual(clamped.tintStrength, 100.0, accuracy: 0.01)

        // Center point maps to tintStrength 0.
        let center = OKLCHColorEngine.polarToWheel(dx: 0.0, dy: 0.0, radius: radius)
        XCTAssertEqual(center.tintStrength, 0.0, accuracy: 0.01)
    }

    func testRemovedSeverityFocusMigratesToTintedAndDefaultIsTinted() {
        XCTAssertEqual(BadgePillStyle.fromStoredRawValue(1), .tinted)
        XCTAssertEqual(BadgePillStyle.fromStoredRawValue(0), .solid)
        XCTAssertEqual(BadgePillStyle.fromStoredRawValue(2), .tinted)
        XCTAssertEqual(BadgePillStyle.fromStoredRawValue(3), .outline)

        let suiteName = "ThemePalettesTests.pillDefault.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create ephemeral UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let freshStore = ThemePaletteStore(userDefaults: defaults)
        XCTAssertEqual(freshStore.badgePillStyle, .tinted)
        XCTAssertEqual(freshStore.summaryLineLimit, 10)
        XCTAssertEqual(freshStore.maxVisibleTags, 30)

        defaults.set(1, forKey: "theme.badgePillStyle")
        let migratedStore = ThemePaletteStore(userDefaults: defaults)
        XCTAssertEqual(migratedStore.badgePillStyle, .tinted)
    }

    @MainActor
    func testAppearanceScopeAndResolvedNSWindowBackgroundRespondToLightDarkAndSurfaceChanges() {
        let prefs = ReaderPreferences.shared
        let prevLib = prefs.libraryAppearanceMode
        let prevReader = prefs.appearanceMode
        defer {
            prefs.libraryAppearanceMode = prevLib
            prefs.appearanceMode = prevReader
        }

        prefs.libraryAppearanceMode = .system
        XCTAssertFalse(AmbrosiaAppearanceScope.library.isDark(systemColorScheme: .light))
        XCTAssertTrue(AmbrosiaAppearanceScope.library.isDark(systemColorScheme: .dark))

        prefs.libraryAppearanceMode = .dark
        XCTAssertTrue(AmbrosiaAppearanceScope.library.isDark(systemColorScheme: .light))
        prefs.libraryAppearanceMode = .light
        XCTAssertFalse(AmbrosiaAppearanceScope.library.isDark(systemColorScheme: .dark))

        prefs.appearanceMode = .dark
        XCTAssertTrue(AmbrosiaAppearanceScope.reader.isDark(systemColorScheme: .light))
        prefs.appearanceMode = .light
        XCTAssertFalse(AmbrosiaAppearanceScope.reader.isDark(systemColorScheme: .dark))

        let suiteName = "ThemePalettesTests.windowBg.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create ephemeral UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ThemePaletteStore(userDefaults: defaults)
        XCTAssertEqual(store.resolvedNSWindowBackground(isDark: false), .windowBackgroundColor)
        XCTAssertEqual(store.resolvedNSWindowBackground(isDark: true), .windowBackgroundColor)

        store.seedHue = 210
        store.tintStrength = 55
        let lightBg = store.resolvedNSWindowBackground(isDark: false)
        let darkBg = store.resolvedNSWindowBackground(isDark: true)
        XCTAssertNotEqual(lightBg, .windowBackgroundColor)
        XCTAssertNotEqual(darkBg, .windowBackgroundColor)
        XCTAssertNotEqual(lightBg, darkBg)
    }

    func testBadgeColorTableMemoizesBySemanticKeyAndRole() {
        BadgeColorTable.clearCacheForTesting()
        let surface = OKLCHColorEngine.deriveSurface(hue: 220, tintStrength: 40, harmony: .matched, isDark: false)

        let freeformA = BadgeColorTable.colors(
            for: "Slow Burn",
            role: .freeform,
            palette: .default,
            accent: .default,
            pillStyle: .tinted,
            isDark: false,
            surface: surface
        )
        let freeformB = BadgeColorTable.colors(
            for: "Alternate Universe",
            role: .freeform,
            palette: .default,
            accent: .default,
            pillStyle: .tinted,
            isDark: false,
            surface: surface
        )
        XCTAssertEqual(freeformA, freeformB)
        XCTAssertEqual(BadgeColorTable.cacheCountForTesting, 1, "Distinct freeform labels should share one cache entry")

        let semanticGen = BadgeColorTable.colors(
            for: "General Audiences",
            role: .rating,
            palette: .semantic,
            accent: .default,
            pillStyle: .solid,
            isDark: false,
            surface: surface
        )
        let semanticExp = BadgeColorTable.colors(
            for: "Explicit",
            role: .rating,
            palette: .semantic,
            accent: .default,
            pillStyle: .solid,
            isDark: false,
            surface: surface
        )
        XCTAssertNotEqual(semanticGen.solidBackgroundHex, semanticExp.solidBackgroundHex)
        XCTAssertEqual(BadgeColorTable.cacheCountForTesting, 3)

        let platonicDistinguished = BadgeColorTable.colors(
            for: "A & B",
            role: .platonicRelationship,
            palette: .default,
            accent: .default,
            pillStyle: .tinted,
            isDark: false,
            surface: surface,
            distinguishPlatonic: true
        )
        let platonicMerged = BadgeColorTable.colors(
            for: "A & B",
            role: .platonicRelationship,
            palette: .default,
            accent: .default,
            pillStyle: .tinted,
            isDark: false,
            surface: surface,
            distinguishPlatonic: false
        )
        XCTAssertNotEqual(platonicDistinguished.foregroundHex, platonicMerged.foregroundHex)
        XCTAssertEqual(BadgeColorTable.cacheCountForTesting, 5)
    }
}
