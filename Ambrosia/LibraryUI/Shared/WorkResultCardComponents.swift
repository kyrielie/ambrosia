// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import SwiftUI

/// Immutable card styling snapshot hoisted into container views so scrolling
/// result lists do not attach per-card `@Bindable` theme subscriptions.
struct ResultCardStyle: Equatable, Sendable {
    let cardFill: Color
    let cardBorder: Color
    let snippetFill: Color
    let accent: Color

    @MainActor
    static func current(store: ThemePaletteStore = .shared, isDark: Bool) -> ResultCardStyle {
        let hasCustom = store.hasCustomSurface
        let cardFill = hasCustom
            ? store.resolvedCardBackground(isDark: isDark)
            : Color(nsColor: .controlBackgroundColor)
        let cardBorder = hasCustom
            ? store.resolvedHairline(isDark: isDark)
            : Color(nsColor: .separatorColor).opacity(0.4)
        let snippetFill = (hasCustom
            ? store.resolvedCardBackground(isDark: isDark)
            : Color(nsColor: .textBackgroundColor)).opacity(0.6)
        let accent = store.resolvedAccentColor(isDark: isDark)
        return ResultCardStyle(
            cardFill: cardFill,
            cardBorder: cardBorder,
            snippetFill: snippetFill,
            accent: accent
        )
    }
}

private struct ResultCardStyleKey: EnvironmentKey {
    static let defaultValue: ResultCardStyle? = nil
}

extension EnvironmentValues {
    var resultCardStyle: ResultCardStyle? {
        get { self[ResultCardStyleKey.self] }
        set { self[ResultCardStyleKey.self] = newValue }
    }
}

/// Rounded card container shared across Search Book Text and related result browsers.
struct ResultCardContainer<Content: View>: View {
    private let content: Content
    @Environment(\.resultCardStyle) private var style

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        if let style {
            let shape = RoundedRectangle(cornerRadius: ChromeStyleDefaults.insetCardCornerRadius, style: .continuous)
            content
                .padding(16)
                .background(style.cardFill, in: shape)
                .clipShape(shape)
                .overlay {
                    shape.stroke(style.cardBorder, lineWidth: 1)
                }
        } else {
            content
                .padding(16)
                .ambrosiaCard(radius: ChromeStyleDefaults.insetCardCornerRadius)
        }
    }
}

/// Standardized work header: clickable title, optional series subtitle, authors, and trailing accessory.
struct WorkCardHeader<Trailing: View>: View {
    let book: CalibreBook
    let onOpenBook: () -> Void
    private let trailing: Trailing

    init(
        book: CalibreBook,
        onOpenBook: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.book = book
        self.onOpenBook = onOpenBook
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Button(action: onOpenBook) {
                    Text(book.displayTitle)
                        .font(.system(.title3, design: .serif).weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)

                if let seriesText = book.displaySeries {
                    Text(seriesText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text("by \(book.displayAuthors)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)
            trailing
        }
    }
}

/// Capsule-shaped AO3 metadata badge strip shared across work result cards.
struct WorkMetadataBadgeStrip: View {
    let book: CalibreBook
    let ao3Metadata: AO3MetadataRecord?

    private var resolvedRating: String {
        if let raw = ao3Metadata?.rating, !raw.isEmpty {
            return (AO3Rating(rawValue: raw) ?? AO3Rating.highest(among: book.tags))?.rawValue ?? raw
        }
        return AO3Rating.highest(among: book.tags)?.rawValue ?? "Not Rated"
    }

    private var fandoms: [String] {
        let metaFandoms = ao3Metadata?.fandoms ?? []
        if !metaFandoms.isEmpty {
            return Array(metaFandoms.prefix(2))
        }
        return []
    }

    private var primaryRelationship: String? {
        ao3Metadata?.relationships.first
    }

    private var wordCountText: String? {
        if let words = ao3Metadata?.wordCount ?? book.wordCount, words > 0 {
            return WordCountFormatting.label(words)
        }
        return nil
    }

    private var completionLabel: String? {
        guard let isComplete = ao3Metadata?.isComplete else { return nil }
        return isComplete ? "✓ Complete" : "In Progress"
    }

    var body: some View {
        FlowLayout(spacing: 6) {
            badgePill(label: resolvedRating, role: .rating)

            ForEach(fandoms, id: \.self) { fandom in
                badgePill(label: fandom, role: .fandom)
            }

            if let ship = primaryRelationship {
                badgePill(label: ship, role: .relationship, isItalic: true)
            }

            if let words = wordCountText {
                neutralPill(label: words)
            }

            if let status = completionLabel {
                neutralPill(label: status)
            }
        }
    }

    private func badgePill(label: String, role: AO3TagRole, isItalic: Bool = false) -> some View {
        AO3TagPill(label: label, role: role, isItalic: isItalic, lineLimit: 1)
    }

    private func neutralPill(label: String) -> some View {
        AO3TagPill(label: label, role: .unknown, lineLimit: 1)
    }
}

/// Standardized inline banner for degraded data, warnings, or unavailable index notices.
struct NoticeStripView: View {
    enum Tone {
        case info
        case success
        case warning
        case error

        var icon: String {
            switch self {
            case .info:    return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error:   return "xmark.octagon.fill"
            }
        }

        var tint: Color {
            switch self {
            case .info:    return .accentColor
            case .success: return .green
            case .warning: return .orange
            case .error:   return .red
            }
        }
    }

    let tone: Tone
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: tone.icon)
                .foregroundStyle(tone.tint)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 8)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tone.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(tone.tint.opacity(0.25), lineWidth: 1)
        )
    }
}
