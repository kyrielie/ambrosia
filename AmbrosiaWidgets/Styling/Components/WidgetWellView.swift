// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import SwiftUI

struct WidgetWellView<Content: View>: View {
    let palette: WidgetStylePalette
    var cornerRadius: CGFloat = 10
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(widgetHex: palette.wellBackgroundHex).opacity(palette.wellOpacity))
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                Color(widgetHex: palette.borderHex).opacity(palette.borderOpacity),
                                lineWidth: palette.style == .ao3 ? 1 : 0.75
                            )
                    }
            }
    }
}
