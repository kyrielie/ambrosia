// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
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
        let isSolid = palette.badgePillStyleRaw == 0
        let isOutline = palette.badgePillStyleRaw == 3

        let textColor: Color = {
            if useVibrantWhite {
                return Color.white
            }
            if let hex = roleColorHex, useRoleTint {
                return isSolid ? Color.white : Color(widgetHex: hex)
            }
            return Color(widgetHex: palette.secondaryTextHex)
        }()

        let bgColor: Color = {
            if useVibrantWhite {
                return Color.white.opacity(item.role == .freeform ? 0.16 : 0.24)
            }
            if let hex = roleColorHex, useRoleTint {
                if isSolid {
                    return Color(widgetHex: hex)
                }
                if isOutline {
                    return Color.clear
                }
                return Color(widgetHex: hex).opacity(palette.isDark ? 0.22 : 0.14)
            }
            return Color(widgetHex: palette.pillBackgroundHex).opacity(palette.isDark ? 0.18 : 0.10)
        }()

        let borderColor: Color? = {
            guard isOutline, !useVibrantWhite else {
                return nil
            }
            if let hex = roleColorHex, useRoleTint {
                return Color(widgetHex: hex).opacity(0.45)
            }
            return Color(widgetHex: palette.secondaryTextHex).opacity(0.35)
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
        let maxHeight = proposal.height ?? .infinity
        if maxHeight <= 0 {
            return CGSize(width: proposal.width ?? 0, height: 0)
        }

        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        var fittingHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            var nextX = currentX
            var nextY = currentY
            var nextRowHeight = rowHeight

            if nextX > 0 && nextX + size.width > maxWidth {
                nextX = 0
                nextY += rowHeight + verticalSpacing
                nextRowHeight = 0
            }

            let candidateRowHeight = max(nextRowHeight, size.height)
            if nextY + candidateRowHeight > maxHeight {
                break
            }

            currentX = nextX
            currentY = nextY
            rowHeight = candidateRowHeight
            usedWidth = max(usedWidth, min(maxWidth, currentX + size.width))
            fittingHeight = max(fittingHeight, currentY + rowHeight)
            currentX += size.width + horizontalSpacing
        }

        return CGSize(width: proposal.width ?? usedWidth, height: fittingHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0
        var overflowed = false

        for subview in subviews {
            if overflowed {
                subview.place(
                    at: CGPoint(x: bounds.minX, y: bounds.maxY + 1000),
                    proposal: ProposedViewSize(width: 0, height: 0)
                )
                continue
            }

            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            var nextX = currentX
            var nextY = currentY
            var nextRowHeight = rowHeight

            if nextX > bounds.minX && nextX + size.width > bounds.maxX {
                nextX = bounds.minX
                nextY += rowHeight + verticalSpacing
                nextRowHeight = 0
            }

            let candidateRowHeight = max(nextRowHeight, size.height)
            if nextY + candidateRowHeight > bounds.maxY {
                overflowed = true
                subview.place(
                    at: CGPoint(x: bounds.minX, y: bounds.maxY + 1000),
                    proposal: ProposedViewSize(width: 0, height: 0)
                )
                continue
            }

            subview.place(
                at: CGPoint(x: nextX, y: nextY),
                proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
            )
            currentX = nextX + size.width + horizontalSpacing
            currentY = nextY
            rowHeight = candidateRowHeight
        }
    }
}

struct WidgetMaxHeightLayout: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else {
            return .zero
        }
        let clampedHeight = max(0, min(proposal.height ?? maxHeight, maxHeight))
        let childSize = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: clampedHeight))
        return CGSize(
            width: proposal.width ?? childSize.width,
            height: min(childSize.height, clampedHeight)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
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
