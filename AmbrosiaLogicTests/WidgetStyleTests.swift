// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import XCTest

final class WidgetStyleTests: XCTestCase {

    func testWidgetStyleOptionResolvesAppDefaultAndOverrides() {
        XCTAssertEqual(WidgetStyleOption.appDefault.resolved(defaultStyle: .ao3), .ao3)
        XCTAssertEqual(WidgetStyleOption.appDefault.resolved(defaultStyle: .vibrant), .vibrant)
        XCTAssertEqual(WidgetStyleOption.modern.resolved(defaultStyle: .ao3), .modern)
        XCTAssertEqual(WidgetStyleOption.glassy.resolved(defaultStyle: .modern), .glassy)
        XCTAssertEqual(WidgetStyleOption.vibrant.resolved(defaultStyle: .ao3), .vibrant)
    }

    func testWidgetStylePaletteNonOpaqueInAccentedAndVibrantModes() {
        let theme = WidgetThemeSnapshot.defaultTheme
        for style in WidgetStyle.allCases {
            for scheme in [ColorScheme.light, ColorScheme.dark] {
                for mode in [WidgetRenderModeKind.accented, WidgetRenderModeKind.vibrant] {
                    let palette = WidgetStylePalette.resolve(
                        style: style,
                        colorScheme: scheme,
                        renderMode: mode,
                        theme: theme
                    )
                    XCTAssertFalse(palette.isOpaqueCanvas, "Expected non-opaque canvas for \(style) in \(mode)")
                    XCTAssertTrue(palette.canvasGradientHexes.isEmpty, "Expected no opaque gradient for \(style) in \(mode)")
                    XCTAssertFalse(palette.usesMaterialCanvas, "Expected no material canvas for \(style) in \(mode)")
                }
            }
        }
    }

    func testVibrantGradientCoversAllAccentKeys() {
        let keys = [
            "default", "rosePine", "sepia", "forest", "slate", "berry",
            "ocean", "sunset", "lavender", "graphite", "crimson", "amber", "teal"
        ]
        for key in keys {
            let light = WidgetStylePalette.vibrantGradient(for: key, isDark: false)
            let dark = WidgetStylePalette.vibrantGradient(for: key, isDark: true)
            XCTAssertEqual(light.count, 3, "Expected 3-stop light gradient for \(key)")
            XCTAssertEqual(dark.count, 3, "Expected 3-stop dark gradient for \(key)")
        }
    }
}
