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
        clusters = await LibraryHealthDuplicatesCoordinator.loadClusters(
            snapshots: snapshots,
            anthologyIDs: anthologyIDs,
            library: library,
            metaDB: metaDB
        )
    }

    func loadStaleWIPs(
        snapshots: [AmbrosiaMetaDB.AO3HealthSnapshot],
        ao3BookIDs: Set<Int>,
        wipDismissals: Set<String>,
        session: LibrarySession
    ) async {
        guard let library = session.library, let metaDB = session.metaDB else { return }
        staleWIPs = await LibraryHealthSeriesAndWIPsLoader.loadStaleWIPs(
            snapshots: snapshots,
            ao3BookIDs: ao3BookIDs,
            wipDismissals: wipDismissals,
            includeNonAO3Works: includeNonAO3Works,
            library: library,
            metaDB: metaDB,
            readLaterIDs: session.effectiveReadLaterIDs
        )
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
        let result = await LibraryHealthSeriesAndWIPsLoader.loadSeriesHealth(
            inputs: inputs,
            includeNonAO3Works: includeNonAO3Works,
            library: library,
            metaDB: metaDB
        )
        unlinkedSeriesItems = result.unlinkedSeriesItems
        gapReports = result.gapReports
        gapExportMetaByKey = result.gapExportMetaByKey
        sequelCheckItems = result.sequelCheckItems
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
            guard let updatedClusters = await LibraryHealthDuplicatesCoordinator.verifyClusters(
                snapshotClusters,
                library: library,
                libraryRoot: libraryRoot
            ) else { return }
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
                try await LibraryHealthDuplicatesCoordinator.migrateCluster(cluster, metaDB: metaDB)
                migratedClusterIDs.insert(cluster.workID)
                statusMessage = "Migrated state for \"\(cluster.title)\"."
            } catch {
                statusMessage = "Migration failed: \(error.localizedDescription)"
            }
        }
    }

    func prepareSafeRemovalCommand(includeContentMatches: Bool, session: LibrarySession) -> String {
        LibraryHealthDuplicatesCoordinator.prepareSafeRemovalCommand(
            clusters: clusters,
            includeContentMatches: includeContentMatches,
            libraryPath: session.activePath
        )
    }

    func migrateExactDuplicates(includeContentMatches: Bool, session: LibrarySession) async -> Int {
        guard let metaDB = session.metaDB else { return 0 }
        let outcome = await LibraryHealthDuplicatesCoordinator.migrateExactDuplicates(
            clusters: clusters,
            includeContentMatches: includeContentMatches,
            metaDB: metaDB
        )
        migratedClusterIDs.formUnion(outcome.succeededWorkIDs)
        if outcome.failedCount > 0 {
            let detail = outcome.lastError?.localizedDescription ?? "Unknown database error."
            statusMessage = "Migrated \(outcome.migratedCount) work(s); \(outcome.failedCount) failed: \(detail)"
        }
        return outcome.migratedCount
    }

    func predictedTrashDestination(session: LibrarySession) -> TrashDestination {
        LibraryHealthDuplicatesCoordinator.predictedTrashDestination(activePath: session.activePath)
    }

    func trashExactDuplicates(includeContentMatches: Bool, session: LibrarySession) async {
        guard !isTrashing else { return }
        let targets = LibraryHealthDuplicatesCoordinator.exactDuplicateTrashTargets(
            clusters: clusters,
            includeContentMatches: includeContentMatches
        )
        guard !targets.loserIDs.isEmpty else { return }

        isTrashing = true
        defer { isTrashing = false }
        do {
            let result = try await CalibreTrashManager.trashBooks(
                winnerByLoserID: targets.winnerByLoserID,
                loserIDs: targets.loserIDs,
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
        let targets = LibraryHealthDuplicatesCoordinator.supersededTrashTargets(from: strictlySupersededLosers)
        guard !targets.loserIDs.isEmpty else { return }
        isTrashing = true
        defer { isTrashing = false }
        do {
            let result = try await CalibreTrashManager.trashBooks(
                winnerByLoserID: targets.winnerByLoserID,
                loserIDs: targets.loserIDs,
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
        let outcome = await LibraryHealthDuplicatesCoordinator.migrateAllClusters(clusters, metaDB: metaDB)
        migratedClusterIDs.formUnion(outcome.succeededWorkIDs)
        if let error = outcome.error {
            statusMessage = "State migration failed: \(error.localizedDescription)"
            return
        }
        statusMessage = "Migrated reading state and annotations to winners for \(outcome.migratedCount) cluster(s) without removing any files."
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
                try await LibraryHealthSeriesAndWIPsLoader.toggleDismissal(
                    kind: Self.dismissalKindWIP,
                    targetKey: key,
                    isCurrentlyDismissed: item.isDismissed,
                    metaDB: metaDB
                )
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
                try await LibraryHealthSeriesAndWIPsLoader.toggleDismissal(
                    kind: Self.dismissalKindSequel,
                    targetKey: item.seriesKey,
                    isCurrentlyDismissed: item.isDismissed,
                    metaDB: metaDB
                )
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
        LibraryHealthExportBuilder.csvEscape(value)
    }

    static func formatISODate(_ date: Date?) -> String {
        LibraryHealthExportBuilder.formatISODate(date)
    }

    static func formatYearsSince(_ date: Date?, now: Date = Date()) -> String {
        LibraryHealthExportBuilder.formatYearsSince(date, now: now)
    }

    static func gapTypeLabel(for report: SeriesGapReport) -> String {
        LibraryHealthExportBuilder.gapTypeLabel(for: report)
    }

    func buildStaleWIPsCSV(items: [StaleWIPItem], now: Date = Date()) -> String {
        LibraryHealthExportBuilder.buildStaleWIPsCSV(items: items, now: now)
    }

    func buildStaleWIPsSeriesLinks(items: [StaleWIPItem]) -> (header: String, lines: [String], uniqueCount: Int) {
        LibraryHealthExportBuilder.buildStaleWIPsSeriesLinks(items: items)
    }

    func buildSeriesGapsCSV(reports: [SeriesGapReport], now: Date = Date()) -> String {
        LibraryHealthExportBuilder.buildSeriesGapsCSV(
            reports: reports,
            gapExportMetaByKey: gapExportMetaByKey,
            now: now
        )
    }

    func buildSequelChecksCSV(items: [SequelCheckSeriesItem], now: Date = Date()) -> String {
        LibraryHealthExportBuilder.buildSequelChecksCSV(items: items, now: now)
    }
}
