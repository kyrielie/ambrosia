// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Computes cosmetic CSS variable injection scripts and tracks layout geometry
/// changes so theme/color updates avoid unnecessary full web-view reloads.
enum ReaderStyleInjector {

    @MainActor
    static func geometryKey(for prefs: ReaderPreferences) -> String {
        [
            prefs.fontFamily,
            "\(prefs.fontSize)",
            "\(prefs.lineHeight)",
            "\(prefs.paragraphSpacing)",
            "\(prefs.paddingH)",
            "\(prefs.paddingV)",
            "\(prefs.maxWidth)",
            prefs.paragraphIndent.map { String($0) } ?? "nil",
            prefs.textAlignment.rawValue
        ].joined(separator: "|")
    }

    static func makeCosmeticCSSUpdateScript(
        declarations: String,
        geometryChanged: Bool
    ) -> String? {
        guard let data = try? JSONEncoder().encode(declarations),
              let jsStringLiteral = String(data: data, encoding: .utf8) else { return nil }
        let refreshJS = geometryChanged
            ? """
            if (window.ambrosiaRefreshColumnCount) { window.ambrosiaRefreshColumnCount(); }
            if (window.ambrosiaInvalidateSectionCache) { window.ambrosiaInvalidateSectionCache(); }
            """
            : ""
        return """
        (function() {
            var style = document.getElementById('ambrosia-vars');
            if (!style) {
                style = document.createElement('style');
                style.id = 'ambrosia-vars';
                document.head.appendChild(style);
            }
            style.textContent = ':root {' + \(jsStringLiteral) + '}';
            \(refreshJS)
        })();
        """
    }
}
