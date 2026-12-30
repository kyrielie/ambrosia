// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import SwiftUI
import WidgetKit

/// Authentic 2x2 AO3 blurb icon square (Rating, Category, Warning, Complete/WIP)
/// using `BadgeColorTable` semantic hexes in `.fullColor` and 1pt stroked
/// `.widgetAccentable()` squares in `.accented` / `.vibrant` modes.
struct AO3IconGridView: View {
    let rating: String
    let category: String
    let hasArchiveWarning: Bool
    let isComplete: Bool
    let palette: WidgetStylePalette
    var size: CGFloat = 26

    private var tileSize: CGFloat { (size - 2) / 2 }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                tile(label: ratingLabel, hex: ratingHex)
                tile(label: categoryLabel, hex: categoryHex)
            }
            HStack(spacing: 2) {
                tile(label: hasArchiveWarning ? "!" : "—", hex: hasArchiveWarning ? "#C0483F" : "#6FA971")
                tile(label: isComplete ? "✓" : "…", hex: isComplete ? "#6FA971" : "#D9A941")
            }
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private func tile(label: String, hex: String) -> some View {
        let isFull = palette.renderMode.isFullColor
        ZStack {
            if isFull {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Color(widgetHex: hex))
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(Color.white.opacity(0.22))
                            .frame(height: tileSize * 0.45)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .strokeBorder(Color(widgetHex: palette.accentHex), lineWidth: 1)
                    .widgetAccentable()
            }
            Text(label)
                .font(.system(size: tileSize * 0.62, weight: .bold, design: .rounded))
                .foregroundStyle(isFull ? Color.white : Color(widgetHex: palette.primaryTextHex))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .frame(width: tileSize, height: tileSize)
    }

    private var ratingLabel: String {
        switch rating {
        case "G", "General Audiences": return "G"
        case "T", "Teen And Up Audiences": return "T"
        case "M", "Mature": return "M"
        case "E", "Explicit": return "E"
        default: return "?"
        }
    }

    private var ratingHex: String {
        switch ratingLabel {
        case "G": return "#3A874D"
        case "T": return "#B5841A"
        case "M": return "#C96824"
        case "E": return "#C23B3B"
        default:  return "#8E8E93"
        }
    }

    private var categoryLabel: String {
        switch category {
        case "M/M":   return "♂"
        case "F/F":   return "♀"
        case "F/M":   return "⚤"
        case "Multi": return "✦"
        case "Gen":   return "○"
        default:      return "?"
        }
    }

    private var categoryHex: String {
        switch category {
        case "M/M":   return "#5A5FA8"
        case "F/F":   return "#9E4F84"
        case "F/M":   return "#38807C"
        case "Multi": return "#7A60A8"
        default:      return "#567799"
        }
    }
}
