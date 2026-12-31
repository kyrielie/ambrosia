// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import Foundation
import Testing

@Suite("OKLCHColorEngineLogic")
struct OKLCHColorEngineLogicTests {

    @Test("polarToWheel and wheelToPolar round-trip across hues and tint strengths")
    func polarWheelRoundTrip() {
        let radius = 80.0
        for hue in stride(from: 0.0, through: 330.0, by: 45.0) {
            let polar = OKLCHColorEngine.wheelToPolar(hue: hue, tintStrength: 0.6, radius: radius)
            let back = OKLCHColorEngine.polarToWheel(dx: polar.dx, dy: polar.dy, radius: radius)
            #expect(abs(back.tintStrength - 0.6) < 0.01)
            let hueDelta = min(abs(back.hue - hue), 360.0 - abs(back.hue - hue))
            #expect(hueDelta < 0.5)
        }
    }

    @Test("deriveSurface produces distinct light and dark palettes with readable text contrast")
    func derivedSurfaceContrast() {
        for harmony in AccentHarmony.allCases {
            let light = OKLCHColorEngine.deriveSurface(hue: 215, tintStrength: 0.5, harmony: harmony, isDark: false)
            let dark = OKLCHColorEngine.deriveSurface(hue: 215, tintStrength: 0.5, harmony: harmony, isDark: true)
            #expect(light != dark)
            #expect(OKLCHColorEngine.wcagContrastRatio(light.text, light.card) >= 4.5)
            #expect(OKLCHColorEngine.wcagContrastRatio(dark.text, dark.card) >= 4.5)
        }
    }
}
