// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Immutable snapshot of pill styling inputs hoisted from `ThemePaletteStore`
/// and appearance state so individual `AO3TagPill` instances do not attach
/// per-pill Observation subscriptions.
struct AO3TagPillStyle: Equatable, Sendable {
    let palette: BadgeColorPalette
    let accent: AppAccentPalette
    let pillStyle: BadgePillStyle
    let isDark: Bool
    let surface: OKLCHDerivedSurface
    let distinguishPlatonic: Bool
    let firstShipMarker: FirstShipMarkerStyle

    @MainActor
    static func current(store: ThemePaletteStore = .shared, isDark: Bool) -> AO3TagPillStyle {
        AO3TagPillStyle(
            palette: store.badgeColorPalette,
            accent: store.appAccentPalette,
            pillStyle: store.badgePillStyle,
            isDark: isDark,
            surface: store.resolvedDerivedSurface(isDark: isDark),
            distinguishPlatonic: store.distinguishPlatonic,
            firstShipMarker: store.firstShipMarker
        )
    }
}

private struct AO3TagPillStyleKey: EnvironmentKey {
    static let defaultValue: AO3TagPillStyle? = nil
}

extension EnvironmentValues {
    var ao3TagPillStyle: AO3TagPillStyle? {
        get { self[AO3TagPillStyleKey.self] }
        set { self[AO3TagPillStyleKey.self] = newValue }
    }
}

/// Unified AO3 tag and metadata pill shared across library rows, series rows,
/// email detail, search result cards, appearance previews, and reading statistics.
/// Resolves colors from `BadgeColorTable` using an injected `AO3TagPillStyle`
/// snapshot rather than observing `ThemePaletteStore` per pill.
struct AO3TagPill: View {
    static let horizontalPadding: CGFloat = 6
    static let verticalPadding: CGFloat = 2

    let label: String
    let role: AO3TagRole
    var isSelected: Bool
    var isFirstListed: Bool
    var isItalic: Bool
    var trailingBadge: String?
    var lineLimit: Int?
    var style: AO3TagPillStyle?

    @Environment(\.ao3TagPillStyle) private var environmentStyle

    init(
        label: String,
        role: AO3TagRole,
        isSelected: Bool = false,
        isFirstListed: Bool = false,
        isItalic: Bool = false,
        trailingBadge: String? = nil,
        lineLimit: Int? = nil,
        style: AO3TagPillStyle? = nil
    ) {
        self.label = label
        self.role = role
        self.isSelected = isSelected
        self.isFirstListed = isFirstListed
        self.isItalic = isItalic
        self.trailingBadge = trailingBadge
        self.lineLimit = lineLimit
        self.style = style
    }

    init(
        pill: TagPillDisplay,
        isSelected: Bool = false,
        lineLimit: Int? = nil,
        style: AO3TagPillStyle? = nil
    ) {
        self.init(
            label: pill.label,
            role: pill.role,
            isSelected: isSelected,
            isFirstListed: pill.isFirstListed,
            lineLimit: lineLimit,
            style: style
        )
    }

    var resolvedAccessibilityLabel: String {
        let base: String
        if isFirstListed {
            if role == .relationship {
                base = "First-listed relationship: \(label)"
            } else if role == .platonicRelationship {
                base = "First-listed platonic relationship: \(label)"
            } else if role == .character {
                base = "First-listed character: \(label)"
            } else {
                base = label
            }
        } else {
            base = label
        }
        if let trailingBadge, !trailingBadge.isEmpty {
            return "\(base), \(trailingBadge)"
        }
        return base
    }

    private var isRelationshipRole: Bool {
        role == .relationship || role == .platonicRelationship
    }

    private func shouldBoldFirstListed(using activeStyle: AO3TagPillStyle) -> Bool {
        guard isFirstListed else { return false }
        if isRelationshipRole {
            return activeStyle.firstShipMarker != .off
        }
        return role == .character
    }

    private func firstListedIconName(using activeStyle: AO3TagPillStyle) -> String? {
        guard isFirstListed else { return nil }
        if isRelationshipRole {
            guard activeStyle.firstShipMarker == .iconBold else { return nil }
            if role == .platonicRelationship && activeStyle.distinguishPlatonic {
                return "person.2.fill"
            }
            return "heart.fill"
        }
        if role == .character {
            return "person.fill"
        }
        return nil
    }

    var body: some View {
        let activeStyle = style ?? environmentStyle ?? AO3TagPillStyle.current(isDark: false)
        let resolved = BadgeColorTable.colors(
            for: label,
            role: role,
            palette: activeStyle.palette,
            accent: activeStyle.accent,
            isSelected: isSelected,
            pillStyle: activeStyle.pillStyle,
            isDark: activeStyle.isDark,
            surface: activeStyle.surface,
            distinguishPlatonic: activeStyle.distinguishPlatonic
        )

        let baseText = Text(label)
        let styledLabel = isItalic ? baseText.italic() : baseText

        HStack(spacing: trailingBadge != nil ? 5 : 3) {
            if let iconName = firstListedIconName(using: activeStyle) {
                Image(systemName: iconName)
                    .font(.system(size: 7))
            }
            styledLabel
                .lineLimit(lineLimit)
            if let trailingBadge, !trailingBadge.isEmpty {
                Text(trailingBadge)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .font(shouldBoldFirstListed(using: activeStyle) ? .caption2.weight(.semibold) : .caption2)
        .fixedSize(horizontal: lineLimit == nil, vertical: false)
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, Self.verticalPadding)
        .background(resolved.background, in: Capsule())
        .foregroundStyle(resolved.foreground)
        .overlay {
            if let border = resolved.border {
                Capsule().strokeBorder(border, lineWidth: 0.75)
            }
        }
        .accessibilityLabel(resolvedAccessibilityLabel)
    }
}
