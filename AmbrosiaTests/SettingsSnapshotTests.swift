// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

@MainActor
final class SettingsSnapshotTests: XCTestCase {

    func testSettingsBundleRoundTripAndSchemaValidation() throws {
        let suiteName = "com.ambrosia.test-settings-snapshot-\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { ud.removePersistentDomain(forName: suiteName) }

        let prefs = ReaderPreferences(userDefaults: ud)
        let themeStore = ThemePaletteStore(userDefaults: ud)

        prefs.fontSize = 22
        prefs.hideBlockedBooks = false
        themeStore.badgeColorPalette = .editorial

        let bundle = prefs.exportSettingsBundle(themeStore: themeStore)
        let data = try JSONEncoder().encode(bundle)
        var decoded = try JSONDecoder().decode(AmbrosiaSettingsBundle.self, from: data)

        // Reset and import
        prefs.fontSize = 16
        prefs.hideBlockedBooks = true
        themeStore.badgeColorPalette = .default

        try prefs.importSettingsBundle(decoded, themeStore: themeStore)
        XCTAssertEqual(prefs.fontSize, 22)
        XCTAssertEqual(prefs.hideBlockedBooks, false)
        XCTAssertEqual(themeStore.badgeColorPalette, .editorial)

        // Unsupported schema version throws
        decoded.schemaVersion = 999
        XCTAssertThrowsError(try prefs.importSettingsBundle(decoded, themeStore: themeStore))
    }

    func testAppearanceSettingsRoundTripAllNewFields() throws {
        let suiteName = "com.ambrosia.test-settings-snapshot-new-\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { ud.removePersistentDomain(forName: suiteName) }

        let prefs = ReaderPreferences(userDefaults: ud)
        let themeStore = ThemePaletteStore(userDefaults: ud)

        themeStore.seedHue = 132
        themeStore.tintStrength = 64
        themeStore.accentHarmony = .complementary
        themeStore.moodPinSet = .japanese
        themeStore.badgePillStyle = .outline
        themeStore.badgeColorPalette = .semantic
        themeStore.distinguishPlatonic = false
        themeStore.firstShipMarker = .boldOnly
        themeStore.summaryLineLimit = 5
        themeStore.maxVisibleTags = 18
        themeStore.showRowStats = false
        themeStore.showLastOpenedIndicator = false
        prefs.selectedTheme = .matchLibrary

        let bundle = prefs.exportSettingsBundle(themeStore: themeStore)
        let data = try JSONEncoder().encode(bundle)
        let decoded = try JSONDecoder().decode(AmbrosiaSettingsBundle.self, from: data)

        themeStore.resetToDefaults()
        prefs.selectedTheme = .parchment

        try prefs.importSettingsBundle(decoded, themeStore: themeStore)

        XCTAssertEqual(themeStore.seedHue, 132, accuracy: 0.01)
        XCTAssertEqual(themeStore.tintStrength, 64, accuracy: 0.01)
        XCTAssertEqual(themeStore.accentHarmony, .complementary)
        XCTAssertEqual(themeStore.moodPinSet, .japanese)
        XCTAssertEqual(themeStore.badgePillStyle, .outline)
        XCTAssertEqual(themeStore.badgeColorPalette, .semantic)
        XCTAssertFalse(themeStore.distinguishPlatonic)
        XCTAssertEqual(themeStore.firstShipMarker, .boldOnly)
        XCTAssertEqual(themeStore.summaryLineLimit, 5)
        XCTAssertEqual(themeStore.maxVisibleTags, 18)
        XCTAssertFalse(themeStore.showRowStats)
        XCTAssertFalse(themeStore.showLastOpenedIndicator)
        XCTAssertEqual(prefs.selectedTheme, .matchLibrary)
    }

    func testLegacyV1SnapshotWithoutNewFieldsDecodesAndMigratesCleanly() throws {
        let suiteName = "com.ambrosia.test-settings-snapshot-legacy-\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { ud.removePersistentDomain(forName: suiteName) }

        let prefs = ReaderPreferences(userDefaults: ud)
        let themeStore = ThemePaletteStore(userDefaults: ud)

        let legacyJSON = """
        {
          "schemaVersion": 1,
          "exportedAt": 0,
          "reader": {
            "fontFamily": "Georgia, serif",
            "fontSize": 18,
            "lineHeight": 1.6,
            "paragraphSpacing": 0.8,
            "paddingH": 40,
            "paddingV": 24,
            "maxWidth": 720,
            "readerBackgroundColor": "#1C1C1E",
            "readerTextColor": "#E5E5EA",
            "defaultReadingModeRaw": "scroll",
            "colsPerScreenRaw": 1,
            "appearanceModeRaw": "system",
            "selectedTheme": "night",
            "textAlignmentRaw": "book",
            "highlightPaletteRaw": 0
          },
          "appearance": {
            "libraryColorModeRaw": "systemDefault",
            "libraryAppearanceModeRaw": "system",
            "libraryLightBackgroundColor": "#FFFFFF",
            "libraryDarkBackgroundColor": "#1C1C1E",
            "libraryLightTextColor": "#000000",
            "libraryDarkTextColor": "#FFFFFF",
            "appAccentPaletteRaw": 0,
            "surfacePaletteRaw": 5,
            "badgeColorPaletteRaw": 4,
            "useInsetCards": true,
            "filterBarStyleRaw": 0,
            "readerToolbarStyleRaw": 0
          },
          "library": {
            "showSkippedCollection": false,
            "hideFanworksTagPill": true,
            "hideNonAO3PublisherBooks": false,
            "hideAnthologyBooks": false,
            "hideDuplicateBooks": true,
            "hideBlockedBooks": true,
            "keepInteractedWorksVisible": true,
            "groupBySeries": false
          },
          "shortcuts": []
        }
        """

        let decoded = try JSONDecoder().decode(AmbrosiaSettingsBundle.self, from: Data(legacyJSON.utf8))
        try prefs.importSettingsBundle(decoded, themeStore: themeStore)

        XCTAssertEqual(prefs.selectedTheme, .paper)
        XCTAssertEqual(themeStore.seedHue, SurfacePalette.rosePine.legacyWheelSeed.hue, accuracy: 0.01)
        XCTAssertEqual(themeStore.tintStrength, SurfacePalette.rosePine.legacyWheelSeed.tintStrength, accuracy: 0.01)
        XCTAssertEqual(themeStore.accentHarmony, SurfacePalette.rosePine.legacyWheelSeed.harmony)
        XCTAssertEqual(themeStore.badgeColorPalette, .semantic)
        XCTAssertEqual(themeStore.badgePillStyle, .tinted)
    }
}
