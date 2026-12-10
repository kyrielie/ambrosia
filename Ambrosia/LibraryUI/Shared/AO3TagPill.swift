// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Unified AO3 tag and metadata pill shared across library rows, series rows,
/// email detail, search result cards, and reading statistics.
/// Resolves colors from `BadgeColorTable` using the active `ThemePaletteStore`
/// badge and accent palettes.
struct AO3TagPill: View {
    enum PillSize {
        case compact
        case regular

        var font: Font {
            switch self {
            case .compact: return .caption2
            case .regular: return .caption
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .compact: return 6
            case .regular: return 8
            }
        }

        var verticalPadding: CGFloat {
            switch self {
            case .compact: return 2
            case .regular: return 3
            }
        }
    }

    let label: String
    let role: AO3TagRole
    var isSelected: Bool
    var isFirstListed: Bool
    var isItalic: Bool
    var trailingBadge: String?
    var size: PillSize
    var lineLimit: Int?

    init(
        label: String,
        role: AO3TagRole,
        isSelected: Bool = false,
        isFirstListed: Bool = false,
        isItalic: Bool = false,
        trailingBadge: String? = nil,
        size: PillSize = .compact,
        lineLimit: Int? = nil
    ) {
        self.label = label
        self.role = role
        self.isSelected = isSelected
        self.isFirstListed = isFirstListed
        self.isItalic = isItalic
        self.trailingBadge = trailingBadge
        self.size = size
        self.lineLimit = lineLimit
    }

    init(
        pill: TagPillDisplay,
        isSelected: Bool = false,
        size: PillSize = .compact,
        lineLimit: Int? = nil
    ) {
        self.init(
            label: pill.label,
            role: pill.role,
            isSelected: isSelected,
            isFirstListed: pill.isFirstListed,
            size: size,
            lineLimit: lineLimit
        )
    }

    var resolvedAccessibilityLabel: String {
        let base: String
        if isFirstListed {
            if role == .relationship {
                base = "First-listed relationship: \(label)"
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

    var body: some View {
        let store = ThemePaletteStore.shared
        let resolved = BadgeColorTable.colors(
            for: label,
            role: role,
            palette: store.badgeColorPalette,
            accent: store.appAccentPalette,
            isSelected: isSelected
        )

        let baseText = Text(label)
        let styledLabel = isItalic ? baseText.italic() : baseText

        HStack(spacing: trailingBadge != nil ? 5 : 3) {
            if isFirstListed {
                if role == .relationship {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 7))
                } else if role == .character {
                    Image(systemName: "person.fill")
                        .font(.system(size: 7))
                }
            }
            styledLabel
                .lineLimit(lineLimit)
            if let trailingBadge, !trailingBadge.isEmpty {
                Text(trailingBadge)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .font(isFirstListed ? size.font.weight(.semibold) : size.font)
        .fixedSize(horizontal: lineLimit == nil, vertical: false)
        .padding(.horizontal, size.horizontalPadding)
        .padding(.vertical, size.verticalPadding)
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
