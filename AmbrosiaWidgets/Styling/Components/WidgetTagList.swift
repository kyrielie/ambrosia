// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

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
                    tagPill(for: item)
                }
            }
        } else {
            HStack(spacing: 5) {
                ForEach(visible) { item in
                    tagPill(for: item)
                }
            }
        }
    }

    private func roleHex(for role: WidgetTagRole) -> String? {
        guard role != .freeform else { return nil }
        return palette.badgeRoleHexes[role.rawValue]
            ?? WidgetThemeSnapshot.defaultBadgeRoleHexes[role.rawValue]
    }

    @ViewBuilder
    private func tagPill(for item: WidgetStyledTag) -> some View {
        let roleColorHex = roleHex(for: item.role)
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
                return Color(widgetHex: hex).opacity(palette.isDark ? 0.24 : 0.14)
            }
            return Color(widgetHex: palette.pillBackgroundHex).opacity(palette.isDark ? 0.18 : 0.10)
        }()

        Text(item.label)
            .font(.system(size: 9.5, weight: item.role == .freeform ? .medium : .semibold))
            .foregroundStyle(textColor)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(bgColor)
            )
    }
}
