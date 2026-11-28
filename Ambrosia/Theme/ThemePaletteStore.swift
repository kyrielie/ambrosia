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

    static let shared = ThemePaletteStore()

    private let userDefaults: UserDefaults

    private enum Keys {
        static let appAccentPalette = "theme.appAccentPalette"
        static let surfacePalette = "theme.surfacePalette"
        static let badgeColorPalette = "theme.badgeColorPalette"
        static let useInsetCards = "theme.useInsetCards"
        static let useDeepFilterBar = "theme.useDeepFilterBar"
        static let readerToolbarStyle = "theme.readerToolbarStyle"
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

    var useDeepFilterBar: Bool {
        didSet {
            guard oldValue != useDeepFilterBar else { return }
            userDefaults.set(useDeepFilterBar, forKey: Keys.useDeepFilterBar)
        }
    }

    var readerToolbarStyle: ReaderToolbarStyle {
        didSet {
            guard oldValue != readerToolbarStyle else { return }
            userDefaults.set(readerToolbarStyle.rawValue, forKey: Keys.readerToolbarStyle)
            NotificationCenter.default.post(name: .readerToolbarStyleDidChange, object: self)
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
        self.useDeepFilterBar = userDefaults.bool(forKey: Keys.useDeepFilterBar)
        if userDefaults.object(forKey: Keys.readerToolbarStyle) != nil {
            self.readerToolbarStyle = ReaderToolbarStyle(
                rawValue: userDefaults.integer(forKey: Keys.readerToolbarStyle)
            ) ?? .default
        } else {
            self.readerToolbarStyle = .default
        }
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

    func resetToDefaults() {
        appAccentPalette = .default
        surfacePalette = .default
        badgeColorPalette = .default
        useInsetCards = false
        useDeepFilterBar = false
        readerToolbarStyle = .default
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
            NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateAccentColor()
                }
            }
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
