import SwiftUI
import AppKit

extension NSColor {
    /// Converts the color into sRGB and returns an uppercase `#RRGGBB` hex string
    /// with rounded (not truncated) 8-bit channels.
    var sRGBHexString: String? {
        guard let srgb = usingColorSpace(.sRGB) else { return nil }
        let red = max(0, min(255, Int((srgb.redComponent * 255.0).rounded())))
        let green = max(0, min(255, Int((srgb.greenComponent * 255.0).rounded())))
        let blue = max(0, min(255, Int((srgb.blueComponent * 255.0).rounded())))
        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}

extension Color {
    init?(hex: String) {
        var normalized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("#") { normalized = String(normalized.dropFirst()) }
        if normalized.count == 3 { normalized = normalized.map { "\($0)\($0)" }.joined() }
        guard normalized.count == 6, let value = UInt64(normalized, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }

    var hexString: String? {
        NSColor(self).sRGBHexString
    }
}
