// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct WidgetTagList: View {
    let tags: [String]
    let palette: WidgetStylePalette
    var maxCount: Int = 2

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(tags.prefix(maxCount)), id: \.self) { tag in
                if palette.style == .ao3 {
                    Text(tag)
                        .font(.system(size: 10))
                        .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                        .lineLimit(1)
                        .underline(true, pattern: .dot, color: Color(widgetHex: palette.isDark ? "#777777" : "#999999"))
                } else {
                    Text(tag)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(widgetHex: palette.pillTextHex))
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(Color(widgetHex: palette.pillBackgroundHex).opacity(palette.pillBackgroundOpacity))
                        )
                }
            }
        }
    }
}
