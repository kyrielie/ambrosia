import Combine
import XCTest
@testable import Ambrosia

@MainActor
final class ReaderPreferencesTests: XCTestCase {

    override func tearDown() async throws {
        ReaderPreferences.shared.resetReaderToDefaults()
        try await super.tearDown()
    }

    func testPreferredReaderDefaultAndPersistence() {
        let prefs = ReaderPreferences.shared
        XCTAssertEqual(prefs.preferredReader, .inbuilt)

        prefs.preferredReader = .systemDefault
        XCTAssertEqual(prefs.preferredReader, .systemDefault)
        XCTAssertEqual(prefs.userDefaults.string(forKey: "rp.preferredReader"), "systemDefault")

        prefs.preferredReader = .customApp
        XCTAssertEqual(prefs.preferredReader, .customApp)
        XCTAssertEqual(prefs.userDefaults.string(forKey: "rp.preferredReader"), "customApp")
    }

    func testCustomReaderAppNameDerivation() {
        let prefs = ReaderPreferences.shared
        prefs.customReaderAppPath = ""
        XCTAssertEqual(prefs.customReaderAppName, "")

        prefs.customReaderAppPath = "/Applications/Honeycrisp.app"
        XCTAssertEqual(prefs.customReaderAppName, "Honeycrisp")

        prefs.customReaderAppPath = "/Applications/Calibre.app/Contents/MacOS/ebook-viewer.app"
        XCTAssertEqual(prefs.customReaderAppName, "ebook-viewer")
    }

    func testResetReaderRestoresPreferredReaderDefaults() {
        let prefs = ReaderPreferences.shared
        prefs.preferredReader = .customApp
        prefs.customReaderAppPath = "/Applications/Test.app"
        XCTAssertTrue(prefs.isReaderCustomized)

        prefs.resetReaderToDefaults()
        XCTAssertEqual(prefs.preferredReader, .inbuilt)
        XCTAssertEqual(prefs.customReaderAppPath, "")
    }

    func testAO3TailoredCSSEmission() {
        let prefs = ReaderPreferences.shared
        let emittedCSS = prefs.css(paginated: false)

        XCTAssertTrue(emittedCSS.contains("#preface"), "Must contain #preface styling for AO3 header")
        XCTAssertTrue(emittedCSS.contains("#preface dl.tags"), "Must style AO3 metadata tag list")
        XCTAssertTrue(emittedCSS.contains(".summary, .notes"), "Must style AO3 summary and author notes")
        XCTAssertTrue(emittedCSS.contains(".ao3-endmatter"), "Must style AO3 endmatter")
    }

    func testAO3WorkLayoutOrderDefaultAndPersistence() {
        let prefs = ReaderPreferences.shared
        XCTAssertEqual(prefs.ao3WorkLayoutOrder, .ao3Web)

        prefs.ao3WorkLayoutOrder = .titleFirst
        XCTAssertEqual(prefs.ao3WorkLayoutOrder, .titleFirst)
        XCTAssertEqual(prefs.userDefaults.string(forKey: "rp.ao3WorkLayoutOrder"), "titleFirst")

        prefs.ao3WorkLayoutOrder = .ao3EPUB
        XCTAssertEqual(prefs.ao3WorkLayoutOrder, .ao3EPUB)
        XCTAssertEqual(prefs.userDefaults.string(forKey: "rp.ao3WorkLayoutOrder"), "ao3EPUB")

        prefs.resetReaderToDefaults()
        XCTAssertEqual(prefs.ao3WorkLayoutOrder, .ao3Web)
    }

    func testStandardAO3AfterwordPreferenceDefaultsOffPersistsAndResets() {
        let prefs = ReaderPreferences.shared
        XCTAssertFalse(prefs.showStandardAO3Afterword)

        prefs.showStandardAO3Afterword = true
        XCTAssertTrue(prefs.showStandardAO3Afterword)
        XCTAssertTrue(prefs.userDefaults.bool(forKey: "rp.showStandardAO3Afterword"))

        prefs.resetReaderToDefaults()
        XCTAssertFalse(prefs.showStandardAO3Afterword)
    }

    func testAppearanceModeAndThemes() {
        let prefs = ReaderPreferences.shared
        XCTAssertEqual(prefs.appearanceMode, .system)

        prefs.appearanceMode = .light
        XCTAssertEqual(prefs.appearanceMode, .light)
        XCTAssertEqual(prefs.userDefaults.string(forKey: "rp.appearanceMode"), "light")
        XCTAssertFalse(prefs.effectiveIsDark)

        prefs.appearanceMode = .dark
        XCTAssertEqual(prefs.appearanceMode, .dark)
        XCTAssertEqual(prefs.userDefaults.string(forKey: "rp.appearanceMode"), "dark")
        XCTAssertTrue(prefs.effectiveIsDark)

        let theme = ReaderTheme.sepia
        XCTAssertEqual(theme.colorSet(for: false).background, "#FBF0D9")
        XCTAssertEqual(theme.colorSet(for: true).background, "#2B2216")

        prefs.resetReaderToDefaults()
        XCTAssertEqual(prefs.appearanceMode, .system)
    }

    func testTextAlignmentAndIndentPersistenceAndCSS() {
        let prefs = ReaderPreferences.shared
        XCTAssertEqual(prefs.textAlignment, .book)
        XCTAssertNil(prefs.paragraphIndent)

        prefs.textAlignment = .justify
        XCTAssertEqual(prefs.textAlignment, .justify)
        XCTAssertEqual(prefs.userDefaults.string(forKey: "rp.textAlignment"), "justify")

        prefs.paragraphIndent = 1.75
        XCTAssertEqual(prefs.paragraphIndent, 1.75)
        XCTAssertEqual(prefs.userDefaults.double(forKey: "rp.paragraphIndent"), 1.75)

        let emittedCSS = prefs.css(paginated: false)
        XCTAssertTrue(emittedCSS.contains("--ambrosia-text-align: justify"), "Must emit text-align CSS variable")
        XCTAssertTrue(emittedCSS.contains("--ambrosia-paragraph-indent: 1.75em"), "Must emit paragraph-indent CSS variable")
        XCTAssertTrue(emittedCSS.contains("text-indent: var(--ambrosia-paragraph-indent);"), "Must style paragraph indent")

        prefs.resetReaderToDefaults()
        XCTAssertEqual(prefs.textAlignment, .book)
        XCTAssertNil(prefs.paragraphIndent)
    }

    /// Documents why the live cosmetic path is not enough: the `p` rules that
    /// read `--ambrosia-text-align` / `--ambrosia-paragraph-indent` exist in the
    /// built stylesheet only when the preference is non-default at build time.
    func testOptionalParagraphRulesAreAbsentAtDefaults() {
        let prefs = ReaderPreferences.shared
        prefs.resetReaderToDefaults()

        let css = prefs.css(paginated: false)
        XCTAssertFalse(css.contains("text-indent: var(--ambrosia-paragraph-indent);"))
        XCTAssertFalse(css.contains("text-align: var(--ambrosia-text-align);"))
        XCTAssertEqual(prefs.cssRuleGate, ReaderPreferences.CSSRuleGate(customAlignment: false, customIndent: false))
    }

    func testCSSRuleGateTracksOptionalParagraphRules() {
        let prefs = ReaderPreferences.shared
        prefs.resetReaderToDefaults()

        prefs.paragraphIndent = 1.5
        XCTAssertEqual(prefs.cssRuleGate, ReaderPreferences.CSSRuleGate(customAlignment: false, customIndent: true))
        XCTAssertTrue(prefs.css(paginated: false).contains("text-indent: var(--ambrosia-paragraph-indent);"))
        XCTAssertTrue(prefs.css(paginated: true).contains("text-indent: var(--ambrosia-paragraph-indent);"))

        // Changing the value keeps the gate unchanged: this is the live path.
        let gateBefore = prefs.cssRuleGate
        prefs.paragraphIndent = 2.25
        XCTAssertEqual(prefs.cssRuleGate, gateBefore)
        XCTAssertTrue(prefs.cssVariableDeclarations.contains("--ambrosia-paragraph-indent: 2.25em;"))

        prefs.textAlignment = .left
        XCTAssertEqual(prefs.cssRuleGate, ReaderPreferences.CSSRuleGate(customAlignment: true, customIndent: true))
        XCTAssertTrue(prefs.css(paginated: false).contains("text-align: var(--ambrosia-text-align);"))

        // Left to Justified stays on the live path.
        let alignGate = prefs.cssRuleGate
        prefs.textAlignment = .justify
        XCTAssertEqual(prefs.cssRuleGate, alignGate)

        prefs.paragraphIndent = nil
        prefs.textAlignment = .book
        XCTAssertEqual(prefs.cssRuleGate, ReaderPreferences.CSSRuleGate(customAlignment: false, customIndent: false))
        XCTAssertFalse(prefs.cssVariableDeclarations.contains("--ambrosia-paragraph-indent"))
    }

    func testCollapseSpacerParagraphsPersistenceResetAndCSS() {
        let prefs = ReaderPreferences.shared
        prefs.resetReaderToDefaults()
        XCTAssertFalse(prefs.collapseSpacerParagraphs)

        prefs.collapseSpacerParagraphs = true
        XCTAssertTrue(prefs.userDefaults.bool(forKey: "rp.collapseSpacerParagraphs"))
        XCTAssertTrue(prefs.isReaderCustomized)

        // The collapse rule is always present; the class decides what it hits.
        let css = prefs.css(paginated: false)
        XCTAssertTrue(css.contains("p.ambrosia-spacer, div.ambrosia-spacer {"))
        XCTAssertTrue(css.contains("margin-bottom: 0 !important;"))
        XCTAssertTrue(prefs.css(paginated: true).contains("p.ambrosia-spacer, div.ambrosia-spacer {"))

        prefs.resetReaderToDefaults()
        XCTAssertFalse(prefs.collapseSpacerParagraphs)
        XCTAssertFalse(prefs.userDefaults.bool(forKey: "rp.collapseSpacerParagraphs"))
    }

    func testCollapseSpacerParagraphsIsStructural() {
        let prefs = ReaderPreferences.shared
        prefs.resetReaderToDefaults()
        var kinds: [PreferenceChangeKind] = []
        let cancellable = prefs.preferenceChangeKind.sink { kinds.append($0) }
        prefs.collapseSpacerParagraphs = true
        cancellable.cancel()
        XCTAssertEqual(kinds, [.structural])
    }

    func testKeyBindingsDefaultsAndReset() {
        let prefs = ReaderPreferences.shared
        let defaults = ReaderPreferences.defaultKeyBindingsForReset

        XCTAssertEqual(defaults[.showTOCSidebar]?.character, "t")
        XCTAssertEqual(defaults[.likeCurrentWork]?.character, "l")
        XCTAssertEqual(defaults[.readLaterCurrentWork]?.character, "r")

        prefs.keyBindings[.showTOCSidebar] = KeyBinding(character: "u", modifiers: [.control])
        XCTAssertEqual(prefs.keyBindings[.showTOCSidebar]?.character, "u")

        prefs.resetReaderShortcutsToDefaults()
        XCTAssertEqual(prefs.keyBindings[.showTOCSidebar]?.character, "t")
    }

    func testParagraphIndentModeMappingAndCSS() {
        let prefs = ReaderPreferences.shared
        prefs.resetReaderToDefaults()

        // 1. Default state: .bookDefault -> nil
        XCTAssertEqual(prefs.paragraphIndentMode, .bookDefault)
        XCTAssertNil(prefs.paragraphIndent)
        var css = prefs.css(paginated: false)
        XCTAssertFalse(css.contains("text-indent: var(--ambrosia-paragraph-indent);"))

        // 2. None state: .none -> 0.0em
        prefs.paragraphIndentMode = .none
        XCTAssertEqual(prefs.paragraphIndentMode, .none)
        XCTAssertEqual(prefs.paragraphIndent, 0.0)
        css = prefs.css(paginated: false)
        XCTAssertTrue(css.contains("--ambrosia-paragraph-indent: 0.0em;"))
        XCTAssertTrue(css.contains("text-indent: var(--ambrosia-paragraph-indent);"))

        // 3. Indented state: .indented -> default 1.5em (or custom)
        prefs.paragraphIndentMode = .indented
        XCTAssertEqual(prefs.paragraphIndentMode, .indented)
        XCTAssertEqual(prefs.paragraphIndent, 1.5)
        css = prefs.css(paginated: false)
        XCTAssertTrue(css.contains("--ambrosia-paragraph-indent: 1.5em;"))
        XCTAssertTrue(css.contains("text-indent: var(--ambrosia-paragraph-indent);"))

        // Adjusting indent value preserves .indented mode
        prefs.paragraphIndent = 2.0
        XCTAssertEqual(prefs.paragraphIndentMode, .indented)
        XCTAssertEqual(prefs.paragraphIndent, 2.0)

        // Switching back to bookDefault
        prefs.paragraphIndentMode = .bookDefault
        XCTAssertEqual(prefs.paragraphIndentMode, .bookDefault)
        XCTAssertNil(prefs.paragraphIndent)

        prefs.resetReaderToDefaults()
    }

    func testTypographyValueFormatParsingAndSnapping() {
        // 1. Parsing
        XCTAssertEqual(TypographyValueFormat.parseNumber("16 pt"), 16.0)
        XCTAssertEqual(TypographyValueFormat.parseNumber("18"), 18.0)
        XCTAssertEqual(TypographyValueFormat.parseNumber("1.5 em"), 1.5)
        XCTAssertEqual(TypographyValueFormat.parseNumber("1,75"), 1.75)
        XCTAssertEqual(TypographyValueFormat.parseNumber("600px"), 600.0)
        XCTAssertEqual(TypographyValueFormat.parseNumber("   2.25  "), 2.25)
        XCTAssertNil(TypographyValueFormat.parseNumber("invalid"))
        XCTAssertNil(TypographyValueFormat.parseNumber(""))

        // 2. Formatting
        XCTAssertEqual(TypographyValueFormat.format(value: 16.0, fractionDigits: 0, unit: "pt"), "16 pt")
        XCTAssertEqual(TypographyValueFormat.format(value: 1.4, fractionDigits: 1, unit: ""), "1.4")
        XCTAssertEqual(TypographyValueFormat.format(value: 1.50, fractionDigits: 2, unit: "em"), "1.5 em")
        XCTAssertEqual(TypographyValueFormat.format(value: 1.25, fractionDigits: 2, unit: "em"), "1.25 em")
        XCTAssertEqual(TypographyValueFormat.format(value: 600.0, fractionDigits: 0, unit: "px"), "600px")

        // 3. Clamping
        XCTAssertEqual(TypographyValueFormat.clamp(5.0, to: 10.0...36.0), 10.0)
        XCTAssertEqual(TypographyValueFormat.clamp(45.0, to: 10.0...36.0), 36.0)
        XCTAssertEqual(TypographyValueFormat.clamp(20.0, to: 10.0...36.0), 20.0)

        // 4. Snapping
        let snapped1 = TypographyValueFormat.snap(1.34, range: 1.0...3.0, step: 0.1, fractionDigits: 1)
        XCTAssertEqual(snapped1, 1.3)
        let snapped2 = TypographyValueFormat.snap(1.36, range: 1.0...3.0, step: 0.1, fractionDigits: 1)
        XCTAssertEqual(snapped2, 1.4)
    }

    @MainActor
    func testMatchLibraryThemeResolvesValidHexesAndLegacyThemesFallback() {
        let suiteName = "com.ambrosia.test-reader-theme.\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { ud.removePersistentDomain(forName: suiteName) }

        let themeStore = ThemePaletteStore(userDefaults: ud)
        themeStore.seedHue = 148
        themeStore.tintStrength = 50
        themeStore.accentHarmony = .analogous

        for isDark in [false, true] {
            let colorSet = ReaderTheme.matchLibrary.resolvedColorSet(isDark: isDark, themeStore: themeStore)
            for hex in [
                colorSet.background, colorSet.text, colorSet.link,
                colorSet.prefaceBorder, colorSet.prefaceBackground, colorSet.prefaceLabel
            ] {
                XCTAssertNotNil(NSColor(cssHex: hex), "Invalid hex \(hex) for matchLibrary dark=\(isDark)")
            }
            XCTAssertGreaterThanOrEqual(
                OKLCHColorEngine.wcagContrastRatio(colorSet.text, colorSet.background),
                7.0
            )
        }

        XCTAssertEqual(ReaderTheme.fromStoredRawValue("night"), .paper)
        XCTAssertEqual(ReaderTheme.fromStoredRawValue("dark"), .paper)
        XCTAssertEqual(ReaderTheme.fromStoredRawValue("matchLibrary"), .matchLibrary)

        ud.set("night", forKey: "rp.selectedTheme")
        let loadedNight = ReaderPreferences(userDefaults: ud)
        XCTAssertEqual(loadedNight.selectedTheme, .paper)

        ud.set("dark", forKey: "rp.selectedTheme")
        let loadedDark = ReaderPreferences(userDefaults: ud)
        XCTAssertEqual(loadedDark.selectedTheme, .paper)
    }

    func testReaderPreferencesUsesIsolatedSuiteDuringTests() {
        let prefs = ReaderPreferences.shared
        XCTAssertNotEqual(prefs.userDefaults, UserDefaults.standard, "ReaderPreferences must use isolated suite during tests")
        let standardFont = UserDefaults.standard.object(forKey: "rp.fontSize")
        prefs.fontSize = 99
        XCTAssertEqual(prefs.userDefaults.integer(forKey: "rp.fontSize"), 99)
        XCTAssertEqual(UserDefaults.standard.object(forKey: "rp.fontSize") as? Int, standardFont as? Int,
                       "UserDefaults.standard must not be modified by ReaderPreferences in tests")
        prefs.resetReaderToDefaults()
    }

    func testZeroPaddingPersistsAcrossReinitializationAndHighlightPaletteResets() {
        let suiteName = "com.ambrosia.test-prefs-\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Failed to create test UserDefaults suite")
        }
        defer { ud.removePersistentDomain(forName: suiteName) }

        let prefs = ReaderPreferences(userDefaults: ud)
        prefs.paddingH = 0
        prefs.paddingV = 0
        if let alternatePalette = HighlightPalette.allCases.last {
            prefs.highlightPalette = alternatePalette
        }

        let reloaded = ReaderPreferences(userDefaults: ud)
        XCTAssertEqual(reloaded.paddingH, 0)
        XCTAssertEqual(reloaded.paddingV, 0)

        reloaded.resetReaderToDefaults()
        XCTAssertEqual(reloaded.highlightPalette, .default)
    }

    func testParagraphSpacingDefaultsPersistsZeroEmitsCosmeticAndResets() {
        let suiteName = "com.ambrosia.test-prefs-\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Failed to create test UserDefaults suite")
        }
        defer { ud.removePersistentDomain(forName: suiteName) }

        let prefs = ReaderPreferences(userDefaults: ud)
        XCTAssertEqual(prefs.paragraphSpacing, 0.8)

        var kinds: [PreferenceChangeKind] = []
        let cancellable = prefs.preferenceChangeKind.sink { kinds.append($0) }

        prefs.paragraphSpacing = 0.0
        XCTAssertEqual(kinds, [.cosmetic])
        XCTAssertTrue(prefs.cssVariableDeclarations.contains("--ambrosia-paragraph-spacing: 0.0em;"))
        XCTAssertTrue(prefs.css(paginated: false).contains("margin-bottom: var(--ambrosia-paragraph-spacing);"))

        let reloaded = ReaderPreferences(userDefaults: ud)
        XCTAssertEqual(reloaded.paragraphSpacing, 0.0)

        reloaded.resetReaderToDefaults()
        XCTAssertEqual(reloaded.paragraphSpacing, 0.8)
        cancellable.cancel()
    }

    func testDefaultReadingModePublishesOnReadingModeDidChangeWithoutStructuralAndEditOnlyHasNoUnderline() {
        let suiteName = "com.ambrosia.test-prefs-\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Failed to create test UserDefaults suite")
        }
        defer { ud.removePersistentDomain(forName: suiteName) }

        let prefs = ReaderPreferences(userDefaults: ud)
        var kinds: [PreferenceChangeKind] = []
        var modes: [ReadingMode] = []
        let c1 = prefs.preferenceChangeKind.sink { kinds.append($0) }
        let c2 = prefs.readingModeDidChange.sink { modes.append($0) }

        prefs.defaultReadingMode = prefs.defaultReadingMode == .scroll ? .paginated : .scroll
        XCTAssertTrue(kinds.isEmpty)
        XCTAssertEqual(modes, [prefs.defaultReadingMode])

        let css = prefs.css(paginated: false)
        XCTAssertFalse(css.contains("border-bottom: 1px dotted currentColor;"))
        c1.cancel()
        c2.cancel()
    }

    func testPaginatedColumnCSSKeepsHorizontalPaddingOffHTMLAndMatchesViewportPitch() {
        let suiteName = "com.ambrosia.test-prefs-\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Failed to create test UserDefaults suite")
        }
        defer { ud.removePersistentDomain(forName: suiteName) }

        let prefs = ReaderPreferences(userDefaults: ud)
        prefs.paddingH = 48

        prefs.colsPerScreen = .one
        let oneColCSS = prefs.paginatedColumnCSS(viewportWidth: 800, viewportHeight: 600)
        XCTAssertTrue(oneColCSS.contains("padding-left: 0px !important;"))
        XCTAssertTrue(oneColCSS.contains("padding-right: 0px !important;"))
        XCTAssertTrue(oneColCSS.contains("padding: 0 48px !important;"))
        XCTAssertTrue(oneColCSS.contains("column-width: 800px !important;"))
        XCTAssertTrue(oneColCSS.contains("column-gap: 0px !important;"))

        prefs.colsPerScreen = .two
        let twoColOddCSS = prefs.paginatedColumnCSS(viewportWidth: 801, viewportHeight: 600)
        XCTAssertTrue(twoColOddCSS.contains("padding-left: 0px !important;"))
        XCTAssertTrue(twoColOddCSS.contains("padding-right: 0px !important;"))
        XCTAssertTrue(twoColOddCSS.contains("column-width: 400px !important;"))
        XCTAssertTrue(twoColOddCSS.contains("column-gap: 1px !important;"))

        prefs.colsPerScreen = .three
        let threeColCSS = prefs.paginatedColumnCSS(viewportWidth: 800, viewportHeight: 600)
        XCTAssertTrue(threeColCSS.contains("padding-left: 0px !important;"))
        XCTAssertTrue(threeColCSS.contains("padding-right: 0px !important;"))
        XCTAssertTrue(threeColCSS.contains("column-width: 266px !important;"))
        XCTAssertTrue(threeColCSS.contains("column-gap: 2px !important;"))
    }

    func testImprovedJustificationAndHyphenationCSS() {
        let prefs = ReaderPreferences.shared
        prefs.resetReaderToDefaults()

        let defaultCSS = prefs.css(paginated: false)
        XCTAssertTrue(defaultCSS.contains("text-wrap: pretty;"))
        XCTAssertTrue(defaultCSS.contains("hanging-punctuation: first allow-end last;"))
        XCTAssertTrue(defaultCSS.contains("-webkit-hyphens: var(--ambrosia-hyphens);"))
        XCTAssertTrue(defaultCSS.contains("hyphens: var(--ambrosia-hyphens);"))
        XCTAssertTrue(defaultCSS.contains("hyphenate-limit-chars: 6 3 3;"))
        XCTAssertTrue(prefs.cssVariableDeclarations.contains("--ambrosia-hyphens: manual;"))

        prefs.textAlignment = .left
        XCTAssertTrue(prefs.cssVariableDeclarations.contains("--ambrosia-hyphens: manual;"))

        let leftGate = prefs.cssRuleGate
        prefs.textAlignment = .justify
        XCTAssertEqual(prefs.cssRuleGate, leftGate, "Switching between left and justify stays on the live CSS variable path")
        XCTAssertTrue(prefs.cssVariableDeclarations.contains("--ambrosia-hyphens: auto;"))
    }

    func testResolvedHTMLLangNormalization() {
        XCTAssertEqual(EPUBParser.resolvedHTMLLang(opfLanguage: "en-US", ao3Language: "English"), "en-US")
        XCTAssertEqual(EPUBParser.resolvedHTMLLang(opfLanguage: "en_GB", ao3Language: nil), "en-GB")
        XCTAssertEqual(EPUBParser.resolvedHTMLLang(opfLanguage: nil, ao3Language: "English"), "en")
        XCTAssertEqual(EPUBParser.resolvedHTMLLang(opfLanguage: nil, ao3Language: "French"), "fr")
        XCTAssertEqual(EPUBParser.resolvedHTMLLang(opfLanguage: " ", ao3Language: ""), "en")
        XCTAssertEqual(EPUBParser.resolvedHTMLLang(opfLanguage: nil, ao3Language: nil), "en")
    }

    func testBookInfoSummaryFormatterPreservesParagraphsAndDecodesEntities() {
        let raw = "<p>First &amp; foremost.<br/>Line two.</p><p>Second &quot;paragraph&quot; &#39;here&#39;.</p>"
        let formatted = BookInfoSummaryFormatter.format(raw)
        XCTAssertEqual(formatted, "First & foremost.\nLine two.\n\nSecond \"paragraph\" 'here'.")
        XCTAssertEqual(BookInfoSummaryFormatter.format(""), "")
    }

    func testBuildScrollHTMLHonorsTaskCancellation() async {
        let dummyBook = CalibreBook(
            id: 1,
            title: "Test",
            relativePath: "",
            authors: ["Author"]
        )
        let cancelledTask = Task<String?, Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            return try ReaderViewController.buildScrollHTML(
                target: .singleBook(dummyBook),
                workParsers: [],
                workImageBaseURLs: [],
                workAO3Records: [],
                userCSS: "",
                removeParagraphIndents: false,
                collapseSpacerParagraphs: false,
                ao3Order: .ao3Web,
                hideStandardAO3Afterword: true
            )
        }
        do {
            _ = try await cancelledTask.value
            XCTFail("Expected CancellationError when task is cancelled")
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

}
