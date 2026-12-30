// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import AppIntents
import SwiftUI

struct WidgetActionIconButton<IntentType: AppIntent>: View {
    let intent: IntentType
    let systemImage: String
    let palette: WidgetStylePalette
    var tintHex: String?
    var accessibilityLabel: String

    private var iconColor: Color {
        if let tintHex, palette.renderMode.isFullColor {
            return Color(widgetHex: tintHex)
        }
        if palette.style == .vibrant && palette.renderMode.isFullColor {
            return .white
        }
        return Color(widgetHex: palette.accentHex)
    }

    var body: some View {
        Button(intent: intent) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 22, height: 22)
                .background {
                    if palette.style == .ao3 {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color(widgetHex: palette.pillBackgroundHex).opacity(palette.pillBackgroundOpacity))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(Color(widgetHex: palette.borderHex).opacity(palette.borderOpacity), lineWidth: 1)
                            )
                    } else if palette.style == .glassy && palette.renderMode.isFullColor {
                        Circle()
                            .fill(.regularMaterial)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.75))
                    } else {
                        Circle()
                            .fill(Color(widgetHex: palette.pillBackgroundHex).opacity(palette.pillBackgroundOpacity))
                    }
                }
        }
        .contentShape(palette.style == .ao3 ? AnyShape(RoundedRectangle(cornerRadius: 5, style: .continuous)) : AnyShape(Circle()))
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct WidgetCycleButton<IntentType: AppIntent>: View {
    let intent: IntentType
    let palette: WidgetStylePalette
    var accessibilityLabel: String = "Next"

    var body: some View {
        WidgetActionIconButton(
            intent: intent,
            systemImage: "arrow.clockwise",
            palette: palette,
            accessibilityLabel: accessibilityLabel
        )
    }
}
