import AppKit
import Foundation
import Observation

extension LibraryHealthViewModel {

    // MARK: - Loading

    func loadIfNeeded(session: LibrarySession) async {
        if hasLoadedOnce,
           !isLoading,
           lastLoadedPath == session.activePath,
           lastLoadedIncludeNonAO3 == includeNonAO3Works {
            if let library = session.library,
               let currentFP = await library.libraryFingerprint(),
               LibraryFingerprint.isUnchanged(stored: lastLoadedFingerprint, current: currentFP) {
                isCurrentScanOutdated = false
                return
            }
        }
        await reload(session: session)
    }

    func reload(session: LibrarySession) async {
        reloadGeneration &+= 1
        let generation = reloadGeneration
        let expectedPath = session.activePath
        verificationTask?.cancel()
        verificationTask = nil
        isVerifyingExactDuplicates = false
        lastLoadedPath = expectedPath
        isLoading = true
        verificationComplete = false
        statusMessage = nil

        guard let metaDB = session.metaDB, let library = session.library else {
            clusters = []
            staleWIPs = []
            gapReports = []
            unlinkedSeriesItems = []
            sequelCheckItems = []
            isLoading = false
            return
        }

        async let snapshotsTask = metaDB.ao3MetadataStore.allAO3HealthSnapshots()
        async let cacheAnthologiesTask = metaDB.ao3MetadataStore.allAnthologyCacheIDs()
        async let commentAnthologiesTask = library.anthologyBookIDs()
        async let calibreSeriesBookIDsTask = library.fetchCalibreSeriesBookIDs()
        async let ao3PublisherIDsTask = library.ao3PublisherBookIDs()
        async let wipDismissalsTask = metaDB.maintenanceStore.dismissedMaintenanceKeys(kind: Self.dismissalKindWIP)
        async let sequelDismissalsTask = metaDB.maintenanceStore.dismissedMaintenanceKeys(kind: Self.dismissalKindSequel)

        let snapshots = await snapshotsTask
        let anthologyIDs = await cacheAnthologiesTask.union(commentAnthologiesTask)
        let calibreSeriesBookIDs = await calibreSeriesBookIDsTask
        let ao3PublisherIDs = await ao3PublisherIDsTask
        let ao3BookIDs = ao3PublisherIDs.union(
            snapshots.compactMap { ($0.workID?.isEmpty == false) ? $0.calibreID : nil }
        )
        let wipDismissals = await wipDismissalsTask
        let sequelDismissals = await sequelDismissalsTask

        guard generation == reloadGeneration, !Task.isCancelled, session.activePath == expectedPath else {
            if generation == reloadGeneration { isLoading = false }
            return
        }

        // 1. Build Duplicates
        await loadDuplicates(
            snapshots: snapshots,
            anthologyIDs: anthologyIDs,
            library: library,
            metaDB: metaDB
        )

        guard generation == reloadGeneration, !Task.isCancelled, session.activePath == expectedPath else {
            if generation == reloadGeneration { isLoading = false }
            return
        }

        // 2. Build Stale WIPs
        await loadStaleWIPs(
            snapshots: snapshots,
            ao3BookIDs: ao3BookIDs,
            wipDismissals: wipDismissals,
            session: session
        )

        guard generation == reloadGeneration, !Task.isCancelled, session.activePath == expectedPath else {
            if generation == reloadGeneration { isLoading = false }
            return
        }

        // 3. Build Series Gaps & Sequels
        await loadSeriesHealth(
            inputs: SeriesHealthInputs(
                snapshots: snapshots,
                ao3BookIDs: ao3BookIDs,
                anthologyIDs: anthologyIDs,
                calibreSeriesBookIDs: calibreSeriesBookIDs,
                sequelDismissals: sequelDismissals
            ),
            session: session
        )

        guard generation == reloadGeneration, !Task.isCancelled, session.activePath == expectedPath else {
            if generation == reloadGeneration { isLoading = false }
            return
        }

        let validWIPIDs = Set(staleWIPs.map(\.calibreID))
        selectedWIPIDs.formIntersection(validWIPIDs)
        let validGapKeys = Set(gapReports.map(\.seriesKey))
        selectedGapKeys.formIntersection(validGapKeys)
        let validSequelKeys = Set(sequelCheckItems.map(\.seriesKey))
        selectedSequelKeys.formIntersection(validSequelKeys)

        let scannedAt = Date()
        let currentFingerprint = await library.libraryFingerprint()
        guard generation == reloadGeneration, !Task.isCancelled, session.activePath == expectedPath else {
            if generation == reloadGeneration { isLoading = false }
            return
        }
        hasLoadedOnce = true
        lastLoadedFingerprint = currentFingerprint
        lastLoadedIncludeNonAO3 = includeNonAO3Works
        lastScannedAt = scannedAt
        isCurrentScanOutdated = false

        if let currentFingerprint {
            let defaultStaleWIPCount = staleWIPs.filter { item in
                !item.isDismissed
                    && !item.isSkipped
                    && WIPAgeFilter.overOneYear.matches(date: item.updatedDate ?? item.publishedDate, now: scannedAt)
            }.count
            let summary = LibraryHealthSummary(
                fingerprint: currentFingerprint,
                includeNonAO3Works: includeNonAO3Works,
                scannedAt: scannedAt,
                duplicateClusterCount: clusters.count,
                duplicateLoserCount: clusters.flatMap(\.loserEntries).count,
                staleWIPCount: defaultStaleWIPCount,
                seriesGapCount: gapReports.count,
                unlinkedSeriesCount: unlinkedSeriesItems.count,
                sequelQueueCount: sequelCheckItems.filter { !$0.isDismissed }.count
            )
            try? await metaDB.maintenanceStore.saveLibraryHealthSummary(summary)
            guard generation == reloadGeneration, !Task.isCancelled, session.activePath == expectedPath else {
                if generation == reloadGeneration { isLoading = false }
                return
            }
            session.applyHealthSummary(summary, currentFingerprint: currentFingerprint)
        }

        isLoading = false
        startExactDuplicateVerification(session: session)
    }

    func loadDuplicates(
        snapshots: [AmbrosiaMetaDB.AO3HealthSnapshot],
        anthologyIDs: Set<Int>,
        library: CalibreLibrary,
        metaDB: AmbrosiaMetaDB
    ) async {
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
            clusters = []
            return
        }

        let books = await library.bookSummaries(for: candidateIDs)
        let booksByID = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
        let metaByID = (try? await metaDB.ao3MetadataStore.ao3Metadata(for: candidateIDs)) ?? [:]
        let statesByID = await metaDB.readingHistoryStore.bookStates(for: candidateIDs)
        let datesAdded = await library.fetchDateAdded(for: candidateIDs)
        let annotationsByID = await metaDB.annotationStore.annotationCounts(for: candidateIDs)

        clusters = CalibreDuplicateManager.buildClusters(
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

    func loadStaleWIPs(
        snapshots: [AmbrosiaMetaDB.AO3HealthSnapshot],
        ao3BookIDs: Set<Int>,
        wipDismissals: Set<String>,
        session: LibrarySession
    ) async {
        guard let library = session.library, let metaDB = session.metaDB else { return }
        let wipSnaps = snapshots.filter {
            $0.isComplete == false && (includeNonAO3Works || ao3BookIDs.contains($0.calibreID))
        }
        let wipIDs = wipSnaps.map(\.calibreID)
        guard !wipIDs.isEmpty else {
            staleWIPs = []
            return
        }

        let books = await library.bookSummaries(for: wipIDs)
        let booksByID = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
        let datesAdded = await library.fetchDateAdded(for: wipIDs)
        let statesByID = await metaDB.readingHistoryStore.bookStates(for: wipIDs)
        let skippedIDs = await metaDB.maintenanceStore.effectiveCollectionBookIDs(collectionID: SystemCollectionID.skipped)
        let readLaterIDs = session.effectiveReadLaterIDs

        var items: [StaleWIPItem] = []
        items.reserveCapacity(wipSnaps.count)
        for snap in wipSnaps {
            guard let book = booksByID[snap.calibreID] else { continue }
            let upd = snap.updatedDate.flatMap { parseISODate($0) }
            let pub = snap.publishedDate.flatMap { parseISODate($0) }
            items.append(StaleWIPItem(
                calibreID: snap.calibreID,
                workID: snap.workID,
                title: book.displayTitle,
                authors: book.authors,
                chapterCurrent: snap.chapterCurrent,
                chapterTotal: snap.chapterTotal,
                wordCount: snap.wordCount ?? book.wordCount,
                updatedDate: upd,
                publishedDate: pub,
                dateAdded: datesAdded[snap.calibreID],
                isSkipped: skippedIDs.contains(snap.calibreID),
                isReadLater: readLaterIDs.contains(snap.calibreID),
                readPercent: statesByID[snap.calibreID]?.totalReadPercent ?? 0,
                isDismissed: wipDismissals.contains("\(snap.calibreID)"),
                seriesEntries: snap.series
            ))
        }
        items.sort { ($0.updatedDate ?? $0.publishedDate ?? .distantPast) < ($1.updatedDate ?? $1.publishedDate ?? .distantPast) }
        staleWIPs = items
    }

    struct SeriesHealthInputs {
        let snapshots: [AmbrosiaMetaDB.AO3HealthSnapshot]
        let ao3BookIDs: Set<Int>
        let anthologyIDs: Set<Int>
        let calibreSeriesBookIDs: Set<Int>
        let sequelDismissals: Set<String>
    }

    func loadSeriesHealth(
        inputs: SeriesHealthInputs,
        session: LibrarySession
    ) async {
        guard let library = session.library, let metaDB = session.metaDB else { return }
        let snapshots = inputs.snapshots
        let ao3BookIDs = inputs.ao3BookIDs
        let anthologyIDs = inputs.anthologyIDs
        let calibreSeriesBookIDs = inputs.calibreSeriesBookIDs
        let sequelDismissals = inputs.sequelDismissals
        let snapshotByID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.calibreID, $0) })
        // Unlinked local series
        let unlinkedSnaps = snapshots.filter {
            !$0.series.isEmpty
                && !calibreSeriesBookIDs.contains($0.calibreID)
                && (includeNonAO3Works || ao3BookIDs.contains($0.calibreID))
        }
        let unlinkedIDs = unlinkedSnaps.map(\.calibreID)
        let unlinkedBooks = unlinkedIDs.isEmpty ? [] : await library.bookSummaries(for: unlinkedIDs)
        let unlinkedByID = Dictionary(uniqueKeysWithValues: unlinkedBooks.map { ($0.id, $0) })
        unlinkedSeriesItems = unlinkedSnaps.compactMap { snap in
            guard let book = unlinkedByID[snap.calibreID] else { return nil }
            return UnlinkedSeriesItem(
                calibreID: snap.calibreID,
                workID: snap.workID,
                title: book.displayTitle,
                authors: book.authors,
                seriesEntries: snap.series
            )
        }

        // Series gaps & sequel queue
        let rawEntries = await metaDB.ao3MetadataStore.allSeriesCacheEntries()
        let allEntries = includeNonAO3Works
            ? rawEntries
            : rawEntries.filter { ao3BookIDs.contains($0.calibreID) || ($0.ao3SeriesID?.isEmpty == false) }
        let allSeriesIDs = Array(Set(allEntries.map(\.calibreID)))
        guard !allSeriesIDs.isEmpty else {
            gapReports = []
            gapExportMetaByKey = [:]
            sequelCheckItems = []
            return
        }

        let seriesBooks = await library.bookSummaries(for: allSeriesIDs)
        let seriesDatesAdded = await library.fetchDateAdded(for: allSeriesIDs)
        let booksByID = Dictionary(uniqueKeysWithValues: seriesBooks.map { ($0.id, $0) })
        var metaByID: [Int: AO3MetadataRecord] = [:]
        metaByID.reserveCapacity(allSeriesIDs.count)
        for id in allSeriesIDs {
            guard let snap = snapshotByID[id] else { continue }
            metaByID[id] = AO3MetadataRecord(
                storyURL: nil,
                workID: snap.workID,
                authors: [],
                kudosCount: nil,
                wordCount: snap.wordCount,
                chapterCurrent: snap.chapterCurrent,
                chapterTotal: snap.chapterTotal,
                isComplete: snap.isComplete ?? false,
                language: nil,
                publishedDate: snap.publishedDate,
                updatedDate: snap.updatedDate,
                fandoms: [],
                relationships: [],
                characters: [],
                additionalTags: [],
                categories: [],
                ao3Collections: [],
                series: snap.series,
                rating: nil,
                warnings: [],
                extractedAt: snap.extractedAt,
                isRestricted: nil
            )
        }
        let statesByID = await metaDB.readingHistoryStore.bookStates(for: allSeriesIDs)
        let duplicateLoserIDs = await library.duplicateLoserBookIDs()
        let finishedIDs = await metaDB.maintenanceStore.effectiveCollectionBookIDs(collectionID: SystemCollectionID.finished)
        let groups = buildSeriesGroups(
            allEntries: allEntries,
            byID: booksByID,
            seriesMetadata: metaByID,
            anthologyIDs: anthologyIDs,
            duplicateLoserIDs: duplicateLoserIDs
        )

        var reports: [SeriesGapReport] = []
        var gapMeta: [String: SeriesGapExportMeta] = [:]
        var sequels: [SequelCheckSeriesItem] = []

        for (_, group) in groups {
            let report = SeriesGapAnalyzer.analyze(series: group, metadataByID: metaByID)
            if !report.missingIndices.isEmpty {
                reports.append(report)
                let latestUpdated = group.works.compactMap { work -> Date? in
                    guard let snap = snapshotByID[work.id] else { return nil }
                    return (snap.updatedDate ?? snap.publishedDate).flatMap { parseISODate($0) }
                }.max()
                let latestAdded = group.works.compactMap { seriesDatesAdded[$0.id] }.max()
                let totalWords = group.works.reduce(0) { acc, work in
                    acc + (snapshotByID[work.id]?.wordCount ?? work.wordCount ?? 0)
                }
                gapMeta[report.seriesKey] = SeriesGapExportMeta(
                    latestUpdatedDate: latestUpdated,
                    latestDateAdded: latestAdded,
                    totalWords: totalWords
                )
            }
            if let ao3SID = report.ao3SeriesID, !ao3SID.isEmpty, let latestWork = group.works.last {
                let latestSnap = snapshotByID[latestWork.id]
                let isComplete = latestSnap?.isComplete ?? false
                let isFinished = (statesByID[latestWork.id]?.totalReadPercent ?? 0) >= 0.9
                    || finishedIDs.contains(latestWork.id)
                if isComplete || isFinished {
                    let presentWorkIDs = group.works.compactMap { work -> String? in
                        guard let wid = snapshotByID[work.id]?.workID, !wid.isEmpty else { return nil }
                        return wid
                    }
                    let latestUpdated = (latestSnap?.updatedDate ?? latestSnap?.publishedDate).flatMap { parseISODate($0) }
                    sequels.append(SequelCheckSeriesItem(
                        seriesKey: group.seriesKey,
                        seriesName: group.seriesName,
                        ao3SeriesID: ao3SID,
                        authors: group.allAuthors,
                        presentCount: group.works.count,
                        presentWorkIDs: presentWorkIDs,
                        latestCalibreID: latestWork.id,
                        latestTitle: latestWork.displayTitle,
                        isLatestComplete: isComplete,
                        isFinishedReading: isFinished,
                        isDismissed: sequelDismissals.contains(group.seriesKey),
                        latestUpdatedDate: latestUpdated
                    ))
                }
            }
        }

        gapReports = reports.sorted { $0.coverageFraction > $1.coverageFraction }
        gapExportMetaByKey = gapMeta
        sequelCheckItems = sequels.sorted { $0.seriesName.localizedCaseInsensitiveCompare($1.seriesName) == .orderedAscending }
    }

    // MARK: - Exact Duplicate Verification

    func startExactDuplicateVerification(session: LibrarySession) {
        verificationTask?.cancel()
        verificationGeneration &+= 1
        let generation = verificationGeneration
        guard let libraryRoot = session.activeURL,
              let library = session.library,
              !clusters.isEmpty else {
            isVerifyingExactDuplicates = false
            verificationComplete = true
            return
        }

        isVerifyingExactDuplicates = true
        let snapshotClusters = clusters
        verificationTask = Task { [weak self] in
            defer {
                if self?.verificationGeneration == generation {
                    self?.isVerifyingExactDuplicates = false
                }
            }
            var updatedClusters = snapshotClusters
            for idx in updatedClusters.indices {
                if Task.isCancelled { return }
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

                if Task.isCancelled { return }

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

            guard let self, !Task.isCancelled, self.verificationGeneration == generation else { return }
            self.clusters = updatedClusters
            self.isVerifyingExactDuplicates = false
            self.verificationComplete = true
        }
    }

    // MARK: - Actions

    func setWinner(clusterID: String, newWinnerID: Int, session: LibrarySession) {
        guard let idx = clusters.firstIndex(where: { $0.workID == clusterID }) else { return }
        clusters[idx] = clusters[idx].withWinner(newWinnerID)
        statusMessage = "Set Calibre ID #\(newWinnerID) as preferred winner."
        startExactDuplicateVerification(session: session)
    }

    func migrateCluster(_ cluster: AO3DuplicateCluster, session: LibrarySession) {
        guard let metaDB = session.metaDB else { return }
        Task {
            do {
                for loserID in cluster.loserIDs {
                    try await metaDB.readingHistoryStore.transferBookState(fromLoserID: loserID, toWinnerID: cluster.winnerID)
                }
                migratedClusterIDs.insert(cluster.workID)
                statusMessage = "Migrated state for \"\(cluster.title)\"."
            } catch {
                statusMessage = "Migration failed: \(error.localizedDescription)"
            }
        }
    }

    func prepareSafeRemovalCommand(includeContentMatches: Bool, session: LibrarySession) -> String {
        let targetTiers: Set<DuplicateMatchTier> = includeContentMatches
            ? [.exactFileMatch, .contentMatch]
            : [.exactFileMatch]
        let targetIDs = clusters.flatMap { cluster in
            cluster.loserEntries
                .filter { entry in entry.matchTier.map { targetTiers.contains($0) } ?? false }
                .map(\.calibreID)
        }
        return CalibreDuplicateManager.calibrePruneCLICommand(
            loserIDs: targetIDs,
            libraryPath: session.activePath
        )
    }

    func migrateExactDuplicates(includeContentMatches: Bool, session: LibrarySession) async -> Int {
        guard let metaDB = session.metaDB else { return 0 }
        let targetTiers: Set<DuplicateMatchTier> = includeContentMatches
            ? [.exactFileMatch, .contentMatch]
            : [.exactFileMatch]
        var migratedCount = 0
        var failedCount = 0
        var lastError: Error?
        for cluster in clusters {
            let matchingLosers = cluster.loserEntries.filter { entry in
                entry.matchTier.map { targetTiers.contains($0) } ?? false
            }
            guard !matchingLosers.isEmpty else { continue }
            var clusterSucceeded = true
            for loser in matchingLosers {
                do {
                    try await metaDB.readingHistoryStore.transferBookState(fromLoserID: loser.calibreID, toWinnerID: cluster.winnerID)
                    migratedCount += 1
                } catch {
                    clusterSucceeded = false
                    failedCount += 1
                    lastError = error
                }
            }
            if clusterSucceeded {
                migratedClusterIDs.insert(cluster.workID)
            }
        }
        if failedCount > 0 {
            let detail = lastError?.localizedDescription ?? "Unknown database error."
            statusMessage = "Migrated \(migratedCount) work(s); \(failedCount) failed: \(detail)"
        }
        return migratedCount
    }

    func predictedTrashDestination(session: LibrarySession) -> TrashDestination {
        guard let activePath = session.activePath else { return .macOSTrash }
        return CalibreTrashManager.predictedDestination(for: URL(fileURLWithPath: activePath))
    }

    func trashExactDuplicates(includeContentMatches: Bool, session: LibrarySession) async {
        guard !isTrashing else { return }
        let targetTiers: Set<DuplicateMatchTier> = includeContentMatches
            ? [.exactFileMatch, .contentMatch]
            : [.exactFileMatch]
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
        guard !loserIDs.isEmpty else { return }

        isTrashing = true
        defer { isTrashing = false }
        do {
            let result = try await CalibreTrashManager.trashBooks(
                winnerByLoserID: winnerByLoserID,
                loserIDs: loserIDs,
                session: session
            )
            let mb = String(format: "%.2f", Double(result.reclaimedBytes) / (1024 * 1024))
            statusMessage = "Moved \(result.trashedIDs.count) duplicate(s) (\(mb) MB) to \(result.destination.displayName)."
            await reload(session: session)
        } catch {
            statusMessage = "Trash failed: \(error.localizedDescription)"
        }
    }

    func trashStrictlySuperseded(session: LibrarySession) async {
        guard !isTrashing else { return }
        let targets = strictlySupersededLosers
        guard !targets.isEmpty else { return }
        var winnerByLoserID: [Int: Int] = [:]
        var loserIDs: [Int] = []
        for (entry, cluster) in targets {
            winnerByLoserID[entry.calibreID] = cluster.winnerID
            loserIDs.append(entry.calibreID)
        }
        isTrashing = true
        defer { isTrashing = false }
        do {
            let result = try await CalibreTrashManager.trashBooks(
                winnerByLoserID: winnerByLoserID,
                loserIDs: loserIDs,
                session: session
            )
            let mb = String(format: "%.2f", Double(result.reclaimedBytes) / (1024 * 1024))
            statusMessage = "Backed up and moved \(result.trashedIDs.count) older/smaller copy(s) (\(mb) MB) to \(result.destination.displayName)."
            await reload(session: session)
        } catch {
            statusMessage = "Cleanup failed: \(error.localizedDescription)"
        }
    }

    func migrateAllClusters(session: LibrarySession) async {
        guard let metaDB = session.metaDB else { return }
        var migrated = 0
        for cluster in clusters {
            guard !cluster.loserIDs.isEmpty else { continue }
            do {
                for loserID in cluster.loserIDs {
                    try await metaDB.readingHistoryStore.transferBookState(fromLoserID: loserID, toWinnerID: cluster.winnerID)
                }
                migratedClusterIDs.insert(cluster.workID)
                migrated += 1
            } catch {
                statusMessage = "State migration failed: \(error.localizedDescription)"
                return
            }
        }
        statusMessage = "Migrated reading state and annotations to winners for \(migrated) cluster(s) without removing any files."
    }

    func trashSupersededEntry(
        entry: AO3DuplicateEntry,
        cluster: AO3DuplicateCluster,
        session: LibrarySession
    ) async {
        guard !isTrashing, !entry.isWinner else { return }
        isTrashing = true
        defer { isTrashing = false }
        do {
            let result = try await CalibreTrashManager.trashBooks(
                winnerByLoserID: [entry.calibreID: cluster.winnerID],
                loserIDs: [entry.calibreID],
                session: session
            )
            statusMessage = "Backed up and moved #\(entry.calibreID) to \(result.destination.displayName) and migrated state to #\(cluster.winnerID)."
            await reload(session: session)
        } catch {
            statusMessage = "Trash failed: \(error.localizedDescription)"
        }
    }

    func toggleDismissWIP(_ item: StaleWIPItem, session: LibrarySession) {
        guard let metaDB = session.metaDB else { return }
        let key = "\(item.calibreID)"
        Task {
            do {
                if item.isDismissed {
                    try await metaDB.maintenanceStore.undismissMaintenanceItem(kind: Self.dismissalKindWIP, targetKey: key)
                } else {
                    try await metaDB.maintenanceStore.dismissMaintenanceItem(kind: Self.dismissalKindWIP, targetKey: key)
                }
                if let idx = staleWIPs.firstIndex(where: { $0.calibreID == item.calibreID }) {
                    staleWIPs[idx].isDismissed.toggle()
                }
            } catch {
                statusMessage = "Could not update dismissal: \(error.localizedDescription)"
            }
        }
    }

    func toggleDismissSequel(_ item: SequelCheckSeriesItem, session: LibrarySession) {
        guard let metaDB = session.metaDB else { return }
        Task {
            do {
                if item.isDismissed {
                    try await metaDB.maintenanceStore.undismissMaintenanceItem(kind: Self.dismissalKindSequel, targetKey: item.seriesKey)
                } else {
                    try await metaDB.maintenanceStore.dismissMaintenanceItem(kind: Self.dismissalKindSequel, targetKey: item.seriesKey)
                }
                if let idx = sequelCheckItems.firstIndex(where: { $0.seriesKey == item.seriesKey }) {
                    sequelCheckItems[idx].isDismissed.toggle()
                }
            } catch {
                statusMessage = "Could not update dismissal: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - CSV & URL Export Builders

    static func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    static func formatISODate(_ date: Date?) -> String {
        guard let date else { return "" }
        return date.formatted(
            Date.ISO8601FormatStyle(timeZone: TimeZone(secondsFromGMT: 0) ?? .gmt)
                .year()
                .month()
                .day()
        )
    }

    static func formatYearsSince(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let seconds = max(0, now.timeIntervalSince(date))
        let years = seconds / (365.25 * 86_400)
        return String(format: "%.1f", years)
    }

    static func gapTypeLabel(for report: SeriesGapReport) -> String {
        let minPresent = report.presentIndices.min() ?? 1
        let hasPrefix = report.missingIndices.contains { $0 < minPresent }
        let hasInfix = report.missingIndices.contains { $0 > minPresent }
        if hasPrefix && hasInfix { return "prefix_and_infix" }
        if hasPrefix { return "prefix" }
        return "infix"
    }

    func buildStaleWIPsCSV(items: [StaleWIPItem], now: Date = Date()) -> String {
        var lines: [String] = [
            "title,authors,work_id,work_url,series_name,series_url,chapters_current,"
                + "chapters_total,word_count,ao3_updated,years_since_update,date_added,"
                + "missing_metadata_fields,started_or_read_later,skipped"
        ]
        for item in items {
            let workID = item.workID ?? ""
            let workURL = workID.isEmpty ? "" : "https://archiveofourown.org/works/\(workID)"
            let primarySeries = item.seriesEntries.first
            let seriesName = primarySeries?.name ?? ""
            let seriesURL: String
            if let sid = primarySeries?.ao3ID, !sid.isEmpty {
                seriesURL = "https://archiveofourown.org/series/\(sid)"
            } else {
                seriesURL = ""
            }
            let updatedRef = item.updatedDate ?? item.publishedDate
            let fields: [String] = [
                Self.csvEscape(item.title),
                Self.csvEscape(item.authors.joined(separator: "; ")),
                Self.csvEscape(workID),
                Self.csvEscape(workURL),
                Self.csvEscape(seriesName),
                Self.csvEscape(seriesURL),
                item.chapterCurrent.map(String.init) ?? "",
                item.chapterTotal.map(String.init) ?? "",
                item.wordCount.map(String.init) ?? "",
                Self.formatISODate(updatedRef),
                Self.formatYearsSince(updatedRef, now: now),
                Self.formatISODate(item.dateAdded),
                String(item.missingMetadataFieldCount),
                (item.isReadLater || item.readPercent > 0) ? "true" : "false",
                item.isSkipped ? "true" : "false"
            ]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    func buildStaleWIPsSeriesLinks(items: [StaleWIPItem]) -> (header: String, lines: [String], uniqueCount: Int) {
        var seenSeriesIDs: Set<String> = []
        var lines: [String] = []
        for item in items {
            for entry in item.seriesEntries {
                guard let sid = entry.ao3ID, !sid.isEmpty, !seenSeriesIDs.contains(sid) else { continue }
                seenSeriesIDs.insert(sid)
                let updatedText = Self.formatISODate(item.updatedDate ?? item.publishedDate)
                let suffix = updatedText.isEmpty ? "" : ", updated \(updatedText)"
                lines.append("# \(entry.name) (from \(item.title)\(suffix))")
                lines.append("https://archiveofourown.org/series/\(sid)")
            }
        }
        let header = "# Stale WIPs Series Listing Links (\(seenSeriesIDs.count) unique series)"
        return (header, lines, seenSeriesIDs.count)
    }

    func buildSeriesGapsCSV(reports: [SeriesGapReport], now: Date = Date()) -> String {
        var lines: [String] = [
            "series_name,authors,ao3_series_id,series_url,gap_type,local_parts_count,"
                + "expected_parts_count,missing_count,missing_parts,latest_ao3_updated,"
                + "years_since_update,latest_date_added,total_words"
        ]
        for report in reports {
            let sid = report.ao3SeriesID ?? ""
            let seriesURL = sid.isEmpty ? "" : "https://archiveofourown.org/series/\(sid)"
            let meta = gapExportMetaByKey[report.seriesKey]
            let fallbackWords = report.items.compactMap(\.wordCount).reduce(0, +)
            let totalWords = meta?.totalWords ?? fallbackWords
            let missingParts = report.missingIndices.map(String.init).joined(separator: ";")
            let fields: [String] = [
                Self.csvEscape(report.seriesName),
                Self.csvEscape(report.authors.joined(separator: "; ")),
                Self.csvEscape(sid),
                Self.csvEscape(seriesURL),
                Self.gapTypeLabel(for: report),
                String(report.presentIndices.count),
                String(report.totalKnownParts),
                String(report.missingIndices.count),
                Self.csvEscape(missingParts),
                Self.formatISODate(meta?.latestUpdatedDate),
                Self.formatYearsSince(meta?.latestUpdatedDate, now: now),
                Self.formatISODate(meta?.latestDateAdded),
                String(totalWords)
            ]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    func buildSequelChecksCSV(items: [SequelCheckSeriesItem], now: Date = Date()) -> String {
        var lines: [String] = [
            "series_name,authors,ao3_series_id,series_url,local_parts,latest_title,"
                + "latest_work_id,latest_ao3_updated,years_since_update,finished_reading,latest_complete"
        ]
        for item in items {
            let seriesURL = item.ao3SeriesID.isEmpty ? "" : "https://archiveofourown.org/series/\(item.ao3SeriesID)"
            let latestWorkID = item.presentWorkIDs.last ?? ""
            let fields: [String] = [
                Self.csvEscape(item.seriesName),
                Self.csvEscape(item.authors.joined(separator: "; ")),
                Self.csvEscape(item.ao3SeriesID),
                Self.csvEscape(seriesURL),
                String(item.presentCount),
                Self.csvEscape(item.latestTitle),
                Self.csvEscape(latestWorkID),
                Self.formatISODate(item.latestUpdatedDate),
                Self.formatYearsSince(item.latestUpdatedDate, now: now),
                item.isFinishedReading ? "true" : "false",
                item.isLatestComplete ? "true" : "false"
            ]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
