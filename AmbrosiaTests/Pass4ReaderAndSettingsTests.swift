// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

@MainActor
final class Pass4ReaderAndSettingsTests: XCTestCase {

    func testResolvedReaderAppearanceMatchesAppearanceMode() {
        let prefs = ReaderPreferences.shared
        let original = prefs.appearanceMode
        defer { prefs.appearanceMode = original }

        prefs.appearanceMode = .system
        XCTAssertNil(prefs.resolvedReaderNSAppearance)
        XCTAssertNil(prefs.resolvedReaderColorScheme)

        prefs.appearanceMode = .light
        XCTAssertEqual(prefs.resolvedReaderNSAppearance?.name, .aqua)
        XCTAssertEqual(prefs.resolvedReaderColorScheme, .light)

        prefs.appearanceMode = .dark
        XCTAssertEqual(prefs.resolvedReaderNSAppearance?.name, .darkAqua)
        XCTAssertEqual(prefs.resolvedReaderColorScheme, .dark)
    }

    func testParagraphIndentModeTransitions() {
        let prefs = ReaderPreferences.shared
        let original = prefs.paragraphIndent
        defer { prefs.paragraphIndent = original }

        prefs.paragraphIndentMode = .bookDefault
        XCTAssertNil(prefs.paragraphIndent)

        prefs.paragraphIndentMode = .none
        XCTAssertEqual(prefs.paragraphIndent, 0.0)

        prefs.paragraphIndentMode = .indented
        XCTAssertEqual(prefs.paragraphIndent, 1.5)
    }
}
