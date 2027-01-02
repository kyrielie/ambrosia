// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import SwiftUI

struct WidgetSettingsTab: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.colorScheme) private var systemColorScheme
    @Bindable private var prefs = ReaderPreferences.shared
    @Bindable private var themeStore = ThemePaletteStore.shared

    @State private var model = WidgetSettingsViewModel()

    private var previewIsDark: Bool {
        switch prefs.libraryAppearanceMode {
        case .system: return systemColorScheme == .dark
        case .light:  return false
        case .dark:   return true
        }
    }

    private var indexedLibraries: [LibraryIndexEntry] {
        LibraryIndexManager.shared.entries()
    }

    private func filterDescription(_ expr: FilterExpression) -> String {
        expr.hasCompleteRules ? FilterSummary.humanReadable(expression: expr) : "Entire Library"
    }

    var body: some View {
        @Bindable var model = model

        Form {
            Section("Library Scope") {
                Picker("Libraries", selection: $model.libraryScopeValue) {
                    Text("All Libraries").tag("all")
                    ForEach(indexedLibraries) { entry in
                        Text(entry.displayName).tag(entry.hash)
                    }
                }
            }

            Section("Random Books & Discovery") {
                Picker("Book Pool Preset", selection: $model.selectedPreset) {
                    ForEach(WidgetBookPoolPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }

                if model.selectedPreset == .custom {
                    LabeledContent("Active Filter") {
                        VStack(alignment: .trailing, spacing: 6) {
                            Text(filterDescription(model.bookFilter))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.trailing)
                            HStack(spacing: 8) {
                                Button("Edit Filter…") {
                                    model.showingBookFilterSheet = true
                                }
                                .controlSize(.small)
                                Button("Use Current Library Filter") {
                                    model.applyCurrentLibraryFilterToBooks()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }

                Toggle("On This Day Only (Published / Updated Anniversaries)", isOn: $model.onThisDayOnly)
            }

            Section("Random Quotes") {
                Picker("Quote Field", selection: $model.quoteField) {
                    ForEach(WidgetQuoteField.allCases) { field in
                        Text(field.displayName).tag(field)
                    }
                }

                if model.quoteField != .highlights {
                    LabeledContent("Quote Book Filter") {
                        Text(filterDescription(model.quoteBookFilter))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }

                    HStack(spacing: 8) {
                        Button("Edit Quote Filter…") {
                            model.showingQuoteFilterSheet = true
                        }
                        Button("Use Current Library Filter") {
                            model.applyCurrentLibraryFilterToQuotes()
                        }
                    }
                }

                Picker("Quote Formatting", selection: $model.quoteFormatMode) {
                    ForEach(WidgetQuoteFormatMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if model.quoteFormatMode == .custom {
                    Picker("Sentence Paper", selection: $model.sentencePaperStyle) {
                        ForEach(WidgetSentencePaperStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }

                    Picker("Sentence Font", selection: $model.sentenceFontStyle) {
                        ForEach(WidgetSentenceFontStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }

                    Picker("Sentence Alignment", selection: $model.sentenceAlignment) {
                        ForEach(WidgetSentenceAlignment.allCases) { alignment in
                            Text(alignment.displayName).tag(alignment)
                        }
                    }
                }

                Picker("Sentence Size", selection: $model.sentenceTextSize) {
                    ForEach(WidgetSentenceTextSize.allCases) { size in
                        Text(size.displayName).tag(size)
                    }
                }
                .pickerStyle(.segmented)

                sentenceLivePreviewCard
            }

            Section("Random Freeform Tags") {
                Picker("Tag Mode", selection: $model.tagMode) {
                    ForEach(WidgetTagMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                if model.tagMode == .customMaxWorks {
                    LabeledContent("Fewer Than") {
                        HStack(spacing: 6) {
                            TextField("", value: $model.tagMaxWorkCount, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 64)
                            Stepper("", value: $model.tagMaxWorkCount, in: 2...9_999)
                                .labelsHidden()
                            Text("works")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("Rotation Cadence") {
                Picker("Rotate Discovery Widgets", selection: $model.rotationCadence) {
                    ForEach(WidgetRotationCadence.allCases) { cadence in
                        Text(cadence.displayName).tag(cadence)
                    }
                }
            }

            Section("Desktop Widget Style") {
                Picker("Default Style", selection: $model.defaultStyle) {
                    ForEach(WidgetStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)

                widgetStyleLivePreviewCard
            }

            Section("Desktop Privacy & Content") {
                Picker("Widget Rating Ceiling", selection: $model.ratingCeiling) {
                    ForEach(WidgetRatingCeiling.allCases) { ceiling in
                        Text(ceiling.displayName).tag(ceiling)
                    }
                }
            }

            Section("Sync & Diagnostics") {
                HStack {
                    Button(model.isRefreshing ? "Refreshing…" : "Refresh Widgets Now") {
                        model.refreshNow(session: session)
                    }
                    .disabled(model.isRefreshing)

                    Spacer()

                    if let lastRefreshedAt = model.lastRefreshedAt {
                        Text("Updated \(lastRefreshedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .task {
            model.attach(session: session)
        }
        .sheet(isPresented: $model.showingBookFilterSheet) {
            FilterDrawerView(
                expression: $model.bookFilter,
                onApply: {
                    model.applyBookFilter(model.bookFilter)
                },
                onClear: {
                    model.clearBookFilter()
                },
                onDismiss: {
                    model.showingBookFilterSheet = false
                },
                sheetWidth: 640
            )
            .environment(session)
            .frame(minWidth: 640, maxWidth: 640, minHeight: 420)
        }
        .sheet(isPresented: $model.showingQuoteFilterSheet) {
            FilterDrawerView(
                expression: $model.quoteBookFilter,
                onApply: {
                    model.applyQuoteBookFilter(model.quoteBookFilter)
                },
                onClear: {
                    model.clearQuoteBookFilter()
                },
                onDismiss: {
                    model.showingQuoteFilterSheet = false
                },
                sheetWidth: 640
            )
            .environment(session)
            .frame(minWidth: 640, maxWidth: 640, minHeight: 420)
        }
    }

    // MARK: - Live Previews

    private var sentenceLivePreviewCard: some View {
        let surface = themeStore.resolvedDerivedSurface(isDark: previewIsDark)
        let readerColors = prefs.selectedTheme.resolvedColorSet(isDark: previewIsDark, themeStore: themeStore)

        let bg: Color = {
            switch model.sentencePaperStyle {
            case .matchReader:
                return Color(hex: readerColors.background) ?? Color(nsColor: .textBackgroundColor)
            case .paper:
                return Color(hex: previewIsDark ? "#262421" : "#FFFDF6") ?? .white
            case .sepia:
                return Color(hex: previewIsDark ? "#2C241B" : "#F4ECD8") ?? .white
            case .charcoal:
                return Color(hex: "#1E1E22") ?? .black
            case .widgetStyle:
                return widgetCardBackground(for: model.defaultStyle, surface: surface)
            }
        }()

        let fg: Color = {
            switch model.sentencePaperStyle {
            case .matchReader:
                return Color(hex: readerColors.text) ?? .primary
            case .paper:
                return Color(hex: previewIsDark ? "#EDE6DA" : "#1A1A1A") ?? .primary
            case .sepia:
                return Color(hex: previewIsDark ? "#E8DCC6" : "#3B2F23") ?? .primary
            case .charcoal:
                return Color(hex: "#EAEAEF") ?? .white
            case .widgetStyle:
                return model.defaultStyle == .vibrant ? .white : (Color(hex: surface.text) ?? .primary)
            }
        }()

        let fontSize = CGFloat(13.5 * model.sentenceTextSize.scaleFactor)
        let quoteFont: Font = {
            switch model.sentenceFontStyle {
            case .matchReader: return .custom(prefs.displayFontFamily, size: fontSize)
            case .serif:       return .system(size: fontSize, design: .serif)
            case .sansSerif:   return .system(size: fontSize, design: .default)
            case .georgia:     return .custom("Georgia", size: fontSize)
            case .palatino:    return .custom("Palatino", size: fontSize)
            case .monospaced:  return .system(size: fontSize, design: .monospaced)
            }
        }()

        let alignment: TextAlignment = {
            switch model.sentenceAlignment {
            case .center:   return .center
            case .trailing: return .trailing
            default:        return .leading
            }
        }()
        let frameAlign: Alignment = alignment == .center ? .center : (alignment == .trailing ? .trailing : .leading)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(model.quoteField.displayName.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(fg.opacity(0.65))
                Spacer()
                Text("\(model.quoteFormatMode.rawValue) · \(model.sentenceTextSize.displayName)")
                    .font(.caption2)
                    .foregroundStyle(fg.opacity(0.65))
            }

            Text("\"The rain fell over the harbor for three days, and nobody expected the lighthouse to answer back.\"")
                .font(quoteFont)
                .multilineTextAlignment(alignment)
                .frame(maxWidth: .infinity, alignment: frameAlign)
                .foregroundStyle(fg)
                .lineSpacing(2)

            Text("Harbour Chronicles · M. Vance")
                .font(.caption2)
                .foregroundStyle(fg.opacity(0.70))
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
        )
    }

    private var widgetStyleLivePreviewCard: some View {
        let surface = themeStore.resolvedDerivedSurface(isDark: previewIsDark)
        let isVibrant = model.defaultStyle == .vibrant
        let cardBg = widgetCardBackground(for: model.defaultStyle, surface: surface)
        let primaryFg: Color = isVibrant ? .white : (Color(hex: surface.text) ?? .primary)
        let secondaryFg: Color = isVibrant ? .white.opacity(0.80) : (Color(hex: surface.secondaryText) ?? .secondary)
        let sampleTags: [(String, AO3TagRole)] = [
            ("Harbour Chronicles", .fandom),
            ("Elena/Soren", .relationship),
            ("Slow Burn", .freeform)
        ]

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("RANDOM BOOK")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(secondaryFg)
                Spacer()
                Text(model.defaultStyle.displayName)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(secondaryFg)
            }

            Text("The Lantern Keepers")
                .font(.callout.weight(.semibold))
                .foregroundStyle(primaryFg)
                .lineLimit(1)

            Text("by M. Vance · 48,200 words · Complete")
                .font(.caption)
                .foregroundStyle(secondaryFg)
                .lineLimit(1)

            HStack(spacing: 5) {
                ForEach(sampleTags, id: \.0) { label, role in
                    let resolved = BadgeColorTable.colors(
                        for: label,
                        role: role,
                        palette: themeStore.badgeColorPalette,
                        accent: themeStore.appAccentPalette,
                        pillStyle: themeStore.badgePillStyle,
                        isDark: previewIsDark,
                        surface: surface
                    )
                    Text(label)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(isVibrant ? .white : resolved.foreground)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            isVibrant ? Color.white.opacity(0.22) : resolved.background,
                            in: Capsule()
                        )
                        .overlay {
                            if !isVibrant, let border = resolved.border {
                                Capsule().stroke(border, lineWidth: 0.75)
                            }
                        }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
        )
    }

    private func widgetCardBackground(for style: WidgetStyle, surface: OKLCHDerivedSurface) -> Color {
        switch style {
        case .modern:
            return Color(hex: surface.card) ?? Color(nsColor: .controlBackgroundColor)
        case .ao3:
            return Color(hex: previewIsDark ? "#333333" : "#FFFDF6") ?? Color(nsColor: .controlBackgroundColor)
        case .glassy:
            return (Color(hex: surface.accent) ?? Color.accentColor).opacity(previewIsDark ? 0.24 : 0.12)
        case .vibrant:
            return Color(hex: surface.accent) ?? Color.accentColor
        }
    }
}
