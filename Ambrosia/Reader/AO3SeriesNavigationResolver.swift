// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A local library work adjacent to the currently open work within a single series.
struct AO3SeriesAdjacentWork: Equatable, Sendable {
    let calibreID: Int
    let title: String
    let partIndex: Int
}

/// Resolved inline navigation links for one series membership of the current work.
/// Works belonging to multiple series receive one entry per membership.
struct AO3SeriesNavigationEntry: Equatable, Sendable {
    let seriesName: String
    let ao3SeriesID: String?
    let currentPartIndex: Int
    let totalLocalParts: Int
    let previousWork: AO3SeriesAdjacentWork?
    let nextWork: AO3SeriesAdjacentWork?
    let firstWork: AO3SeriesAdjacentWork?
    let hasGapBefore: Bool
    let hasGapAfter: Bool
}

/// Resolves per-series adjacent works from local `SeriesCacheEntry` rows.
/// Modeled on Nectar's multi-series navigation model so works belonging to
/// multiple series never collapse to a single "first membership wins" link.
enum AO3SeriesNavigationResolver {
    static func resolve(
        currentCalibreID: Int,
        memberships: [SeriesCacheEntry],
        allSeriesEntries: [SeriesCacheEntry],
        titlesByCalibreID: [Int: String],
        duplicateLosers: Set<Int> = [],
        excludedIDs: Set<Int> = []
    ) -> [AO3SeriesNavigationEntry] {
        let ownMemberships = memberships
            .filter { $0.calibreID == currentCalibreID && !$0.isAnthology }
            .sorted { lhs, rhs in
                if lhs.seriesName != rhs.seriesName {
                    return lhs.seriesName.localizedCaseInsensitiveCompare(rhs.seriesName) == .orderedAscending
                }
                return lhs.seriesIndex < rhs.seriesIndex
            }
        guard !ownMemberships.isEmpty else { return [] }

        let entriesByKey = Dictionary(grouping: allSeriesEntries, by: { $0.seriesKey })
        var seenKeys: Set<String> = []
        var results: [AO3SeriesNavigationEntry] = []

        for membership in ownMemberships {
            guard seenKeys.insert(membership.seriesKey).inserted else { continue }
            let rawMembers = (entriesByKey[membership.seriesKey] ?? [])
                .filter { !$0.isAnthology && (!excludedIDs.contains($0.calibreID) || $0.calibreID == currentCalibreID) }

            var byIndex: [Int: SeriesCacheEntry] = [:]
            for candidate in rawMembers.sorted(by: { $0.calibreID < $1.calibreID }) {
                if let existing = byIndex[candidate.seriesIndex] {
                    if candidate.calibreID == currentCalibreID {
                        byIndex[candidate.seriesIndex] = candidate
                    } else if existing.calibreID != currentCalibreID,
                              duplicateLosers.contains(existing.calibreID),
                              !duplicateLosers.contains(candidate.calibreID) {
                        byIndex[candidate.seriesIndex] = candidate
                    }
                } else {
                    byIndex[candidate.seriesIndex] = candidate
                }
            }

            let ordered = byIndex.values.sorted { $0.seriesIndex < $1.seriesIndex }
            let currentIdx = membership.seriesIndex

            let prevEntry = ordered.last(where: { $0.seriesIndex < currentIdx && $0.calibreID != currentCalibreID })
            let nextEntry = ordered.first(where: { $0.seriesIndex > currentIdx && $0.calibreID != currentCalibreID })
            let firstEntry = ordered.first(where: { $0.seriesIndex == 1 && $0.calibreID != currentCalibreID })

            func makeAdjacent(_ entry: SeriesCacheEntry?) -> AO3SeriesAdjacentWork? {
                guard let entry else { return nil }
                let title = titlesByCalibreID[entry.calibreID] ?? "Part \(entry.seriesIndex)"
                return AO3SeriesAdjacentWork(
                    calibreID: entry.calibreID,
                    title: title,
                    partIndex: entry.seriesIndex
                )
            }

            let previousWork = makeAdjacent(prevEntry)
            let nextWork = makeAdjacent(nextEntry)
            let firstWork: AO3SeriesAdjacentWork? = {
                guard currentIdx > 1,
                      let first = makeAdjacent(firstEntry),
                      first.calibreID != previousWork?.calibreID else {
                    return nil
                }
                return first
            }()

            let hasGapBefore = prevEntry.map { currentIdx - $0.seriesIndex > 1 } ?? (currentIdx > 1)
            let hasGapAfter = nextEntry.map { $0.seriesIndex - currentIdx > 1 } ?? false

            results.append(AO3SeriesNavigationEntry(
                seriesName: membership.seriesName,
                ao3SeriesID: membership.ao3SeriesID,
                currentPartIndex: currentIdx,
                totalLocalParts: ordered.count,
                previousWork: previousWork,
                nextWork: nextWork,
                firstWork: firstWork,
                hasGapBefore: hasGapBefore,
                hasGapAfter: hasGapAfter
            ))
        }

        return results
    }
}
