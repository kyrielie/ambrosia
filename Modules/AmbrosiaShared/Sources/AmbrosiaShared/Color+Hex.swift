import SwiftUI
import AppKit

/// Shared `#RGB` and `#RRGGBB` hex color parser.
public enum HexColorParser {
    public static func rgb(from hex: String) -> (r: Double, g: Double, b: Double)? {
        var normalized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("#") { normalized = String(normalized.dropFirst()) }
        if normalized.count == 3 { normalized = normalized.map { "\($0)\($0)" }.joined() }
        guard normalized.count == 6, let value = UInt64(normalized, radix: 16) else { return nil }
        return (
            r: Double((value >> 16) & 0xFF) / 255.0,
            g: Double((value >> 8) & 0xFF) / 255.0,
            b: Double(value & 0xFF) / 255.0
        )
    }
}

public extension NSColor {
    convenience init?(hex: String) {
        guard let rgb = HexColorParser.rgb(from: hex) else { return nil }
        self.init(red: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: 1)
    }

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

public extension Color {
    init?(hex: String) {
        guard let rgb = HexColorParser.rgb(from: hex) else { return nil }
        self.init(red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    var hexString: String? {
        NSColor(self).sRGBHexString
    }
}
