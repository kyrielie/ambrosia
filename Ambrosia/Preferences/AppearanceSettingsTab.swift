// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

/// Streamlined Appearance & Theming tab in Settings driven by the OKLCH
/// Surface & Accent Wheel, decoupled tag pill controls, and live dual-card preview.
struct AppearanceSettingsTab: View {
    private enum PreviewAppearance: String, CaseIterable, Identifiable {
        case live
        case light
        case dark

        var id: String { rawValue }
        var label: String {
            switch self {
            case .live:  return "Live"
            case .light: return "Light"
            case .dark:  return "Dark"
            }
        }
    }

    @Bindable private var prefs = ReaderPreferences.shared
    @Bindable private var themeStore = ThemePaletteStore.shared
    @Environment(\.colorScheme) private var systemColorScheme

    @State private var previewAppearance: PreviewAppearance = .live
    @State private var showResetAppearanceConfirmation: Bool = false

    private var effectiveIsDark: Bool {
        switch prefs.libraryAppearanceMode {
        case .system: return systemColorScheme == .dark
        case .light:  return false
        case .dark:   return true
        }
    }

    private var previewIsDark: Bool {
        switch previewAppearance {
        case .live:  return effectiveIsDark
        case .light: return false
        case .dark:  return true
        }
    }

    private var previewSurface: OKLCHDerivedSurface {
        themeStore.resolvedDerivedSurface(isDark: previewIsDark)
    }

    var body: some View {
        Form {
            // 1. Interface Appearance
            Section {
                Picker("Color Scheme", selection: $prefs.libraryAppearanceMode) {
                    ForEach(LibraryAppearanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Label("Interface Appearance", systemImage: "circle.lefthalf.filled").font(.headline)
            }

            // 2. Surface & Accent Wheel + Dual Contrasting Live Preview
            Section {
                OKLCHColorWheelView(isDark: previewIsDark)
                dualPreviewCards
            } header: {
                HStack {
                    Label("Surface & Accent", systemImage: "paintpalette").font(.headline)
                    Spacer()
                    Picker("Preview appearance", selection: $previewAppearance) {
                        ForEach(PreviewAppearance.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.mini)
                    .frame(width: 150)
                }
            }

            // 3. Library & Window Chrome
            Section {
                Picker("Row Style", selection: $themeStore.useInsetCards) {
                    Text("List").tag(false)
                    Text("Cards").tag(true)
                }
                .pickerStyle(.segmented)

                Picker("Filter Ribbon", selection: $themeStore.filterBarStyle) {
                    ForEach(FilterBarStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }

                Toggle("Tint Library Titlebar", isOn: $themeStore.tintLibraryTitlebar)
                    .disabled(!themeStore.hasCustomSurface)

                HStack {
                    Text("Summary Lines")
                    Spacer()
                    Slider(
                        value: Binding(
                            get: { Double(themeStore.summaryLineLimit) },
                            set: { themeStore.summaryLineLimit = Int(round($0)) }
                        ),
                        in: 0...10,
                        step: 1
                    )
                    .frame(width: 150)
                    Text(themeStore.summaryLineLimit == 0 ? "Hidden" : "\(themeStore.summaryLineLimit)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }

                HStack {
                    Text("Max Visible Tags")
                    Spacer()
                    Slider(
                        value: Binding(
                            get: { Double(themeStore.maxVisibleTags) },
                            set: { themeStore.maxVisibleTags = Int(round($0)) }
                        ),
                        in: 0...30,
                        step: 1
                    )
                    .frame(width: 150)
                    Text(themeStore.maxVisibleTags == 0 ? "Hidden" : "\(themeStore.maxVisibleTags)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }

                Toggle("Show Stats & Dates", isOn: $themeStore.showRowStats)
                Toggle("Last-Opened Indicator (›)", isOn: $themeStore.showLastOpenedIndicator)
                Toggle("Hide \"Fanworks\" / Archive Tag Pill", isOn: $prefs.hideFanworksTagPill)
            } header: {
                Label("Library & Window Chrome", systemImage: "macwindow").font(.headline)
            }

            // 4. Tag Pills & Relationships
            Section {
                Picker("Pill Style", selection: $themeStore.badgePillStyle) {
                    ForEach(BadgePillStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Tag Colors", selection: $themeStore.badgeColorPalette) {
                    ForEach(BadgeColorPalette.pickerOrder) { palette in
                        Text(palette.displayName).tag(palette)
                    }
                }

                Toggle("Distinguish Platonic (&) vs. Romantic (/)", isOn: $themeStore.distinguishPlatonic)

                Picker("First-Listed Ship Marker", selection: $themeStore.firstShipMarker) {
                    ForEach(FirstShipMarkerStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("Match Heart & Read Later Icons to Accent", isOn: $themeStore.useThemeActionIconColors)
                    .disabled(!themeStore.hasCustomSurface && themeStore.appAccentPalette == .default)
            } header: {
                Label("Tag Pills & Relationships", systemImage: "tag").font(.headline)
            }

            // 5. Reader Highlight Palette
            Section {
                Picker("Highlight Palette", selection: $prefs.highlightPalette) {
                    ForEach(HighlightPalette.allCases) { palette in
                        Text(palette.displayName).tag(palette)
                    }
                }

                highlightPreviewRow
            } header: {
                Label("Reader Highlight Palette", systemImage: "highlighter").font(.headline)
            }

            // 6. Reset
            Section {
                HStack {
                    Spacer()
                    Button("Reset Appearance to Defaults…", role: .destructive) {
                        showResetAppearanceConfirmation = true
                    }
                }
            }
        }
        .formStyle(.grouped)
        .tint(themeStore.hasCustomSurface || themeStore.appAccentPalette != .default
              ? themeStore.resolvedAccentColor(isDark: effectiveIsDark)
              : nil)
        .confirmationDialog(
            "Reset Appearance to Defaults?",
            isPresented: $showResetAppearanceConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset Appearance", role: .destructive) {
                themeStore.resetToDefaults()
                prefs.highlightPalette = .default
                prefs.libraryAppearanceMode = .system
                prefs.libraryColorMode = .systemDefault
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Surface, accent, tag pill, row layout, and highlight settings will be restored to defaults.")
        }
    }

    // MARK: - Dual Contrasting Live Work Preview Cards

    private struct PreviewWorkCard {
        let title: String
        let author: String
        let stats: String
        let summary: String
        let tags: [(String, AO3TagRole, Bool)]
        let isLiked: Bool
        let isReadLater: Bool
        let isLastOpened: Bool
    }

    private struct PreviewPalette {
        let cardBg: Color
        let primaryText: Color
        let secondaryText: Color
        let hairline: Color
        let accent: Color
        let surface: OKLCHDerivedSurface
    }

    private var dualPreviewCards: some View {
        let surface = previewSurface
        let palette = PreviewPalette(
            cardBg: Color(hex: surface.card) ?? Color(nsColor: .controlBackgroundColor),
            primaryText: Color(hex: surface.text) ?? .primary,
            secondaryText: Color(hex: surface.secondaryText) ?? .secondary,
            hairline: Color(hex: surface.hairline) ?? Color(nsColor: .separatorColor),
            accent: Color(hex: surface.accent) ?? .accentColor,
            surface: surface
        )
        let listBg = Color(hex: surface.list) ?? Color(nsColor: .controlBackgroundColor)
        let firstWork = PreviewWorkCard(
            title: "The Lantern Keeper's Almanac",
            author: "marigold_ink",
            stats: "14/14 · 48.2k words · Updated 2026-09-12",
            summary: """
            Three winters after the coastal signal towers went dark, two estranged archivists rebuild the harbour index one margin note at a time.
            """,
            tags: [
                ("Teen And Up Audiences", .rating, false),
                ("No Archive Warnings Apply", .warning, false),
                ("Gen", .category, false),
                ("Harbour Chronicles", .fandom, false),
                ("Linnea & Tomas", .platonicRelationship, true),
                ("Found Family", .freeform, false),
                ("Quiet Winter", .freeform, false),
                ("Slow Pace", .freeform, false)
            ],
            isLiked: true,
            isReadLater: false,
            isLastOpened: true
        )
        let secondWork = PreviewWorkCard(
            title: "Ashes of the Velvet Meridian",
            author: "vesper_clause",
            stats: "22/? · 112.4k words · Updated 2026-11-04",
            summary: """
            When the final treaty collapses at midnight, the only two negotiators left inside the embassy must decide which secrets survive the fire.
            """,
            tags: [
                ("Explicit", .rating, false),
                ("Major Character Death", .warning, false),
                ("M/M", .category, false),
                ("Meridian Accord", .fandom, false),
                ("Julian / Cassian", .relationship, true),
                ("Political Intrigue", .freeform, false),
                ("Angst", .freeform, false),
                ("Hurt/Comfort", .freeform, false)
            ],
            isLiked: false,
            isReadLater: true,
            isLastOpened: false
        )

        return VStack(spacing: themeStore.useInsetCards ? 8 : 0) {
            previewWorkCard(firstWork, palette: palette)

            if !themeStore.useInsetCards {
                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: 1)
            }

            previewWorkCard(secondWork, palette: palette)
        }
        .padding(themeStore.useInsetCards ? 10 : 0)
        .background(listBg, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.vertical, 4)
    }

    private func previewWorkCard(
        _ work: PreviewWorkCard,
        palette: PreviewPalette
    ) -> some View {
        let visibleTags = themeStore.maxVisibleTags > 0
            ? Array(work.tags.prefix(themeStore.maxVisibleTags))
            : []
        let hiddenCount = max(0, work.tags.count - visibleTags.count)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(work.title)
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Spacer()
                Image(systemName: work.isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 12))
                    .foregroundStyle(work.isLiked ? themeStore.likedColor : palette.secondaryText)
                Image(systemName: work.isReadLater ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 12))
                    .foregroundStyle(work.isReadLater ? themeStore.readLaterColor : palette.secondaryText)
                if work.isLastOpened && themeStore.showLastOpenedIndicator {
                    Text("›")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
            }

            Text(work.author)
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)

            if themeStore.showRowStats {
                Text(work.stats)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
            }

            if !visibleTags.isEmpty {
                FlowLayout(spacing: 4) {
                    ForEach(Array(visibleTags.enumerated()), id: \.offset) { _, entry in
                        previewTagPill(
                            label: entry.0,
                            role: entry.1,
                            isFirstListed: entry.2,
                            surface: palette.surface
                        )
                    }
                    if hiddenCount > 0 {
                        previewTagPill(
                            label: "+\(hiddenCount)",
                            role: .freeform,
                            isFirstListed: false,
                            surface: palette.surface
                        )
                    }
                }
            }

            if themeStore.summaryLineLimit > 0 {
                Text(work.summary)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(themeStore.summaryLineLimit)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            themeStore.useInsetCards
                ? AnyShapeStyle(palette.cardBg)
                : AnyShapeStyle(themeStore.hasCustomSurface ? palette.cardBg : Color.clear)
        )
        .clipShape(RoundedRectangle(cornerRadius: themeStore.useInsetCards ? 8 : 0))
        .overlay {
            if themeStore.useInsetCards {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            }
        }
    }

    private func previewTagPill(
        label: String,
        role: AO3TagRole,
        isFirstListed: Bool,
        surface: OKLCHDerivedSurface
    ) -> some View {
        let resolved = BadgeColorTable.colors(
            for: label,
            role: role,
            palette: themeStore.badgeColorPalette,
            accent: themeStore.appAccentPalette,
            isSelected: false,
            pillStyle: themeStore.badgePillStyle,
            isDark: previewIsDark,
            surface: surface,
            distinguishPlatonic: themeStore.distinguishPlatonic
        )
        let isRel = (role == .relationship || role == .platonicRelationship)
        let showIcon = isFirstListed && isRel && themeStore.firstShipMarker == .iconBold
        let isBold = isFirstListed && isRel && themeStore.firstShipMarker != .off
        let iconName = (role == .platonicRelationship && themeStore.distinguishPlatonic)
            ? "person.2.fill"
            : "heart.fill"

        return HStack(spacing: 3) {
            if showIcon {
                Image(systemName: iconName)
                    .font(.system(size: 7))
            }
            Text(label)
        }
        .font(isBold ? .caption2.weight(.semibold) : .caption2)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(resolved.background, in: Capsule())
        .foregroundStyle(resolved.foreground)
        .overlay {
            if let border = resolved.border {
                Capsule().strokeBorder(border, lineWidth: 0.75)
            }
        }
    }

    // MARK: - Highlight Preview

    private var highlightPreviewRow: some View {
        let lightSet = prefs.highlightPalette.lightHexSet
        let darkSet = prefs.highlightPalette.darkHexSet

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Light")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(AnnotationColor.allCases) { color in
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color(hex: lightSet[color]) ?? .yellow)
                            .frame(width: 28, height: 18)
                            .overlay(
                                Text("Aa")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.black)
                            )
                    }
                }
            }

            Spacer()

            VStack(alignment: .leading, spacing: 4) {
                Text("Dark (WCAG AA)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(AnnotationColor.allCases) { color in
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color(hex: darkSet[color]) ?? .yellow)
                            .frame(width: 28, height: 18)
                            .overlay(
                                Text("Aa")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white)
                            )
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}
