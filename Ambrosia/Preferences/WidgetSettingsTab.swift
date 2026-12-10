// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct WidgetSettingsTab: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.colorScheme) private var colorScheme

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
    @State private var sentenceTextSize: WidgetSentenceTextSize = WidgetPreferences.sentenceTextSize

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

                Text("Each library keeps its own cached widget snapshot on disk so switching libraries never clears pinned or All Libraries widgets.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

                LabeledContent("Active Filter") {
                    Text(filterDescription(bookFilter))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }

                HStack(spacing: 8) {
                    Button("Edit Filter…") {
                        showingBookFilterSheet = true
                    }
                    Button("Use Current Library Filter") {
                        if let active = AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.filterExpression {
                            bookFilter = active
                            selectedPreset = BookPoolPreset.match(active)
                            WidgetPreferences.bookFilter = active
                            triggerForceRefresh()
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
                            if let active = AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.filterExpression {
                                quoteBookFilter = active
                                WidgetPreferences.quoteBookFilter = active
                                triggerForceRefresh()
                            }
                        }
                    }

                    if quoteField == .fulltext {
                        Text("Samples indexed passages from PassageDatabase without unpacking EPUBs. Defaulting to Liked or Completed works avoids spoilers.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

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

                Text(
                    "Controls how often Plain Sentence, Random Book, Read Later, and Random Freeform Tag "
                        + "rotate to a new item. Reading stats always refresh when you read."
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                    triggerForceRefresh()
                }

                Text(
                    "Works rated above this ceiling, blocked works, skipped works, "
                        + "duplicate losers, and blocked tag rules are never shown in desktop widgets."
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Sync & Diagnostics") {
                HStack {
                    Button(isRefreshing ? "Refreshing…" : "Refresh Widgets Now") {
                        isRefreshing = true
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
