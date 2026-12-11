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
            } footer: {
                Text(
                    "Choose whether double-clicking a work opens it in Ambrosia's built-in reader " +
                    "(tailored to AO3 EPUBs), your system default reader, or a custom application."
                )
                .font(.caption).foregroundStyle(.secondary)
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
                themePresetRow(
                    onPick: { bg, fg in
                        prefs.readerBackgroundColor = bg
                        prefs.readerTextColor       = fg
                        readerBgColor   = Color(hex: bg) ?? .white
                        readerTextColor = Color(hex: fg) ?? .black
                    }
                )
            } header: {
                Label("Reader Colors", systemImage: "paintbrush").font(.headline)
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
            } footer: {
                Text(themeStore.readerToolbarStyle.summaryDescription)
                    .font(.caption).foregroundStyle(.secondary)
            }

            // ── Default reading mode ──────────────────────────────────────
            Section {
                Picker("Default reading mode", selection: $prefs.defaultReadingMode) {
                    ForEach(ReadingMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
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
            } footer: {
                Text("Choose whether to display tags before title (AO3 web order), title first, or the original AO3 EPUB order.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            // ── Reader cleanup and interaction ───────────────────────────
            Section {
                Toggle("Allow link clicks", isOn: $prefs.allowReaderLinkClicks)
                Toggle("Trim leading whitespace used as indents", isOn: $prefs.removeParagraphIndents)
                Toggle("Collapse empty spacer paragraphs", isOn: $prefs.collapseSpacerParagraphs)
                Toggle("Show standard AO3 Afterword", isOn: $prefs.showStandardAO3Afterword)
            } header: {
                Label("Reader Content", systemImage: "doc.text.magnifyingglass").font(.headline)
            } footer: {
                Text(
                    "Links open in your browser. " +
                    "Trimming removes spaces some converters use as fake first-line indents (use Paragraph indent for the real gap). " +
                    "Collapsing spacer paragraphs removes the blank lines some converters insert between paragraphs. " +
                    "The Afterword option shows AO3's standard invitation-to-comment page; author-written Afterwords are always kept. " +
                    "Neither changes EPUB files."
                )
                .font(.caption).foregroundStyle(.secondary)
            }

            // ── Find bar ──────────────────────────────────────────────────
            Section {
                Toggle("Automatically open Find bar for full-text search", isOn: $prefs.autoOpenFindBarForFullTextSearch)
            } header: {
                Label("Find", systemImage: "magnifyingglass").font(.headline)
            } footer: {
                Text(
                    "When on, opening a book from a full-text search (or editing that search " +
                    "while the book is open) shows the Find bar and jumps to your search phrase. " +
                    "Turn off to open books without the Find bar appearing automatically."
                )
                    .font(.caption).foregroundStyle(.secondary)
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
            } footer: {
                Text("Open reader windows reload immediately when any preference changes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text("Preset")
                    .frame(minWidth: 52, alignment: .leading)
                    .padding(.top, 2)
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 74), spacing: 6)],
                    alignment: .leading,
                    spacing: 6
                ) {
                    ForEach(ReaderTheme.allCases) { theme in
                        Button(theme.label) { onPick(theme.bg, theme.fg) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .lineLimit(1)
                    }
                }
            }
            if !prefs.savedThemes.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Text("Saved")
                        .frame(minWidth: 52, alignment: .leading)
                        .padding(.top, 2)
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 100), spacing: 6)],
                        alignment: .leading,
                        spacing: 6
                    ) {
                        ForEach(prefs.savedThemes) { theme in
                            HStack(spacing: 2) {
                                Button(theme.name) { onPick(theme.bg, theme.fg) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .lineLimit(1)
                                Button {
                                    confirmDeleteTheme(theme)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Delete theme \(theme.name)")
                            }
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
            .frame(width: 480)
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
            .frame(width: 480)
            .accessibilityLabeledPair(role: .content, id: label, in: a11y)
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
