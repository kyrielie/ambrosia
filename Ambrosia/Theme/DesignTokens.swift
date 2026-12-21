// SPDX-License-Identifier: GPL-3.0-only
import CoreGraphics

/// Shared UI layout tokens for Ambrosia's macOS views.
enum DesignTokens {
    enum Radius {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let lg: CGFloat = 12
        static let xl: CGFloat = 16
    }

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
    }

    enum Control {
        static let rowActionButtonSize: CGFloat = 24
    }
}
