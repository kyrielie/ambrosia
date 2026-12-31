import AppIntents
import Foundation

// MARK: - App Group Constants

public enum WidgetAppGroup {
    public static let identifier = "S35M3D45Z9.com.kyrielie.ambrosia"
    public static let snapshotFilename = "widget_snapshot.json"
    public static let literaryClockFilename = "literary_clock.json"

    public static let sentenceCursorKey = "widget.sentenceCursor"
    public static let readLaterCursorKey = "widget.readLaterCursor"
    public static let randomBookCursorKey = "widget.randomBookCursor"
    public static let tagCursorKey = "widget.tagCursor"

    public static func sentenceCursorKey(family: String, slot: Int = 1) -> String {
        let clampedSlot = max(1, min(4, slot))
        return "widget.sentenceCursor.\(family).slot\(clampedSlot)"
    }

    public static func randomBookCursorKey(family: String, slot: Int = 1) -> String {
        let clampedSlot = max(1, min(4, slot))
        if clampedSlot == 1 {
            return "widget.randomBookCursor.\(family)"
        }
        return "widget.randomBookCursor.\(family).slot\(clampedSlot)"
    }

    public static func tagCursorKey(family: String, slot: Int = 1) -> String {
        let clampedSlot = max(1, min(4, slot))
        if clampedSlot == 1 {
            return "widget.tagCursor.\(family)"
        }
        return "widget.tagCursor.\(family).slot\(clampedSlot)"
    }
    public static let defaultStyleKey = "widget.defaultStyle"
    public static let ratingCeilingKey = "widget.ratingCeiling"
    public static let heatmapWeekCount = 16
    public static let heatmapDayCount = heatmapWeekCount * 7

    /// Snapshots sync via `appSupportSnapshotURL` and `WidgetLoopbackServer` (`127.0.0.1:41927`).
    /// App Group container access is intentionally omitted on non-sandboxed builds to avoid macOS 15+ TCC prompts.
    public static var appSupportSnapshotURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Ambrosia", isDirectory: true)
            .appendingPathComponent("widget_snapshot.json")
    }

    public static var perLibraryCacheDirectoryURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Ambrosia", isDirectory: true)
            .appendingPathComponent("widgets", isDirectory: true)
    }

    public static func perLibrarySnapshotURL(for libraryHash: String) -> URL? {
        perLibraryCacheDirectoryURL?.appendingPathComponent("library_\(libraryHash).json")
    }
}

// MARK: - Widget Style & Configuration

public enum WidgetStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case modern
    case ao3
    case glassy
    case vibrant

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .modern:  return "Modern"
        case .ao3:     return "AO3 Classic"
        case .glassy:  return "Glassy"
        case .vibrant: return "Colorful Vibrant"
        }
    }
}

public enum WidgetRotationCadence: String, Codable, CaseIterable, Identifiable, Sendable {
    case hourly
    case every4Hours
    case every12Hours
    case daily
    case manualOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hourly:       return "Every Hour"
        case .every4Hours:  return "Every 4 Hours"
        case .every12Hours: return "Every 12 Hours"
        case .daily:        return "Daily"
        case .manualOnly:   return "Manual Only"
        }
    }

    /// Bucket duration in hours, or `nil` when rotation is manual-only.
    public var intervalHours: Int? {
        switch self {
        case .hourly:       return 1
        case .every4Hours:  return 4
        case .every12Hours: return 12
        case .daily:        return 24
        case .manualOnly:   return nil
        }
    }
}

public enum WidgetSentencePaperStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case matchReader
    case paper
    case sepia
    case charcoal
    case widgetStyle

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .matchReader: return "Match Reader"
        case .paper:       return "Warm Paper"
        case .sepia:       return "Sepia"
        case .charcoal:    return "Charcoal"
        case .widgetStyle: return "Follow Widget Style"
        }
    }
}

public enum WidgetSentenceFontStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case matchReader
    case serif
    case sansSerif
    case georgia
    case palatino
    case monospaced

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .matchReader: return "Match Reader"
        case .serif:       return "Serif"
        case .sansSerif:   return "Sans-Serif"
        case .georgia:     return "Georgia"
        case .palatino:    return "Palatino"
        case .monospaced:  return "Monospaced"
        }
    }
}

public enum WidgetSentenceAlignment: String, Codable, CaseIterable, Identifiable, Sendable {
    case matchReader
    case leading
    case center
    case trailing

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .matchReader: return "Match Reader"
        case .leading:     return "Left"
        case .center:      return "Center"
        case .trailing:    return "Right"
        }
    }
}

public enum WidgetSentenceTextSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact
    case standard
    case large

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact:  return "Compact"
        case .standard: return "Standard"
        case .large:    return "Large"
        }
    }

    public var scaleFactor: Double {
        switch self {
        case .compact:  return 0.90
        case .standard: return 1.00
        case .large:    return 1.14
        }
    }
}

public enum WidgetStyleOption: String, AppEnum, Sendable {
    case appDefault
    case modern
    case ao3
    case glassy
    case vibrant

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Widget Style"
    public static let caseDisplayRepresentations: [WidgetStyleOption: DisplayRepresentation] = [
        .appDefault: "App Default",
        .modern: "Modern",
        .ao3: "AO3 Classic",
        .glassy: "Glassy",
        .vibrant: "Colorful Vibrant"
    ]

    public func resolved(defaultStyle: WidgetStyle) -> WidgetStyle {
        switch self {
        case .appDefault: return defaultStyle
        case .modern:     return .modern
        case .ao3:        return .ao3
        case .glassy:     return .glassy
        case .vibrant:    return .vibrant
        }
    }
}

public enum ReadLaterLengthBucket: String, Codable, CaseIterable, AppEnum, Sendable {
    case any
    case quick
    case evening
    case longfic

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Work Length"
    public static let caseDisplayRepresentations: [ReadLaterLengthBucket: DisplayRepresentation] = [
        .any: "Any Length",
        .quick: "Quick (< 10k)",
        .evening: "Evening (10k–40k)",
        .longfic: "Longfic (40k+)"
    ]

    public func matches(wordCount: Int) -> Bool {
        switch self {
        case .any:     return true
        case .quick:   return wordCount > 0 && wordCount < 10_000
        case .evening: return wordCount >= 10_000 && wordCount <= 40_000
        case .longfic: return wordCount > 40_000
        }
    }
}

public enum ReadingInsightStyle: String, Codable, CaseIterable, AppEnum, Sendable {
    case goalAndHeatmap
    case topFandoms
    case topShips
    case monthlyVolume
    case fullDashboard

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Insight View"
    public static let caseDisplayRepresentations: [ReadingInsightStyle: DisplayRepresentation] = [
        .goalAndHeatmap: "Goal & Heatmap",
        .topFandoms: "Top Fandoms",
        .topShips: "Top Pairings",
        .monthlyVolume: "Monthly Volume",
        .fullDashboard: "Full Dashboard"
    ]
}

public enum WidgetSentenceSlot: Int, Codable, CaseIterable, AppEnum, Sendable {
    case slot1 = 1
    case slot2 = 2
    case slot3 = 3
    case slot4 = 4

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Quote Slot"
    public static let caseDisplayRepresentations: [WidgetSentenceSlot: DisplayRepresentation] = [
        .slot1: "Slot 1",
        .slot2: "Slot 2",
        .slot3: "Slot 3",
        .slot4: "Slot 4"
    ]
}

public enum WidgetTagRole: String, Codable, Equatable, Sendable {
    case fandom
    case relationship
    case character
    case freeform
}

public struct WidgetStyledTag: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(role.rawValue)-\(label.lowercased())" }
    public let label: String
    public let role: WidgetTagRole

    public init(label: String, role: WidgetTagRole) {
        self.label = label
        self.role = role
    }
}

// MARK: - Rating Ceiling

public enum WidgetRatingCeiling: String, Codable, CaseIterable, Identifiable, Sendable {
    case general = "General Audiences"
    case teenAndUp = "Teen And Up Audiences"
    case mature = "Mature"
    case explicit = "Explicit"

    public var id: String { rawValue }

    public var displayName: String { rawValue }

    public func allows(ratingRawValue: String?) -> Bool {
        guard let raw = ratingRawValue, !raw.isEmpty else { return true }
        let ratingLevel: Int
        switch raw {
        case "General Audiences": ratingLevel = 1
        case "Teen And Up Audiences": ratingLevel = 2
        case "Mature": ratingLevel = 3
        case "Explicit": ratingLevel = 4
        default: return true
        }
        return ratingLevel <= level
    }

    public var level: Int {
        switch self {
        case .general:   return 1
        case .teenAndUp: return 2
        case .mature:    return 3
        case .explicit:  return 4
        }
    }
}
