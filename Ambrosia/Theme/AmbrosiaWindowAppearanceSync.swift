// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Observation
import SwiftUI

enum AmbrosiaAppearanceScope {
    case library
    case reader

    @MainActor
    var resolvedNSAppearance: NSAppearance? {
        switch self {
        case .library: return ReaderPreferences.shared.resolvedLibraryNSAppearance
        case .reader:  return ReaderPreferences.shared.resolvedReaderNSAppearance
        }
    }

    @MainActor
    var resolvedColorScheme: ColorScheme? {
        switch self {
        case .library: return ReaderPreferences.shared.resolvedLibraryColorScheme
        case .reader:  return ReaderPreferences.shared.resolvedReaderColorScheme
        }
    }

    @MainActor
    func isDark(systemColorScheme: ColorScheme) -> Bool {
        switch self {
        case .library:
            switch ReaderPreferences.shared.libraryAppearanceMode {
            case .system: return systemColorScheme == .dark
            case .light:  return false
            case .dark:   return true
            }
        case .reader:
            switch ReaderPreferences.shared.appearanceMode {
            case .system: return systemColorScheme == .dark
            case .light:  return false
            case .dark:   return true
            }
        }
    }

    @MainActor
    func isDark(for window: NSWindow?) -> Bool {
        let isSystemDark = {
            let appearance = window?.effectiveAppearance ?? NSApp?.effectiveAppearance
            return appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        switch self {
        case .library:
            switch ReaderPreferences.shared.libraryAppearanceMode {
            case .light:  return false
            case .dark:   return true
            case .system: return isSystemDark()
            }
        case .reader:
            switch ReaderPreferences.shared.appearanceMode {
            case .light:  return false
            case .dark:   return true
            case .system: return isSystemDark()
            }
        }
    }
}

/// Live AppKit window appearance and OKLCH surface background synchronizer.
/// Keeps any NSWindow or NSPanel in sync with system dark/light mode changes
/// as well as live appearance and surface palette edits in Settings.
@MainActor
final class AmbrosiaWindowAppearanceSync {
    private weak var window: NSWindow?
    private let scope: AmbrosiaAppearanceScope
    private let applyWindowBackground: Bool
    private let observerBag = AppKitObserverBag()
    private var isStopped = false

    init(
        window: NSWindow,
        scope: AmbrosiaAppearanceScope = .library,
        applyWindowBackground: Bool = true
    ) {
        self.window = window
        self.scope = scope
        self.applyWindowBackground = applyWindowBackground
        apply()
        observeSettings()
        if let app = NSApp {
            observerBag.addKVO(app.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.apply()
                }
            })
        }
    }

    func stop() {
        isStopped = true
        observerBag.removeAll()
    }

    func apply() {
        guard !isStopped, let window else { return }
        window.appearance = scope.resolvedNSAppearance
        if applyWindowBackground {
            let isDark = scope.isDark(for: window)
            window.backgroundColor = ThemePaletteStore.shared.resolvedNSWindowBackground(isDark: isDark)
        }
    }

    private func observeSettings() {
        guard !isStopped, window != nil else { return }
        withObservationTracking {
            let prefs = ReaderPreferences.shared
            switch scope {
            case .library: _ = prefs.libraryAppearanceMode
            case .reader:  _ = prefs.appearanceMode
            }
            let store = ThemePaletteStore.shared
            _ = store.seedHue
            _ = store.tintStrength
            _ = store.accentHarmony
            _ = store.surfacePalette
            _ = store.appAccentPalette
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isStopped, self.window != nil else { return }
                self.apply()
                self.observeSettings()
            }
        }
    }
}
