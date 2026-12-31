// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import SwiftUI

struct WidgetSettingsTab: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.colorScheme) private var systemColorScheme
    @Bindable private var prefs = ReaderPreferences.shared
    @Bindable private var themeStore = ThemePaletteStore.shared

    private enum QuoteFormatMode: String, CaseIterable, Identifiable {
        case matchWidget = "Match Widget"
        case matchReader = "Match Reader"
        case custom = "Custom"

        var id: String { rawValue }

        static func infer(
            paper: WidgetSentencePaperStyle,
            font: WidgetSentenceFontStyle,
            alignment: WidgetSentenceAlignment
        ) -> QuoteFormatMode {
            if paper == .widgetStyle && font == .sansSerif && alignment == .leading {
                return .matchWidget
            }
            if paper == .matchReader && font == .matchReader && alignment == .matchReader {
                return .matchReader
            }
            return .custom
        }
    }

    @State private var defaultStyle: WidgetStyle = WidgetDefaultStylePreference.current()
    @State private var ratingCeiling: WidgetRatingCeiling = WidgetRatingCeilingPreference.current()
    @State private var libraryScopeValue: String = WidgetPreferences.libraryScope.storageValue
    private enum BookPoolPreset: String, CaseIterable, Identifiable {
        case readLater = "Read Later"
        case entireLibrary = "Entire Library"
        case liked = "Liked"
        case completeOnly = "Complete Only"
        case custom = "Custom"

        var id: String { rawValue }

        static func match(_ expr: FilterExpression) -> BookPoolPreset {
            if expr == WidgetPreferences.readLaterPreset() { return .readLater }
            if expr == WidgetPreferences.entireLibraryPreset() || !expr.hasCompleteRules { return .entireLibrary }
            if expr == WidgetPreferences.likedPreset() { return .liked }
            if expr == WidgetPreferences.completeOnlyPreset() { return .completeOnly }
            return .custom
        }
    }

    @State private var bookFilter: FilterExpression = WidgetPreferences.bookFilter
    @State private var selectedPreset: BookPoolPreset = BookPoolPreset.match(WidgetPreferences.bookFilter)
    @State private var onThisDayOnly: Bool = WidgetPreferences.onThisDayOnly
    @State private var quoteField: WidgetQuoteField = WidgetPreferences.quoteField
    @State private var quoteBookFilter: FilterExpression = WidgetPreferences.quoteBookFilter
    @State private var tagMode: WidgetTagMode = WidgetPreferences.tagMode
    @State private var tagMaxWorkCount: Int = WidgetPreferences.tagMaxWorkCount
    @State private var rotationCadence: WidgetRotationCadence = WidgetPreferences.rotationCadence
    @State private var sentencePaperStyle: WidgetSentencePaperStyle = WidgetPreferences.sentencePaperStyle
    @State private var sentenceFontStyle: WidgetSentenceFontStyle = WidgetPreferences.sentenceFontStyle
    @State private var sentenceAlignment: WidgetSentenceAlignment = WidgetPreferences.sentenceAlignment
    @State private var quoteFormatMode: QuoteFormatMode = QuoteFormatMode.infer(
        paper: WidgetPreferences.sentencePaperStyle,
        font: WidgetPreferences.sentenceFontStyle,
        alignment: WidgetPreferences.sentenceAlignment
    )
    @State private var sentenceTextSize: WidgetSentenceTextSize = WidgetPreferences.sentenceTextSize

    private var previewIsDark: Bool {
        switch prefs.libraryAppearanceMode {
        case .system: return systemColorScheme == .dark
        case .light:  return false
        case .dark:   return true
        }
    }

    @State private var showingBookFilterSheet = false
    @State private var showingQuoteFilterSheet = false
    @State private var isRefreshing = false
    @State private var lastRefreshedAt: Date?

    private var indexedLibraries: [LibraryIndexEntry] {
        LibraryIndexManager.shared.entries()
    }

    private func triggerForceRefresh() {
        Task {
            await WidgetSnapshotWriter.shared.flushNow(session: session, force: true)
            lastRefreshedAt = Date()
        }
    }

    private func triggerStyleRefresh(affectedKinds: [String]? = nil) {
        Task {
            await WidgetSnapshotWriter.shared.flushStyleOnly(affectedKinds: affectedKinds, force: true)
            lastRefreshedAt = Date()
        }
    }

    private func filterDescription(_ expr: FilterExpression) -> String {
        expr.hasCompleteRules ? FilterSummary.humanReadable(expression: expr) : "Entire Library"
    }

    var body: some View {
        Form {
            Section("Library Scope") {
                Picker("Libraries", selection: $libraryScopeValue) {
                    Text("All Libraries").tag("all")
                    ForEach(indexedLibraries) { entry in
                        Text(entry.displayName).tag(entry.hash)
                    }
                }
                .onChange(of: libraryScopeValue) { _, newValue in
                    WidgetPreferences.libraryScope = WidgetLibraryScope(storageValue: newValue)
                    triggerForceRefresh()
                }

            }

            Section("Random Books & Discovery") {
                Picker("Book Pool Preset", selection: $selectedPreset) {
                    ForEach(BookPoolPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                .onChange(of: selectedPreset) { _, newValue in
                    switch newValue {
                    case .readLater:
                        bookFilter = WidgetPreferences.readLaterPreset()
                    case .entireLibrary:
                        bookFilter = WidgetPreferences.entireLibraryPreset()
                    case .liked:
                        bookFilter = WidgetPreferences.likedPreset()
                    case .completeOnly:
                        bookFilter = WidgetPreferences.completeOnlyPreset()
                    case .custom:
                        return
                    }
                    WidgetPreferences.bookFilter = bookFilter
                    triggerForceRefresh()
                }

                if selectedPreset == .custom {
                    LabeledContent("Active Filter") {
                        VStack(alignment: .trailing, spacing: 6) {
                            Text(filterDescription(bookFilter))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.trailing)
                            HStack(spacing: 8) {
                                Button("Edit Filter…") {
                                    showingBookFilterSheet = true
                                }
                                .controlSize(.small)
                                Button("Use Current Library Filter") {
                                    if let active = LibraryRouter.shared.libraryWindowController?.toolbarStateForCommands?.filterExpression {
                                        bookFilter = active
                                        selectedPreset = BookPoolPreset.match(active)
                                        WidgetPreferences.bookFilter = active
                                        triggerForceRefresh()
                                    }
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }

                Toggle("On This Day Only (Published / Updated Anniversaries)", isOn: $onThisDayOnly)
                    .onChange(of: onThisDayOnly) { _, newValue in
                        WidgetPreferences.onThisDayOnly = newValue
                        triggerForceRefresh()
                    }
            }

            Section("Random Quotes") {
                Picker("Quote Field", selection: $quoteField) {
                    ForEach(WidgetQuoteField.allCases) { field in
                        Text(field.displayName).tag(field)
                    }
                }
                .onChange(of: quoteField) { _, newValue in
                    WidgetPreferences.quoteField = newValue
                    triggerForceRefresh()
                }

                if quoteField != .highlights {
                    LabeledContent("Quote Book Filter") {
                        Text(filterDescription(quoteBookFilter))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }

                    HStack(spacing: 8) {
                        Button("Edit Quote Filter…") {
                            showingQuoteFilterSheet = true
                        }
                        Button("Use Current Library Filter") {
                            if let active = LibraryRouter.shared.libraryWindowController?.toolbarStateForCommands?.filterExpression {
                                quoteBookFilter = active
                                WidgetPreferences.quoteBookFilter = active
                                triggerForceRefresh()
                            }
                        }
                    }

                }

                Picker("Quote Formatting", selection: $quoteFormatMode) {
                    ForEach(QuoteFormatMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: quoteFormatMode) { _, newValue in
                    switch newValue {
                    case .matchWidget:
                        sentencePaperStyle = .widgetStyle
                        sentenceFontStyle = .sansSerif
                        sentenceAlignment = .leading
                    case .matchReader:
                        sentencePaperStyle = .matchReader
                        sentenceFontStyle = .matchReader
                        sentenceAlignment = .matchReader
                    case .custom:
                        break
                    }
                    WidgetPreferences.sentencePaperStyle = sentencePaperStyle
                    WidgetPreferences.sentenceFontStyle = sentenceFontStyle
                    WidgetPreferences.sentenceAlignment = sentenceAlignment
                    triggerStyleRefresh(affectedKinds: [WidgetKindID.plainSentence])
                }

                if quoteFormatMode == .custom {
                    Picker("Sentence Paper", selection: $sentencePaperStyle) {
                        ForEach(WidgetSentencePaperStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .onChange(of: sentencePaperStyle) { _, newValue in
                        WidgetPreferences.sentencePaperStyle = newValue
                        triggerStyleRefresh(affectedKinds: [WidgetKindID.plainSentence])
                    }

                    Picker("Sentence Font", selection: $sentenceFontStyle) {
                        ForEach(WidgetSentenceFontStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .onChange(of: sentenceFontStyle) { _, newValue in
                        WidgetPreferences.sentenceFontStyle = newValue
                        triggerStyleRefresh(affectedKinds: [WidgetKindID.plainSentence])
                    }

                    Picker("Sentence Alignment", selection: $sentenceAlignment) {
                        ForEach(WidgetSentenceAlignment.allCases) { alignment in
                            Text(alignment.displayName).tag(alignment)
                        }
                    }
                    .onChange(of: sentenceAlignment) { _, newValue in
                        WidgetPreferences.sentenceAlignment = newValue
                        triggerStyleRefresh(affectedKinds: [WidgetKindID.plainSentence])
                    }
                }

                Picker("Sentence Size", selection: $sentenceTextSize) {
                    ForEach(WidgetSentenceTextSize.allCases) { size in
                        Text(size.displayName).tag(size)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: sentenceTextSize) { _, newValue in
                    WidgetPreferences.sentenceTextSize = newValue
                    triggerStyleRefresh(affectedKinds: [WidgetKindID.plainSentence])
                }

                sentenceLivePreviewCard
            }

            Section("Random Freeform Tags") {
                Picker("Tag Mode", selection: $tagMode) {
                    ForEach(WidgetTagMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .onChange(of: tagMode) { _, newValue in
                    WidgetPreferences.tagMode = newValue
                    triggerForceRefresh()
                }

                if tagMode == .customMaxWorks {
                    LabeledContent("Fewer Than") {
                        HStack(spacing: 6) {
                            TextField("", value: $tagMaxWorkCount, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 64)
                            Stepper("", value: $tagMaxWorkCount, in: 2...9_999)
                                .labelsHidden()
                            Text("works")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onChange(of: tagMaxWorkCount) { _, newValue in
                        let clamped = max(2, min(9_999, newValue))
                        if clamped != tagMaxWorkCount {
                            tagMaxWorkCount = clamped
                        }
                        WidgetPreferences.tagMaxWorkCount = clamped
                        triggerForceRefresh()
                    }
                }
            }

            Section("Rotation Cadence") {
                Picker("Rotate Discovery Widgets", selection: $rotationCadence) {
                    ForEach(WidgetRotationCadence.allCases) { cadence in
                        Text(cadence.displayName).tag(cadence)
                    }
                }
                .onChange(of: rotationCadence) { _, newValue in
                    WidgetPreferences.rotationCadence = newValue
                    triggerStyleRefresh(affectedKinds: WidgetKindID.rotatingKinds)
                }

            }

            Section("Desktop Widget Style") {
                Picker("Default Style", selection: $defaultStyle) {
                    ForEach(WidgetStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: defaultStyle) { _, newValue in
                    WidgetDefaultStylePreference.set(newValue)
                    triggerStyleRefresh()
                }

                widgetStyleLivePreviewCard
            }

            Section("Desktop Privacy & Content") {
                Picker("Widget Rating Ceiling", selection: $ratingCeiling) {
                    ForEach(WidgetRatingCeiling.allCases) { ceiling in
                        Text(ceiling.displayName).tag(ceiling)
                    }
                }
                .onChange(of: ratingCeiling) { _, newValue in
                    WidgetRatingCeilingPreference.set(newValue)
                    triggerForceRefresh()
                }

            }

            Section("Sync & Diagnostics") {
                HStack {
                    Button(isRefreshing ? "Refreshing…" : "Refresh Widgets Now") {
                        isRefreshing = true
                        WidgetPreferences.bumpManualRefreshNonce()
                        Task {
                            await WidgetSnapshotWriter.shared.flushNow(session: session, force: true)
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
        .sheet(isPresented: $showingBookFilterSheet) {
            FilterDrawerView(
                expression: $bookFilter,
                onApply: {
                    selectedPreset = BookPoolPreset.match(bookFilter)
                    WidgetPreferences.bookFilter = bookFilter
                    showingBookFilterSheet = false
                    triggerForceRefresh()
                },
                onClear: {
                    bookFilter = FilterExpression()
                    selectedPreset = .entireLibrary
                    WidgetPreferences.bookFilter = bookFilter
                    showingBookFilterSheet = false
                    triggerForceRefresh()
                },
                onDismiss: {
                    showingBookFilterSheet = false
                },
                sheetWidth: 640
            )
            .environment(session)
            .frame(minWidth: 640, maxWidth: 640, minHeight: 420)
        }
        .sheet(isPresented: $showingQuoteFilterSheet) {
            FilterDrawerView(
                expression: $quoteBookFilter,
                onApply: {
                    WidgetPreferences.quoteBookFilter = quoteBookFilter
                    showingQuoteFilterSheet = false
                    triggerForceRefresh()
                },
                onClear: {
                    quoteBookFilter = FilterExpression()
                    WidgetPreferences.quoteBookFilter = quoteBookFilter
                    showingQuoteFilterSheet = false
                    triggerForceRefresh()
                },
                onDismiss: {
                    showingQuoteFilterSheet = false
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
            switch sentencePaperStyle {
            case .matchReader:
                return Color(hex: readerColors.background) ?? Color(nsColor: .textBackgroundColor)
            case .paper:
                return Color(hex: previewIsDark ? "#262421" : "#FFFDF6") ?? .white
            case .sepia:
                return Color(hex: previewIsDark ? "#2C241B" : "#F4ECD8") ?? .white
            case .charcoal:
                return Color(hex: "#1E1E22") ?? .black
            case .widgetStyle:
                return widgetCardBackground(for: defaultStyle, surface: surface)
            }
        }()

        let fg: Color = {
            switch sentencePaperStyle {
            case .matchReader:
                return Color(hex: readerColors.text) ?? .primary
            case .paper:
                return Color(hex: previewIsDark ? "#EDE6DA" : "#1A1A1A") ?? .primary
            case .sepia:
                return Color(hex: previewIsDark ? "#E8DCC6" : "#3B2F23") ?? .primary
            case .charcoal:
                return Color(hex: "#EAEAEF") ?? .white
            case .widgetStyle:
                return defaultStyle == .vibrant ? .white : (Color(hex: surface.text) ?? .primary)
            }
        }()

        let fontSize = CGFloat(13.5 * sentenceTextSize.scaleFactor)
        let quoteFont: Font = {
            switch sentenceFontStyle {
            case .matchReader: return .custom(prefs.displayFontFamily, size: fontSize)
            case .serif:       return .system(size: fontSize, design: .serif)
            case .sansSerif:   return .system(size: fontSize, design: .default)
            case .georgia:     return .custom("Georgia", size: fontSize)
            case .palatino:    return .custom("Palatino", size: fontSize)
            case .monospaced:  return .system(size: fontSize, design: .monospaced)
            }
        }()

        let alignment: TextAlignment = {
            switch sentenceAlignment {
            case .center:   return .center
            case .trailing: return .trailing
            default:        return .leading
            }
        }()
        let frameAlign: Alignment = alignment == .center ? .center : (alignment == .trailing ? .trailing : .leading)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(quoteField.displayName.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(fg.opacity(0.65))
                Spacer()
                Text("\(quoteFormatMode.rawValue) · \(sentenceTextSize.displayName)")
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
        let isVibrant = defaultStyle == .vibrant
        let cardBg = widgetCardBackground(for: defaultStyle, surface: surface)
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
                Text(defaultStyle.displayName)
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
