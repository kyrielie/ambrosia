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

    enum ValidationError: LocalizedError {
        case unsupportedSchemaVersion(Int)

        var errorDescription: String? {
            switch self {
            case .unsupportedSchemaVersion(let version):
                return "Unsupported settings schema version (\(version)). Please update Ambrosia before importing."
            }
        }
    }

    func validate() throws {
        guard schemaVersion >= 1 && schemaVersion <= Self.currentSchemaVersion else {
            throw ValidationError.unsupportedSchemaVersion(schemaVersion)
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
        if let theme = ReaderTheme(rawValue: snapshot.selectedTheme) {
            selectedTheme = theme
        }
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
            rowDensityRaw: resolvedThemeStore.rowDensity.rawValue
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
        if let badge = BadgeColorPalette(rawValue: snapshot.badgeColorPaletteRaw) {
            badgeColorPalette = badge
        }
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
    }
}
