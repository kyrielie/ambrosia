// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import AppKit
import Observation
import SwiftUI

/// Centralized observable store for Ambrosia's UI chrome palettes
/// (`AppAccentPalette`, `SurfacePalette`, `BadgeColorPalette`).
///
/// Works alongside `ReaderPreferences` (which owns `libraryAppearanceMode`,
/// `highlightPalette`, and `ReaderTheme` paper settings) so SwiftUI views update
/// reactively via `@Observable` and AppKit views repaint via synchronous
/// `NotificationCenter` notifications.
@Observable
@MainActor
final class ThemePaletteStore {

    private nonisolated static let surfaceSnapshotLock = NSLock()
    private nonisolated(unsafe) static var cachedLightSurface = OKLCHColorEngine.deriveSurface(
        hue: 245,
        tintStrength: 0,
        harmony: .matched,
        isDark: false
    )
    private nonisolated(unsafe) static var cachedDarkSurface = OKLCHColorEngine.deriveSurface(
        hue: 245,
        tintStrength: 0,
        harmony: .matched,
        isDark: true
    )

    nonisolated static func threadSafeDerivedSurface(isDark: Bool) -> OKLCHDerivedSurface {
        surfaceSnapshotLock.lock()
        defer { surfaceSnapshotLock.unlock() }
        return isDark ? cachedDarkSurface : cachedLightSurface
    }

    func syncThreadSafeSurfaceSnapshot() {
        let light = resolvedDerivedSurface(isDark: false)
        let dark = resolvedDerivedSurface(isDark: true)
        Self.surfaceSnapshotLock.lock()
        Self.cachedLightSurface = light
        Self.cachedDarkSurface = dark
        Self.surfaceSnapshotLock.unlock()
    }

    static let shared: ThemePaletteStore = {
        let store = ThemePaletteStore(
            userDefaults: AppEnvironment.isRunningTests
                ? (UserDefaults(suiteName: "com.ambrosia.test-theme-palette-store") ?? .standard)
                : .standard
        )
        store.syncThreadSafeSurfaceSnapshot()
        return store
    }()

    private let userDefaults: UserDefaults

    private enum Keys {
        static let appAccentPalette = "theme.appAccentPalette"
        static let surfacePalette = "theme.surfacePalette"
        static let badgeColorPalette = "theme.badgeColorPalette"
        static let useInsetCards = "theme.useInsetCards"
        static let useDeepFilterBar = "theme.useDeepFilterBar"
        static let filterBarStyle = "theme.filterBarStyle"
        static let readerToolbarStyle = "theme.readerToolbarStyle"
        static let tintLibraryTitlebar = "theme.tintLibraryTitlebar"
        static let showCardBorder = "theme.showCardBorder"
        static let rowDensity = "theme.rowDensity"
        static let useThemeActionIconColors = "theme.useThemeActionIconColors"
        static let seedHue = "theme.seedHue"
        static let tintStrength = "theme.tintStrength"
        static let accentHarmony = "theme.accentHarmony"
        static let moodPinSet = "theme.moodPinSet"
        static let badgePillStyle = "theme.badgePillStyle"
        static let distinguishPlatonic = "theme.distinguishPlatonic"
        static let firstShipMarker = "theme.firstShipMarker"
        static let summaryLineLimit = "theme.summaryLineLimit"
        static let maxVisibleTags = "theme.maxVisibleTags"
        static let showRowStats = "theme.showRowStats"
        static let showLastOpenedIndicator = "theme.showLastOpenedIndicator"
    }

    var appAccentPalette: AppAccentPalette {
        didSet {
            guard oldValue != appAccentPalette else { return }
            userDefaults.set(appAccentPalette.rawValue, forKey: Keys.appAccentPalette)
            NotificationCenter.default.post(name: .appAccentDidChange, object: self)
        }
    }

    var surfacePalette: SurfacePalette {
        didSet {
            guard oldValue != surfacePalette else { return }
            userDefaults.set(surfacePalette.rawValue, forKey: Keys.surfacePalette)
            let seed = surfacePalette.legacyWheelSeed
            if !isSyncingLegacySurface {
                isSyncingLegacySurface = true
                seedHue = seed.hue
                tintStrength = seed.tintStrength
                accentHarmony = seed.harmony
                isSyncingLegacySurface = false
            }
            if self === Self.shared {
                syncThreadSafeSurfaceSnapshot()
            }
            NotificationCenter.default.post(name: .surfacePaletteDidChange, object: self)
        }
    }

    private struct DerivedSurfaceCacheKey: Equatable {
        let hue: Double
        let tintStrength: Double
        let harmony: AccentHarmony
        let isDark: Bool
    }

    private var isSyncingLegacySurface = false
    @ObservationIgnored private var isUpdatingSeedAtomically = false
    @ObservationIgnored private var lightDerivedCache: (key: DerivedSurfaceCacheKey, surface: OKLCHDerivedSurface)?
    @ObservationIgnored private var darkDerivedCache: (key: DerivedSurfaceCacheKey, surface: OKLCHDerivedSurface)?

    var seedHue: Double {
        didSet {
            let normalized = OKLCHColorEngine.normalizeHue(seedHue)
            if seedHue != normalized {
                seedHue = normalized
                return
            }
            guard oldValue != seedHue else { return }
            lightDerivedCache = nil
            darkDerivedCache = nil
            guard !isUpdatingSeedAtomically else { return }
            userDefaults.set(seedHue, forKey: Keys.seedHue)
            if self === Self.shared {
                syncThreadSafeSurfaceSnapshot()
            }
            NotificationCenter.default.post(name: .surfacePaletteDidChange, object: self)
            NotificationCenter.default.post(name: .appAccentDidChange, object: self)
        }
    }

    var tintStrength: Double {
        didSet {
            let clamped = OKLCHColorEngine.clampTintStrength(tintStrength)
            if tintStrength != clamped {
                tintStrength = clamped
                return
            }
            guard oldValue != tintStrength else { return }
            lightDerivedCache = nil
            darkDerivedCache = nil
            guard !isUpdatingSeedAtomically else { return }
            userDefaults.set(tintStrength, forKey: Keys.tintStrength)
            if self === Self.shared {
                syncThreadSafeSurfaceSnapshot()
            }
            NotificationCenter.default.post(name: .surfacePaletteDidChange, object: self)
            NotificationCenter.default.post(name: .appAccentDidChange, object: self)
        }
    }

    /// Updates `seedHue` and `tintStrength` atomically with a single snapshot sync
    /// and notification pair. Set `persist: false` during interactive wheel drags
    /// and commit with `persist: true` on gesture end.
    func setSeed(hue: Double, tintStrength newTint: Double, persist: Bool = true) {
        let normalizedHue = OKLCHColorEngine.normalizeHue(hue)
        let clampedTint = OKLCHColorEngine.clampTintStrength(newTint)
        let changed = (seedHue != normalizedHue) || (tintStrength != clampedTint)
        if changed {
            isUpdatingSeedAtomically = true
            seedHue = normalizedHue
            tintStrength = clampedTint
            isUpdatingSeedAtomically = false
            lightDerivedCache = nil
            darkDerivedCache = nil
        }
        if persist {
            userDefaults.set(seedHue, forKey: Keys.seedHue)
            userDefaults.set(tintStrength, forKey: Keys.tintStrength)
        }
        if changed {
            if self === Self.shared {
                syncThreadSafeSurfaceSnapshot()
            }
            NotificationCenter.default.post(name: .surfacePaletteDidChange, object: self)
            NotificationCenter.default.post(name: .appAccentDidChange, object: self)
        }
    }

    var accentHarmony: AccentHarmony {
        didSet {
            guard oldValue != accentHarmony else { return }
            userDefaults.set(accentHarmony.rawValue, forKey: Keys.accentHarmony)
            if self === Self.shared {
                syncThreadSafeSurfaceSnapshot()
            }
            NotificationCenter.default.post(name: .surfacePaletteDidChange, object: self)
            NotificationCenter.default.post(name: .appAccentDidChange, object: self)
        }
    }

    var moodPinSet: MoodPinSet {
        didSet {
            guard oldValue != moodPinSet else { return }
            userDefaults.set(moodPinSet.rawValue, forKey: Keys.moodPinSet)
        }
    }

    /// True whenever the OKLCH Surface Wheel has a non-neutral tint applied.
    var hasCustomSurface: Bool {
        tintStrength > 1.0
    }

    var badgeColorPalette: BadgeColorPalette {
        didSet {
            guard oldValue != badgeColorPalette else { return }
            userDefaults.set(badgeColorPalette.rawValue, forKey: Keys.badgeColorPalette)
            NotificationCenter.default.post(name: .badgePaletteDidChange, object: self)
        }
    }

    var badgePillStyle: BadgePillStyle {
        didSet {
            guard oldValue != badgePillStyle else { return }
            userDefaults.set(badgePillStyle.rawValue, forKey: Keys.badgePillStyle)
            NotificationCenter.default.post(name: .badgePaletteDidChange, object: self)
        }
    }

    var distinguishPlatonic: Bool {
        didSet {
            guard oldValue != distinguishPlatonic else { return }
            userDefaults.set(distinguishPlatonic, forKey: Keys.distinguishPlatonic)
            NotificationCenter.default.post(name: .badgePaletteDidChange, object: self)
        }
    }

    var firstShipMarker: FirstShipMarkerStyle {
        didSet {
            guard oldValue != firstShipMarker else { return }
            userDefaults.set(firstShipMarker.rawValue, forKey: Keys.firstShipMarker)
            NotificationCenter.default.post(name: .badgePaletteDidChange, object: self)
        }
    }

    var useInsetCards: Bool {
        didSet {
            guard oldValue != useInsetCards else { return }
            userDefaults.set(useInsetCards, forKey: Keys.useInsetCards)
        }
    }

    var filterBarStyle: FilterBarStyle {
        didSet {
            guard oldValue != filterBarStyle else { return }
            userDefaults.set(filterBarStyle.rawValue, forKey: Keys.filterBarStyle)
        }
    }

    var readerToolbarStyle: ReaderToolbarStyle {
        didSet {
            guard oldValue != readerToolbarStyle else { return }
            userDefaults.set(readerToolbarStyle.rawValue, forKey: Keys.readerToolbarStyle)
            NotificationCenter.default.post(name: .readerToolbarStyleDidChange, object: self)
        }
    }

    var tintLibraryTitlebar: Bool {
        didSet {
            guard oldValue != tintLibraryTitlebar else { return }
            userDefaults.set(tintLibraryTitlebar, forKey: Keys.tintLibraryTitlebar)
            NotificationCenter.default.post(name: .surfacePaletteDidChange, object: self)
        }
    }

    var showCardBorder: Bool {
        didSet {
            guard oldValue != showCardBorder else { return }
            userDefaults.set(showCardBorder, forKey: Keys.showCardBorder)
        }
    }

    var rowDensity: RowDensity {
        didSet {
            guard oldValue != rowDensity else { return }
            userDefaults.set(rowDensity.rawValue, forKey: Keys.rowDensity)
            NotificationCenter.default.post(name: .surfacePaletteDidChange, object: self)
        }
    }

    var useThemeActionIconColors: Bool {
        didSet {
            guard oldValue != useThemeActionIconColors else { return }
            userDefaults.set(useThemeActionIconColors, forKey: Keys.useThemeActionIconColors)
            NotificationCenter.default.post(name: .appAccentDidChange, object: self)
        }
    }

    var summaryLineLimit: Int {
        didSet {
            let clamped = min(max(summaryLineLimit, 0), 10)
            if summaryLineLimit != clamped {
                summaryLineLimit = clamped
                return
            }
            guard oldValue != summaryLineLimit else { return }
            userDefaults.set(summaryLineLimit, forKey: Keys.summaryLineLimit)
        }
    }

    var maxVisibleTags: Int {
        didSet {
            let clamped = min(max(maxVisibleTags, 0), 30)
            if maxVisibleTags != clamped {
                maxVisibleTags = clamped
                return
            }
            guard oldValue != maxVisibleTags else { return }
            userDefaults.set(maxVisibleTags, forKey: Keys.maxVisibleTags)
        }
    }

    var showRowStats: Bool {
        didSet {
            guard oldValue != showRowStats else { return }
            userDefaults.set(showRowStats, forKey: Keys.showRowStats)
        }
    }

    var showLastOpenedIndicator: Bool {
        didSet {
            guard oldValue != showLastOpenedIndicator else { return }
            userDefaults.set(showLastOpenedIndicator, forKey: Keys.showLastOpenedIndicator)
        }
    }

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults

        if userDefaults.object(forKey: Keys.appAccentPalette) != nil {
            self.appAccentPalette = AppAccentPalette(
                rawValue: userDefaults.integer(forKey: Keys.appAccentPalette)
            ) ?? .default
        } else {
            self.appAccentPalette = .default
        }

        let resolvedSurfacePalette: SurfacePalette
        if userDefaults.object(forKey: Keys.surfacePalette) != nil {
            resolvedSurfacePalette = SurfacePalette(
                rawValue: userDefaults.integer(forKey: Keys.surfacePalette)
            ) ?? .default
        } else {
            resolvedSurfacePalette = .default
        }
        self.surfacePalette = resolvedSurfacePalette

        let storedBadgeRaw = userDefaults.object(forKey: Keys.badgeColorPalette) != nil
            ? userDefaults.integer(forKey: Keys.badgeColorPalette)
            : nil
        if let storedBadgeRaw {
            self.badgeColorPalette = BadgeColorPalette.fromStoredRawValue(storedBadgeRaw)
        } else {
            self.badgeColorPalette = .default
        }

        if userDefaults.object(forKey: Keys.badgePillStyle) != nil {
            self.badgePillStyle = BadgePillStyle.fromStoredRawValue(
                userDefaults.integer(forKey: Keys.badgePillStyle)
            )
        } else {
            self.badgePillStyle = .tinted
        }

        if userDefaults.object(forKey: Keys.distinguishPlatonic) != nil {
            self.distinguishPlatonic = userDefaults.bool(forKey: Keys.distinguishPlatonic)
        } else {
            self.distinguishPlatonic = true
        }

        if userDefaults.object(forKey: Keys.firstShipMarker) != nil {
            self.firstShipMarker = FirstShipMarkerStyle(
                rawValue: userDefaults.integer(forKey: Keys.firstShipMarker)
            ) ?? .iconBold
        } else {
            self.firstShipMarker = .iconBold
        }

        self.useInsetCards = userDefaults.bool(forKey: Keys.useInsetCards)
        if userDefaults.object(forKey: Keys.filterBarStyle) != nil {
            self.filterBarStyle = FilterBarStyle(
                rawValue: userDefaults.integer(forKey: Keys.filterBarStyle)
            ) ?? .standard
        } else if userDefaults.bool(forKey: Keys.useDeepFilterBar) {
            self.filterBarStyle = .deep
        } else {
            self.filterBarStyle = .standard
        }
        if userDefaults.object(forKey: Keys.readerToolbarStyle) != nil {
            self.readerToolbarStyle = ReaderToolbarStyle(
                rawValue: userDefaults.integer(forKey: Keys.readerToolbarStyle)
            ) ?? .default
        } else {
            self.readerToolbarStyle = .default
        }
        self.tintLibraryTitlebar = userDefaults.bool(forKey: Keys.tintLibraryTitlebar)
        if userDefaults.object(forKey: Keys.showCardBorder) != nil {
            self.showCardBorder = userDefaults.bool(forKey: Keys.showCardBorder)
        } else {
            self.showCardBorder = true
        }
        if userDefaults.object(forKey: Keys.rowDensity) != nil {
            self.rowDensity = RowDensity(
                rawValue: userDefaults.integer(forKey: Keys.rowDensity)
            ) ?? .comfortable
        } else {
            self.rowDensity = .comfortable
        }
        self.useThemeActionIconColors = userDefaults.bool(forKey: Keys.useThemeActionIconColors)

        if userDefaults.object(forKey: Keys.seedHue) != nil {
            self.seedHue = OKLCHColorEngine.normalizeHue(userDefaults.double(forKey: Keys.seedHue))
            self.tintStrength = OKLCHColorEngine.clampTintStrength(userDefaults.double(forKey: Keys.tintStrength))
            if userDefaults.object(forKey: Keys.accentHarmony) != nil {
                self.accentHarmony = AccentHarmony(rawValue: userDefaults.integer(forKey: Keys.accentHarmony)) ?? .matched
            } else {
                self.accentHarmony = .matched
            }
        } else if resolvedSurfacePalette != .default {
            let migrated = resolvedSurfacePalette.legacyWheelSeed
            self.seedHue = migrated.hue
            self.tintStrength = migrated.tintStrength
            self.accentHarmony = migrated.harmony
            userDefaults.set(migrated.hue, forKey: Keys.seedHue)
            userDefaults.set(migrated.tintStrength, forKey: Keys.tintStrength)
            userDefaults.set(migrated.harmony.rawValue, forKey: Keys.accentHarmony)
        } else {
            self.seedHue = 245.0
            self.tintStrength = 0.0
            self.accentHarmony = .matched
        }

        if userDefaults.object(forKey: Keys.moodPinSet) != nil {
            self.moodPinSet = MoodPinSet(rawValue: userDefaults.integer(forKey: Keys.moodPinSet)) ?? .everyday
        } else {
            self.moodPinSet = .everyday
        }

        if userDefaults.object(forKey: Keys.summaryLineLimit) != nil {
            self.summaryLineLimit = min(max(userDefaults.integer(forKey: Keys.summaryLineLimit), 0), 10)
        } else {
            self.summaryLineLimit = 10
        }

        if userDefaults.object(forKey: Keys.maxVisibleTags) != nil {
            self.maxVisibleTags = min(max(userDefaults.integer(forKey: Keys.maxVisibleTags), 0), 30)
        } else {
            self.maxVisibleTags = 30
        }

        if userDefaults.object(forKey: Keys.showRowStats) != nil {
            self.showRowStats = userDefaults.bool(forKey: Keys.showRowStats)
        } else {
            self.showRowStats = true
        }

        if userDefaults.object(forKey: Keys.showLastOpenedIndicator) != nil {
            self.showLastOpenedIndicator = userDefaults.bool(forKey: Keys.showLastOpenedIndicator)
        } else {
            self.showLastOpenedIndicator = true
        }
    }

    // MARK: - Resolved Action Button Colors (Heart = Red, Save for Later = Yellow)

    var likedHex: String {
        if useThemeActionIconColors, let overrideHex = appAccentPalette.actionIconHexSet?.liked {
            return overrideHex
        }
        return AppAccentPalette.defaultLikedHex
    }

    var readLaterHex: String {
        if useThemeActionIconColors, let overrideHex = appAccentPalette.actionIconHexSet?.readLater {
            return overrideHex
        }
        return AppAccentPalette.defaultReadLaterHex
    }

    var likedColor: Color {
        Color(hex: likedHex) ?? .red
    }

    var readLaterColor: Color {
        Color(hex: readLaterHex) ?? .yellow
    }

    var nsLikedColor: NSColor {
        NSColor(cssHex: likedHex) ?? .systemRed
    }

    var nsReadLaterColor: NSColor {
        NSColor(cssHex: readLaterHex) ?? .systemYellow
    }

    // MARK: - Resolved Surface & Accent Colors

    func resolvedDerivedSurface(isDark: Bool) -> OKLCHDerivedSurface {
        let key = DerivedSurfaceCacheKey(
            hue: seedHue,
            tintStrength: tintStrength,
            harmony: accentHarmony,
            isDark: isDark
        )
        if isDark {
            if let cached = darkDerivedCache, cached.key == key {
                return cached.surface
            }
            let derived = OKLCHColorEngine.deriveSurface(
                hue: key.hue,
                tintStrength: key.tintStrength,
                harmony: key.harmony,
                isDark: true
            )
            darkDerivedCache = (key, derived)
            return derived
        } else {
            if let cached = lightDerivedCache, cached.key == key {
                return cached.surface
            }
            let derived = OKLCHColorEngine.deriveSurface(
                hue: key.hue,
                tintStrength: key.tintStrength,
                harmony: key.harmony,
                isDark: false
            )
            lightDerivedCache = (key, derived)
            return derived
        }
    }

    func resolvedSurfaceHexSet(isDark: Bool) -> SurfacePalette.HexSet? {
        guard hasCustomSurface else { return nil }
        let derived = resolvedDerivedSurface(isDark: isDark)
        return SurfacePalette.HexSet(
            windowBackground: derived.window,
            sidebarBackground: derived.sidebar,
            listBackground: derived.list,
            cardBackground: derived.card,
            searchFieldBackground: derived.sidebar,
            toolbarBackground: derived.toolbar,
            vibrantText: derived.text,
            secondaryText: derived.secondaryText,
            hairline: derived.hairline
        )
    }

    func resolvedAccentHex(isDark: Bool) -> String? {
        if hasCustomSurface {
            return resolvedDerivedSurface(isDark: isDark).accent
        }
        return appAccentPalette.primaryHex
    }

    func resolvedAccentColor(isDark: Bool) -> Color {
        if let hex = resolvedAccentHex(isDark: isDark), let color = Color(hex: hex) {
            return color
        }
        return .accentColor
    }

    func resolvedNSAccentColor(isDark: Bool) -> NSColor {
        if let hex = resolvedAccentHex(isDark: isDark), let color = NSColor(cssHex: hex) {
            return color
        }
        return .controlAccentColor
    }

    func resetSurfaceToDefault() {
        tintStrength = 0.0
        accentHarmony = .matched
        isSyncingLegacySurface = true
        surfacePalette = .default
        isSyncingLegacySurface = false
        appAccentPalette = .default
    }

    func resolvedWindowBackground(isDark: Bool) -> Color {
        if let hex = resolvedSurfaceHexSet(isDark: isDark)?.windowBackground,
           let color = Color(hex: hex) {
            return color
        }
        return Color(nsColor: .windowBackgroundColor)
    }

    func resolvedNSWindowBackground(isDark: Bool) -> NSColor {
        if let hex = resolvedSurfaceHexSet(isDark: isDark)?.windowBackground,
           let color = NSColor(cssHex: hex) {
            return color
        }
        return .windowBackgroundColor
    }

    func resolvedAccentColor(
        systemColorScheme: ColorScheme,
        scope: AmbrosiaAppearanceScope = .library
    ) -> Color {
        resolvedAccentColor(isDark: scope.isDark(systemColorScheme: systemColorScheme))
    }

    func resolvedListBackground(isDark: Bool) -> Color {
        if let hex = resolvedSurfaceHexSet(isDark: isDark)?.listBackground,
           let color = Color(hex: hex) {
            return color
        }
        return Color(nsColor: .controlBackgroundColor)
    }

    func resolvedCardBackground(isDark: Bool) -> Color {
        if let hex = resolvedSurfaceHexSet(isDark: isDark)?.cardBackground,
           let color = Color(hex: hex) {
            return color
        }
        return Color(nsColor: .controlBackgroundColor)
    }

    func resolvedSidebarBackground(isDark: Bool) -> Color {
        if let hex = resolvedSurfaceHexSet(isDark: isDark)?.sidebarBackground,
           let color = Color(hex: hex) {
            return color
        }
        return Color(nsColor: .windowBackgroundColor)
    }

    func resolvedToolbarBackground(isDark: Bool) -> Color {
        if let hex = resolvedSurfaceHexSet(isDark: isDark)?.toolbarBackground,
           let color = Color(hex: hex) {
            return color
        }
        return Color(nsColor: .controlBackgroundColor)
    }

    func resolvedSecondaryText(isDark: Bool) -> Color {
        if let hex = resolvedSurfaceHexSet(isDark: isDark)?.secondaryText,
           let color = Color(hex: hex) {
            return color
        }
        return .secondary
    }

    func resolvedHairline(isDark: Bool) -> Color {
        if let hex = resolvedSurfaceHexSet(isDark: isDark)?.hairline,
           let color = Color(hex: hex) {
            return color
        }
        return Color(nsColor: .separatorColor)
    }

    func resetToDefaults() {
        appAccentPalette = .default
        useThemeActionIconColors = false
        surfacePalette = .default
        badgeColorPalette = .default
        badgePillStyle = .tinted
        distinguishPlatonic = true
        firstShipMarker = .iconBold
        useInsetCards = false
        filterBarStyle = .standard
        userDefaults.removeObject(forKey: Keys.useDeepFilterBar)
        readerToolbarStyle = .default
        tintLibraryTitlebar = false
        showCardBorder = true
        rowDensity = .comfortable
        seedHue = 245.0
        tintStrength = 0.0
        accentHarmony = .matched
        moodPinSet = .everyday
        summaryLineLimit = 10
        maxVisibleTags = 30
        showRowStats = true
        showLastOpenedIndicator = true
    }
}

enum SurfacePaletteRole {
    case window
    case sidebar
    case list
    case card
    case toolbar
}

private struct SurfaceBackgroundModifier: ViewModifier {
    let role: SurfacePaletteRole
    let fallback: Color
    let opacity: Double
    let scope: AmbrosiaAppearanceScope

    @Bindable private var themeStore = ThemePaletteStore.shared
    @Bindable private var prefs = ReaderPreferences.shared
    @Environment(\.colorScheme) private var systemColorScheme

    private var isDark: Bool {
        _ = prefs.libraryAppearanceMode
        _ = prefs.appearanceMode
        return scope.isDark(systemColorScheme: systemColorScheme)
    }

    private var resolvedColor: Color {
        guard themeStore.hasCustomSurface else {
            return fallback
        }
        switch role {
        case .window:  return themeStore.resolvedWindowBackground(isDark: isDark)
        case .sidebar: return themeStore.resolvedSidebarBackground(isDark: isDark)
        case .list:    return themeStore.resolvedListBackground(isDark: isDark)
        case .card:    return themeStore.resolvedCardBackground(isDark: isDark)
        case .toolbar: return themeStore.resolvedToolbarBackground(isDark: isDark)
        }
    }

    func body(content: Content) -> some View {
        content.background(resolvedColor.opacity(opacity))
    }
}

private struct AmbrosiaWindowStylingModifier: ViewModifier {
    let role: SurfacePaletteRole
    let fallback: Color
    let scope: AmbrosiaAppearanceScope

    @Bindable private var prefs = ReaderPreferences.shared

    func body(content: Content) -> some View {
        _ = prefs.libraryAppearanceMode
        _ = prefs.appearanceMode
        return content
            .surfaceBackground(role, fallback: fallback, scope: scope)
            .appAccentTint(scope: scope)
            .preferredColorScheme(scope.resolvedColorScheme)
    }
}

extension View {
    func surfaceBackground(
        _ role: SurfacePaletteRole,
        fallback: Color = Color(nsColor: .windowBackgroundColor),
        opacity: Double = 1.0,
        scope: AmbrosiaAppearanceScope = .library
    ) -> some View {
        modifier(SurfaceBackgroundModifier(role: role, fallback: fallback, opacity: opacity, scope: scope))
    }

    func appAccentTint(scope: AmbrosiaAppearanceScope = .library) -> some View {
        modifier(AppAccentTintModifier(scope: scope))
    }

    func ambrosiaWindowStyling(
        role: SurfacePaletteRole = .window,
        fallback: Color = Color(nsColor: .windowBackgroundColor),
        scope: AmbrosiaAppearanceScope = .library
    ) -> some View {
        modifier(AmbrosiaWindowStylingModifier(role: role, fallback: fallback, scope: scope))
    }

    func filterBarBackground(forcedDark: Bool? = nil) -> some View {
        modifier(FilterBarBackgroundModifier(forcedDark: forcedDark))
    }

    /// Unified Ambrosia card chrome using `DesignTokens.Radius`, the active
    /// surface palette card fill, and hairline border.
    func ambrosiaCard(
        radius: CGFloat = DesignTokens.Radius.md,
        bordered: Bool = true,
        opacity: Double = 1.0,
        scope: AmbrosiaAppearanceScope = .library
    ) -> some View {
        modifier(AmbrosiaCardModifier(radius: radius, bordered: bordered, opacity: opacity, scope: scope))
    }
}

private struct AmbrosiaCardModifier: ViewModifier {
    let radius: CGFloat
    let bordered: Bool
    let opacity: Double
    let scope: AmbrosiaAppearanceScope

    @Bindable private var themeStore = ThemePaletteStore.shared
    @Bindable private var prefs = ReaderPreferences.shared
    @Environment(\.colorScheme) private var systemColorScheme

    private var isDark: Bool {
        _ = prefs.libraryAppearanceMode
        _ = prefs.appearanceMode
        return scope.isDark(systemColorScheme: systemColorScheme)
    }

    private var fillColor: Color {
        themeStore.hasCustomSurface
            ? themeStore.resolvedCardBackground(isDark: isDark)
            : Color(nsColor: .controlBackgroundColor)
    }

    private var borderColor: Color {
        themeStore.hasCustomSurface
            ? themeStore.resolvedHairline(isDark: isDark)
            : Color(nsColor: .separatorColor).opacity(0.4)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(fillColor.opacity(opacity), in: shape)
            .clipShape(shape)
            .overlay {
                if bordered {
                    shape.stroke(borderColor, lineWidth: 1)
                }
            }
    }
}

private struct FilterBarBackgroundModifier: ViewModifier {
    let forcedDark: Bool?
    @Bindable private var themeStore = ThemePaletteStore.shared
    @Bindable private var prefs = ReaderPreferences.shared
    @Environment(\.colorScheme) private var systemColorScheme

    private var isDark: Bool {
        if let forcedDark { return forcedDark }
        _ = prefs.libraryAppearanceMode
        return AmbrosiaAppearanceScope.library.isDark(systemColorScheme: systemColorScheme)
    }

    private var hasSurfacePalette: Bool {
        themeStore.hasCustomSurface
    }

    func body(content: Content) -> some View {
        content
            .background(backgroundLayer)
            .overlay(alignment: .top) {
                if themeStore.filterBarStyle == .glass {
                    Rectangle()
                        .fill(Color.white.opacity(isDark ? 0.14 : 0.6))
                        .frame(height: 1)
                }
            }
            .overlay(alignment: .bottom) {
                if hasSurfacePalette {
                    Rectangle()
                        .fill(themeStore.resolvedHairline(isDark: isDark))
                        .frame(height: 1)
                } else {
                    Divider()
                }
            }
    }

    @ViewBuilder
    private var backgroundLayer: some View {
        switch themeStore.filterBarStyle {
        case .standard:
            if hasSurfacePalette {
                themeStore.resolvedToolbarBackground(isDark: isDark)
            } else {
                Color(nsColor: .windowBackgroundColor)
            }

        case .deep:
            if hasSurfacePalette {
                themeStore.resolvedSidebarBackground(isDark: isDark)
                    .overlay(Color.black.opacity(isDark ? 0.22 : 0.06))
            } else {
                Color(nsColor: .underPageBackgroundColor)
                    .overlay(Color.primary.opacity(isDark ? 0.04 : 0.03))
            }

        case .glass:
            Rectangle()
                .fill(.regularMaterial)
                .overlay {
                    if hasSurfacePalette {
                        themeStore.resolvedToolbarBackground(isDark: isDark).opacity(0.28)
                    }
                }
        }
    }
}

private struct AppAccentTintModifier: ViewModifier {
    let scope: AmbrosiaAppearanceScope
    @Bindable private var themeStore = ThemePaletteStore.shared
    @Bindable private var prefs = ReaderPreferences.shared
    @Environment(\.colorScheme) private var systemColorScheme

    private var isDark: Bool {
        _ = prefs.libraryAppearanceMode
        _ = prefs.appearanceMode
        return scope.isDark(systemColorScheme: systemColorScheme)
    }

    func body(content: Content) -> some View {
        if themeStore.hasCustomSurface || themeStore.appAccentPalette != .default {
            content.tint(themeStore.resolvedAccentColor(isDark: isDark))
        } else {
            content.tint(nil)
        }
    }
}
