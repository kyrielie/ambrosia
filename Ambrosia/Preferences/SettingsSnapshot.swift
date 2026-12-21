// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Versioned `Codable` snapshots for Reading/Appearance Presets and JSON Export/Import (D7).
struct ReaderPresetSnapshot: Codable, Equatable {
    var fontFamily: String
    var fontSize: Int
    var lineHeight: Double
    var paragraphSpacing: Double
    var maxWidth: Int
    var readerBackgroundColor: String
    var readerTextColor: String
    var paddingH: Int
    var paddingV: Int
    var colsPerScreenRaw: Int
    var defaultReadingModeRaw: String
    var appearanceModeRaw: String
    var selectedTheme: String
    var textAlignmentRaw: String
    var paragraphIndent: Double?
    var highlightPaletteRaw: Int
}

struct AppearancePresetSnapshot: Codable, Equatable {
    var libraryColorModeRaw: String
    var libraryAppearanceModeRaw: String
    var libraryLightBackgroundColor: String
    var libraryDarkBackgroundColor: String
    var libraryLightTextColor: String
    var libraryDarkTextColor: String
    var appAccentPaletteRaw: Int
    var surfacePaletteRaw: Int
    var badgeColorPaletteRaw: Int
    var useInsetCards: Bool
    var cardCornerStyleRaw: Int?
    var filterBarStyleRaw: Int
    var filterPillStyleRaw: Int?
    var readerToolbarStyleRaw: Int
    var tintLibraryTitlebar: Bool?
    var showCardBorder: Bool?
    var rowDensityRaw: Int?
    var seedHue: Double?
    var tintStrength: Double?
    var accentHarmonyRaw: Int?
    var moodPinSetRaw: Int?
    var badgePillStyleRaw: Int?
    var distinguishPlatonic: Bool?
    var firstShipMarkerRaw: Int?
    var summaryLineLimit: Int?
    var maxVisibleTags: Int?
    var showRowStats: Bool?
    var showLastOpenedIndicator: Bool?
}

struct LibraryVisibilitySnapshot: Codable, Equatable {
    var showSkippedCollection: Bool
    var hideFanworksTagPill: Bool
    var hideNonAO3PublisherBooks: Bool
    var hideAnthologyBooks: Bool
    var hideDuplicateBooks: Bool
    var hideBlockedBooks: Bool
    var keepInteractedWorksVisible: Bool
    var groupBySeries: Bool
}

struct AmbrosiaSettingsBundle: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var exportedAt: Date
    var reader: ReaderPresetSnapshot
    var appearance: AppearancePresetSnapshot
    var library: LibraryVisibilitySnapshot
    var shortcuts: [RebindableAction: KeyBinding]

    enum ValidationError: LocalizedError, Equatable {
        case unsupportedSchemaVersion(Int)
        case invalidValue(field: String, detail: String)

        var errorDescription: String? {
            switch self {
            case .unsupportedSchemaVersion(let version):
                return "Unsupported settings schema version (\(version)). Please update Ambrosia before importing."
            case .invalidValue(let field, let detail):
                return "Invalid settings value for \(field): \(detail)."
            }
        }
    }

    private static func isValidHexColor(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return false }
        let hex = trimmed.dropFirst()
        guard hex.count == 3 || hex.count == 6 || hex.count == 8 else { return false }
        return hex.allSatisfy(\.isHexDigit)
    }

    private static func isValidFontFamily(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128 else { return false }
        let forbidden = CharacterSet(charactersIn: ";{}<>\n\r")
        return trimmed.rangeOfCharacter(from: forbidden) == nil
    }

    func validate() throws {
        guard schemaVersion >= 1 && schemaVersion <= Self.currentSchemaVersion else {
            throw ValidationError.unsupportedSchemaVersion(schemaVersion)
        }
        guard Self.isValidFontFamily(reader.fontFamily) else {
            throw ValidationError.invalidValue(field: "reader.fontFamily", detail: "must be a non-empty font name without CSS control characters")
        }
        guard (10...48).contains(reader.fontSize) else {
            throw ValidationError.invalidValue(field: "reader.fontSize", detail: "must be between 10 and 48")
        }
        guard reader.lineHeight.isFinite, (1.0...3.0).contains(reader.lineHeight) else {
            throw ValidationError.invalidValue(field: "reader.lineHeight", detail: "must be between 1.0 and 3.0")
        }
        guard reader.paragraphSpacing.isFinite, (0.0...3.0).contains(reader.paragraphSpacing) else {
            throw ValidationError.invalidValue(field: "reader.paragraphSpacing", detail: "must be between 0.0 and 3.0")
        }
        guard (300...2000).contains(reader.maxWidth) else {
            throw ValidationError.invalidValue(field: "reader.maxWidth", detail: "must be between 300 and 2000")
        }
        guard (0...200).contains(reader.paddingH) else {
            throw ValidationError.invalidValue(field: "reader.paddingH", detail: "must be between 0 and 200")
        }
        guard (0...200).contains(reader.paddingV) else {
            throw ValidationError.invalidValue(field: "reader.paddingV", detail: "must be between 0 and 200")
        }
        if let indent = reader.paragraphIndent {
            guard indent.isFinite, (0.0...4.0).contains(indent) else {
                throw ValidationError.invalidValue(field: "reader.paragraphIndent", detail: "must be between 0.0 and 4.0")
            }
        }
        let colorFields: [(String, String)] = [
            ("reader.readerBackgroundColor", reader.readerBackgroundColor),
            ("reader.readerTextColor", reader.readerTextColor),
            ("appearance.libraryLightBackgroundColor", appearance.libraryLightBackgroundColor),
            ("appearance.libraryDarkBackgroundColor", appearance.libraryDarkBackgroundColor),
            ("appearance.libraryLightTextColor", appearance.libraryLightTextColor),
            ("appearance.libraryDarkTextColor", appearance.libraryDarkTextColor)
        ]
        for (field, value) in colorFields where !Self.isValidHexColor(value) {
            throw ValidationError.invalidValue(field: field, detail: "must be a valid #RGB, #RRGGBB, or #RRGGBBAA hex color")
        }
    }
}

extension ReaderPreferences {
    var readerPresetSnapshot: ReaderPresetSnapshot {
        ReaderPresetSnapshot(
            fontFamily: fontFamily,
            fontSize: fontSize,
            lineHeight: lineHeight,
            paragraphSpacing: paragraphSpacing,
            maxWidth: maxWidth,
            readerBackgroundColor: readerBackgroundColor,
            readerTextColor: readerTextColor,
            paddingH: paddingH,
            paddingV: paddingV,
            colsPerScreenRaw: colsPerScreen.rawValue,
            defaultReadingModeRaw: defaultReadingMode.rawValue,
            appearanceModeRaw: appearanceMode.rawValue,
            selectedTheme: selectedTheme.rawValue,
            textAlignmentRaw: textAlignment.rawValue,
            paragraphIndent: paragraphIndent,
            highlightPaletteRaw: highlightPalette.rawValue
        )
    }

    var libraryVisibilitySnapshot: LibraryVisibilitySnapshot {
        LibraryVisibilitySnapshot(
            showSkippedCollection: showSkippedCollection,
            hideFanworksTagPill: hideFanworksTagPill,
            hideNonAO3PublisherBooks: hideNonAO3PublisherBooks,
            hideAnthologyBooks: hideAnthologyBooks,
            hideDuplicateBooks: hideDuplicateBooks,
            hideBlockedBooks: hideBlockedBooks,
            keepInteractedWorksVisible: keepInteractedWorksVisible,
            groupBySeries: groupBySeries
        )
    }

    func apply(_ snapshot: ReaderPresetSnapshot) {
        suppressCosmeticBroadcast = true
        fontFamily = snapshot.fontFamily
        fontSize = snapshot.fontSize
        lineHeight = snapshot.lineHeight
        paragraphSpacing = snapshot.paragraphSpacing
        maxWidth = snapshot.maxWidth
        readerBackgroundColor = snapshot.readerBackgroundColor
        readerTextColor = snapshot.readerTextColor
        paddingH = snapshot.paddingH
        paddingV = snapshot.paddingV
        if let cols = ColsPerScreen(rawValue: snapshot.colsPerScreenRaw) {
            colsPerScreen = cols
        }
        if let mode = ReadingMode(rawValue: snapshot.defaultReadingModeRaw) {
            defaultReadingMode = mode
        }
        if let appMode = AppearanceMode(rawValue: snapshot.appearanceModeRaw) {
            appearanceMode = appMode
        }
        selectedTheme = ReaderTheme.fromStoredRawValue(snapshot.selectedTheme)
        if let align = ThemeTextAlignment(rawValue: snapshot.textAlignmentRaw) {
            textAlignment = align
        }
        paragraphIndent = snapshot.paragraphIndent
        if let hl = HighlightPalette(rawValue: snapshot.highlightPaletteRaw) {
            highlightPalette = hl
        }
        suppressCosmeticBroadcast = false
        preferenceChangeKind.send(.cosmetic)
    }

    func apply(_ snapshot: LibraryVisibilitySnapshot) {
        showSkippedCollection = snapshot.showSkippedCollection
        hideFanworksTagPill = snapshot.hideFanworksTagPill
        hideNonAO3PublisherBooks = snapshot.hideNonAO3PublisherBooks
        hideAnthologyBooks = snapshot.hideAnthologyBooks
        hideDuplicateBooks = snapshot.hideDuplicateBooks
        hideBlockedBooks = snapshot.hideBlockedBooks
        keepInteractedWorksVisible = snapshot.keepInteractedWorksVisible
        groupBySeries = snapshot.groupBySeries
    }

    @MainActor
    func exportSettingsBundle(themeStore: ThemePaletteStore? = nil) -> AmbrosiaSettingsBundle {
        let resolvedThemeStore = themeStore ?? .shared
        let appearance = AppearancePresetSnapshot(
            libraryColorModeRaw: libraryColorMode.rawValue,
            libraryAppearanceModeRaw: libraryAppearanceMode.rawValue,
            libraryLightBackgroundColor: libraryLightBackgroundColor,
            libraryDarkBackgroundColor: libraryDarkBackgroundColor,
            libraryLightTextColor: libraryLightTextColor,
            libraryDarkTextColor: libraryDarkTextColor,
            appAccentPaletteRaw: resolvedThemeStore.appAccentPalette.rawValue,
            surfacePaletteRaw: resolvedThemeStore.surfacePalette.rawValue,
            badgeColorPaletteRaw: resolvedThemeStore.badgeColorPalette.rawValue,
            useInsetCards: resolvedThemeStore.useInsetCards,
            cardCornerStyleRaw: nil,
            filterBarStyleRaw: resolvedThemeStore.filterBarStyle.rawValue,
            filterPillStyleRaw: nil,
            readerToolbarStyleRaw: resolvedThemeStore.readerToolbarStyle.rawValue,
            tintLibraryTitlebar: resolvedThemeStore.tintLibraryTitlebar,
            showCardBorder: resolvedThemeStore.showCardBorder,
            rowDensityRaw: resolvedThemeStore.rowDensity.rawValue,
            seedHue: resolvedThemeStore.seedHue,
            tintStrength: resolvedThemeStore.tintStrength,
            accentHarmonyRaw: resolvedThemeStore.accentHarmony.rawValue,
            moodPinSetRaw: resolvedThemeStore.moodPinSet.rawValue,
            badgePillStyleRaw: resolvedThemeStore.badgePillStyle.rawValue,
            distinguishPlatonic: resolvedThemeStore.distinguishPlatonic,
            firstShipMarkerRaw: resolvedThemeStore.firstShipMarker.rawValue,
            summaryLineLimit: resolvedThemeStore.summaryLineLimit,
            maxVisibleTags: resolvedThemeStore.maxVisibleTags,
            showRowStats: resolvedThemeStore.showRowStats,
            showLastOpenedIndicator: resolvedThemeStore.showLastOpenedIndicator
        )
        return AmbrosiaSettingsBundle(
            schemaVersion: AmbrosiaSettingsBundle.currentSchemaVersion,
            exportedAt: Date(),
            reader: readerPresetSnapshot,
            appearance: appearance,
            library: libraryVisibilitySnapshot,
            shortcuts: keyBindings
        )
    }

    @MainActor
    func importSettingsBundle(_ bundle: AmbrosiaSettingsBundle, themeStore: ThemePaletteStore? = nil) throws {
        let resolvedThemeStore = themeStore ?? .shared
        try bundle.validate()
        apply(bundle.reader)
        apply(bundle.library)

        if let colorMode = LibraryColorMode(rawValue: bundle.appearance.libraryColorModeRaw) {
            libraryColorMode = colorMode
        }
        if let appMode = LibraryAppearanceMode(rawValue: bundle.appearance.libraryAppearanceModeRaw) {
            libraryAppearanceMode = appMode
        }
        libraryLightBackgroundColor = bundle.appearance.libraryLightBackgroundColor
        libraryDarkBackgroundColor = bundle.appearance.libraryDarkBackgroundColor
        libraryLightTextColor = bundle.appearance.libraryLightTextColor
        libraryDarkTextColor = bundle.appearance.libraryDarkTextColor

        resolvedThemeStore.apply(bundle.appearance)

        var mergedShortcuts = Self.defaultKeyBindingsForReset
        for (action, binding) in bundle.shortcuts {
            mergedShortcuts[action] = binding
        }
        keyBindings = mergedShortcuts
    }
}

extension ThemePaletteStore {
    func apply(_ snapshot: AppearancePresetSnapshot) {
        if let accent = AppAccentPalette(rawValue: snapshot.appAccentPaletteRaw) {
            appAccentPalette = accent
        }
        if let surface = SurfacePalette(rawValue: snapshot.surfacePaletteRaw) {
            surfacePalette = surface
        }
        badgeColorPalette = BadgeColorPalette.fromStoredRawValue(snapshot.badgeColorPaletteRaw)
        useInsetCards = snapshot.useInsetCards
        if let bar = FilterBarStyle(rawValue: snapshot.filterBarStyleRaw) {
            filterBarStyle = bar
        }
        if let toolbar = ReaderToolbarStyle(rawValue: snapshot.readerToolbarStyleRaw) {
            readerToolbarStyle = toolbar
        }
        if let tintLibraryTitlebar = snapshot.tintLibraryTitlebar {
            self.tintLibraryTitlebar = tintLibraryTitlebar
        }
        if let showCardBorder = snapshot.showCardBorder {
            self.showCardBorder = showCardBorder
        }
        if let rowDensityRaw = snapshot.rowDensityRaw,
           let density = RowDensity(rawValue: rowDensityRaw) {
            self.rowDensity = density
        }
        if let seedHue = snapshot.seedHue {
            self.seedHue = seedHue
        }
        if let tintStrength = snapshot.tintStrength {
            self.tintStrength = tintStrength
        }
        if let harmonyRaw = snapshot.accentHarmonyRaw,
           let harmony = AccentHarmony(rawValue: harmonyRaw) {
            self.accentHarmony = harmony
        }
        if let pinSetRaw = snapshot.moodPinSetRaw,
           let pinSet = MoodPinSet(rawValue: pinSetRaw) {
            self.moodPinSet = pinSet
        }
        if let pillStyleRaw = snapshot.badgePillStyleRaw,
           let pillStyle = BadgePillStyle(rawValue: pillStyleRaw) {
            self.badgePillStyle = pillStyle
        } else if snapshot.badgeColorPaletteRaw == 4 {
            self.badgePillStyle = .tinted
        }
        if let distinguishPlatonic = snapshot.distinguishPlatonic {
            self.distinguishPlatonic = distinguishPlatonic
        }
        if let markerRaw = snapshot.firstShipMarkerRaw,
           let marker = FirstShipMarkerStyle(rawValue: markerRaw) {
            self.firstShipMarker = marker
        }
        if let summaryLineLimit = snapshot.summaryLineLimit {
            self.summaryLineLimit = summaryLineLimit
        }
        if let maxVisibleTags = snapshot.maxVisibleTags {
            self.maxVisibleTags = maxVisibleTags
        }
        if let showRowStats = snapshot.showRowStats {
            self.showRowStats = showRowStats
        }
        if let showLastOpenedIndicator = snapshot.showLastOpenedIndicator {
            self.showLastOpenedIndicator = showLastOpenedIndicator
        }
    }
}
