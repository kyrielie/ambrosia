// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Coordinates duplicate cluster assembly, file/ZIP verification, state migration,
/// and trash target resolution for Library Health.
@MainActor
enum LibraryHealthDuplicatesCoordinator {

    static func loadClusters(
        snapshots: [AmbrosiaMetaDB.AO3HealthSnapshot],
        anthologyIDs: Set<Int>,
        library: CalibreLibrary,
        metaDB: AmbrosiaMetaDB
    ) async -> [AO3DuplicateCluster] {
        var workIDs: [Int: String] = [:]
        var dates: [Int: (published: String?, updated: String?)] = [:]
        for snap in snapshots {
            if let wid = snap.workID, !wid.isEmpty {
                workIDs[snap.calibreID] = wid
            }
            dates[snap.calibreID] = (snap.publishedDate, snap.updatedDate)
        }

        let grouped = Dictionary(grouping: workIDs.keys, by: { workIDs[$0] ?? "" })
            .filter { !$0.key.isEmpty && $0.value.count > 1 }
        let candidateIDs = grouped.values.flatMap { $0 }.filter { !anthologyIDs.contains($0) }

        guard !candidateIDs.isEmpty else {
            return []
        }

        let books = await library.bookSummaries(for: candidateIDs)
        let booksByID = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
        let metaByID = (try? await metaDB.ao3MetadataStore.ao3Metadata(for: candidateIDs)) ?? [:]
        let statesByID = await metaDB.readingHistoryStore.bookStates(for: candidateIDs)
        let datesAdded = await library.fetchDateAdded(for: candidateIDs)
        let annotationsByID = await metaDB.annotationStore.annotationCounts(for: candidateIDs)

        return CalibreDuplicateManager.buildClusters(
            workIDs: workIDs,
            dates: dates,
            booksByID: booksByID,
            metadataByID: metaByID,
            bookStatesByID: statesByID,
            annotationCountsByID: annotationsByID,
            anthologyIDs: anthologyIDs,
            datesAdded: datesAdded
        )
    }

    static func verifyClusters(
        _ snapshotClusters: [AO3DuplicateCluster],
        library: CalibreLibrary,
        libraryRoot: URL
    ) async -> [AO3DuplicateCluster]? {
        var updatedClusters = snapshotClusters
        for idx in updatedClusters.indices {
            if Task.isCancelled { return nil }
            let cluster = updatedClusters[idx]
            let winnerID = cluster.winnerID
            let loserIDs = cluster.loserIDs
            let allIDs = [winnerID] + loserIDs

            var urls: [Int: URL] = [:]
            for id in allIDs {
                if let url = await library.epubURL(calibreID: id) {
                    urls[id] = url
                } else if let rel = cluster.entries.first(where: { $0.calibreID == id })?.epubPath {
                    let fallback = libraryRoot.appendingPathComponent(rel)
                    if FileManager.default.fileExists(atPath: fallback.path) {
                        urls[id] = fallback
                    }
                }
            }

            let winnerURL = urls[winnerID]
            let loserURLMap = Dictionary(uniqueKeysWithValues: loserIDs.map { ($0, urls[$0]) })
            let verified = await Task.detached(priority: .utility) {
                let tiers = DuplicateVerificationService.verifyCluster(
                    winnerURL: winnerURL,
                    loserURLs: loserURLMap
                )
                var sizes: [Int: Int64] = [:]
                for (id, url) in urls {
                    if let sz = DuplicateVerificationService.fileSize(of: url) {
                        sizes[id] = sz
                    }
                }
                return (tiers, sizes)
            }.value

            if Task.isCancelled { return nil }

            let newEntries = cluster.entries.map { entry -> AO3DuplicateEntry in
                var copy = entry
                copy.fileSizeBytes = verified.1[entry.calibreID]
                if !entry.isWinner {
                    copy.matchTier = verified.0[entry.calibreID]
                }
                return copy
            }
            updatedClusters[idx] = AO3DuplicateCluster(
                workID: cluster.workID,
                title: cluster.title,
                winnerID: cluster.winnerID,
                loserIDs: cluster.loserIDs,
                entries: newEntries
            )
        }
        return Task.isCancelled ? nil : updatedClusters
    }

    static func prepareSafeRemovalCommand(
        clusters: [AO3DuplicateCluster],
        includeContentMatches: Bool,
        libraryPath: String?
    ) -> String {
        let targetTiers = matchTiers(includeContentMatches: includeContentMatches)
        let targetIDs = clusters.flatMap { cluster in
            cluster.loserEntries
                .filter { entry in entry.matchTier.map { targetTiers.contains($0) } ?? false }
                .map(\.calibreID)
        }
        return CalibreDuplicateManager.calibrePruneCLICommand(
            loserIDs: targetIDs,
            libraryPath: libraryPath
        )
    }

    static func migrateCluster(
        _ cluster: AO3DuplicateCluster,
        metaDB: AmbrosiaMetaDB
    ) async throws {
        for loserID in cluster.loserIDs {
            try await metaDB.readingHistoryStore.transferBookState(
                fromLoserID: loserID,
                toWinnerID: cluster.winnerID
            )
        }
    }

    static func migrateExactDuplicates(
        clusters: [AO3DuplicateCluster],
        includeContentMatches: Bool,
        metaDB: AmbrosiaMetaDB
    ) async -> (migratedCount: Int, failedCount: Int, succeededWorkIDs: [String], lastError: Error?) {
        let targetTiers = matchTiers(includeContentMatches: includeContentMatches)
        var migratedCount = 0
        var failedCount = 0
        var succeededWorkIDs: [String] = []
        var lastError: Error?

        for cluster in clusters {
            let matchingLosers = cluster.loserEntries.filter { entry in
                entry.matchTier.map { targetTiers.contains($0) } ?? false
            }
            guard !matchingLosers.isEmpty else { continue }
            var clusterSucceeded = true
            for loser in matchingLosers {
                do {
                    try await metaDB.readingHistoryStore.transferBookState(
                        fromLoserID: loser.calibreID,
                        toWinnerID: cluster.winnerID
                    )
                    migratedCount += 1
                } catch {
                    clusterSucceeded = false
                    failedCount += 1
                    lastError = error
                }
            }
            if clusterSucceeded {
                succeededWorkIDs.append(cluster.workID)
            }
        }
        return (migratedCount, failedCount, succeededWorkIDs, lastError)
    }

    static func migrateAllClusters(
        _ clusters: [AO3DuplicateCluster],
        metaDB: AmbrosiaMetaDB
    ) async -> (migratedCount: Int, succeededWorkIDs: [String], error: Error?) {
        var migrated = 0
        var succeededWorkIDs: [String] = []
        for cluster in clusters {
            guard !cluster.loserIDs.isEmpty else { continue }
            do {
                try await migrateCluster(cluster, metaDB: metaDB)
                succeededWorkIDs.append(cluster.workID)
                migrated += 1
            } catch {
                return (migrated, succeededWorkIDs, error)
            }
        }
        return (migrated, succeededWorkIDs, nil)
    }

    static func predictedTrashDestination(activePath: String?) -> TrashDestination {
        guard let activePath else { return .macOSTrash }
        return CalibreTrashManager.predictedDestination(for: URL(fileURLWithPath: activePath))
    }

    static func exactDuplicateTrashTargets(
        clusters: [AO3DuplicateCluster],
        includeContentMatches: Bool
    ) -> (winnerByLoserID: [Int: Int], loserIDs: [Int]) {
        let targetTiers = matchTiers(includeContentMatches: includeContentMatches)
        var winnerByLoserID: [Int: Int] = [:]
        var loserIDs: [Int] = []
        for cluster in clusters {
            for entry in cluster.loserEntries {
                if let tier = entry.matchTier, targetTiers.contains(tier) {
                    winnerByLoserID[entry.calibreID] = cluster.winnerID
                    loserIDs.append(entry.calibreID)
                }
            }
        }
        return (winnerByLoserID, loserIDs)
    }

    static func supersededTrashTargets(
        from targets: [(entry: AO3DuplicateEntry, cluster: AO3DuplicateCluster)]
    ) -> (winnerByLoserID: [Int: Int], loserIDs: [Int]) {
        var winnerByLoserID: [Int: Int] = [:]
        var loserIDs: [Int] = []
        for (entry, cluster) in targets {
            winnerByLoserID[entry.calibreID] = cluster.winnerID
            loserIDs.append(entry.calibreID)
        }
        return (winnerByLoserID, loserIDs)
    }

    private static func matchTiers(includeContentMatches: Bool) -> Set<DuplicateMatchTier> {
        includeContentMatches ? [.exactFileMatch, .contentMatch] : [.exactFileMatch]
    }
}
