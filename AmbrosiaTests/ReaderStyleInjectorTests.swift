// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Ambrosia

@Suite("ReaderStyleInjector")
struct ReaderStyleInjectorTests {

    @Test("makeCosmeticCSSUpdateScript includes refresh hooks only when geometry changes")
    func cosmeticScriptGeometryFlag() throws {
        let unchanged = try #require(
            ReaderStyleInjector.makeCosmeticCSSUpdateScript(
                declarations: "--ambrosia-bg: #fff;",
                geometryChanged: false
            )
        )
        #expect(unchanged.contains("ambrosia-vars"))
        #expect(unchanged.contains("--ambrosia-bg"))
        #expect(!unchanged.contains("ambrosiaRefreshColumnCount"))

        let changed = try #require(
            ReaderStyleInjector.makeCosmeticCSSUpdateScript(
                declarations: "--ambrosia-font-size: 18px;",
                geometryChanged: true
            )
        )
        #expect(changed.contains("ambrosiaRefreshColumnCount"))
        #expect(changed.contains("ambrosiaInvalidateSectionCache"))
    }
}
