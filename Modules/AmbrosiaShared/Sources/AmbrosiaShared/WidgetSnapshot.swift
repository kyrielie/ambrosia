// swiftlint:disable file_length
// SPDX-License-Identifier: GPL-3.0-only
import AppIntents
import Foundation
import os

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

// MARK: - Snapshot Models

public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let generatedAt: Date
    public let libraryHash: String
    public let libraryName: String

    public let theme: WidgetThemeSnapshot
    public let today: WidgetTodayStats
    public let currentlyReading: [WidgetWorkItem]
    public let insights: WidgetInsightsSnapshot
    public let sentences: [WidgetSentenceItem]
    public let readLaterPool: [WidgetWorkItem]
    public let nextInSeries: [WidgetSeriesItem]
    public let freeformTags: [WidgetTagItem]
    public let anniversaryWorksByMonthDay: [String: [WidgetWorkItem]]

    public init(
        schemaVersion: Int = 1,
        generatedAt: Date = Date(),
        libraryHash: String,
        libraryName: String,
        theme: WidgetThemeSnapshot,
        today: WidgetTodayStats,
        currentlyReading: [WidgetWorkItem],
        insights: WidgetInsightsSnapshot,
        sentences: [WidgetSentenceItem],
        readLaterPool: [WidgetWorkItem],
        nextInSeries: [WidgetSeriesItem] = [],
        freeformTags: [WidgetTagItem] = [],
        anniversaryWorksByMonthDay: [String: [WidgetWorkItem]] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.libraryHash = libraryHash
        self.libraryName = libraryName
        self.theme = theme
        self.today = today
        self.currentlyReading = currentlyReading
        self.insights = insights
        self.sentences = sentences
        self.readLaterPool = readLaterPool
        self.nextInSeries = nextInSeries
        self.freeformTags = freeformTags
        self.anniversaryWorksByMonthDay = anniversaryWorksByMonthDay
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, generatedAt, libraryHash, libraryName
        case theme, today, currentlyReading, insights
        case sentences, readLaterPool, nextInSeries
        case freeformTags, anniversaryWorksByMonthDay
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        libraryHash = try container.decode(String.self, forKey: .libraryHash)
        libraryName = try container.decode(String.self, forKey: .libraryName)
        theme = try container.decode(WidgetThemeSnapshot.self, forKey: .theme)
        today = try container.decode(WidgetTodayStats.self, forKey: .today)
        currentlyReading = try container.decode([WidgetWorkItem].self, forKey: .currentlyReading)
        insights = try container.decode(WidgetInsightsSnapshot.self, forKey: .insights)
        sentences = try container.decode([WidgetSentenceItem].self, forKey: .sentences)
        readLaterPool = try container.decode([WidgetWorkItem].self, forKey: .readLaterPool)
        nextInSeries = try container.decodeIfPresent([WidgetSeriesItem].self, forKey: .nextInSeries) ?? []
        freeformTags = try container.decodeIfPresent([WidgetTagItem].self, forKey: .freeformTags) ?? []
        anniversaryWorksByMonthDay = try container.decodeIfPresent([String: [WidgetWorkItem]].self, forKey: .anniversaryWorksByMonthDay) ?? [:]
    }

    public static let placeholder = WidgetSnapshot(
        schemaVersion: 1,
        generatedAt: Date(timeIntervalSince1970: 0),
        libraryHash: "sample",
        libraryName: "My Library",
        theme: .defaultTheme,
        today: WidgetTodayStats(
            activeMinutes: 42,
            wordsRead: 12_400,
            currentStreakDays: 7,
            goalCompleted: 14,
            goalTarget: 24
        ),
        currentlyReading: [
            WidgetWorkItem(
                calibreID: 1,
                libraryHash: "sample",
                title: "The Stars Between Chapters",
                author: "A. Author",
                primaryFandom: "Original Work",
                wordCount: 38_500,
                readPercent: 64,
                lastOpenedDate: Date(timeIntervalSince1970: 1_700_000_000),
                rating: "T",
                category: "Gen",
                hasArchiveWarning: false,
                isComplete: true,
                tags: ["Slow Burn", "Found Family"]
            )
        ],
        insights: WidgetInsightsSnapshot(
            wordsPerHour: 15_000,
            heatmapDays: [],
            topFandoms: [WidgetFandomStat(name: "Original Work", words: 42_000, works: 4)],
            topRelationships: [WidgetRelationshipStat(name: "A / B", words: 28_000, works: 3, isRomantic: true)],
            monthlyWords: []
        ),
        sentences: [
            WidgetSentenceItem(
                id: "placeholder-1",
                calibreID: 1,
                libraryHash: "sample",
                title: "The Stars Between Chapters",
                author: "A. Author",
                sentence: "She turned the page and realized the margin note had been written in her own hand.",
                highlightStartUTF16: 35,
                highlightLengthUTF16: 39,
                colorKey: "yellow",
                annotationID: nil,
                offsetUTF16: 0
            )
        ],
        readLaterPool: [
            WidgetWorkItem(
                calibreID: 2,
                libraryHash: "sample",
                title: "Lanterns on the Pier",
                author: "B. Writer",
                primaryFandom: "Original Work",
                wordCount: 8_400,
                readPercent: 0,
                lastOpenedDate: nil,
                rating: "G",
                category: "F/F",
                hasArchiveWarning: false,
                isComplete: true,
                tags: ["Cozy", "Short Fic"]
            )
        ],
        nextInSeries: []
    )
}

public struct WidgetThemeSnapshot: Codable, Equatable, Sendable {
    public let surfaceLightHex: String
    public let surfaceDarkHex: String
    public let accentPrimaryHex: String
    public let accentSecondaryHex: String
    public let romanticBarHex: String
    public let platonicBarHex: String

    public let readerBgLightHex: String
    public let readerBgDarkHex: String
    public let readerFgLightHex: String
    public let readerFgDarkHex: String
    public let readerFontFamily: String
    public let readerTextAlignment: String

    public let highlightColors: [String: String]
    public let highlightColorsDark: [String: String]
    public let defaultWidgetStyle: WidgetStyle
    public let vibrantPaletteKey: String
    public let badgeRoleHexes: [String: String]
    public let badgeRoleHexesDark: [String: String]
    public let badgeStyleIsTinted: Bool
    public let badgePillStyleRaw: Int
    public let rotationCadence: WidgetRotationCadence
    public let sentencePaperStyle: WidgetSentencePaperStyle
    public let sentenceFontStyle: WidgetSentenceFontStyle
    public let sentenceAlignment: WidgetSentenceAlignment
    public let sentenceTextSize: WidgetSentenceTextSize
    public let likedHex: String
    public let readLaterHex: String
    public let refreshNonce: Int

    public static let defaultLikedHex = "#E11D48"
    public static let defaultReadLaterHex = "#EAB308"

    public static let defaultBadgeRoleHexes: [String: String] = [
        "fandom": "#AF52DE",
        "relationship": "#FF2D55",
        "character": "#30B0C7",
        "freeform": "#8E8E93"
    ]

    public init(
        surfaceLightHex: String,
        surfaceDarkHex: String,
        accentPrimaryHex: String,
        accentSecondaryHex: String,
        romanticBarHex: String,
        platonicBarHex: String,
        readerBgLightHex: String,
        readerBgDarkHex: String,
        readerFgLightHex: String,
        readerFgDarkHex: String,
        readerFontFamily: String,
        readerTextAlignment: String,
        highlightColors: [String: String],
        highlightColorsDark: [String: String]? = nil,
        defaultWidgetStyle: WidgetStyle = .modern,
        vibrantPaletteKey: String = "default",
        badgeRoleHexes: [String: String] = WidgetThemeSnapshot.defaultBadgeRoleHexes,
        badgeRoleHexesDark: [String: String]? = nil,
        badgeStyleIsTinted: Bool = true,
        badgePillStyleRaw: Int = 2,
        rotationCadence: WidgetRotationCadence = .daily,
        sentencePaperStyle: WidgetSentencePaperStyle = .matchReader,
        sentenceFontStyle: WidgetSentenceFontStyle = .matchReader,
        sentenceAlignment: WidgetSentenceAlignment = .matchReader,
        sentenceTextSize: WidgetSentenceTextSize = .standard,
        likedHex: String = WidgetThemeSnapshot.defaultLikedHex,
        readLaterHex: String = WidgetThemeSnapshot.defaultReadLaterHex,
        refreshNonce: Int = 0
    ) {
        self.surfaceLightHex = surfaceLightHex
        self.surfaceDarkHex = surfaceDarkHex
        self.accentPrimaryHex = accentPrimaryHex
        self.accentSecondaryHex = accentSecondaryHex
        self.romanticBarHex = romanticBarHex
        self.platonicBarHex = platonicBarHex
        self.readerBgLightHex = readerBgLightHex
        self.readerBgDarkHex = readerBgDarkHex
        self.readerFgLightHex = readerFgLightHex
        self.readerFgDarkHex = readerFgDarkHex
        self.readerFontFamily = readerFontFamily
        self.readerTextAlignment = readerTextAlignment
        self.highlightColors = highlightColors
        self.highlightColorsDark = highlightColorsDark ?? highlightColors
        self.defaultWidgetStyle = defaultWidgetStyle
        self.vibrantPaletteKey = vibrantPaletteKey
        self.badgeRoleHexes = badgeRoleHexes
        self.badgeRoleHexesDark = badgeRoleHexesDark ?? badgeRoleHexes
        self.badgeStyleIsTinted = badgeStyleIsTinted
        self.badgePillStyleRaw = badgePillStyleRaw
        self.rotationCadence = rotationCadence
        self.sentencePaperStyle = sentencePaperStyle
        self.sentenceFontStyle = sentenceFontStyle
        self.sentenceAlignment = sentenceAlignment
        self.sentenceTextSize = sentenceTextSize
        self.likedHex = likedHex
        self.readLaterHex = readLaterHex
        self.refreshNonce = refreshNonce
    }

    enum CodingKeys: String, CodingKey {
        case surfaceLightHex, surfaceDarkHex, accentPrimaryHex, accentSecondaryHex
        case romanticBarHex, platonicBarHex
        case readerBgLightHex, readerBgDarkHex, readerFgLightHex, readerFgDarkHex
        case readerFontFamily, readerTextAlignment, highlightColors, highlightColorsDark
        case defaultWidgetStyle, vibrantPaletteKey, badgeRoleHexes, badgeRoleHexesDark, badgeStyleIsTinted, badgePillStyleRaw
        case rotationCadence, sentencePaperStyle, sentenceFontStyle, sentenceAlignment, sentenceTextSize
        case likedHex, readLaterHex, refreshNonce
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        surfaceLightHex = try container.decode(String.self, forKey: .surfaceLightHex)
        surfaceDarkHex = try container.decode(String.self, forKey: .surfaceDarkHex)
        accentPrimaryHex = try container.decode(String.self, forKey: .accentPrimaryHex)
        accentSecondaryHex = try container.decode(String.self, forKey: .accentSecondaryHex)
        romanticBarHex = try container.decode(String.self, forKey: .romanticBarHex)
        platonicBarHex = try container.decode(String.self, forKey: .platonicBarHex)
        readerBgLightHex = try container.decode(String.self, forKey: .readerBgLightHex)
        readerBgDarkHex = try container.decode(String.self, forKey: .readerBgDarkHex)
        readerFgLightHex = try container.decode(String.self, forKey: .readerFgLightHex)
        readerFgDarkHex = try container.decode(String.self, forKey: .readerFgDarkHex)
        readerFontFamily = try container.decode(String.self, forKey: .readerFontFamily)
        readerTextAlignment = try container.decode(String.self, forKey: .readerTextAlignment)
        highlightColors = try container.decode([String: String].self, forKey: .highlightColors)
        highlightColorsDark = try container.decodeIfPresent([String: String].self, forKey: .highlightColorsDark) ?? highlightColors
        defaultWidgetStyle = try container.decodeIfPresent(WidgetStyle.self, forKey: .defaultWidgetStyle) ?? .modern
        vibrantPaletteKey = try container.decodeIfPresent(String.self, forKey: .vibrantPaletteKey) ?? "default"
        badgeRoleHexes = try container.decodeIfPresent([String: String].self, forKey: .badgeRoleHexes) ?? Self.defaultBadgeRoleHexes
        badgeRoleHexesDark = try container.decodeIfPresent([String: String].self, forKey: .badgeRoleHexesDark) ?? badgeRoleHexes
        badgeStyleIsTinted = try container.decodeIfPresent(Bool.self, forKey: .badgeStyleIsTinted) ?? true
        let decodedPillStyle = try container.decodeIfPresent(Int.self, forKey: .badgePillStyleRaw) ?? 2
        badgePillStyleRaw = (decodedPillStyle == 0 || decodedPillStyle == 2 || decodedPillStyle == 3) ? decodedPillStyle : 2
        rotationCadence = try container.decodeIfPresent(WidgetRotationCadence.self, forKey: .rotationCadence) ?? .daily
        sentencePaperStyle = try container.decodeIfPresent(WidgetSentencePaperStyle.self, forKey: .sentencePaperStyle) ?? .matchReader
        sentenceFontStyle = try container.decodeIfPresent(WidgetSentenceFontStyle.self, forKey: .sentenceFontStyle) ?? .matchReader
        sentenceAlignment = try container.decodeIfPresent(WidgetSentenceAlignment.self, forKey: .sentenceAlignment) ?? .matchReader
        sentenceTextSize = try container.decodeIfPresent(WidgetSentenceTextSize.self, forKey: .sentenceTextSize) ?? .standard
        likedHex = try container.decodeIfPresent(String.self, forKey: .likedHex) ?? Self.defaultLikedHex
        readLaterHex = try container.decodeIfPresent(String.self, forKey: .readLaterHex) ?? Self.defaultReadLaterHex
        refreshNonce = try container.decodeIfPresent(Int.self, forKey: .refreshNonce) ?? 0
    }

    public static let defaultTheme = WidgetThemeSnapshot(
        surfaceLightHex: "#FFFFFF",
        surfaceDarkHex: "#242426",
        accentPrimaryHex: "#2F6690",
        accentSecondaryHex: "#7EC8E3",
        romanticBarHex: "#EC4899",
        platonicBarHex: "#3B82F6",
        readerBgLightHex: "#FFFDF6",
        readerBgDarkHex: "#242426",
        readerFgLightHex: "#1A1A1A",
        readerFgDarkHex: "#E8E0D4",
        readerFontFamily: "Iowan Old Style",
        readerTextAlignment: "left",
        highlightColors: [
            "yellow": "#FFCC00",
            "red": "#FF3B30",
            "green": "#34C759",
            "blue": "#007AFF",
            "purple": "#AF52DE"
        ],
        defaultWidgetStyle: .modern,
        vibrantPaletteKey: "ocean"
    )
}

public struct WidgetTodayStats: Codable, Equatable, Sendable {
    public let activeMinutes: Int
    public let wordsRead: Int
    public let currentStreakDays: Int
    public let goalCompleted: Int
    public let goalTarget: Int

    public init(
        activeMinutes: Int,
        wordsRead: Int,
        currentStreakDays: Int,
        goalCompleted: Int,
        goalTarget: Int
    ) {
        self.activeMinutes = activeMinutes
        self.wordsRead = wordsRead
        self.currentStreakDays = currentStreakDays
        self.goalCompleted = goalCompleted
        self.goalTarget = goalTarget
    }
}

public struct WidgetWorkItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(libraryHash)-\(calibreID)" }
    public let calibreID: Int
    public let libraryHash: String
    public let title: String
    public let author: String
    public let primaryFandom: String
    public let wordCount: Int
    /// Integer percentage [0, 100] to avoid micro-scroll reload churn.
    public let readPercent: Int
    public let lastOpenedDate: Date?

    // AO3 2x2 Blurb Icon Grid fields
    public let rating: String
    public let category: String
    public let hasArchiveWarning: Bool
    public let isComplete: Bool
    public let tags: [String]
    public let styledTags: [WidgetStyledTag]
    public let yearsAgo: Int?
    public let anniversaryKind: String?
    public let summary: String?
    public let chapterText: String?
    public let updatedDateText: String?
    public let isLiked: Bool
    public let isInReadLater: Bool

    public var deepLinkURL: URL? {
        URL(string: "ambrosia://book/\(libraryHash)/\(calibreID)")
    }

    public init(
        calibreID: Int,
        libraryHash: String,
        title: String,
        author: String,
        primaryFandom: String,
        wordCount: Int,
        readPercent: Int,
        lastOpenedDate: Date?,
        rating: String = "NR",
        category: String = "Gen",
        hasArchiveWarning: Bool = false,
        isComplete: Bool = true,
        tags: [String] = [],
        styledTags: [WidgetStyledTag] = [],
        yearsAgo: Int? = nil,
        anniversaryKind: String? = nil,
        summary: String? = nil,
        chapterText: String? = nil,
        updatedDateText: String? = nil,
        isLiked: Bool = false,
        isInReadLater: Bool = false
    ) {
        self.calibreID = calibreID
        self.libraryHash = libraryHash
        self.title = title
        self.author = author
        self.primaryFandom = primaryFandom
        self.wordCount = wordCount
        self.readPercent = readPercent
        self.lastOpenedDate = lastOpenedDate
        self.rating = rating
        self.category = category
        self.hasArchiveWarning = hasArchiveWarning
        self.isComplete = isComplete
        self.tags = tags
        self.styledTags = styledTags
        self.yearsAgo = yearsAgo
        self.anniversaryKind = anniversaryKind
        self.summary = summary
        self.chapterText = chapterText
        self.updatedDateText = updatedDateText
        self.isLiked = isLiked
        self.isInReadLater = isInReadLater
    }

    enum CodingKeys: String, CodingKey {
        case calibreID, libraryHash, title, author, primaryFandom
        case wordCount, readPercent, lastOpenedDate
        case rating, category, hasArchiveWarning, isComplete, tags, styledTags
        case yearsAgo, anniversaryKind
        case summary, chapterText, updatedDateText, isLiked, isInReadLater
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        calibreID = try container.decode(Int.self, forKey: .calibreID)
        libraryHash = try container.decode(String.self, forKey: .libraryHash)
        title = try container.decode(String.self, forKey: .title)
        author = try container.decode(String.self, forKey: .author)
        primaryFandom = try container.decode(String.self, forKey: .primaryFandom)
        wordCount = try container.decode(Int.self, forKey: .wordCount)
        readPercent = try container.decode(Int.self, forKey: .readPercent)
        lastOpenedDate = try container.decodeIfPresent(Date.self, forKey: .lastOpenedDate)
        rating = try container.decodeIfPresent(String.self, forKey: .rating) ?? "NR"
        category = try container.decodeIfPresent(String.self, forKey: .category) ?? "Gen"
        hasArchiveWarning = try container.decodeIfPresent(Bool.self, forKey: .hasArchiveWarning) ?? false
        isComplete = try container.decodeIfPresent(Bool.self, forKey: .isComplete) ?? true
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        styledTags = try container.decodeIfPresent([WidgetStyledTag].self, forKey: .styledTags) ?? []
        yearsAgo = try container.decodeIfPresent(Int.self, forKey: .yearsAgo)
        anniversaryKind = try container.decodeIfPresent(String.self, forKey: .anniversaryKind)
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        chapterText = try container.decodeIfPresent(String.self, forKey: .chapterText)
        updatedDateText = try container.decodeIfPresent(String.self, forKey: .updatedDateText)
        isLiked = try container.decodeIfPresent(Bool.self, forKey: .isLiked) ?? false
        isInReadLater = try container.decodeIfPresent(Bool.self, forKey: .isInReadLater) ?? false
    }
}

public struct WidgetHeatmapDay: Codable, Equatable, Identifiable, Sendable {
    public var id: String { dateISO }
    public let dateISO: String
    public let words: Int
    public let level: Int // 0...4

    public init(dateISO: String, words: Int, level: Int) {
        self.dateISO = dateISO
        self.words = words
        self.level = level
    }
}

public struct WidgetFandomStat: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let words: Int
    public let works: Int

    public init(name: String, words: Int, works: Int) {
        self.name = name
        self.words = words
        self.works = works
    }
}

public struct WidgetRelationshipStat: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let words: Int
    public let works: Int
    public let isRomantic: Bool

    public init(name: String, words: Int, works: Int, isRomantic: Bool) {
        self.name = name
        self.words = words
        self.works = works
        self.isRomantic = isRomantic
    }
}

public struct WidgetMonthlyStat: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { monthIndex }
    public let monthIndex: Int // 1...12
    public let label: String
    public let words: Int

    public init(monthIndex: Int, label: String, words: Int) {
        self.monthIndex = monthIndex
        self.label = label
        self.words = words
    }
}

public struct WidgetInsightsSnapshot: Codable, Equatable, Sendable {
    public let wordsPerHour: Double
    public let activeSeconds: Double
    public let heatmapDays: [WidgetHeatmapDay]
    public let topFandoms: [WidgetFandomStat]
    public let topRelationships: [WidgetRelationshipStat]
    public let monthlyWords: [WidgetMonthlyStat]

    public init(
        wordsPerHour: Double,
        activeSeconds: Double = 0,
        heatmapDays: [WidgetHeatmapDay],
        topFandoms: [WidgetFandomStat],
        topRelationships: [WidgetRelationshipStat],
        monthlyWords: [WidgetMonthlyStat]
    ) {
        self.wordsPerHour = wordsPerHour
        self.activeSeconds = activeSeconds
        self.heatmapDays = heatmapDays
        self.topFandoms = topFandoms
        self.topRelationships = topRelationships
        self.monthlyWords = monthlyWords
    }

    enum CodingKeys: String, CodingKey {
        case wordsPerHour, activeSeconds, heatmapDays
        case topFandoms, topRelationships, monthlyWords
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        wordsPerHour = try container.decode(Double.self, forKey: .wordsPerHour)
        activeSeconds = try container.decodeIfPresent(Double.self, forKey: .activeSeconds) ?? 0
        heatmapDays = try container.decode([WidgetHeatmapDay].self, forKey: .heatmapDays)
        topFandoms = try container.decode([WidgetFandomStat].self, forKey: .topFandoms)
        topRelationships = try container.decode([WidgetRelationshipStat].self, forKey: .topRelationships)
        monthlyWords = try container.decode([WidgetMonthlyStat].self, forKey: .monthlyWords)
    }
}

public struct WidgetSentenceItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let calibreID: Int
    public let libraryHash: String
    public let title: String
    public let author: String
    public let sentence: String
    public let highlightStartUTF16: Int?
    public let highlightLengthUTF16: Int?
    public let colorKey: String
    public let annotationID: String?
    public let offsetUTF16: Int
    public let sourceLabel: String?

    public var deepLinkURL: URL? {
        if let annotationID {
            return URL(string: "ambrosia://book/\(libraryHash)/\(calibreID)?annotation=\(annotationID)")
        }
        if offsetUTF16 > 0 {
            return URL(string: "ambrosia://book/\(libraryHash)/\(calibreID)?offset=\(offsetUTF16)")
        }
        return URL(string: "ambrosia://book/\(libraryHash)/\(calibreID)")
    }

    public init(
        id: String,
        calibreID: Int,
        libraryHash: String,
        title: String,
        author: String,
        sentence: String,
        highlightStartUTF16: Int?,
        highlightLengthUTF16: Int?,
        colorKey: String,
        annotationID: String?,
        offsetUTF16: Int,
        sourceLabel: String? = nil
    ) {
        self.id = id
        self.calibreID = calibreID
        self.libraryHash = libraryHash
        self.title = title
        self.author = author
        self.sentence = sentence
        self.highlightStartUTF16 = highlightStartUTF16
        self.highlightLengthUTF16 = highlightLengthUTF16
        self.colorKey = colorKey
        self.annotationID = annotationID
        self.offsetUTF16 = offsetUTF16
        self.sourceLabel = sourceLabel
    }

    enum CodingKeys: String, CodingKey {
        case id, calibreID, libraryHash, title, author, sentence
        case highlightStartUTF16, highlightLengthUTF16, colorKey
        case annotationID, offsetUTF16, sourceLabel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        calibreID = try container.decode(Int.self, forKey: .calibreID)
        libraryHash = try container.decode(String.self, forKey: .libraryHash)
        title = try container.decode(String.self, forKey: .title)
        author = try container.decode(String.self, forKey: .author)
        sentence = try container.decode(String.self, forKey: .sentence)
        highlightStartUTF16 = try container.decodeIfPresent(Int.self, forKey: .highlightStartUTF16)
        highlightLengthUTF16 = try container.decodeIfPresent(Int.self, forKey: .highlightLengthUTF16)
        colorKey = try container.decode(String.self, forKey: .colorKey)
        annotationID = try container.decodeIfPresent(String.self, forKey: .annotationID)
        offsetUTF16 = try container.decode(Int.self, forKey: .offsetUTF16)
        sourceLabel = try container.decodeIfPresent(String.self, forKey: .sourceLabel)
    }
}

public struct WidgetSeriesItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(libraryHash)-\(seriesName)-\(partIndex)" }
    public let seriesName: String
    public let partIndex: Int
    public let totalParts: Int
    public let currentBookTitle: String
    public let currentReadPercent: Int
    public let nextBookID: Int?
    public let nextBookTitle: String?
    public let libraryHash: String

    public var deepLinkURL: URL? {
        if let nextBookID {
            return URL(string: "ambrosia://book/\(libraryHash)/\(nextBookID)")
        }
        return nil
    }

    public init(
        seriesName: String,
        partIndex: Int,
        totalParts: Int,
        currentBookTitle: String,
        currentReadPercent: Int,
        nextBookID: Int?,
        nextBookTitle: String?,
        libraryHash: String
    ) {
        self.seriesName = seriesName
        self.partIndex = partIndex
        self.totalParts = totalParts
        self.currentBookTitle = currentBookTitle
        self.currentReadPercent = currentReadPercent
        self.nextBookID = nextBookID
        self.nextBookTitle = nextBookTitle
        self.libraryHash = libraryHash
    }
}

// MARK: - Selection & Snapshot Store Helpers

public struct WidgetTimelineSchedule: Equatable, Sendable {
    public let entryDates: [Date]
    public let reloadAfter: Date

    public init(entryDates: [Date], reloadAfter: Date) {
        self.entryDates = entryDates
        self.reloadAfter = reloadAfter
    }
}

public enum WidgetSelectionMath {
    /// Deterministic daily seed based on calendar day-of-year + year.
    public static func dailySeed(for date: Date = Date(), calendar: Calendar = .current) -> Int {
        let year = calendar.component(.year, from: date)
        let day = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        return max(0, (year * 366) + day)
    }

    /// Deterministic seed bucketed by `cadence`. Returns `0` for `.manualOnly` so items
    /// only advance when the user explicitly triggers a cycle intent.
    public static func bucketedSeed(
        for date: Date = Date(),
        cadence: WidgetRotationCadence,
        calendar: Calendar = .current
    ) -> Int {
        switch cadence {
        case .manualOnly:
            return 0
        case .daily:
            return dailySeed(for: date, calendar: calendar)
        case .hourly, .every4Hours, .every12Hours:
            let interval = cadence.intervalHours ?? 24
            let bucketsPerDay = max(1, 24 / interval)
            let hour = calendar.component(.hour, from: date)
            let bucket = hour / interval
            let daySeed = dailySeed(for: date, calendar: calendar)
            return max(0, (daySeed * bucketsPerDay) + bucket)
        }
    }

    /// Builds a DST-safe 24-hour pre-populated schedule of timeline entry dates and the next
    /// reload boundary so sub-daily cadences rotate on schedule without extra reload budget.
    public static func timelineSchedule(
        from now: Date = Date(),
        cadence: WidgetRotationCadence,
        calendar: Calendar = .current
    ) -> WidgetTimelineSchedule {
        let startOfToday = calendar.startOfDay(for: now)
        let nextMidnight = calendar.date(byAdding: .day, value: 1, to: startOfToday)
            ?? now.addingTimeInterval(86_400)

        switch cadence {
        case .manualOnly, .daily:
            return WidgetTimelineSchedule(entryDates: [now], reloadAfter: nextMidnight)
        case .hourly, .every4Hours, .every12Hours:
            let step = cadence.intervalHours ?? 24
            let boundaryCount = max(1, 24 / step)
            let currentHour = calendar.component(.hour, from: now)
            let nextAlignedHour = ((currentHour / step) + 1) * step
            var cursor = calendar.date(byAdding: .hour, value: nextAlignedHour, to: startOfToday)
                ?? now.addingTimeInterval(Double(step) * 3_600)
            while cursor <= now {
                cursor = calendar.date(byAdding: .hour, value: step, to: cursor)
                    ?? cursor.addingTimeInterval(Double(step) * 3_600)
            }

            var dates: [Date] = [now]
            dates.reserveCapacity(boundaryCount + 1)
            for _ in 0..<boundaryCount {
                dates.append(cursor)
                cursor = calendar.date(byAdding: .hour, value: step, to: cursor)
                    ?? cursor.addingTimeInterval(Double(step) * 3_600)
            }
            return WidgetTimelineSchedule(entryDates: dates, reloadAfter: cursor)
        }
    }

    /// Deterministically mixes a string salt (such as widget family + slot) into a base seed
    /// using FNV-1a so independent widget instances show different items while refreshing together.
    public static func saltedSeed(baseSeed: Int, salt: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in salt.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        let mixed = UInt64(max(0, baseSeed)) &+ (hash % 1_000_003)
        return Int(mixed % UInt64(Int.max / 2))
    }

    /// Returns the circular index `(seed + cursor) % count`, or `nil` when empty.
    public static func indexedPosition(count: Int, seed: Int, cursor: Int) -> Int? {
        guard count > 0 else { return nil }
        let raw = (seed + cursor) % count
        return raw >= 0 ? raw : (raw + count)
    }

    /// Computes a deterministic 64-bit FNV-1a + SplitMix64 avalanche rank for a `(seed, key)` pair
    /// so sequential numeric IDs distribute uniformly across the full 64-bit range.
    public static func stableRank(seed: Int, key: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in "\(seed):\(key)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        hash ^= hash >> 30
        hash = hash &* 0xBF58_476D_1CE4_E5B9
        hash ^= hash >> 27
        hash = hash &* 0x94D0_49BB_1331_11EB
        hash ^= hash >> 31
        return hash
    }

    /// Deterministically shuffles and selects up to `limit` IDs using a seeded rank so repeated
    /// snapshot flushes within the same rotation window always produce the same subset,
    /// without preserving Calibre import-order ID bias when `ids.count <= limit`.
    public static func deterministicSample(ids: [Int], limit: Int, seed: Int) -> [Int] {
        guard limit > 0, !ids.isEmpty else { return [] }
        let ranked = ids.sorted { lhs, rhs in
            let lhsRank = stableRank(seed: seed, key: "\(lhs)")
            let rhsRank = stableRank(seed: seed, key: "\(rhs)")
            if lhsRank == rhsRank { return lhs < rhs }
            return lhsRank < rhsRank
        }
        return Array(ranked.prefix(limit))
    }

    /// Selects an item by deterministic seeded rank instead of `(seed + cursor) % count`
    /// so adding or removing unrelated items from the pool does not shift today's pick.
    public static func selectStableItem<T>(
        from items: [T],
        seed: Int,
        cursor: Int,
        key: (T) -> String
    ) -> T? {
        guard !items.isEmpty else { return nil }
        let ranked = items.sorted { lhs, rhs in
            let lhsKey = key(lhs)
            let rhsKey = key(rhs)
            let lhsRank = stableRank(seed: seed, key: lhsKey)
            let rhsRank = stableRank(seed: seed, key: rhsKey)
            if lhsRank == rhsRank { return lhsKey < rhsKey }
            return lhsRank < rhsRank
        }
        let normalized = cursor % ranked.count
        let index = normalized >= 0 ? normalized : (normalized + ranked.count)
        return ranked[index]
    }
}

public struct WidgetHeatmapMonthTick: Equatable, Sendable {
    public let weekIndex: Int
    public let label: String

    public init(weekIndex: Int, label: String) {
        self.weekIndex = weekIndex
        self.label = label
    }
}

public enum WidgetHeatmapLayout {
    /// Computes column-aligned month tick positions directly from `heatmapDays` ISO dates
    /// (`YYYY-MM-DD`), placing each month label at the first week column where that month begins.
    public static func monthTicks(
        for days: [WidgetHeatmapDay],
        weekCount: Int = WidgetAppGroup.heatmapWeekCount,
        minWeekGap: Int = 3,
        calendar: Calendar = .current
    ) -> [WidgetHeatmapMonthTick] {
        guard weekCount > 0 else { return [] }
        let symbols = calendar.shortMonthSymbols
        var ticks: [WidgetHeatmapMonthTick] = []
        var lastMonth = -1
        var lastLabeledWeek = -minWeekGap

        for week in 0..<weekCount {
            let idx = week * 7
            guard idx < days.count else { break }
            let parts = days[idx].dateISO.split(separator: "-")
            guard parts.count >= 2, let month = Int(parts[1]), (1...12).contains(month) else {
                continue
            }
            if month != lastMonth {
                if week - lastLabeledWeek >= minWeekGap {
                    let label = symbols.indices.contains(month - 1) ? symbols[month - 1] : "\(month)"
                    ticks.append(WidgetHeatmapMonthTick(weekIndex: week, label: label))
                    lastLabeledWeek = week
                }
                lastMonth = month
            }
        }
        return ticks
    }
}

public enum WidgetFormatting {
    /// Formats a minute count as `"45m"`, `"2h"`, or `"2h 15m"`.
    public static func duration(minutes: Int) -> String {
        let clamped = max(0, minutes)
        if clamped < 60 { return "\(clamped)m" }
        let hours = clamped / 60
        let mins = clamped % 60
        return mins == 0 ? "\(hours)h" : "\(hours)h \(mins)m"
    }
}

public enum WidgetSnapshotStore {
    private static let logger = Logger(subsystem: "com.kyrielie.ambrosia.widgets", category: "snapshot")
    private static let loopbackURL = URL(string: "http://127.0.0.1:41927/widget-snapshot.json")

    private static var privateCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("widget_snapshot.json")
    }

    private static func decodeSnapshot(from data: Data) -> WidgetSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(WidgetSnapshot.self, from: data)
        } catch {
            logger.error("Failed to decode widget_snapshot.json: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    public static func writePrivateCache(_ data: Data, to cacheURL: URL) throws {
        try FileManager.default.createDirectory(
            at: cacheURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: cacheURL, options: .atomic)
    }

    public static func load() -> WidgetSnapshot? {
        load(privateCacheURL: privateCacheURL, groupSnapshotURL: nil)
    }

    public static func load(privateCacheURL: URL?, groupSnapshotURL: URL?) -> WidgetSnapshot? {
        let candidates = [privateCacheURL, groupSnapshotURL].compactMap { $0 }
        let decoded = candidates.compactMap { url -> WidgetSnapshot? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return decodeSnapshot(from: data)
        }
        return decoded.max(by: { $0.generatedAt < $1.generatedAt })
    }

    private actor LoopbackRefreshCoordinator {
        static let shared = LoopbackRefreshCoordinator()

        private var inFlightTask: Task<WidgetSnapshot?, Never>?
        private var lastSnapshot: WidgetSnapshot?
        private var lastFetchDate: Date?
        private var generation: UInt64 = 0
        private let memoizationWindow: TimeInterval = 1.0

        func load(
            timeout: TimeInterval,
            loopbackURL: URL?,
            cacheURL: URL?,
            groupSnapshotURL: URL?
        ) async -> WidgetSnapshot? {
            if let lastSnapshot,
               let lastFetchDate,
               Date().timeIntervalSince(lastFetchDate) < memoizationWindow {
                return lastSnapshot
            }
            if let existing = inFlightTask {
                return await existing.value
            }
            let startGeneration = generation
            let task = Task<WidgetSnapshot?, Never> {
                await WidgetSnapshotStore.loadWithLoopbackRefresh(
                    timeout: timeout,
                    loopbackURL: loopbackURL,
                    cacheURL: cacheURL,
                    groupSnapshotURL: groupSnapshotURL
                )
            }
            inFlightTask = task
            let result = await task.value
            inFlightTask = nil
            if let result, generation == startGeneration {
                lastSnapshot = result
                lastFetchDate = Date()
            }
            return (generation == startGeneration) ? result : (lastSnapshot ?? result)
        }

        func update(_ snapshot: WidgetSnapshot) {
            generation &+= 1
            lastSnapshot = snapshot
            lastFetchDate = Date()
        }
    }

    public static let loopbackActionURL = URL(string: "http://127.0.0.1:41927/widget-action")

    @discardableResult
    public static func performWidgetAction(
        _ actionRequest: WidgetLoopbackActionRequest,
        timeout: TimeInterval = 2.0,
        actionURL: URL? = nil,
        cacheURL: URL? = nil
    ) async -> Bool {
        guard let url = actionURL ?? loopbackActionURL else { return false }
        let encoder = JSONEncoder()
        guard let body = try? encoder.encode(actionRequest) else { return false }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return false
            }
            if let snapshot = decodeSnapshot(from: data) {
                let targetCache = cacheURL ?? privateCacheURL
                if let targetCache {
                    try? writePrivateCache(data, to: targetCache)
                }
                await LoopbackRefreshCoordinator.shared.update(snapshot)
            }
            return true
        } catch {
            logger.warning("Widget loopback action failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    public static func loadWithLoopbackRefresh(timeout: TimeInterval = 1.5) async -> WidgetSnapshot? {
        await LoopbackRefreshCoordinator.shared.load(
            timeout: timeout,
            loopbackURL: loopbackURL,
            cacheURL: privateCacheURL,
            groupSnapshotURL: nil
        )
    }

    public static func loadWithLoopbackRefresh(
        timeout: TimeInterval = 1.5,
        loopbackURL: URL?,
        cacheURL: URL?,
        groupSnapshotURL: URL?
    ) async -> WidgetSnapshot? {
        if let url = loopbackURL {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            request.httpMethod = "GET"
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 200, let snapshot = decodeSnapshot(from: data) {
                        if let cacheURL {
                            do {
                                try writePrivateCache(data, to: cacheURL)
                            } catch {
                                logger.warning("Failed to persist private widget cache: \(String(describing: error), privacy: .public)")
                            }
                        }
                        return snapshot
                    }
                    logger.warning("Loopback snapshot refresh returned HTTP \(http.statusCode, privacy: .public)")
                }
            } catch {
                logger.warning("Loopback snapshot refresh failed: \(String(describing: error), privacy: .public)")
            }
        }
        return load(privateCacheURL: cacheURL, groupSnapshotURL: groupSnapshotURL)
    }

    private static let cursorLock = NSLock()

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestSessionIdentifier"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    public static var cursorDefaults: UserDefaults {
        isRunningTests
            ? (UserDefaults(suiteName: "com.ambrosia.test-widget-cursor") ?? .standard)
            : .standard
    }

    public static func cursor(forKey key: String, userDefaults: UserDefaults? = nil) -> Int {
        let defaults = userDefaults ?? cursorDefaults
        cursorLock.lock()
        defer { cursorLock.unlock() }
        return defaults.integer(forKey: key)
    }

    @discardableResult
    public static func incrementCursor(forKey key: String, by step: Int = 1, userDefaults: UserDefaults? = nil) -> Int {
        let defaults = userDefaults ?? cursorDefaults
        cursorLock.lock()
        defer { cursorLock.unlock() }
        let next = defaults.integer(forKey: key) + step
        defaults.set(next, forKey: key)
        return next
    }
}

// MARK: - Freeform Tag Item & Widget Scope Enums

public struct WidgetTagItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(libraryHash)-\(tag.lowercased())" }
    public let tag: String
    public let workCount: Int
    public let libraryHash: String
    public let sampleTitles: [String]

    public var deepLinkURL: URL? {
        var comps = URLComponents()
        comps.scheme = "ambrosia"
        comps.host = "search"
        comps.queryItems = [
            URLQueryItem(name: "library", value: libraryHash),
            URLQueryItem(name: "tag", value: tag)
        ]
        return comps.url
    }

    public init(
        tag: String,
        workCount: Int,
        libraryHash: String,
        sampleTitles: [String] = []
    ) {
        self.tag = tag
        self.workCount = workCount
        self.libraryHash = libraryHash
        self.sampleTitles = sampleTitles
    }
}

public enum WidgetLibraryScope: Equatable, Hashable, Sendable {
    case allLibraries
    case specific(hash: String)

    public var storageValue: String {
        switch self {
        case .allLibraries: return "all"
        case .specific(let hash): return hash
        }
    }

    public init(storageValue: String?) {
        guard let raw = storageValue, !raw.isEmpty, raw != "all" else {
            self = .allLibraries
            return
        }
        self = .specific(hash: raw)
    }
}

public enum WidgetQuoteField: String, Codable, CaseIterable, Identifiable, Sendable {
    case highlights
    case summaries
    case fulltext

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .highlights: return "My Highlights"
        case .summaries:  return "Work Summaries"
        case .fulltext:   return "Fulltext Passages"
        }
    }
}

public enum WidgetTagMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case any
    case popular
    case deepCuts
    case customMaxWorks

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .any:            return "Any Freeform Tag"
        case .popular:        return "Popular (3+ Works)"
        case .deepCuts:       return "Deep Cuts (1-2 Works)"
        case .customMaxWorks: return "Custom (Fewer Than N Works)"
        }
    }
}

// MARK: - Multi-Library Snapshot Merger

public enum WidgetSnapshotMerger {
    /// Round-robin interleaves arrays from multiple libraries so large archives
    /// do not drown out smaller libraries, while deduplicating by stable ID.
    public static func interleave<T: Identifiable>(_ lists: [[T]], maxCount: Int) -> [T] where T.ID: Hashable {
        var result: [T] = []
        var seen: Set<T.ID> = []
        let maxDepth = lists.map(\.count).max() ?? 0
        for index in 0..<maxDepth {
            for list in lists where index < list.count {
                let item = list[index]
                if seen.insert(item.id).inserted {
                    result.append(item)
                    if result.count >= maxCount {
                        return result
                    }
                }
            }
        }
        return result
    }

    public static func withTheme(
        _ snapshot: WidgetSnapshot,
        theme: WidgetThemeSnapshot,
        generatedAt: Date = Date()
    ) -> WidgetSnapshot {
        WidgetSnapshot(
            schemaVersion: snapshot.schemaVersion,
            generatedAt: generatedAt,
            libraryHash: snapshot.libraryHash,
            libraryName: snapshot.libraryName,
            theme: theme,
            today: snapshot.today,
            currentlyReading: snapshot.currentlyReading,
            insights: snapshot.insights,
            sentences: snapshot.sentences,
            readLaterPool: snapshot.readLaterPool,
            nextInSeries: snapshot.nextInSeries,
            freeformTags: snapshot.freeformTags,
            anniversaryWorksByMonthDay: snapshot.anniversaryWorksByMonthDay
        )
    }

    public static func merge(
        snapshots: [WidgetSnapshot],
        theme: WidgetThemeSnapshot,
        generatedAt: Date = Date()
    ) -> WidgetSnapshot? {
        guard !snapshots.isEmpty else { return nil }
        if snapshots.count == 1, let only = snapshots.first {
            return withTheme(only, theme: theme, generatedAt: generatedAt)
        }

        let ordered = snapshots.sorted { $0.libraryHash < $1.libraryHash }
        let totalMinutes = ordered.reduce(0) { $0 + $1.today.activeMinutes }
        let totalWords = ordered.reduce(0) { $0 + $1.today.wordsRead }
        let maxStreak = ordered.map(\.today.currentStreakDays).max() ?? 0
        let totalGoalCompleted = ordered.reduce(0) { $0 + $1.today.goalCompleted }
        let maxGoalTarget = ordered.map(\.today.goalTarget).max() ?? 0

        let today = WidgetTodayStats(
            activeMinutes: totalMinutes,
            wordsRead: totalWords,
            currentStreakDays: maxStreak,
            goalCompleted: totalGoalCompleted,
            goalTarget: maxGoalTarget
        )

        var seenReading: Set<String> = []
        let currentlyReading = ordered
            .flatMap(\.currentlyReading)
            .sorted { ($0.lastOpenedDate ?? .distantPast) > ($1.lastOpenedDate ?? .distantPast) }
            .filter { seenReading.insert($0.id).inserted }
            .prefix(6)

        // Merge heatmap days by dateISO
        var wordsByDate: [String: Int] = [:]
        var orderedDates: [String] = []
        for snap in ordered {
            for day in snap.insights.heatmapDays {
                if wordsByDate[day.dateISO] == nil {
                    orderedDates.append(day.dateISO)
                }
                wordsByDate[day.dateISO, default: 0] += day.words
            }
        }
        let sortedDates = orderedDates.sorted()
        let maxDays = WidgetAppGroup.heatmapDayCount
        let tailDates = sortedDates.count > maxDays ? Array(sortedDates.suffix(maxDays)) : sortedDates
        let maxHeatWords = max(1, tailDates.compactMap { wordsByDate[$0] }.max() ?? 1)
        let heatmapDays = tailDates.map { dateISO -> WidgetHeatmapDay in
            let words = wordsByDate[dateISO] ?? 0
            let level: Int
            if words == 0 {
                level = 0
            } else {
                let ratio = Double(words) / Double(maxHeatWords)
                if ratio < 0.25 {
                    level = 1
                } else if ratio < 0.50 {
                    level = 2
                } else if ratio < 0.75 {
                    level = 3
                } else {
                    level = 4
                }
            }
            return WidgetHeatmapDay(dateISO: dateISO, words: words, level: level)
        }

        // Merge monthly words by monthIndex
        var monthlyTotals: [Int: (label: String, words: Int)] = [:]
        for snap in ordered {
            for stat in snap.insights.monthlyWords {
                let existing = monthlyTotals[stat.monthIndex]
                monthlyTotals[stat.monthIndex] = (
                    label: existing?.label ?? stat.label,
                    words: (existing?.words ?? 0) + stat.words
                )
            }
        }
        let monthlyWords = monthlyTotals.keys.sorted().compactMap { idx -> WidgetMonthlyStat? in
            guard let entry = monthlyTotals[idx] else { return nil }
            return WidgetMonthlyStat(monthIndex: idx, label: entry.label, words: entry.words)
        }

        // Merge top fandoms & relationships
        var fandomMap: [String: (words: Int, works: Int)] = [:]
        for stat in ordered.flatMap(\.insights.topFandoms) {
            let cur = fandomMap[stat.name] ?? (0, 0)
            fandomMap[stat.name] = (cur.words + stat.words, cur.works + stat.works)
        }
        let topFandoms = fandomMap
            .map { WidgetFandomStat(name: $0.key, words: $0.value.words, works: $0.value.works) }
            .sorted { $0.words > $1.words }
            .prefix(5)

        var relMap: [String: (words: Int, works: Int, isRomantic: Bool)] = [:]
        for stat in ordered.flatMap(\.insights.topRelationships) {
            let cur = relMap[stat.name] ?? (0, 0, stat.isRomantic)
            relMap[stat.name] = (cur.words + stat.words, cur.works + stat.works, cur.isRomantic || stat.isRomantic)
        }
        let topRelationships = relMap
            .map { WidgetRelationshipStat(name: $0.key, words: $0.value.words, works: $0.value.works, isRomantic: $0.value.isRomantic) }
            .sorted { $0.words > $1.words }
            .prefix(5)

        let measured = ordered.filter { $0.insights.wordsPerHour > 0 && $0.insights.activeSeconds > 0 }
        let totalMeasuredSeconds = measured.reduce(0.0) { $0 + $1.insights.activeSeconds }
        let wordsPerHour: Double
        if totalMeasuredSeconds > 0 {
            let weighted = measured.reduce(0.0) { $0 + ($1.insights.wordsPerHour * $1.insights.activeSeconds) }
            wordsPerHour = weighted / totalMeasuredSeconds
        } else {
            let avgWPH = ordered.map(\.insights.wordsPerHour).filter { $0 > 0 }
            wordsPerHour = avgWPH.isEmpty ? 0 : (avgWPH.reduce(0, +) / Double(avgWPH.count))
        }

        let insights = WidgetInsightsSnapshot(
            wordsPerHour: wordsPerHour,
            activeSeconds: totalMeasuredSeconds,
            heatmapDays: heatmapDays,
            topFandoms: Array(topFandoms),
            topRelationships: Array(topRelationships),
            monthlyWords: monthlyWords
        )

        let mergedReadLater = interleave(ordered.map(\.readLaterPool), maxCount: 60)
        let mergedSentences = interleave(ordered.map(\.sentences), maxCount: 60)
        let mergedTags = interleave(ordered.map(\.freeformTags), maxCount: 60)

        var allMonthDays: Set<String> = []
        for snap in ordered {
            allMonthDays.formUnion(snap.anniversaryWorksByMonthDay.keys)
        }
        var mergedAnniversaries: [String: [WidgetWorkItem]] = [:]
        for key in allMonthDays {
            let lists = ordered.compactMap { $0.anniversaryWorksByMonthDay[key] }
            let merged = interleave(lists, maxCount: 20)
            if !merged.isEmpty {
                mergedAnniversaries[key] = merged
            }
        }

        return WidgetSnapshot(
            schemaVersion: 1,
            generatedAt: generatedAt,
            libraryHash: "all",
            libraryName: "All Libraries",
            theme: theme,
            today: today,
            currentlyReading: Array(currentlyReading),
            insights: insights,
            sentences: mergedSentences,
            readLaterPool: mergedReadLater,
            nextInSeries: [],
            freeformTags: mergedTags,
            anniversaryWorksByMonthDay: mergedAnniversaries
        )
    }
}

// MARK: - Loopback Widget Actions

public enum WidgetLoopbackActionKind: String, Codable, Sendable {
    case toggleLike
    case toggleReadLater
}

public struct WidgetLoopbackActionRequest: Codable, Equatable, Sendable {
    public let action: WidgetLoopbackActionKind
    public let libraryHash: String
    public let calibreID: Int
    public let desiredState: Bool?

    public init(
        action: WidgetLoopbackActionKind,
        libraryHash: String,
        calibreID: Int,
        desiredState: Bool? = nil
    ) {
        self.action = action
        self.libraryHash = libraryHash
        self.calibreID = calibreID
        self.desiredState = desiredState
    }
}
