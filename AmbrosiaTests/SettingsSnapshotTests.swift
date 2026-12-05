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
        themeStore.badgeColorPalette = .vivid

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
        XCTAssertEqual(themeStore.badgeColorPalette, .vivid)

        // Unsupported schema version throws
        decoded.schemaVersion = 999
        XCTAssertThrowsError(try prefs.importSettingsBundle(decoded, themeStore: themeStore))
    }
}
