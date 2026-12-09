// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct WidgetSettingsTab: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.colorScheme) private var colorScheme

    @State private var defaultStyle: WidgetStyle = WidgetDefaultStylePreference.current()
    @State private var ratingCeiling: WidgetRatingCeiling = WidgetRatingCeilingPreference.current()
    @State private var isRefreshing = false
    @State private var lastRefreshedAt: Date?

    var body: some View {
        Form {
            Section("Desktop Widget Style") {
                Picker("Default Style", selection: $defaultStyle) {
                    ForEach(WidgetStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: defaultStyle) { _, newValue in
                    WidgetDefaultStylePreference.set(newValue)
                    Task { await WidgetSnapshotWriter.shared.flushNow(session: session) }
                }

                livePreviewStrip
                    .padding(.top, 6)
            }

            Section("Desktop Privacy & Content") {
                Picker("Widget Rating Ceiling", selection: $ratingCeiling) {
                    ForEach(WidgetRatingCeiling.allCases) { ceiling in
                        Text(ceiling.displayName).tag(ceiling)
                    }
                }
                .onChange(of: ratingCeiling) { _, newValue in
                    WidgetRatingCeilingPreference.set(newValue)
                    Task { await WidgetSnapshotWriter.shared.flushNow(session: session) }
                }

                Text("Works rated above this ceiling, blocked works, skipped works, and duplicate losers are never shown in desktop widgets.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Sync & Diagnostics") {
                HStack {
                    Button(isRefreshing ? "Refreshing…" : "Refresh Widgets Now") {
                        isRefreshing = true
                        Task {
                            await WidgetSnapshotWriter.shared.flushNow(session: session)
                            lastRefreshedAt = Date()
                            isRefreshing = false
                        }
                    }
                    .disabled(isRefreshing)

                    Spacer()

                    if let lastRefreshedAt {
                        Text("Updated \(lastRefreshedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var livePreviewStrip: some View {
        let accent = ThemePaletteStore.shared.appAccentPalette
        let surface = ThemePaletteStore.shared.surfacePalette
        let theme = WidgetThemeSnapshot(
            surfaceLightHex: surface.lightHexSet?.cardBackground ?? "#FFFFFF",
            surfaceDarkHex: surface.darkHexSet?.cardBackground ?? "#242426",
            accentPrimaryHex: accent.primaryHex ?? "#2F6690",
            accentSecondaryHex: accent.secondaryHex ?? "#7EC8E3",
            romanticBarHex: "#EC4899",
            platonicBarHex: "#3B82F6",
            readerBgLightHex: ReaderPreferences.shared.selectedTheme.light.background,
            readerBgDarkHex: ReaderPreferences.shared.selectedTheme.dark.background,
            readerFgLightHex: ReaderPreferences.shared.selectedTheme.light.text,
            readerFgDarkHex: ReaderPreferences.shared.selectedTheme.dark.text,
            readerFontFamily: ReaderPreferences.shared.fontFamily,
            readerTextAlignment: ReaderPreferences.shared.textAlignment.rawValue,
            highlightColors: [:],
            defaultWidgetStyle: defaultStyle,
            vibrantPaletteKey: String(describing: accent)
        )

        return HStack(spacing: 10) {
            ForEach(WidgetStyle.allCases) { style in
                let palette = WidgetStylePalette.resolve(
                    style: style,
                    colorScheme: colorScheme,
                    renderMode: .fullColor,
                    theme: theme
                )
                Button {
                    defaultStyle = style
                } label: {
                    previewCard(style: style, palette: palette, isSelected: defaultStyle == style)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func previewCard(style: WidgetStyle, palette: WidgetStylePalette, isSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(style.displayName)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))

            Text("The Stars Between Chapters")
                .font(style == .ao3 ? .custom("Georgia", size: 11).weight(.semibold) : .system(size: 11, weight: .semibold))
                .foregroundStyle(Color(widgetHex: style == .ao3 ? palette.accentHex : palette.primaryTextHex))
                .lineLimit(2)

            Spacer(minLength: 2)

            RoundedRectangle(cornerRadius: 3)
                .fill(Color(widgetHex: palette.accentHex))
                .frame(height: palette.progressHeight)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
        .background {
            if palette.usesMaterialCanvas {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(widgetHex: palette.canvasBackgroundHex).opacity(0.10))
                    )
            } else if palette.canvasGradientHexes.count >= 2 {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: palette.canvasGradientHexes.map { Color(widgetHex: $0) },
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(widgetHex: palette.canvasBackgroundHex))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : Color(widgetHex: palette.borderHex).opacity(palette.borderOpacity),
                    lineWidth: isSelected ? 2 : 1
                )
        }
    }
}
