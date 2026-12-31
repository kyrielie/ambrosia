// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI

// MARK: - LibraryColorMode

/// Controls how the library background and text colours are determined.
enum LibraryColorMode: String, CaseIterable, Identifiable {
    case systemDefault  // NSColor.windowBackgroundColor / SurfacePalette (default)
    case custom         // user picks separate light/dark colour pairs

    var id: String { rawValue }
    var label: String {
        switch self {
        case .systemDefault: return "Surface Palette"
        case .custom:        return "Custom"
        }
    }
}

// MARK: - LibraryAppearanceMode

/// Whether the library follows the system appearance or is locked to light/dark.
enum LibraryAppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "Follow System"
        case .light:  return "Always Light"
        case .dark:   return "Always Dark"
        }
    }
}

// MARK: - PreferredReaderOption

/// The reader application used to open EPUB books.
enum PreferredReaderOption: String, CaseIterable, Identifiable {
    case inbuilt
    case systemDefault
    case customApp

    var id: String { rawValue }
    var label: String {
        switch self {
        case .inbuilt:       return "Inbuilt Ambrosia Reader"
        case .systemDefault: return "System Default Application"
        case .customApp:     return "Custom Application…"
        }
    }
}

// MARK: - AO3WorkLayoutOrder

/// The order in which AO3 metadata (tags/preface), title, author, and summary/notes are presented.
enum AO3WorkLayoutOrder: String, CaseIterable, Identifiable {
    case ao3Web
    case titleFirst
    case ao3EPUB

    var id: String { rawValue }
    var label: String {
        switch self {
        case .ao3Web: return "Tags Before Title (AO3 Web Order)"
        case .titleFirst: return "Title First (Title, Tags, Summary)"
        case .ao3EPUB: return "AO3 EPUB Order (Title, Link, Tags, Title)"
        }
    }
}

// MARK: - ThemeTextAlignment

public enum ThemeTextAlignment: String, Codable, CaseIterable, Identifiable, Sendable {
    case book
    case left
    case justify

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .book: return "Book Default"
        case .left: return "Left"
        case .justify: return "Justified"
        }
    }
    public var cssValue: String {
        switch self {
        case .book: return "inherit"
        case .left: return "left"
        case .justify: return "justify"
        }
    }
}

// MARK: - ParagraphIndentMode

public enum ParagraphIndentMode: String, Codable, CaseIterable, Identifiable {
    case bookDefault = "default"
    case none = "none"
    case indented = "indented"

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .bookDefault: return "Book Default"
        case .none: return "None (0em)"
        case .indented: return "Indented"
        }
    }
}

// MARK: - LibraryColorScheme

/// The colour pair applied to the library background and text.
struct LibraryColorScheme: Equatable {
    var backgroundColor: String   // "#RRGGBB"
    var textColor: String
}

// MARK: - PreferenceChangeKind

/// Distinguishes preference changes that can be applied to an already-loaded
/// reader document by mutating CSS variables in place (`.cosmetic`) from ones
/// that require a full `reloadHTML()`/`loadSpineItem(...)` (`.structural`).
/// `keyBindings` and `contextMenu` are read by neither `css(paginated:)` nor
/// any reload path, so they intentionally send neither case.
enum PreferenceChangeKind: Equatable {
    case cosmetic
    case structural
}
