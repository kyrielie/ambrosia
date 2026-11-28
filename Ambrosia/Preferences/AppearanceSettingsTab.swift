// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

/// Unified Appearance & Theming tab in Settings (Nectar parity):
/// - App Appearance Mode (`System` / `Light` / `Dark`)
/// - Library Background Mode (`System Default` / `Use Accent Color` / `Custom` light & dark pairs)
/// - Surface Palettes (`System Default`, `Slate`, `Sepia`, `Forest`, `Berry`) with live container/card preview
/// - Reader Titlebar Style (`Default`, `Blend with Paper`, `Tinted`)
/// - Accent Color Palettes (10 curated two-tone presets + System Default)
/// - Tag Pill / Badge Color Palettes (`Monochrome`, `Default`, `Semantic`, `Tinted`, `Accent`) with live AO3 pill strip
/// - Highlight Palettes (9 WCAG AA palettes) with live 5-chip Light + Dark preview
struct AppearanceSettingsTab: View {
    @Bindable private var prefs = ReaderPreferences.shared
    @Bindable private var themeStore = ThemePaletteStore.shared
    @Environment(\.colorScheme) private var systemColorScheme
    @Namespace private var a11y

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

            // 2. Surface Palette & Background Mode
            Section {
                Picker("Background mode", selection: $prefs.libraryColorMode) {
                    ForEach(LibraryColorMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                if prefs.libraryColorMode == .custom {
                    customColourPairs
                } else {
                    Picker("Surface palette", selection: $themeStore.surfacePalette) {
                        ForEach(SurfacePalette.allCases) { palette in
                            Text(palette.displayName).tag(palette)
                        }
                    }
                }

                Toggle("Inset book & series cards", isOn: $themeStore.useInsetCards)

                Picker("Filter ribbon style", selection: $themeStore.filterBarStyle) {
                    ForEach(FilterBarStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                Text(themeStore.filterBarStyle.summaryDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                surfacePreviewCard
            } header: {
                Label("Surface Palette & Background", systemImage: "rectangle.3.group").font(.headline)
            } footer: {
                Text(
                    "Tints library, sidebar, and card surfaces with coordinated container-to-card contrast, " +
                    "independent of the Reader paper theme."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            // 3. Reader Titlebar Style
            Section {
                Picker("Reader titlebar", selection: $themeStore.readerToolbarStyle) {
                    ForEach(ReaderToolbarStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                Text(themeStore.readerToolbarStyle.summaryDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Label("Reader Chrome", systemImage: "macwindow").font(.headline)
            }

            // 4. Accent Color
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
                Picker("Tag pill palette", selection: $themeStore.badgeColorPalette) {
                    ForEach(BadgeColorPalette.allCases) { palette in
                        Text(palette.displayName).tag(palette)
                    }
                }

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
        }
    }

    private func syncCustomColours() {
        lightBG = Color(hex: prefs.libraryLightBackgroundColor) ?? .white
        lightText = Color(hex: prefs.libraryLightTextColor) ?? .black
        darkBG = Color(hex: prefs.libraryDarkBackgroundColor) ?? Color(nsColor: .windowBackgroundColor)
        darkText = Color(hex: prefs.libraryDarkTextColor) ?? Color(nsColor: .labelColor)
    }

    // MARK: - Previews

    private var surfacePreviewCard: some View {
        let bg: Color = {
            switch prefs.libraryColorMode {
            case .systemDefault:
                return themeStore.resolvedListBackground(isDark: effectiveIsDark)
            case .accentColor:
                return themeStore.appAccentPalette.primaryColor.opacity(0.08)
            case .custom:
                return effectiveIsDark ? darkBG : lightBG
            }
        }()
        let card: Color = {
            if prefs.libraryColorMode == .custom {
                return effectiveIsDark ? darkBG : lightBG
            }
            return themeStore.resolvedCardBackground(isDark: effectiveIsDark)
        }()
        let textColor: Color = {
            if prefs.libraryColorMode == .custom {
                return effectiveIsDark ? darkText : lightText
            }
            if let hex = themeStore.resolvedSurfaceHexSet(isDark: effectiveIsDark)?.vibrantText,
               let parsed = Color(hex: hex) {
                return parsed
            }
            return .primary
        }()

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sample Work Title")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(textColor)
                Text("Container vs. Card contrast preview")
                    .font(.caption2)
                    .foregroundStyle(textColor.opacity(0.75))
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(card)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(10)
        .background(bg)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
        )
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
        let samples: [(String, TagPillDisplay.Role)] = [
            ("Explicit", .rating),
            ("Major Character Death", .warning),
            ("M/M", .category),
            ("Fandom", .fandom),
            ("A/B", .relationship),
            ("Character", .character),
            ("Angst", .regular)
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
