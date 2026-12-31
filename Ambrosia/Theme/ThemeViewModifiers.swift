// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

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

    private var hasCustomSurface: Bool {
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
                if hasCustomSurface {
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
            if hasCustomSurface {
                themeStore.resolvedToolbarBackground(isDark: isDark)
            } else {
                Color(nsColor: .windowBackgroundColor)
            }

        case .deep:
            if hasCustomSurface {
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
                    if hasCustomSurface {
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
