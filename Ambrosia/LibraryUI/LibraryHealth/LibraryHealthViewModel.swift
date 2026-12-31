// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Observation

// MARK: - Tabs & Filters

enum LibraryHealthTab: String, CaseIterable, Identifiable {
    case duplicates = "Duplicates"
    case staleWIPs = "Stale WIPs"
    case seriesGaps = "Series Gaps"
    case seriesSequels = "Series Sequels"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .duplicates: return "doc.on.doc"
        case .staleWIPs: return "clock.badge.exclamationmark"
        case .seriesGaps: return "list.number"
        case .seriesSequels: return "sparkles.rectangle.stack"
        }
    }
}

enum DuplicateFilter: String, CaseIterable, Identifiable {
    case all = "True Duplicates"
    case exactSHA = "Exact File (SHA-256)"
    case contentZIP = "Same Content (ZIP)"
    case differentEdition = "Different Editions"

    var id: String { rawValue }
}

enum WIPAgeFilter: String, CaseIterable, Identifiable {
    case all = "All WIPs"
    case underOneMonth = "< 1 Month"
    case underThreeMonths = "< 3 Months"
    case underSixMonths = "< 6 Months"
    case underOneYear = "< 1 Year"
    case overSixMonths = "> 6 Months"
    case overOneYear = "> 1 Year"
    case overTwoYears = "> 2 Years"

    var id: String { rawValue }

    func matches(date: Date?, now: Date = Date()) -> Bool {
        if self == .all { return true }
        guard let date else { return false }
        let days = Calendar.current.dateComponents([.day], from: date, to: now).day ?? 0
        switch self {
        case .all: return true
        case .underOneMonth: return days < 30
        case .underThreeMonths: return days < 90
        case .underSixMonths: return days < 180
        case .underOneYear: return days < 365
        case .overSixMonths: return days >= 180
        case .overOneYear: return days >= 365
        case .overTwoYears: return days >= 730
        }
    }
}

enum WIPDateBasis: String, CaseIterable, Identifiable {
    case ao3Updated = "AO3 Updated"
    case calibreDateAdded = "Date Added"

    var id: String { rawValue }
}

enum SeriesGapFilter: String, CaseIterable, Identifiable {
    case all = "All Gaps"
    case infixOnly = "Infix Gaps"
    case prefixOnly = "Prefix Gaps"

    var id: String { rawValue }
}

// MARK: - Models

struct StaleWIPItem: Identifiable {
    var id: Int { calibreID }
    let calibreID: Int
    let workID: String?
    let title: String
    let authors: [String]
    let chapterCurrent: Int?
    let chapterTotal: Int?
    let wordCount: Int?
    let updatedDate: Date?
    let publishedDate: Date?
    let dateAdded: Date?
    let isSkipped: Bool
    let isReadLater: Bool
    let readPercent: Double
    var isDismissed: Bool
    let seriesEntries: [AO3MetadataRecord.SeriesEntry]

    init(
        calibreID: Int,
        workID: String?,
        title: String,
        authors: [String],
        chapterCurrent: Int?,
        chapterTotal: Int?,
        wordCount: Int?,
        updatedDate: Date?,
        publishedDate: Date?,
        dateAdded: Date?,
        isSkipped: Bool,
        isReadLater: Bool,
        readPercent: Double,
        isDismissed: Bool,
        seriesEntries: [AO3MetadataRecord.SeriesEntry] = []
    ) {
        self.calibreID = calibreID
        self.workID = workID
        self.title = title
        self.authors = authors
        self.chapterCurrent = chapterCurrent
        self.chapterTotal = chapterTotal
        self.wordCount = wordCount
        self.updatedDate = updatedDate
        self.publishedDate = publishedDate
        self.dateAdded = dateAdded
        self.isSkipped = isSkipped
        self.isReadLater = isReadLater
        self.readPercent = readPercent
        self.isDismissed = isDismissed
        self.seriesEntries = seriesEntries
    }

    /// Number of key AO3 metadata fields missing on this work (work ID, word count,
    /// current chapter, or AO3 updated/published date).
    var missingMetadataFieldCount: Int {
        var missing = 0
        if workID?.isEmpty ?? true { missing += 1 }
        if wordCount == nil { missing += 1 }
        if chapterCurrent == nil { missing += 1 }
        if updatedDate == nil && publishedDate == nil { missing += 1 }
        return missing
    }
}

struct SeriesGapExportMeta: Sendable, Equatable {
    let latestUpdatedDate: Date?
    let latestDateAdded: Date?
    let totalWords: Int
}

struct UnlinkedSeriesItem: Identifiable {
    var id: Int { calibreID }
    let calibreID: Int
    let workID: String?
    let title: String
    let authors: [String]
    let seriesEntries: [AO3MetadataRecord.SeriesEntry]
}

struct SequelCheckSeriesItem: Identifiable {
    var id: String { seriesKey }
    let seriesKey: String
    let seriesName: String
    let ao3SeriesID: String
    let authors: [String]
    let presentCount: Int
    let presentWorkIDs: [String]
    let latestCalibreID: Int
    let latestTitle: String
    let isLatestComplete: Bool
    let isFinishedReading: Bool
    var isDismissed: Bool
    let latestUpdatedDate: Date?

    init(
        seriesKey: String,
        seriesName: String,
        ao3SeriesID: String,
        authors: [String],
        presentCount: Int,
        presentWorkIDs: [String],
        latestCalibreID: Int,
        latestTitle: String,
        isLatestComplete: Bool,
        isFinishedReading: Bool,
        isDismissed: Bool,
        latestUpdatedDate: Date? = nil
    ) {
        self.seriesKey = seriesKey
        self.seriesName = seriesName
        self.ao3SeriesID = ao3SeriesID
        self.authors = authors
        self.presentCount = presentCount
        self.presentWorkIDs = presentWorkIDs
        self.latestCalibreID = latestCalibreID
        self.latestTitle = latestTitle
        self.isLatestComplete = isLatestComplete
        self.isFinishedReading = isFinishedReading
        self.isDismissed = isDismissed
        self.latestUpdatedDate = latestUpdatedDate
    }
}

// MARK: - View Model

@Observable
@MainActor
final class LibraryHealthViewModel {
    var selectedTab: LibraryHealthTab = .duplicates
    var isLoading = false
    var isVerifyingExactDuplicates = false
    var isTrashing = false
    var includeNonAO3Works = false
    var statusMessage: String?

    // Duplicates
    var clusters: [AO3DuplicateCluster] = []
    var duplicateFilter: DuplicateFilter = .all
    var duplicateSearchText = ""
    var migratedClusterIDs: Set<String> = []
    var verificationComplete = false

    // Stale WIPs
    var staleWIPs: [StaleWIPItem] = []
    var wipAgeFilter: WIPAgeFilter = .overOneYear
    var wipDateBasis: WIPDateBasis = .ao3Updated
    var wipSearchText = ""
    var wipHideSkipped = true
    var wipOnlyStartedOrReadLater = false
    var wipShowDismissed = false
    var selectedWIPIDs: Set<Int> = []

    // Series Gaps
    var gapReports: [SeriesGapReport] = []
    var gapExportMetaByKey: [String: SeriesGapExportMeta] = [:]
    var gapFilter: SeriesGapFilter = .all
    var gapSearchText = ""
    var selectedGapKeys: Set<String> = []

    // Series Sequels
    var unlinkedSeriesItems: [UnlinkedSeriesItem] = []
    var sequelCheckItems: [SequelCheckSeriesItem] = []
    var sequelSearchText = ""
    var sequelShowDismissed = false
    var sequelOnlyFinishedReading = false
    var selectedSequelKeys: Set<String> = []

    // Scan cache metadata
    var lastScannedAt: Date?
    var isCurrentScanOutdated = false
    var hasLoadedOnce = false
    var lastLoadedPath: String?
    var lastLoadedFingerprint: LibraryFingerprint?
    var lastLoadedIncludeNonAO3: Bool?
    var verificationTask: Task<Void, Never>?
    var reloadGeneration: UInt64 = 0
    var verificationGeneration: UInt64 = 0

    static let dismissalKindWIP = "stale_wip"
    static let dismissalKindSequel = "series_sequel"

    // MARK: - Filtered Collections

    var filteredClusters: [AO3DuplicateCluster] {
        let query = duplicateSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return clusters.filter { cluster in
            if !query.isEmpty {
                let matchesTitle = cluster.title.lowercased().contains(query)
                let matchesAuthor = cluster.entries.contains {
                    $0.authors.joined(separator: " ").lowercased().contains(query)
                }
                let matchesWork = cluster.workID.lowercased().contains(query)
                if !matchesTitle && !matchesAuthor && !matchesWork { return false }
            }
            switch duplicateFilter {
            case .all:
                return true
            case .exactSHA:
                return cluster.loserEntries.contains { $0.matchTier == .exactFileMatch }
            case .contentZIP:
                return cluster.loserEntries.contains { $0.matchTier == .contentMatch }
            case .differentEdition:
                return cluster.loserEntries.contains {
                    $0.matchTier == nil || $0.matchTier == .differentEdition
                }
            }
        }
    }

    var exactMatchLoserCount: Int {
        clusters.flatMap(\.loserEntries).filter { $0.matchTier == .exactFileMatch }.count
    }

    var contentMatchLoserCount: Int {
        clusters.flatMap(\.loserEntries).filter { $0.matchTier == .contentMatch }.count
    }

    var reclaimableExactBytes: Int64 {
        clusters.flatMap(\.loserEntries)
            .filter { $0.matchTier == .exactFileMatch }
            .compactMap(\.fileSizeBytes)
            .reduce(0, +)
    }

    var totalReclaimableBytes: Int64 {
        clusters.flatMap(\.loserEntries)
            .compactMap(\.fileSizeBytes)
            .reduce(0, +)
    }

    /// Disk savings below 50 MB are considered minimal; keeping files untouched with
    /// "Deduplicate books" enabled is usually safer and just as clean.
    static let minimalSavingsThresholdBytes: Int64 = 50 * 1024 * 1024

    var isMinimalDiskSavings: Bool {
        totalReclaimableBytes < Self.minimalSavingsThresholdBytes
    }

    /// Computes `entry.wordCount - winner.wordCount` when both values are known.
    static func wordCountDelta(
        for entry: AO3DuplicateEntry,
        relativeTo winner: AO3DuplicateEntry?
    ) -> Int? {
        guard let entryWords = entry.wordCount, let winnerWords = winner?.wordCount else {
            return nil
        }
        return entryWords - winnerWords
    }

    /// Returns true only when `winner` has strictly more words or chapters than `entry`,
    /// and `entry` does NOT exceed `winner` on either metric (so copies with extra text
    /// or deleted epilogues always require manual review).
    static func isStrictlySuperseded(
        entry: AO3DuplicateEntry,
        by winner: AO3DuplicateEntry
    ) -> Bool {
        if let loserWords = entry.wordCount, let winnerWords = winner.wordCount, loserWords > winnerWords {
            return false
        }
        if let loserCh = entry.chapterCurrent, let winnerCh = winner.chapterCurrent, loserCh > winnerCh {
            return false
        }
        if let loserWords = entry.wordCount, let winnerWords = winner.wordCount, winnerWords > loserWords {
            return true
        }
        if let loserCh = entry.chapterCurrent, let winnerCh = winner.chapterCurrent, winnerCh > loserCh {
            return true
        }
        return false
    }

    var strictlySupersededLosers: [(entry: AO3DuplicateEntry, cluster: AO3DuplicateCluster)] {
        var matches: [(AO3DuplicateEntry, AO3DuplicateCluster)] = []
        for cluster in clusters {
            guard let winner = cluster.winnerEntry else { continue }
            for entry in cluster.loserEntries where Self.isStrictlySuperseded(entry: entry, by: winner) {
                matches.append((entry, cluster))
            }
        }
        return matches
    }

    var filteredWIPs: [StaleWIPItem] {
        let now = Date()
        let query = wipSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return staleWIPs.filter { item in
            if !wipShowDismissed && item.isDismissed { return false }
            if wipHideSkipped && item.isSkipped { return false }
            if wipOnlyStartedOrReadLater && !(item.isReadLater || item.readPercent > 0) { return false }
            let refDate: Date? = wipDateBasis == .ao3Updated
                ? (item.updatedDate ?? item.publishedDate)
                : item.dateAdded
            if !wipAgeFilter.matches(date: refDate, now: now) { return false }
            if !query.isEmpty {
                let titleMatch = item.title.lowercased().contains(query)
                let authorMatch = item.authors.joined(separator: " ").lowercased().contains(query)
                if !titleMatch && !authorMatch { return false }
            }
            return true
        }
    }

    var filteredGapReports: [SeriesGapReport] {
        let query = gapSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return gapReports.filter { report in
            switch gapFilter {
            case .all:
                break
            case .infixOnly:
                let minPresent = report.presentIndices.min() ?? 1
                if !report.missingIndices.contains(where: { $0 > minPresent }) { return false }
            case .prefixOnly:
                let minPresent = report.presentIndices.min() ?? 1
                if !report.missingIndices.contains(where: { $0 < minPresent }) { return false }
            }
            if !query.isEmpty {
                let nameMatch = report.seriesName.lowercased().contains(query)
                let authorMatch = report.authors.joined(separator: " ").lowercased().contains(query)
                if !nameMatch && !authorMatch { return false }
            }
            return true
        }
    }

    var filteredUnlinkedSeries: [UnlinkedSeriesItem] {
        let query = sequelSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return unlinkedSeriesItems }
        return unlinkedSeriesItems.filter { item in
            item.title.lowercased().contains(query)
                || item.authors.joined(separator: " ").lowercased().contains(query)
                || item.seriesEntries.contains { $0.name.lowercased().contains(query) }
        }
    }

    var filteredSequelChecks: [SequelCheckSeriesItem] {
        let query = sequelSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sequelCheckItems.filter { item in
            if !sequelShowDismissed && item.isDismissed { return false }
            if sequelOnlyFinishedReading && !item.isFinishedReading { return false }
            if !query.isEmpty {
                let nameMatch = item.seriesName.lowercased().contains(query)
                let authorMatch = item.authors.joined(separator: " ").lowercased().contains(query)
                if !nameMatch && !authorMatch { return false }
            }
            return true
        }
    }

    // MARK: - Partial Row Selection

    var selectedWIPCountInFilter: Int {
        filteredWIPs.reduce(0) { $0 + (selectedWIPIDs.contains($1.calibreID) ? 1 : 0) }
    }

    var exportTargetWIPs: [StaleWIPItem] {
        let filtered = filteredWIPs
        let selected = filtered.filter { selectedWIPIDs.contains($0.calibreID) }
        return selected.isEmpty ? filtered : selected
    }

    func toggleWIPSelection(_ calibreID: Int) {
        if selectedWIPIDs.contains(calibreID) {
            selectedWIPIDs.remove(calibreID)
        } else {
            selectedWIPIDs.insert(calibreID)
        }
    }

    func selectAllFilteredWIPs() {
        selectedWIPIDs.formUnion(filteredWIPs.map(\.calibreID))
    }

    func clearWIPSelection() {
        selectedWIPIDs.removeAll()
    }

    var selectedGapCountInFilter: Int {
        filteredGapReports.reduce(0) { $0 + (selectedGapKeys.contains($1.seriesKey) ? 1 : 0) }
    }

    var exportTargetGapReports: [SeriesGapReport] {
        let filtered = filteredGapReports
        let selected = filtered.filter { selectedGapKeys.contains($0.seriesKey) }
        return selected.isEmpty ? filtered : selected
    }

    func toggleGapSelection(_ seriesKey: String) {
        if selectedGapKeys.contains(seriesKey) {
            selectedGapKeys.remove(seriesKey)
        } else {
            selectedGapKeys.insert(seriesKey)
        }
    }

    func selectAllFilteredGaps() {
        selectedGapKeys.formUnion(filteredGapReports.map(\.seriesKey))
    }

    func clearGapSelection() {
        selectedGapKeys.removeAll()
    }

    var selectedSequelCountInFilter: Int {
        filteredSequelChecks.reduce(0) { $0 + (selectedSequelKeys.contains($1.seriesKey) ? 1 : 0) }
    }

    var exportTargetSequelChecks: [SequelCheckSeriesItem] {
        let filtered = filteredSequelChecks
        let selected = filtered.filter { selectedSequelKeys.contains($0.seriesKey) }
        return selected.isEmpty ? filtered : selected
    }

    func toggleSequelSelection(_ seriesKey: String) {
        if selectedSequelKeys.contains(seriesKey) {
            selectedSequelKeys.remove(seriesKey)
        } else {
            selectedSequelKeys.insert(seriesKey)
        }
    }

    func selectAllFilteredSequels() {
        selectedSequelKeys.formUnion(filteredSequelChecks.map(\.seriesKey))
    }

    func clearSequelSelection() {
        selectedSequelKeys.removeAll()
    }

}
