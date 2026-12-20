// SPDX-License-Identifier: GPL-3.0-only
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

    static let shared = ThemePaletteStore(
        userDefaults: AppEnvironment.isRunningTests
            ? (UserDefaults(suiteName: "com.ambrosia.test-theme-palette-store") ?? .standard)
            : .standard
    )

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
            NotificationCenter.default.post(name: .surfacePaletteDidChange, object: self)
        }
    }

    var badgeColorPalette: BadgeColorPalette {
        didSet {
            guard oldValue != badgeColorPalette else { return }
            userDefaults.set(badgeColorPalette.rawValue, forKey: Keys.badgeColorPalette)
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

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults

        if userDefaults.object(forKey: Keys.appAccentPalette) != nil {
            self.appAccentPalette = AppAccentPalette(
                rawValue: userDefaults.integer(forKey: Keys.appAccentPalette)
            ) ?? .default
        } else {
            self.appAccentPalette = .default
        }

        if userDefaults.object(forKey: Keys.surfacePalette) != nil {
            self.surfacePalette = SurfacePalette(
                rawValue: userDefaults.integer(forKey: Keys.surfacePalette)
            ) ?? .default
        } else {
            self.surfacePalette = .default
        }

        if userDefaults.object(forKey: Keys.badgeColorPalette) != nil {
            self.badgeColorPalette = BadgeColorPalette(
                rawValue: userDefaults.integer(forKey: Keys.badgeColorPalette)
            ) ?? .default
        } else {
            self.badgeColorPalette = .default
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

    // MARK: - Resolved Surface Colors

    func resolvedSurfaceHexSet(isDark: Bool) -> SurfacePalette.HexSet? {
        surfacePalette.hexSet(isDark: isDark)
    }

    func resolvedWindowBackground(isDark: Bool) -> Color {
        if let hex = resolvedSurfaceHexSet(isDark: isDark)?.windowBackground,
           let color = Color(hex: hex) {
            return color
        }
        return Color(nsColor: .windowBackgroundColor)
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
        useInsetCards = false
        filterBarStyle = .standard
        userDefaults.removeObject(forKey: Keys.useDeepFilterBar)
        readerToolbarStyle = .default
        tintLibraryTitlebar = false
        showCardBorder = true
        rowDensity = .comfortable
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

    @Bindable private var themeStore = ThemePaletteStore.shared
    @Bindable private var prefs = ReaderPreferences.shared
    @Environment(\.colorScheme) private var systemColorScheme

    private var isDark: Bool {
        switch prefs.libraryAppearanceMode {
        case .system: return systemColorScheme == .dark
        case .light:  return false
        case .dark:   return true
        }
    }

    private var resolvedColor: Color {
        guard themeStore.surfacePalette != .default else {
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

extension View {
    func surfaceBackground(
        _ role: SurfacePaletteRole,
        fallback: Color = Color(nsColor: .windowBackgroundColor),
        opacity: Double = 1.0
    ) -> some View {
        modifier(SurfaceBackgroundModifier(role: role, fallback: fallback, opacity: opacity))
    }

    func appAccentTint() -> some View {
        modifier(AppAccentTintModifier())
    }

    func filterBarBackground(forcedDark: Bool? = nil) -> some View {
        modifier(FilterBarBackgroundModifier(forcedDark: forcedDark))
    }
}

private struct FilterBarBackgroundModifier: ViewModifier {
    let forcedDark: Bool?
    @Bindable private var themeStore = ThemePaletteStore.shared
    @Bindable private var prefs = ReaderPreferences.shared
    @Environment(\.colorScheme) private var systemColorScheme

    private var isDark: Bool {
        if let forcedDark { return forcedDark }
        switch prefs.libraryAppearanceMode {
        case .system: return systemColorScheme == .dark
        case .light:  return false
        case .dark:   return true
        }
    }

    private var hasSurfacePalette: Bool {
        themeStore.surfacePalette != .default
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
    @Bindable private var themeStore = ThemePaletteStore.shared

    func body(content: Content) -> some View {
        content.tint(themeStore.appAccentPalette == .default ? nil : themeStore.appAccentPalette.primaryColor)
    }
}

/// Indeterminate horizontal progress bar for AppKit toolbars that tracks
/// `ThemePaletteStore.shared.appAccentPalette` (and OS accent changes when `.default`).
@MainActor
final class AccentIndeterminateBarView: NSView {
    private let thumbLayer = CALayer()
    private var isAnimating = false
    nonisolated(unsafe) private var observerTokens: [NSObjectProtocol] = []

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayers()
    }

    private func setupLayers() {
        wantsLayer = true
        layer?.cornerRadius = 2
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor

        thumbLayer.cornerRadius = 2
        layer?.addSublayer(thumbLayer)
        updateAccentColor()

        for name in [Notification.Name.appAccentDidChange, NSColor.systemColorsDidChangeNotification] {
            let token = NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateAccentColor()
                }
            }
            observerTokens.append(token)
        }
    }

    override func layout() {
        super.layout()
        let barHeight = max(3, bounds.height)
        layer?.cornerRadius = barHeight / 2
        thumbLayer.cornerRadius = barHeight / 2
        if isAnimating {
            restartAnimation()
        } else {
            thumbLayer.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.35, height: barHeight)
        }
    }

    func startAnimation(_ sender: Any?) {
        guard !isAnimating else { return }
        isAnimating = true
        restartAnimation()
    }

    func stopAnimation(_ sender: Any?) {
        isAnimating = false
        thumbLayer.removeAnimation(forKey: "slide")
    }

    private func updateAccentColor() {
        thumbLayer.backgroundColor = ThemePaletteStore.shared.appAccentPalette.nsPrimaryColor.cgColor
    }

    private func restartAnimation() {
        thumbLayer.removeAnimation(forKey: "slide")
        let width = bounds.width > 0 ? bounds.width : 120
        let height = bounds.height > 0 ? bounds.height : 4
        let thumbWidth = width * 0.35
        thumbLayer.frame = CGRect(x: -thumbWidth, y: 0, width: thumbWidth, height: height)

        let anim = CABasicAnimation(keyPath: "position.x")
        anim.fromValue = -thumbWidth / 2
        anim.toValue = width + thumbWidth / 2
        anim.duration = 1.0
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        thumbLayer.add(anim, forKey: "slide")
    }
}
