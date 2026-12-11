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

struct WidgetTagFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 4
    var verticalSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, min(maxWidth, currentX + size.width))
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: usedWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct WidgetTagList: View {
    let styledTags: [WidgetStyledTag]
    let palette: WidgetStylePalette
    var maxCount: Int = 2
    var verticalStack: Bool = false
    var wrapping: Bool = false
    var overflowCount: Int = 0

    init(
        styledTags: [WidgetStyledTag],
        palette: WidgetStylePalette,
        maxCount: Int = 3,
        verticalStack: Bool = false,
        wrapping: Bool = false,
        overflowCount: Int = 0
    ) {
        self.styledTags = styledTags
        self.palette = palette
        self.maxCount = maxCount
        self.verticalStack = verticalStack
        self.wrapping = wrapping
        self.overflowCount = overflowCount
    }

    init(tags: [String], palette: WidgetStylePalette, maxCount: Int = 2) {
        self.styledTags = tags.map { WidgetStyledTag(label: $0, role: .freeform) }
        self.palette = palette
        self.maxCount = maxCount
        self.verticalStack = false
        self.wrapping = false
        self.overflowCount = 0
    }

    var body: some View {
        let visible = Array(styledTags.prefix(maxCount))
        let hidden = max(overflowCount, max(0, styledTags.count - visible.count))
        if verticalStack {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(visible) { item in
                    WidgetTagPill(item: item, palette: palette)
                }
            }
        } else if wrapping {
            WidgetTagFlowLayout(horizontalSpacing: 4, verticalSpacing: 4) {
                ForEach(visible) { item in
                    WidgetTagPill(item: item, palette: palette)
                }
                if hidden > 0 {
                    Text("+\(hidden)")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(
                            Capsule()
                                .strokeBorder(Color(widgetHex: palette.borderHex).opacity(max(0.22, palette.borderOpacity)), lineWidth: 0.75)
                        )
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
