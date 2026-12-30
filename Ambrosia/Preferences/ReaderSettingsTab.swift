import AmbrosiaShared
import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Reader Tab
// ─────────────────────────────────────────────────────────────────────────────

struct ReaderTab: View {
    @Bindable private var prefs = ReaderPreferences.shared
    @Bindable private var themeStore = ThemePaletteStore.shared
    @Namespace private var a11y

    // Reader colour local state
    @State private var readerBgColor: Color = Color(hex: ReaderPreferences.shared.readerBackgroundColor) ?? .white
    @State private var readerTextColor: Color = Color(hex: ReaderPreferences.shared.readerTextColor) ?? .black
    @State private var isPresentingSaveThemeSheet = false
    @State private var newThemeName = ""
    @State private var isCustomColorsExpanded = false

    var body: some View {
        Form {

            // ── Reader Application ────────────────────────────────────────
            Section {
                Picker("Open EPUBs in", selection: $prefs.preferredReader) {
                    ForEach(PreferredReaderOption.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.menu)

                if prefs.preferredReader == .customApp {
                    HStack {
                        Text(prefs.customReaderAppName.isEmpty ? "No application chosen" : prefs.customReaderAppName)
                            .foregroundStyle(prefs.customReaderAppName.isEmpty ? .secondary : .primary)
                        Spacer()
                        Button("Choose…") {
                            chooseCustomReaderApp()
                        }
                    }
                }
            } header: {
                Label("Reader Application", systemImage: "app.badge").font(.headline)
            }

            // ── Typography ────────────────────────────────────────────────
            Section {
                fontFamilyRow
                sliderRow(
                    "Font size",
                    int: $prefs.fontSize,
                    range: 10...36,
                    step: 1,
                    unit: "pt",
                    defaultValue: ReaderPreferences.defaultFontSize
                )
                sliderRow(
                    "Line height",
                    dbl: $prefs.lineHeight,
                    range: 1.0...3.0,
                    step: 0.1,
                    unit: "em",
                    defaultValue: ReaderPreferences.defaultLineHeight
                )
                sliderRow(
                    "Paragraph spacing",
                    dbl: $prefs.paragraphSpacing,
                    range: 0.0...2.5,
                    step: 0.1,
                    unit: "em",
                    defaultValue: ReaderPreferences.defaultParagraphSpacing
                )
                Picker("Text alignment", selection: $prefs.textAlignment) {
                    ForEach(ThemeTextAlignment.allCases) { align in
                        Text(align.label).tag(align)
                    }
                }
                .pickerStyle(.menu)

                Picker("Paragraph indent", selection: $prefs.paragraphIndentMode) {
                    ForEach(ParagraphIndentMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.menu)

                let isIndentEnabled = prefs.paragraphIndentMode == .indented
                let indentDisabledText = prefs.paragraphIndentMode == .bookDefault ? "Book" : "None"
                let indentBinding = Binding<Double>(
                    get: { prefs.paragraphIndent ?? 1.5 },
                    set: { prefs.paragraphIndent = $0 }
                )
                sliderRow(
                    "Indent size",
                    dbl: indentBinding,
                    range: 0.25...3.0,
                    step: 0.25,
                    fractionDigits: 2,
                    unit: "em",
                    disabledText: indentDisabledText,
                    isEnabled: isIndentEnabled,
                    defaultValue: ReaderPreferences.defaultParagraphIndent
                )
                sliderRow(
                    "Max line width",
                    int: $prefs.maxWidth,
                    range: 400...1400,
                    step: 20,
                    unit: "px",
                    defaultValue: ReaderPreferences.defaultMaxWidth
                )
                sliderRow(
                    "Horizontal padding",
                    int: $prefs.paddingH,
                    range: 0...120,
                    step: 4,
                    unit: "px",
                    defaultValue: ReaderPreferences.defaultPaddingH
                )
                sliderRow(
                    "Vertical padding",
                    int: $prefs.paddingV,
                    range: 0...120,
                    step: 4,
                    unit: "px",
                    defaultValue: ReaderPreferences.defaultPaddingV
                )

                // Live typography preview placed below controls
                Text("The quick brown fox jumps over the lazy dog.")
                    .font(.custom(prefs.displayFontFamily, size: CGFloat(prefs.fontSize)))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color(hex: prefs.readerBackgroundColor) ?? Color(nsColor: .textBackgroundColor))
                    .foregroundStyle(Color(hex: prefs.readerTextColor) ?? Color(nsColor: .labelColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
                    )
            } header: {
                Label("Typography", systemImage: "textformat").font(.headline)
            }

            // ── Reader colours ────────────────────────────────────────────
            Section {
                Picker("Appearance mode", selection: $prefs.appearanceMode) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                themePresetRow(
                    onPick: { bg, fg in
                        prefs.readerBackgroundColor = bg
                        prefs.readerTextColor       = fg
                        readerBgColor   = Color(hex: bg) ?? .white
                        readerTextColor = Color(hex: fg) ?? .black
                        isCustomColorsExpanded = true
                    }
                )
                if isCustomColorsExpanded {
                    ColorPicker("Background", selection: $readerBgColor, supportsOpacity: false)
                        .onChange(of: readerBgColor) { _, newColor in
                            if let hex = newColor.hexString { prefs.readerBackgroundColor = hex }
                        }
                        .onChange(of: prefs.readerBackgroundColor) { _, newHex in
                            if let color = Color(hex: newHex) { readerBgColor = color }
                        }
                    ColorPicker("Text", selection: $readerTextColor, supportsOpacity: false)
                        .onChange(of: readerTextColor) { _, newColor in
                            if let hex = newColor.hexString { prefs.readerTextColor = hex }
                        }
                        .onChange(of: prefs.readerTextColor) { _, newHex in
                            if let color = Color(hex: newHex) { readerTextColor = color }
                        }
                    let ratio = OKLCHColorEngine.wcagContrastRatio(
                        prefs.readerBackgroundColor,
                        prefs.readerTextColor
                    )
                    let grade = ratio >= 7.0 ? "AAA" : (ratio >= 4.5 ? "AA" : "Low")
                    LabeledContent("Contrast") {
                        Text(String(format: "%.1f:1 %@", ratio, grade))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(ratio >= 4.5 ? Color.green : Color.orange)
                    }
                }
                readerPaperAndPrefacePreview
            } header: {
                Label("Reader Paper & Colors", systemImage: "paintbrush").font(.headline)
            }
            .sheet(isPresented: $isPresentingSaveThemeSheet) {
                saveThemeSheet
                    .preventInitialButtonFocus()
            }

            // ── Reader Chrome ─────────────────────────────────────────────
            Section {
                Picker("Reader titlebar", selection: $themeStore.readerToolbarStyle) {
                    ForEach(ReaderToolbarStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
            } header: {
                Label("Reader Chrome", systemImage: "macwindow").font(.headline)
            }

            // ── Default reading mode ──────────────────────────────────────
            Section {
                Picker("Default reading mode", selection: $prefs.defaultReadingMode) {
                    ForEach(ReadingMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if prefs.defaultReadingMode == .paginated {
                    Picker("Columns per screen", selection: $prefs.colsPerScreen) {
                        Text("1 Column").tag(ColsPerScreen.one)
                        Text("2 Columns").tag(ColsPerScreen.two)
                    }
                    .pickerStyle(.segmented)
                }
            } header: {
                Label("Reading Mode", systemImage: "book.pages").font(.headline)
            }

            // ── AO3 Work Presentation ─────────────────────────────────────
            Section {
                Picker("Layout order", selection: $prefs.ao3WorkLayoutOrder) {
                    ForEach(AO3WorkLayoutOrder.allCases) { order in
                        Text(order.label).tag(order)
                    }
                }
            } header: {
                Label("AO3 Work Presentation", systemImage: "text.badge.star").font(.headline)
            }

            // ── Reader cleanup and interaction ───────────────────────────
            Section {
                Toggle("Allow link clicks", isOn: $prefs.allowReaderLinkClicks)
                Toggle("Trim leading whitespace used as indents", isOn: $prefs.removeParagraphIndents)
                Toggle("Collapse empty spacer paragraphs", isOn: $prefs.collapseSpacerParagraphs)
                Toggle("Show standard AO3 Afterword", isOn: $prefs.showStandardAO3Afterword)
                Toggle("Show chapter comment links", isOn: $prefs.showChapterCommentLinks)
            } header: {
                Label("Reader Content", systemImage: "doc.text.magnifyingglass").font(.headline)
            }

            // ── Find bar ──────────────────────────────────────────────────
            Section {
                Toggle("Automatically open Find bar for full-text search", isOn: $prefs.autoOpenFindBarForFullTextSearch)
            } header: {
                Label("Find", systemImage: "magnifyingglass").font(.headline)
            }

            // ── Reset ─────────────────────────────────────────────────────
            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults", role: .destructive) {
                        confirmResetReaderDefaults()
                    }
                    .disabled(prefs.isReaderCustomized == false)
                }
            }
        }
        .formStyle(.grouped)
        .padding(.bottom, 8)
    }

    private func confirmResetReaderDefaults() {
        let alert = NSAlert()
        alert.messageText = "Restore Reader Defaults?"
        alert.informativeText = "Font, spacing, and color settings for the reader will be reset. This can't be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Restore Defaults")
        alert.addButton(withTitle: "Cancel")
        WindowSheetPresenter.presentAlert(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            prefs.resetReaderToDefaults()
            readerBgColor   = Color(hex: prefs.readerBackgroundColor) ?? .white
            readerTextColor = Color(hex: prefs.readerTextColor) ?? .black
        }
    }

    private func chooseCustomReaderApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Choose"
        panel.message = "Select an EPUB reader application"
        WindowSheetPresenter.presentPanel(panel) { response in
            if response == .OK, let url = panel.url {
                prefs.customReaderAppPath = url.path
            }
        }
    }

    // MARK: Font family row

    @ViewBuilder
    private var fontFamilyRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Font family")
                Spacer()
                Text("Aa")
                    .font(.custom(prefs.displayFontFamily, size: 15))
                    .foregroundStyle(.secondary)
            }

            // 2-column grid of preset buttons
            let cols = [GridItem(.flexible()), GridItem(.flexible())]
            LazyVGrid(columns: cols, spacing: 6) {
                ForEach(ReaderPreferences.fontPresets, id: \.id) { preset in
                    let selected = prefs.fontFamily == preset.cssStack
                    Button { prefs.fontFamily = preset.cssStack } label: {
                        HStack {
                            Text(preset.label)
                                .font(.custom(preset.label, size: 13))
                                .lineLimit(1)
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.caption.bold())
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(selected
                                        ? Color.accentColor.opacity(0.12)
                                        : Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(selected
                                            ? Color.accentColor.opacity(0.4)
                                            : Color(nsColor: .separatorColor),
                                        lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Spacer()
                Button("More Fonts…") {
                    NSFontManager.shared.target = FontPanelCoordinator.shared
                    NSFontManager.shared.action = #selector(FontPanelCoordinator.changeFont(_:))
                    NSFontPanel.shared.orderFront(nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    // MARK: Shared helpers

    @ViewBuilder
    private func themePresetRow(onPick: @escaping (String, String) -> Void) -> some View {
        let swatchColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: swatchColumns, spacing: 8) {
                ForEach(ReaderTheme.selectableCases) { theme in
                    let isSelected = !isCustomColorsExpanded && prefs.selectedTheme == theme
                    let colors = theme.resolvedColorSet(isDark: prefs.effectiveIsDark, themeStore: themeStore)
                    let swatchBg = Color(hex: colors.background) ?? Color(nsColor: .textBackgroundColor)
                    let swatchFg = Color(hex: colors.text) ?? Color(nsColor: .labelColor)
                    readerPresetSwatchCard(
                        title: theme.label,
                        bg: swatchBg,
                        fg: swatchFg,
                        isSelected: isSelected
                    ) {
                        isCustomColorsExpanded = false
                        prefs.applyTheme(theme)
                        readerBgColor = Color(hex: prefs.readerBackgroundColor) ?? .white
                        readerTextColor = Color(hex: prefs.readerTextColor) ?? .black
                    }
                }

                readerPresetSwatchCard(
                    title: "Custom…",
                    bg: readerBgColor,
                    fg: readerTextColor,
                    isSelected: isCustomColorsExpanded
                ) {
                    isCustomColorsExpanded.toggle()
                }
            }

            if !prefs.savedThemes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Saved Themes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    FlowLayout(spacing: 6) {
                        ForEach(prefs.savedThemes) { theme in
                            HStack(spacing: 5) {
                                Button {
                                    onPick(theme.bg, theme.fg)
                                } label: {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(Color(hex: theme.bg) ?? .white)
                                            .overlay(
                                                Circle().stroke(Color(hex: theme.fg) ?? .primary, lineWidth: 1.5)
                                            )
                                            .frame(width: 11, height: 11)
                                        Text(theme.name)
                                            .font(.caption)
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)

                                Button {
                                    confirmDeleteTheme(theme)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Delete theme \(theme.name)")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                            .overlay(
                                Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
                            )
                        }
                    }
                }
            }

            HStack {
                Spacer()
                Button("Save as New Theme…") {
                    newThemeName = ""
                    isPresentingSaveThemeSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func readerPresetSwatchCard(
        title: String,
        bg: Color,
        fg: Color,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Aa")
                        .font(.system(size: 13, weight: .semibold, design: .serif))
                        .foregroundStyle(fg)
                    Text("Chapter")
                        .font(.system(size: 9))
                        .foregroundStyle(fg.opacity(0.7))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(bg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
                )

                HStack(spacing: 4) {
                    Text(title)
                        .font(.caption.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isSelected {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                    }
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(nsColor: .controlBackgroundColor).opacity(isSelected ? 0.9 : 0.45),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.10), lineWidth: isSelected ? 1.5 : 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var saveThemeSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save Current Theme")
                .font(.headline)
            TextField("Theme name", text: $newThemeName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)
            HStack {
                Spacer()
                Button("Cancel") {
                    isPresentingSaveThemeSheet = false
                }
                Button("Save") {
                    guard let bg = readerBgColor.hexString, let fg = readerTextColor.hexString else { return }
                    let trimmed = newThemeName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = trimmed.isEmpty ? "Untitled Theme" : trimmed
                    prefs.savedThemes.append(ReaderPreferences.SavedTheme(id: UUID(), name: name, bg: bg, fg: fg))
                    isPresentingSaveThemeSheet = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(newThemeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
    }

    private func confirmDeleteTheme(_ theme: ReaderPreferences.SavedTheme) {
        let alert = NSAlert()
        alert.messageText = "Delete Theme?"
        alert.informativeText = "\"\(theme.name)\" will be permanently deleted."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        WindowSheetPresenter.presentAlert(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            prefs.savedThemes.removeAll { $0.id == theme.id }
        }
    }

    private var readerPaperAndPrefacePreview: some View {
        let colorSet = prefs.selectedTheme.resolvedColorSet(
            isDark: prefs.effectiveIsDark,
            themeStore: themeStore
        )
        let paperBg = Color(hex: prefs.readerBackgroundColor) ?? Color(hex: colorSet.background) ?? .white
        let inkFg = Color(hex: prefs.readerTextColor) ?? Color(hex: colorSet.text) ?? .primary
        let linkFg = Color(hex: colorSet.link) ?? .accentColor
        let prefBg = Color(hex: colorSet.prefaceBackground) ?? paperBg
        let prefBorder = Color(hex: colorSet.prefaceBorder) ?? Color(nsColor: .separatorColor)
        let prefLabel = Color(hex: colorSet.prefaceLabel) ?? inkFg.opacity(0.75)

        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("PREFACE")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(prefLabel)
                Text("Chapter 1 · Harbour Chronicles")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(inkFg)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(prefBg, in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(prefBorder, lineWidth: 1)
            )

            Text("The tide turned before dawn, carrying salt and lantern smoke across the stone quay.")
                .font(.custom(prefs.displayFontFamily, size: min(CGFloat(prefs.fontSize), 18)))
                .foregroundStyle(inkFg)
                .lineLimit(2)

            Text("Notes & Bookmark Link")
                .font(.caption)
                .underline()
                .foregroundStyle(linkFg)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paperBg, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(prefBorder, lineWidth: 1)
        )
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func sliderRow(
        _ label: String,
        int value: Binding<Int>,
        range: ClosedRange<Int>,
        step: Int,
        unit: String,
        defaultValue: Int? = nil
    ) -> some View {
        HStack {
            Text(label)
                .accessibilityLabeledPair(role: .label, id: label, in: a11y)
            Spacer()
            TypographySliderControl(
                value: value,
                range: range,
                step: step,
                unit: unit,
                defaultValue: defaultValue.map(Double.init),
                accessibilityLabel: label
            )
            .frame(minWidth: 200, maxWidth: 320)
            .accessibilityLabeledPair(role: .content, id: label, in: a11y)
        }
    }

    @ViewBuilder
    private func sliderRow(
        _ label: String,
        dbl value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        fractionDigits: Int = 1,
        unit: String = "",
        disabledText: String? = nil,
        isEnabled: Bool = true,
        defaultValue: Double? = nil
    ) -> some View {
        HStack {
            Text(label)
                .accessibilityLabeledPair(role: .label, id: label, in: a11y)
            Spacer()
            TypographySliderControl(
                value: value,
                range: range,
                step: step,
                fractionDigits: fractionDigits,
                unit: unit,
                disabledText: disabledText,
                isEnabled: isEnabled,
                defaultValue: defaultValue,
                accessibilityLabel: label
            )
            .frame(minWidth: 200, maxWidth: 320)
            .accessibilityLabeledPair(role: .content, id: label, in: a11y)
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
