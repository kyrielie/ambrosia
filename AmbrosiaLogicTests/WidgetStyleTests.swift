// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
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

    func testAO3StylePreservesReaderFontFamily() {
        let theme = WidgetThemeSnapshot(
            surfaceLightHex: "#FFFFFF",
            surfaceDarkHex: "#242426",
            accentPrimaryHex: "#2F6690",
            accentSecondaryHex: "#7EC8E3",
            romanticBarHex: "#EC4899",
            platonicBarHex: "#3B82F6",
            readerBgLightHex: "#FFFDF6",
            readerBgDarkHex: "#242426",
            readerFgLightHex: "#1A1A1A",
            readerFgDarkHex: "#E8E0D4",
            readerFontFamily: "Palatino",
            readerTextAlignment: "left",
            highlightColors: [:]
        )
        let palette = WidgetStylePalette.resolve(
            style: .ao3,
            colorScheme: .light,
            renderMode: .fullColor,
            theme: theme
        )
        XCTAssertEqual(palette.readerFontFamily, "Palatino")
        XCTAssertEqual(palette.resolvedReaderFont, .custom("Palatino"))
    }

    func testSentenceFontResolutionCoversAllStyles() {
        XCTAssertEqual(
            WidgetStylePalette.resolveSentenceFont(style: .matchReader, readerFontFamily: "Charter, serif"),
            .custom("Charter")
        )
        XCTAssertEqual(
            WidgetStylePalette.resolveSentenceFont(style: .serif, readerFontFamily: "Helvetica"),
            .system(.serif)
        )
        XCTAssertEqual(
            WidgetStylePalette.resolveSentenceFont(style: .sansSerif, readerFontFamily: "Georgia"),
            .system(.default)
        )
        XCTAssertEqual(
            WidgetStylePalette.resolveSentenceFont(style: .georgia, readerFontFamily: "Helvetica"),
            .custom("Georgia")
        )
        XCTAssertEqual(
            WidgetStylePalette.resolveSentenceFont(style: .palatino, readerFontFamily: "Helvetica"),
            .custom("Palatino")
        )
        XCTAssertEqual(
            WidgetStylePalette.resolveSentenceFont(style: .monospaced, readerFontFamily: "Georgia"),
            .system(.monospaced)
        )
    }

    func testSentencePaperResolutionCoversAllStyles() {
        let lightPalette = WidgetStylePalette.resolve(
            style: .modern,
            colorScheme: .light,
            renderMode: .fullColor,
            theme: .defaultTheme
        )
        let darkPalette = WidgetStylePalette.resolve(
            style: .modern,
            colorScheme: .dark,
            renderMode: .fullColor,
            theme: .defaultTheme
        )

        let matchLight = WidgetStylePalette.resolveSentencePaper(style: .matchReader, palette: lightPalette)
        XCTAssertTrue(matchLight.isReaderPaper)
        XCTAssertNil(matchLight.backgroundOverrideHex)
        XCTAssertEqual(matchLight.foregroundHex, lightPalette.readerForegroundHex)

        let widgetFollow = WidgetStylePalette.resolveSentencePaper(style: .widgetStyle, palette: lightPalette)
        XCTAssertFalse(widgetFollow.isReaderPaper)
        XCTAssertNil(widgetFollow.backgroundOverrideHex)
        XCTAssertEqual(widgetFollow.foregroundHex, lightPalette.primaryTextHex)

        let sepiaLight = WidgetStylePalette.resolveSentencePaper(style: .sepia, palette: lightPalette)
        let sepiaDark = WidgetStylePalette.resolveSentencePaper(style: .sepia, palette: darkPalette)
        XCTAssertEqual(sepiaLight.backgroundOverrideHex, "#F4ECD8")
        XCTAssertEqual(sepiaDark.backgroundOverrideHex, "#2C241B")

        let charcoalLight = WidgetStylePalette.resolveSentencePaper(style: .charcoal, palette: lightPalette)
        XCTAssertEqual(charcoalLight.backgroundOverrideHex, "#1E1E22")
        XCTAssertEqual(charcoalLight.foregroundHex, "#EAEAEF")
    }

    func testWidgetStylePalettePropagatesTintedBadgeFlagAndNeutralRoles() {
        let tintedTheme = WidgetThemeSnapshot(
            surfaceLightHex: "#FFFFFF",
            surfaceDarkHex: "#242426",
            accentPrimaryHex: "#2F6690",
            accentSecondaryHex: "#7EC8E3",
            romanticBarHex: "#EC4899",
            platonicBarHex: "#3B82F6",
            readerBgLightHex: "#FFFDF6",
            readerBgDarkHex: "#242426",
            readerFgLightHex: "#1A1A1A",
            readerFgDarkHex: "#E8E0D4",
            readerFontFamily: "Iowan Old Style",
            readerTextAlignment: "left",
            highlightColors: [:],
            badgeRoleHexes: [:],
            badgeStyleIsTinted: true
        )
        for style in WidgetStyle.allCases {
            let palette = WidgetStylePalette.resolve(
                style: style,
                colorScheme: .light,
                renderMode: .fullColor,
                theme: tintedTheme
            )
            XCTAssertTrue(palette.badgeStyleIsTinted, "Expected badgeStyleIsTinted for \(style)")
            XCTAssertTrue(palette.badgeRoleHexes.isEmpty, "Expected neutral empty badgeRoleHexes for \(style)")
        }
    }
}
