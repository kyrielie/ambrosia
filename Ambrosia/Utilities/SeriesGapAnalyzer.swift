import Foundation

/// Item in a series gap report representing either a present or missing part.
struct SeriesGapItem: Identifiable, Sendable, Equatable {
    var id: Int { partIndex }
    let partIndex: Int
    let isPresent: Bool
    let isHidden: Bool
    let title: String
    let wordCount: Int?
    let workID: String?
    let url: URL?
    let calibreID: Int?

    init(
        partIndex: Int,
        isPresent: Bool,
        isHidden: Bool = false,
        title: String,
        wordCount: Int?,
        workID: String?,
        url: URL?,
        calibreID: Int? = nil
    ) {
        self.partIndex = partIndex
        self.isPresent = isPresent
        self.isHidden = isHidden
        self.title = title
        self.wordCount = wordCount
        self.workID = workID
        self.url = url
        self.calibreID = calibreID
    }
}

/// Comprehensive report on missing sequential works or gaps in a fanfiction series.
struct SeriesGapReport: Sendable, Equatable {
    let seriesKey: String
    let seriesName: String
    let ao3SeriesID: String?
    let authors: [String]
    let presentIndices: [Int]
    let missingIndices: [Int]
    let hiddenIndices: [Int]
    let totalKnownParts: Int
    let items: [SeriesGapItem]

    init(
        seriesKey: String,
        seriesName: String,
        ao3SeriesID: String?,
        authors: [String],
        presentIndices: [Int],
        missingIndices: [Int],
        hiddenIndices: [Int] = [],
        totalKnownParts: Int,
        items: [SeriesGapItem]
    ) {
        self.seriesKey = seriesKey
        self.seriesName = seriesName
        self.ao3SeriesID = ao3SeriesID
        self.authors = authors
        self.presentIndices = presentIndices
        self.missingIndices = missingIndices
        self.hiddenIndices = hiddenIndices
        self.totalKnownParts = totalKnownParts
        self.items = items
    }

    /// Direct URLs for missing works or the canonical series page on AO3.
    var targetDownloadURLs: [URL] {
        var urls: [URL] = []
        for item in items where !item.isPresent && !item.isHidden {
            if let url = item.url {
                urls.append(url)
            }
        }
        if urls.isEmpty, let ao3SeriesID, let seriesURL = URL(string: "https://archiveofourown.org/series/\(ao3SeriesID)") {
            urls.append(seriesURL)
        }
        return urls
    }

    /// Progress fraction of local library coverage (0.0 to 1.0).
    var coverageFraction: Double {
        guard totalKnownParts > 0 else { return 0.0 }
        return Double(presentIndices.count) / Double(totalKnownParts)
    }

    /// Percentage string of library coverage (e.g. "40%").
    var coveragePercentageString: String {
        "\(Int(coverageFraction * 100))%"
    }
}

/// Analyzes series structures and detects missing prefix, infix, and known parts.
enum SeriesGapAnalyzer {

    /// Generates a gap report from a `SeriesGroup`.
    static func analyze(
        series: SeriesGroup,
        metadataByID: [Int: AO3MetadataRecord] = [:]
    ) -> SeriesGapReport {
        // Collect present & hidden works
        let presentSet = Set(series.workIndices.filter { $0 > 0 })
        let hiddenSet = Set(series.hiddenIndices.filter { $0 > 0 })
        let presentIndices = presentSet.sorted()
        let hiddenIndices = hiddenSet.sorted()
        let maxPresentOrHidden = max(presentIndices.last ?? 0, hiddenIndices.last ?? 0)
        let rawMax = max(maxPresentOrHidden, 1)
        let maxIndex = min(rawMax, presentSet.count + hiddenSet.count + 500)

        // Missing indices calculation: includes prefix gaps and infix gaps (excluding hidden parts)
        var missing = Set<Int>()
        for idx in 1...maxIndex where !presentSet.contains(idx) && !hiddenSet.contains(idx) {
            missing.insert(idx)
        }
        let missingIndices = Array(missing).sorted()
        let totalParts = max(maxIndex, (missingIndices.last ?? 0))

        // Determine canonical AO3 Series ID from metadata
        var ao3SeriesID: String?
        for work in series.works {
            if let meta = metadataByID[work.id] {
                for seriesEntry in meta.series where seriesEntry.name.caseInsensitiveCompare(series.seriesName) == .orderedSame {
                    if let id = seriesEntry.ao3ID, !id.isEmpty {
                        ao3SeriesID = id
                        break
                    }
                }
            }
            if ao3SeriesID != nil { break }
        }

        // Build item rows for every part from 1 to totalParts
        var items: [SeriesGapItem] = []

        // Map books by their series index
        var booksByPart: [Int: CalibreBook] = [:]
        for work in series.works {
            var matched = false
            if let meta = metadataByID[work.id] {
                for seriesEntry in meta.series where seriesEntry.name.caseInsensitiveCompare(series.seriesName) == .orderedSame {
                    booksByPart[seriesEntry.index] = work
                    matched = true
                }
            }
            if !matched, let fallbackIdx = series.displayIndex(for: work), booksByPart[fallbackIdx] == nil {
                booksByPart[fallbackIdx] = work
            }
        }

        for part in 1...totalParts {
            if presentSet.contains(part) {
                let book = booksByPart[part]
                let meta = book.flatMap { metadataByID[$0.id] }
                let title = book?.displayTitle ?? "Part \(part)"
                let words = meta?.wordCount ?? book?.wordCount
                let workID = meta?.workID
                let url = workID.flatMap { URL(string: "https://archiveofourown.org/works/\($0)") }
                items.append(SeriesGapItem(
                    partIndex: part,
                    isPresent: true,
                    title: title,
                    wordCount: words,
                    workID: workID,
                    url: url,
                    calibreID: book?.id
                ))
            } else if hiddenSet.contains(part) {
                items.append(SeriesGapItem(
                    partIndex: part,
                    isPresent: false,
                    isHidden: true,
                    title: "Part \(part) (Hidden)",
                    wordCount: nil,
                    workID: nil,
                    url: nil
                ))
            } else {
                let title = "Part \(part) (Missing)"
                let url: URL? = {
                    if let ao3SeriesID {
                        return URL(string: "https://archiveofourown.org/series/\(ao3SeriesID)")
                    }
                    return nil
                }()
                items.append(SeriesGapItem(
                    partIndex: part,
                    isPresent: false,
                    title: title,
                    wordCount: nil,
                    workID: nil,
                    url: url
                ))
            }
        }

        return SeriesGapReport(
            seriesKey: series.seriesKey,
            seriesName: series.seriesName,
            ao3SeriesID: ao3SeriesID,
            authors: series.allAuthors,
            presentIndices: presentIndices,
            missingIndices: missingIndices,
            hiddenIndices: hiddenIndices,
            totalKnownParts: totalParts,
            items: items
        )
    }
}
