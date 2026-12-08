// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

/// Unified Appearance & Theming tab in Settings:
/// - App Appearance Mode (`System` / `Light` / `Dark`)
/// - Surface Palettes (`System Default`, `Slate`, `Sepia`, `Forest`, `Berry`, `Rosé Pine`, etc.)
///   with multi-chip swatches, Light/Dark live preview toggle, and background override
/// - Inset card corner style, Filter ribbon style, and Filter tag boldness
/// - Accent Color Palettes (12 curated two-tone presets + System Default)
/// - Tag Pill / Badge Color Palettes (10 curated & semantic palettes)
///   with multi-chip swatches and live AO3 pill strip
/// - Highlight Palettes (9 WCAG AA palettes) with live 5-chip Light + Dark preview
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
    @Namespace private var a11y

    @State private var previewAppearance: PreviewAppearance = .live
    @State private var lightBG: Color = Color(hex: ReaderPreferences.shared.libraryLightBackgroundColor) ?? .white
    @State private var lightText: Color = Color(hex: ReaderPreferences.shared.libraryLightTextColor) ?? .black
    @State private var darkBG: Color = Color(hex: ReaderPreferences.shared.libraryDarkBackgroundColor)
        ?? Color(nsColor: .windowBackgroundColor)
    @State private var darkText: Color = Color(hex: ReaderPreferences.shared.libraryDarkTextColor)
        ?? Color(nsColor: .labelColor)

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

    var body: some View {
        Form {
            // 1. Color Scheme
            Section {
                Picker("Color scheme", selection: $prefs.libraryAppearanceMode) {
                    ForEach(LibraryAppearanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            } header: {
                Label("Interface Appearance", systemImage: "circle.lefthalf.filled").font(.headline)
            } footer: {
                Text("Controls whether library windows and chrome follow macOS or stay Light/Dark.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // 2. Surface Palette & Chrome
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                    ForEach(SurfacePalette.allCases) { palette in
                        surfaceSwatchButton(palette)
                    }
                    customSurfaceButton
                }
                .padding(.vertical, 4)

                if prefs.libraryColorMode == .custom {
                    customColourPairs
                } else if themeStore.surfacePalette != .default,
                          themeStore.appAccentPalette != themeStore.surfacePalette.matchingAccent {
                    HStack {
                        Text("Pair with \(themeStore.surfacePalette.matchingAccent.displayName) accent")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Match Accent") {
                            themeStore.appAccentPalette = themeStore.surfacePalette.matchingAccent
                        }
                        .controlSize(.small)
                    }
                }

                Picker("Row style", selection: $themeStore.useInsetCards) {
                    Text("List").tag(false)
                    Text("Cards").tag(true)
                }
                .pickerStyle(.segmented)

                DisclosureGroup("Library & Window Chrome") {
                    Picker("Row density", selection: $themeStore.rowDensity) {
                        ForEach(RowDensity.allCases) { density in
                            Text(density.displayName).tag(density)
                        }
                    }
                    .pickerStyle(.segmented)

                    if themeStore.useInsetCards {
                        Toggle("Card hairline border", isOn: $themeStore.showCardBorder)
                    }

                    Picker("Filter ribbon", selection: $themeStore.filterBarStyle) {
                        ForEach(FilterBarStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    Text(themeStore.filterBarStyle.summaryDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle("Tint library titlebar", isOn: $themeStore.tintLibraryTitlebar)
                        .disabled(prefs.libraryColorMode == .custom || themeStore.surfacePalette == .default)

                    Picker("Reader titlebar", selection: $themeStore.readerToolbarStyle) {
                        ForEach(ReaderToolbarStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    Text(themeStore.readerToolbarStyle.summaryDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                surfacePreviewCard
            } header: {
                HStack {
                    Label("Surface Palette & Chrome", systemImage: "rectangle.3.group").font(.headline)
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
            } footer: {
                Text(
                    "Tints library, sidebar, and card surfaces with coordinated container-to-card contrast, " +
                    "independent of the Reader paper theme."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            // 3. Accent Color
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                    ForEach(AppAccentPalette.allCases) { accent in
                        accentSwatchButton(accent)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Label("Accent Color", systemImage: "eyedropper").font(.headline)
            } footer: {
                Text("Sets the app-wide accent tint for progress bars, controls, and Accent-mode tag pills.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // 5. Tag Pill / Badge Colors
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], spacing: 8) {
                    ForEach(BadgeColorPalette.allCases) { palette in
                        badgeSwatchButton(palette)
                    }
                }
                .padding(.vertical, 4)

                Text(themeStore.badgeColorPalette.summaryDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                badgePreviewStrip
            } header: {
                Label("Tag Pill Colors", systemImage: "tag").font(.headline)
            }

            // 6. Highlight Palette
            Section {
                Picker("Highlight palette", selection: $prefs.highlightPalette) {
                    ForEach(HighlightPalette.allCases) { palette in
                        Text(palette.displayName).tag(palette)
                    }
                }

                highlightPreviewRow
            } header: {
                Label("Reader Highlight Palette", systemImage: "highlighter").font(.headline)
            } footer: {
                Text(
                    "Re-tints all existing highlights live across open Reader windows, " +
                    "the Annotations Sidebar, and the Annotations Browser. Dark-mode swatches meet WCAG AA contrast."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            // 7. Reset
            Section {
                HStack {
                    Spacer()
                    Button("Reset Appearance to Defaults") {
                        themeStore.resetToDefaults()
                        prefs.highlightPalette = .default
                        prefs.libraryAppearanceMode = .system
                        prefs.libraryColorMode = .systemDefault
                        syncCustomColours()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .tint(themeStore.appAccentPalette == .default ? nil : themeStore.appAccentPalette.primaryColor)
        .onAppear {
            syncCustomColours()
        }
    }

    // MARK: - Custom Color Pickers

    @ViewBuilder
    private var customColourPairs: some View {
        VStack(alignment: .leading, spacing: 12) {
            colourPairRow(
                label: "Light mode",
                bg: $lightBG, text: $lightText,
                onBGChange: { prefs.libraryLightBackgroundColor = $0 },
                onTextChange: { prefs.libraryLightTextColor = $0 }
            )
            Divider()
            colourPairRow(
                label: "Dark mode",
                bg: $darkBG, text: $darkText,
                onBGChange: { prefs.libraryDarkBackgroundColor = $0 },
                onTextChange: { prefs.libraryDarkTextColor = $0 }
            )
        }
    }

    @ViewBuilder
    private func colourPairRow(
        label: String,
        bg: Binding<Color>, text: Binding<Color>,
        onBGChange: @escaping (String) -> Void,
        onTextChange: @escaping (String) -> Void
    ) -> some View {
        HStack(spacing: 16) {
            Text(label)
                .font(.subheadline)
                .frame(width: 80, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text("Background").font(.caption).foregroundStyle(.tertiary)
                    .accessibilityLabeledPair(role: .label, id: "\(label)-bg", in: a11y)
                ColorPicker("", selection: bg, supportsOpacity: false).labelsHidden()
                    .accessibilityLabel("\(label) mode background color")
                    .accessibilityLabeledPair(role: .content, id: "\(label)-bg", in: a11y)
                    .onChange(of: bg.wrappedValue) { _, newColor in
                        if let hex = newColor.hexString { onBGChange(hex) }
                    }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Text").font(.caption).foregroundStyle(.tertiary)
                    .accessibilityLabeledPair(role: .label, id: "\(label)-text", in: a11y)
                ColorPicker("", selection: text, supportsOpacity: false).labelsHidden()
                    .accessibilityLabel("\(label) mode text color")
                    .accessibilityLabeledPair(role: .content, id: "\(label)-text", in: a11y)
                    .onChange(of: text.wrappedValue) { _, newColor in
                        if let hex = newColor.hexString { onTextChange(hex) }
                    }
            }

            RoundedRectangle(cornerRadius: 6)
                .fill(bg.wrappedValue)
                .frame(width: 64, height: 34)
                .overlay(
                    Text("Aa")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(text.wrappedValue)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
                )

            contrastBadge(background: bg.wrappedValue, foreground: text.wrappedValue)
        }
    }

    private func contrastBadge(background: Color, foreground: Color) -> some View {
        let ratio = NSColor(background).contrastRatio(against: NSColor(foreground))
        let label: String
        let badgeColor: Color
        if ratio >= 7.0 {
            label = String(format: "AAA %.1f:1", ratio)
            badgeColor = .green
        } else if ratio >= 4.5 {
            label = String(format: "AA %.1f:1", ratio)
            badgeColor = .green
        } else {
            label = String(format: "Low %.1f:1", ratio)
            badgeColor = .orange
        }
        return Text(label)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(badgeColor.opacity(0.14))
            .foregroundStyle(badgeColor)
            .clipShape(Capsule())
    }

    private func syncCustomColours() {
        lightBG = Color(hex: prefs.libraryLightBackgroundColor) ?? .white
        lightText = Color(hex: prefs.libraryLightTextColor) ?? .black
        darkBG = Color(hex: prefs.libraryDarkBackgroundColor) ?? Color(nsColor: .windowBackgroundColor)
        darkText = Color(hex: prefs.libraryDarkTextColor) ?? Color(nsColor: .labelColor)
    }

    // MARK: - Previews

    private var surfacePreviewCard: some View {
        let isDark = previewIsDark
        let bg: Color = {
            switch prefs.libraryColorMode {
            case .systemDefault:
                return themeStore.resolvedListBackground(isDark: isDark)
            case .custom:
                return isDark ? darkBG : lightBG
            }
        }()
        let sidebar: Color = {
            if prefs.libraryColorMode == .custom {
                return isDark ? darkBG : lightBG
            }
            return themeStore.resolvedSidebarBackground(isDark: isDark)
        }()
        let toolbar: Color = {
            if prefs.libraryColorMode == .systemDefault,
               themeStore.tintLibraryTitlebar,
               themeStore.surfacePalette != .default {
                return themeStore.resolvedToolbarBackground(isDark: isDark)
            }
            return Color(nsColor: .windowBackgroundColor)
        }()
        let card: Color = {
            if prefs.libraryColorMode == .custom {
                return isDark ? darkBG : lightBG
            }
            return themeStore.resolvedCardBackground(isDark: isDark)
        }()
        let textColor: Color = {
            if prefs.libraryColorMode == .custom {
                return isDark ? darkText : lightText
            }
            if let hex = themeStore.resolvedSurfaceHexSet(isDark: isDark)?.vibrantText,
               let parsed = Color(hex: hex) {
                return parsed
            }
            return isDark ? .white : .black
        }()
        let secondaryTextColor: Color = {
            if prefs.libraryColorMode == .custom {
                return textColor.opacity(0.75)
            }
            return themeStore.resolvedSecondaryText(isDark: isDark)
        }()
        let hairlineColor: Color = {
            if prefs.libraryColorMode == .custom {
                return Color(nsColor: .separatorColor)
            }
            return themeStore.resolvedHairline(isDark: isDark)
        }()
        let cardRadius: CGFloat = themeStore.useInsetCards ? ChromeStyleDefaults.insetCardCornerRadius : 6
        let cardPadding: CGFloat = themeStore.rowDensity == .compact ? 7 : 10

        return VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 0) {
                // Mini titlebar / toolbar strip
                HStack(spacing: 5) {
                    Circle().fill(Color.secondary.opacity(0.35)).frame(width: 6, height: 6)
                    Circle().fill(Color.secondary.opacity(0.35)).frame(width: 6, height: 6)
                    Circle().fill(Color.secondary.opacity(0.35)).frame(width: 6, height: 6)
                    Spacer()
                    Text(themeStore.tintLibraryTitlebar ? "Tinted Titlebar" : "System Titlebar")
                        .font(.caption2)
                        .foregroundStyle(secondaryTextColor)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(toolbar)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(hairlineColor).frame(height: 1)
                }

                HStack(spacing: 0) {
                    // Mini sidebar strip
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Library")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(textColor.opacity(0.85))
                        Text("Liked")
                            .font(.caption2)
                            .foregroundStyle(secondaryTextColor)
                        Spacer(minLength: 0)
                    }
                    .padding(8)
                    .frame(width: 78, alignment: .leading)
                    .background(sidebar)
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(hairlineColor).frame(width: 1)
                    }

                    // Mini filter ribbon + list/card
                    VStack(spacing: 0) {
                        HStack(spacing: 5) {
                            previewFilterPill(label: "Tag", value: "Slow Burn", isNegated: false)
                            previewFilterPill(label: "Rating", value: "Explicit", isNegated: true)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(textColor.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .filterBarBackground(forcedDark: isDark)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Sample Work Title")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(textColor)
                            Text("Container vs. Card contrast preview")
                                .font(.caption2)
                                .foregroundStyle(secondaryTextColor)
                        }
                        .padding(cardPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(card)
                        .clipShape(RoundedRectangle(cornerRadius: cardRadius))
                        .overlay {
                            if themeStore.useInsetCards && themeStore.showCardBorder {
                                RoundedRectangle(cornerRadius: cardRadius)
                                    .stroke(hairlineColor.opacity(0.85), lineWidth: 0.5)
                            }
                        }
                        .padding(themeStore.useInsetCards ? themeStore.rowDensity.insetCardSpacing : 4)
                    }
                    .background(bg)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(hairlineColor, lineWidth: 0.5)
            )
            .environment(\.colorScheme, isDark ? .dark : .light)
        }
    }

    private func previewFilterPill(label: String, value: String, isNegated: Bool) -> some View {
        HStack(spacing: 3) {
            if isNegated {
                Text("NOT")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.red.opacity(0.85))
                    .clipShape(Capsule())
            }
            Text(label)
                .font(.caption2)
                .foregroundStyle(ChromeStyleDefaults.filterPillSecondaryText)
            Text(value)
                .font(.caption2.bold())
                .foregroundStyle(ChromeStyleDefaults.filterPillPrimaryText)
        }
        .filterPillChrome(isNegated: isNegated)
    }

    private var customSurfaceButton: some View {
        let isSelected = prefs.libraryColorMode == .custom
        let bgChip = previewIsDark ? darkBG : lightBG
        let textChip = previewIsDark ? darkText : lightText

        return Button {
            prefs.libraryColorMode = .custom
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: 1) {
                    bgChip.frame(width: 14, height: 18)
                    textChip.frame(width: 14, height: 18)
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color(nsColor: .separatorColor), lineWidth: 0.6)
                )

                Text("Custom…")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(themeStore.appAccentPalette.primaryColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(
                        isSelected
                            ? themeStore.appAccentPalette.primaryColor.opacity(0.14)
                            : Color(nsColor: .controlBackgroundColor)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(
                        isSelected ? themeStore.appAccentPalette.primaryColor : Color(nsColor: .separatorColor),
                        lineWidth: isSelected ? 1.25 : 0.5
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func surfaceSwatchButton(_ palette: SurfacePalette) -> some View {
        let isSelected = themeStore.surfacePalette == palette && prefs.libraryColorMode != .custom
        let hexSet = palette.hexSet(isDark: previewIsDark)
        let chips: [Color] = {
            guard let hexSet else {
                return [
                    Color(nsColor: .windowBackgroundColor),
                    Color(nsColor: .controlBackgroundColor),
                    Color(nsColor: .textBackgroundColor),
                    Color(nsColor: .labelColor)
                ]
            }
            return [
                Color(hex: hexSet.windowBackground) ?? .gray,
                Color(hex: hexSet.sidebarBackground) ?? .gray,
                Color(hex: hexSet.cardBackground) ?? .white,
                Color(hex: hexSet.vibrantText) ?? .primary
            ]
        }()

        return Button {
            themeStore.surfacePalette = palette
            if prefs.libraryColorMode == .custom {
                prefs.libraryColorMode = .systemDefault
            }
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: 1) {
                    ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                        chip.frame(width: 7, height: 18)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color(nsColor: .separatorColor), lineWidth: 0.6)
                )

                Text(palette.displayName)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(themeStore.appAccentPalette.primaryColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(
                        isSelected
                            ? themeStore.appAccentPalette.primaryColor.opacity(0.14)
                            : Color(nsColor: .controlBackgroundColor)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(
                        isSelected ? themeStore.appAccentPalette.primaryColor : Color(nsColor: .separatorColor),
                        lineWidth: isSelected ? 1.25 : 0.5
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func badgeSwatchButton(_ palette: BadgeColorPalette) -> some View {
        let isSelected = themeStore.badgeColorPalette == palette
        let sampleRoles: [(String, AO3TagRole)] = [
            ("Explicit", .rating),
            ("M/M", .category),
            ("Fandom", .fandom)
        ]

        return Button {
            themeStore.badgeColorPalette = palette
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    ForEach(sampleRoles, id: \.0) { label, role in
                        let resolved = BadgeColorTable.colors(
                            for: label,
                            role: role,
                            palette: palette,
                            accent: themeStore.appAccentPalette
                        )
                        Circle()
                            .fill(resolved.foreground)
                            .frame(width: 7, height: 7)
                    }
                }

                Text(palette.displayName)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(themeStore.appAccentPalette.primaryColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(
                        isSelected
                            ? themeStore.appAccentPalette.primaryColor.opacity(0.14)
                            : Color(nsColor: .controlBackgroundColor)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(
                        isSelected ? themeStore.appAccentPalette.primaryColor : Color(nsColor: .separatorColor),
                        lineWidth: isSelected ? 1.25 : 0.5
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func accentSwatchButton(_ accent: AppAccentPalette) -> some View {
        let isSelected = themeStore.appAccentPalette == accent
        return Button {
            themeStore.appAccentPalette = accent
        } label: {
            HStack(spacing: 8) {
                VStack(spacing: 0) {
                    accent.primaryColor
                    accent.secondaryColor
                }
                .frame(width: 20, height: 20)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color(nsColor: .separatorColor), lineWidth: 0.75))

                Text(accent.displayName)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent.primaryColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? accent.primaryColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(isSelected ? accent.primaryColor : Color(nsColor: .separatorColor), lineWidth: isSelected ? 1.25 : 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    private var badgePreviewStrip: some View {
        let samples: [(String, AO3TagRole)] = [
            ("Explicit", .rating),
            ("Major Character Death", .warning),
            ("M/M", .category),
            ("Fandom", .fandom),
            ("A/B", .relationship),
            ("Character", .character),
            ("Angst", .freeform)
        ]

        return FlowLayout(spacing: 6) {
            ForEach(samples, id: \.0) { label, role in
                let resolved = BadgeColorTable.colors(
                    for: label,
                    role: role,
                    palette: themeStore.badgeColorPalette,
                    accent: themeStore.appAccentPalette
                )
                Text(label)
                    .font(.caption2)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(resolved.background)
                    .foregroundStyle(resolved.foreground)
                    .clipShape(Capsule())
                    .overlay {
                        if let border = resolved.border {
                            Capsule().strokeBorder(border, lineWidth: 0.75)
                        }
                    }
            }
        }
        .padding(.vertical, 4)
    }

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
