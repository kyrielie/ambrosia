// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import SwiftUI
import WidgetKit

private struct WidgetStyleKey: EnvironmentKey {
    static let defaultValue: WidgetStyle = .modern
}

private struct WidgetThemeSnapshotKey: EnvironmentKey {
    static let defaultValue: WidgetThemeSnapshot = .defaultTheme
}

extension EnvironmentValues {
    var widgetStyle: WidgetStyle {
        get { self[WidgetStyleKey.self] }
        set { self[WidgetStyleKey.self] = newValue }
    }

    var widgetThemeSnapshot: WidgetThemeSnapshot {
        get { self[WidgetThemeSnapshotKey.self] }
        set { self[WidgetThemeSnapshotKey.self] = newValue }
    }
}

extension WidgetRenderingMode {
    var paletteRenderMode: WidgetRenderModeKind {
        if self == .fullColor { return .fullColor }
        if self == .accented { return .accented }
        return .vibrant
    }
}
