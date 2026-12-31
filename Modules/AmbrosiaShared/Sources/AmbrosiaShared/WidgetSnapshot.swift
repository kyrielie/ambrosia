import Foundation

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
