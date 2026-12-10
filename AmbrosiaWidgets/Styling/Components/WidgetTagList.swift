// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct WidgetTagPill: View {
    let item: WidgetStyledTag
    let palette: WidgetStylePalette

    private var roleColorHex: String? {
        guard item.role != .freeform else { return nil }
        return palette.badgeRoleHexes[item.role.rawValue]
    }

    var body: some View {
        let useVibrantWhite = palette.style == .vibrant && palette.renderMode.isFullColor
        let useRoleTint = palette.renderMode.isFullColor && !useVibrantWhite && roleColorHex != nil

        let textColor: Color = {
            if useVibrantWhite {
                return Color.white
            }
            if let hex = roleColorHex, useRoleTint {
                return Color(widgetHex: hex)
            }
            return Color(widgetHex: palette.secondaryTextHex)
        }()

        let bgColor: Color = {
            if useVibrantWhite {
                return Color.white.opacity(item.role == .freeform ? 0.16 : 0.24)
            }
            if let hex = roleColorHex, useRoleTint {
                let opacity = palette.badgeStyleIsTinted ? 0.10 : (palette.isDark ? 0.24 : 0.18)
                return Color(widgetHex: hex).opacity(opacity)
            }
            return Color(widgetHex: palette.pillBackgroundHex).opacity(palette.isDark ? 0.18 : 0.10)
        }()

        let borderColor: Color? = {
            guard palette.badgeStyleIsTinted, useRoleTint, let hex = roleColorHex else {
                return nil
            }
            return Color(widgetHex: hex).opacity(0.24)
        }()

        Text(item.label)
            .font(.system(size: 9.5, weight: .regular))
            .foregroundStyle(textColor)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(bgColor)
            )
            .overlay {
                if let borderColor {
                    Capsule().strokeBorder(borderColor, lineWidth: 0.75)
                }
            }
    }
}

struct WidgetTagList: View {
    let styledTags: [WidgetStyledTag]
    let palette: WidgetStylePalette
    var maxCount: Int = 2
    var verticalStack: Bool = false

    init(
        styledTags: [WidgetStyledTag],
        palette: WidgetStylePalette,
        maxCount: Int = 3,
        verticalStack: Bool = false
    ) {
        self.styledTags = styledTags
        self.palette = palette
        self.maxCount = maxCount
        self.verticalStack = verticalStack
    }

    init(tags: [String], palette: WidgetStylePalette, maxCount: Int = 2) {
        self.styledTags = tags.map { WidgetStyledTag(label: $0, role: .freeform) }
        self.palette = palette
        self.maxCount = maxCount
        self.verticalStack = false
    }

    var body: some View {
        let visible = Array(styledTags.prefix(maxCount))
        if verticalStack {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(visible) { item in
                    WidgetTagPill(item: item, palette: palette)
                }
            }
        } else {
            HStack(spacing: 5) {
                ForEach(visible) { item in
                    WidgetTagPill(item: item, palette: palette)
                }
            }
        }
    }
}
