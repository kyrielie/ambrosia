// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WidgetKit

struct WidgetCanvasModifier: ViewModifier {
    let palette: WidgetStylePalette
    var isReaderPaper: Bool = false

    func body(content: Content) -> some View {
        content
            .containerBackground(for: .widget) {
                if !palette.renderMode.isFullColor {
                    Color.clear
                } else if isReaderPaper && palette.style == .modern {
                    Color(widgetHex: palette.readerBackgroundHex)
                } else if palette.usesMaterialCanvas {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        Color(widgetHex: palette.canvasBackgroundHex)
                            .opacity(palette.isDark ? 0.12 : 0.08)
                    }
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(Color.white.opacity(0.35))
                            .frame(height: 1)
                    }
                } else if palette.canvasGradientHexes.count >= 2 {
                    LinearGradient(
                        colors: palette.canvasGradientHexes.map { Color(widgetHex: $0) },
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                } else {
                    Color(widgetHex: palette.canvasBackgroundHex)
                }
            }
    }
}

extension View {
    func widgetCanvas(_ palette: WidgetStylePalette, isReaderPaper: Bool = false) -> some View {
        modifier(WidgetCanvasModifier(palette: palette, isReaderPaper: isReaderPaper))
    }
}
