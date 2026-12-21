// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Unified AO3 tag and metadata pill shared across library rows, series rows,
/// email detail, search result cards, appearance previews, and reading statistics.
/// Resolves colors from `BadgeColorTable` using the active `ThemePaletteStore`
/// badge palette, pill style, relationship distinction, and OKLCH surface.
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

    @Bindable private var store = ThemePaletteStore.shared
    @Bindable private var prefs = ReaderPreferences.shared
    @Environment(\.colorScheme) private var systemColorScheme

    init(
        label: String,
        role: AO3TagRole,
        isSelected: Bool = false,
        isFirstListed: Bool = false,
        isItalic: Bool = false,
        trailingBadge: String? = nil,
        lineLimit: Int? = nil
    ) {
        self.label = label
        self.role = role
        self.isSelected = isSelected
        self.isFirstListed = isFirstListed
        self.isItalic = isItalic
        self.trailingBadge = trailingBadge
        self.lineLimit = lineLimit
    }

    init(
        pill: TagPillDisplay,
        isSelected: Bool = false,
        lineLimit: Int? = nil
    ) {
        self.init(
            label: pill.label,
            role: pill.role,
            isSelected: isSelected,
            isFirstListed: pill.isFirstListed,
            lineLimit: lineLimit
        )
    }

    private var isDark: Bool {
        switch prefs.libraryAppearanceMode {
        case .system: return systemColorScheme == .dark
        case .light:  return false
        case .dark:   return true
        }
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

    private var shouldBoldFirstListed: Bool {
        guard isFirstListed else { return false }
        if isRelationshipRole {
            return store.firstShipMarker != .off
        }
        return role == .character
    }

    private var firstListedIconName: String? {
        guard isFirstListed else { return nil }
        if isRelationshipRole {
            guard store.firstShipMarker == .iconBold else { return nil }
            if role == .platonicRelationship && store.distinguishPlatonic {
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
        let surface = store.resolvedDerivedSurface(isDark: isDark)
        let resolved = BadgeColorTable.colors(
            for: label,
            role: role,
            palette: store.badgeColorPalette,
            accent: store.appAccentPalette,
            isSelected: isSelected,
            pillStyle: store.badgePillStyle,
            isDark: isDark,
            surface: surface,
            distinguishPlatonic: store.distinguishPlatonic
        )

        let baseText = Text(label)
        let styledLabel = isItalic ? baseText.italic() : baseText

        HStack(spacing: trailingBadge != nil ? 5 : 3) {
            if let iconName = firstListedIconName {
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
        .font(shouldBoldFirstListed ? .caption2.weight(.semibold) : .caption2)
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
