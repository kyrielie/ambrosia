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
                    .overlay {
                        ContainerRelativeShape()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [.white.opacity(0.38), .white.opacity(0.08)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                    }
                } else if palette.canvasGradientHexes.count >= 2 {
                    LinearGradient(
                        colors: palette.canvasGradientHexes.map { Color(widgetHex: $0) },
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                } else {
                    Color(widgetHex: palette.canvasBackgroundHex)
                        .overlay(alignment: .leading) {
                            if isReaderPaper && palette.style == .ao3 {
                                LinearGradient(
                                    colors: [Color.black.opacity(palette.isDark ? 0.25 : 0.09), .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: 10)
                            }
                        }
                }
            }
    }
}

extension View {
    func widgetCanvas(_ palette: WidgetStylePalette, isReaderPaper: Bool = false) -> some View {
        modifier(WidgetCanvasModifier(palette: palette, isReaderPaper: isReaderPaper))
    }
}
