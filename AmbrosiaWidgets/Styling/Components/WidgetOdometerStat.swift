// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct WidgetOdometerStat: View {
    let label: String
    let value: String
    let palette: WidgetStylePalette

    var body: some View {
        if palette.style == .ao3 {
            VStack(alignment: .leading, spacing: 2) {
                Text(label.uppercased())
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                Text(value)
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Color(widgetHex: palette.primaryTextHex))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color(widgetHex: palette.wellBackgroundHex).opacity(palette.wellOpacity))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(Color(widgetHex: palette.borderHex).opacity(palette.borderOpacity), lineWidth: 1)
                            )
                    )
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                Text(value)
                    .font(.system(size: 17, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Color(widgetHex: palette.primaryTextHex))
            }
        }
    }
}
