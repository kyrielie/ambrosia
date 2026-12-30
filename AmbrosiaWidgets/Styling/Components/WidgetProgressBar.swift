// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import SwiftUI
import WidgetKit

struct WidgetProgressBar: View {
    let progress: Double // 0.0...1.0
    let palette: WidgetStylePalette

    private var clamped: Double {
        min(1.0, max(0.0, progress))
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(0, geo.size.width * clamped)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(widgetHex: palette.progressTrackHex).opacity(palette.progressTrackOpacity))
                if palette.style == .ao3 && palette.renderMode.isFullColor {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(widgetHex: palette.accentHex),
                                    Color(widgetHex: palette.accentHex).opacity(0.82)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: width > 0 ? max(palette.progressHeight, width) : 0)
                        .widgetAccentable()
                } else {
                    Capsule()
                        .fill(Color(widgetHex: palette.accentHex))
                        .frame(width: width > 0 ? max(palette.progressHeight, width) : 0)
                        .widgetAccentable()
                }
            }
        }
        .frame(height: palette.progressHeight)
    }
}
