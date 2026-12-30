// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import XCTest
@testable import Ambrosia

@MainActor
final class ActionButtonPaletteTests: XCTestCase {

    private func makeIsolatedDefaults() -> UserDefaults {
        let suiteName = "com.ambrosia.test.action-button-palette.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    func testDefaultActionIconColorsAreSemanticRedAndYellow() {
        let store = ThemePaletteStore(userDefaults: makeIsolatedDefaults())
        XCTAssertFalse(store.useThemeActionIconColors)
        XCTAssertEqual(store.likedHex, AppAccentPalette.defaultLikedHex)
        XCTAssertEqual(store.readLaterHex, AppAccentPalette.defaultReadLaterHex)

        store.appAccentPalette = .rosePine
        XCTAssertEqual(store.likedHex, AppAccentPalette.defaultLikedHex)
        XCTAssertEqual(store.readLaterHex, AppAccentPalette.defaultReadLaterHex)
    }

    func testThemeOverrideUsesPaletteActionIconHexSet() {
        let store = ThemePaletteStore(userDefaults: makeIsolatedDefaults())
        store.appAccentPalette = .rosePine
        store.useThemeActionIconColors = true

        XCTAssertEqual(store.likedHex, AppAccentPalette.rosePine.actionIconHexSet?.liked)
        XCTAssertEqual(store.readLaterHex, AppAccentPalette.rosePine.actionIconHexSet?.readLater)

        store.resetToDefaults()
        XCTAssertFalse(store.useThemeActionIconColors)
        XCTAssertEqual(store.likedHex, AppAccentPalette.defaultLikedHex)
        XCTAssertEqual(store.readLaterHex, AppAccentPalette.defaultReadLaterHex)
    }

    func testEveryNonDefaultAccentPaletteDefinesActionIconHexes() {
        for palette in AppAccentPalette.allCases {
            if palette == .default {
                XCTAssertNil(palette.actionIconHexSet)
            } else {
                XCTAssertNotNil(palette.actionIconHexSet, "Missing actionIconHexSet for \(palette)")
            }
        }
    }

    func testWidgetThemeSnapshotDecodesLegacyJSONWithDefaultActionHexes() throws {
        let legacyJSON = """
        {
          "surfaceLightHex": "#FFFFFF",
          "surfaceDarkHex": "#242426",
          "accentPrimaryHex": "#2F6690",
          "accentSecondaryHex": "#7EC8E3",
          "romanticBarHex": "#EC4899",
          "platonicBarHex": "#3B82F6",
          "readerBgLightHex": "#FFFDF6",
          "readerBgDarkHex": "#242426",
          "readerFgLightHex": "#1A1A1A",
          "readerFgDarkHex": "#E8E0D4",
          "readerFontFamily": "Iowan Old Style",
          "readerTextAlignment": "left",
          "highlightColors": {"yellow": "#FFCC00"}
        }
        """
        let data = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(WidgetThemeSnapshot.self, from: data)
        XCTAssertEqual(decoded.likedHex, WidgetThemeSnapshot.defaultLikedHex)
        XCTAssertEqual(decoded.readLaterHex, WidgetThemeSnapshot.defaultReadLaterHex)
    }
}
