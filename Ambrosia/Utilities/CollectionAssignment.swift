import Foundation

/// Coordinates collection membership mutations and rapid toggle actions across all surfaces
/// (`ReaderWindowController`, `LibraryRootView`, `EmailLibraryViewController`), ensuring:
/// 1. Synchronous optimistic updates of `session.explicitLikedIDs` / `session.explicitReadLaterIDs`.
/// 2. Asynchronous persistence via one debounced batch per collection to prevent racing writes.
/// 3. Invalidation of collection-dependent filter caches.
/// 4. Execution of post-change UI refresh closures after rapid toggling settles.
@MainActor
enum CollectionAssignment {

    private(set) static var inFlightReadLaterIDs: Set<Int> = []
    private(set) static var inFlightLikedIDs: Set<Int> = []

    private static var readLaterDebounceTask: Task<Void, Never>?
    private static var likedDebounceTask: Task<Void, Never>?
    private static var pendingReadLaterIDs: Set<Int> = []
    private static var pendingLikedIDs: Set<Int> = []
    private static var pendingReadLaterRefreshes: [() async -> Void] = []
    private static var pendingLikedRefreshes: [() async -> Void] = []
    private static var pendingSeriesActions: [String: [SeriesPressAction]] = [:]
    private static var pendingSeriesRefreshes: [String: [() async -> Void]] = [:]
    private static var seriesActionTasks: [String: Task<Void, Never>] = [:]
    private static var seriesActionTaskTokens: [String: UUID] = [:]
    private(set) static var inFlightSeriesFlagKeys: Set<String> = []

    /// True whenever any debounced or in-flight Like, Read Later, or Series flag
    /// mutation has not finished persisting to SQLite.
    static var hasPendingWrites: Bool {
        !pendingLikedIDs.isEmpty
            || !pendingReadLaterIDs.isEmpty
            || !pendingSeriesActions.isEmpty
            || !inFlightLikedIDs.isEmpty
            || !inFlightReadLaterIDs.isEmpty
            || !inFlightSeriesFlagKeys.isEmpty
            || likedDebounceTask != nil
            || readLaterDebounceTask != nil
            || !seriesActionTasks.isEmpty
    }

    private struct FlushedBatch {
        let targetStore: CollectionStore?
        let likedDesired: [Int: Bool]
        let readLaterDesired: [Int: Bool]
        let seriesActions: [(collectionID: String, seriesID: Int, actions: [SeriesPressAction])]

        var isEmpty: Bool {
            likedDesired.isEmpty && readLaterDesired.isEmpty && seriesActions.isEmpty
        }
    }

    private static func drainPendingToFlush(for session: LibrarySession) -> FlushedBatch {
        let targetStore = session.collectionStore
        let likedDesired = Dictionary(
            pendingLikedIDs.map { ($0, session.effectiveLikedIDs.contains($0)) },
            uniquingKeysWith: { _, latest in latest }
        )
        let readLaterDesired = Dictionary(
            pendingReadLaterIDs.map { ($0, session.effectiveReadLaterIDs.contains($0)) },
            uniquingKeysWith: { _, latest in latest }
        )
        let seriesActions: [(collectionID: String, seriesID: Int, actions: [SeriesPressAction])] =
            pendingSeriesActions.compactMap { key, actions in
                guard !actions.isEmpty else { return nil }
                let parts = key.split(separator: "|", maxSplits: 1)
                guard parts.count == 2, let seriesID = Int(parts[1]) else { return nil }
                return (String(parts[0]), seriesID, actions)
            }

        readLaterDebounceTask?.cancel()
        readLaterDebounceTask = nil
        likedDebounceTask?.cancel()
        likedDebounceTask = nil
        for task in seriesActionTasks.values { task.cancel() }
        seriesActionTasks.removeAll()
        seriesActionTaskTokens.removeAll()
        pendingReadLaterIDs.removeAll()
        pendingLikedIDs.removeAll()
        inFlightReadLaterIDs.removeAll()
        inFlightLikedIDs.removeAll()
        pendingReadLaterRefreshes.removeAll()
        pendingLikedRefreshes.removeAll()
        pendingSeriesActions.removeAll()
        pendingSeriesRefreshes.removeAll()
        inFlightSeriesFlagKeys.removeAll()

        return FlushedBatch(
            targetStore: targetStore,
            likedDesired: likedDesired,
            readLaterDesired: readLaterDesired,
            seriesActions: seriesActions
        )
    }

    private static func persistFlushedBatch(_ batch: FlushedBatch) async {
        guard let store = batch.targetStore, !batch.isEmpty else { return }
        if !batch.likedDesired.isEmpty {
            _ = try? await store.setWorkFlags(collectionID: SystemCollectionID.liked, desired: batch.likedDesired)
        }
        if !batch.readLaterDesired.isEmpty {
            _ = try? await store.setWorkFlags(collectionID: SystemCollectionID.readLater, desired: batch.readLaterDesired)
        }
        for item in batch.seriesActions {
            _ = try? await store.applySeriesActions(
                collectionID: item.collectionID,
                seriesID: item.seriesID,
                actions: item.actions
            )
        }
    }

    /// Flushes any pending debounced writes in the background and resets in-memory state
    /// when closing or switching libraries.
    static func flushAndReset(for session: LibrarySession) {
        let batch = drainPendingToFlush(for: session)
        guard !batch.isEmpty, batch.targetStore != nil else { return }
        Task { @MainActor in
            await persistFlushedBatch(batch)
        }
    }

    /// Awaits persistence of any pending debounced writes and resets in-memory state.
    static func flushAndResetAndWait(for session: LibrarySession) async {
        let batch = drainPendingToFlush(for: session)
        await persistFlushedBatch(batch)
    }

    static func inFlightSeriesIDs(collectionID: String) -> Set<Int> {
        Set(inFlightSeriesFlagKeys.compactMap { key in
            guard key.hasPrefix(collectionID + "|") else { return nil }
            return Int(key.dropFirst(collectionID.count + 1))
        })
    }

    static func didAssign(session: LibrarySession, onRefresh: () -> Void) {
        session.bumpCollectionVersion()
        onRefresh()
    }

    // MARK: - Reading state and bulk removal (shared by the list and email views)

    /// Marks the books read: persists full progress, moves them to "Finished"
    /// and out of "In Progress", bumps the collection version, then calls `onFinished`.
    static func markRead(
        calibreIDs: [Int],
        session: LibrarySession,
        onFinished: @escaping () -> Void
    ) {
        guard !calibreIDs.isEmpty else { return }
        for calibreID in calibreIDs {
            NotificationCenter.default.post(
                name: .bookStateDidChange,
                object: nil,
                userInfo: ["calibreID": calibreID, "totalReadPercent": 1.0]
            )
        }
        let targetStore = session.collectionStore
        Task { @MainActor in
            if let metaDB = session.metaDB {
                do {
                    try await metaDB.markBooksRead(calibreIDs: calibreIDs)
                } catch {
                    _ = try? await metaDB.logError(
                        subsystem: "Collections",
                        operation: "markRead",
                        message: error.localizedDescription
                    )
                }
            }
            guard session.collectionStore === targetStore else { return }
            await syncReadingCollections(calibreIDs: calibreIDs, session: session, isFinished: true)
            guard session.collectionStore === targetStore else { return }
            session.bumpCollectionVersion()
            onFinished()
        }
    }

    /// Resets reading progress: clears stored position and progress, removes the
    /// books from both "Finished" and "In Progress", bumps the collection
    /// version, then calls `onFinished`.
    static func resetProgress(
        calibreIDs: [Int],
        session: LibrarySession,
        onFinished: @escaping () -> Void
    ) {
        guard !calibreIDs.isEmpty else { return }
        for calibreID in calibreIDs {
            NotificationCenter.default.post(
                name: .bookStateDidChange,
                object: nil,
                userInfo: ["calibreID": calibreID, "totalReadPercent": 0.0]
            )
        }
        let targetStore = session.collectionStore
        Task { @MainActor in
            if let metaDB = session.metaDB {
                do {
                    try await metaDB.resetReadingProgress(calibreIDs: calibreIDs)
                } catch {
                    _ = try? await metaDB.logError(
                        subsystem: "Collections",
                        operation: "resetProgress",
                        message: error.localizedDescription
                    )
                }
            }
            guard session.collectionStore === targetStore else { return }
            await syncReadingCollections(calibreIDs: calibreIDs, session: session, isFinished: false)
            guard session.collectionStore === targetStore else { return }
            session.bumpCollectionVersion()
            onFinished()
        }
    }

    /// Removes the books from the collection with the given display name. Liked and
    /// Read Later are flag-backed, so they route through the optimistic toggle
    /// helpers; every other collection uses `bulkRemove`. Does nothing if no
    /// collection has that name. `onRefresh` runs after the collection version bump.
    static func removeFromCollection(
        named collectionName: String,
        calibreIDs: [Int],
        session: LibrarySession,
        onRefresh: @escaping () async -> Void
    ) {
        guard !calibreIDs.isEmpty else { return }
        let targetStore = session.collectionStore
        Task { @MainActor in
            guard let collections = try? await targetStore?.collections(),
                  let match = collections.first(where: { $0.name == collectionName }) else { return }
            guard session.collectionStore === targetStore else { return }
            if match.id == SystemCollectionID.liked {
                toggleLiked(calibreIDs: calibreIDs, session: session, desiredState: false, onRefresh: onRefresh)
                return
            }
            if match.id == SystemCollectionID.readLater {
                toggleReadLater(calibreIDs: calibreIDs, session: session, desiredState: false, onRefresh: onRefresh)
                return
            }
            do {
                try await targetStore?.bulkRemove(calibreIDs: calibreIDs, from: match.id)
            } catch {
                _ = try? await session.metaDB?.logError(
                    subsystem: "Collections",
                    operation: "removeFromCollection",
                    message: error.localizedDescription
                )
            }
            guard session.collectionStore === targetStore else { return }
            didAssign(session: session) {
                Task { await onRefresh() }
            }
        }
    }

    /// Syncs the automated "Finished" and "In Progress" collections after a
    /// reading-state change. "In Progress" membership is always cleared here.
    private static func syncReadingCollections(
        calibreIDs: [Int],
        session: LibrarySession,
        isFinished: Bool
    ) async {
        do {
            try await session.collectionStore?.syncReadingCollections(
                calibreIDs: calibreIDs,
                isFinished: isFinished
            )
        } catch {
            _ = try? await session.metaDB?.logError(
                subsystem: "Collections",
                operation: "syncReadingCollections",
                message: error.localizedDescription
            )
        }
    }

    /// Toggles the "Liked" state for the given calibre IDs optimistically and persists to the database.
    static func toggleLiked(
        calibreIDs: [Int],
        session: LibrarySession,
        desiredState: Bool? = nil,
        onRefresh: (() async -> Void)? = nil
    ) {
        guard !calibreIDs.isEmpty else { return }
        let shouldLike = desiredState ?? !calibreIDs.allSatisfy { session.effectiveLikedIDs.contains($0) }
        for id in calibreIDs {
            if shouldLike {
                if !session.effectiveLikedIDs.contains(id) { session.explicitLikedIDs.insert(id) }
                session.effectiveLikedIDs.insert(id)
                for (seriesID, flag) in session.likedSeriesFlags where flag.exclusions.contains(id) {
                    var updatedExclusions = flag.exclusions
                    updatedExclusions.remove(id)
                    session.likedSeriesFlags[seriesID] = SeriesCollectionFlag(
                        seriesID: seriesID,
                        seriesName: flag.seriesName,
                        memberIDs: flag.memberIDs,
                        exclusions: updatedExclusions
                    )
                }
            } else {
                session.explicitLikedIDs.remove(id)
                session.effectiveLikedIDs.remove(id)
                for (seriesID, flag) in session.likedSeriesFlags where flag.memberIDs.contains(id) {
                    var updatedExclusions = flag.exclusions
                    updatedExclusions.insert(id)
                    session.likedSeriesFlags[seriesID] = SeriesCollectionFlag(
                        seriesID: seriesID,
                        seriesName: flag.seriesName,
                        memberIDs: flag.memberIDs,
                        exclusions: updatedExclusions
                    )
                }
            }
        }
        session.noteOptimisticCollectionMutation()

        pendingLikedIDs.formUnion(calibreIDs)
        inFlightLikedIDs.formUnion(calibreIDs)
        if let onRefresh { pendingLikedRefreshes.append(onRefresh) }
        let targetStore = session.collectionStore
        likedDebounceTask?.cancel()
        likedDebounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, session.collectionStore === targetStore else { return }

            let ids = pendingLikedIDs
            pendingLikedIDs.subtract(ids)
            let refreshes = pendingLikedRefreshes
            pendingLikedRefreshes.removeAll()
            let states = Dictionary(uniqueKeysWithValues: ids.map { ($0, session.effectiveLikedIDs.contains($0)) })
            _ = try? await targetStore?.setWorkFlags(collectionID: SystemCollectionID.liked, desired: states)
            guard session.collectionStore === targetStore else { return }
            session.noteCollectionMutationPersisted()
            inFlightLikedIDs.subtract(ids.subtracting(pendingLikedIDs))
            for refresh in refreshes { await refresh() }
        }
    }

    /// Toggles the "Read Later" state for the given calibre IDs optimistically and persists to the database.
    static func toggleReadLater(
        calibreIDs: [Int],
        session: LibrarySession,
        desiredState: Bool? = nil,
        onRefresh: (() async -> Void)? = nil
    ) {
        guard !calibreIDs.isEmpty else { return }
        let shouldAdd = desiredState ?? !calibreIDs.allSatisfy { session.effectiveReadLaterIDs.contains($0) }
        for id in calibreIDs {
            if shouldAdd {
                if !session.effectiveReadLaterIDs.contains(id) { session.explicitReadLaterIDs.insert(id) }
                session.effectiveReadLaterIDs.insert(id)
                for (seriesID, flag) in session.readLaterSeriesFlags where flag.exclusions.contains(id) {
                    var updatedExclusions = flag.exclusions
                    updatedExclusions.remove(id)
                    session.readLaterSeriesFlags[seriesID] = SeriesCollectionFlag(
                        seriesID: seriesID,
                        seriesName: flag.seriesName,
                        memberIDs: flag.memberIDs,
                        exclusions: updatedExclusions
                    )
                }
            } else {
                session.explicitReadLaterIDs.remove(id)
                session.effectiveReadLaterIDs.remove(id)
                for (seriesID, flag) in session.readLaterSeriesFlags where flag.memberIDs.contains(id) {
                    var updatedExclusions = flag.exclusions
                    updatedExclusions.insert(id)
                    session.readLaterSeriesFlags[seriesID] = SeriesCollectionFlag(
                        seriesID: seriesID,
                        seriesName: flag.seriesName,
                        memberIDs: flag.memberIDs,
                        exclusions: updatedExclusions
                    )
                }
            }
        }
        session.noteOptimisticCollectionMutation()

        pendingReadLaterIDs.formUnion(calibreIDs)
        inFlightReadLaterIDs.formUnion(calibreIDs)
        if let onRefresh { pendingReadLaterRefreshes.append(onRefresh) }
        let targetStore = session.collectionStore
        readLaterDebounceTask?.cancel()
        readLaterDebounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, session.collectionStore === targetStore else { return }

            let ids = pendingReadLaterIDs
            pendingReadLaterIDs.subtract(ids)
            let refreshes = pendingReadLaterRefreshes
            pendingReadLaterRefreshes.removeAll()
            let states = Dictionary(uniqueKeysWithValues: ids.map { ($0, session.effectiveReadLaterIDs.contains($0)) })
            _ = try? await targetStore?.setWorkFlags(collectionID: SystemCollectionID.readLater, desired: states)
            guard session.collectionStore === targetStore else { return }
            session.noteCollectionMutationPersisted()
            inFlightReadLaterIDs.subtract(ids.subtracting(pendingReadLaterIDs))
            for refresh in refreshes { await refresh() }
        }
    }

    static func toggleLiked(series: SeriesGroup, session: LibrarySession,
                            onRefresh: (() async -> Void)? = nil) {
        toggleSeriesFlag(series: series, collectionID: SystemCollectionID.liked, session: session, onRefresh: onRefresh)
    }

    static func toggleReadLater(series: SeriesGroup, session: LibrarySession,
                                onRefresh: (() async -> Void)? = nil) {
        toggleSeriesFlag(series: series, collectionID: SystemCollectionID.readLater, session: session, onRefresh: onRefresh)
    }

    private static func toggleSeriesFlag(series: SeriesGroup, collectionID: String,
                                         session: LibrarySession,
                                         onRefresh: (() async -> Void)?) {
        guard series.isFlaggable, let seriesID = series.seriesID else { return }
        var flags = collectionID == SystemCollectionID.readLater ? session.readLaterSeriesFlags : session.likedSeriesFlags
        let currentFlag = flags[seriesID]
        var covering: [Int: String] = [:]
        for (otherID, flag) in flags where otherID != seriesID {
            for memberID in flag.memberIDs where !flag.exclusions.contains(memberID) {
                covering[memberID] = flag.seriesName
            }
        }
        let memberIDs = Set(series.works.map(\.id))
        let effective = collectionID == SystemCollectionID.readLater ? session.effectiveReadLaterIDs : session.effectiveLikedIDs
        let explicit = collectionID == SystemCollectionID.readLater ? session.explicitReadLaterIDs : session.explicitLikedIDs
        let plan = SeriesPressPlanner.plan(
            flagIsSet: currentFlag != nil,
            exclusions: currentFlag?.exclusions ?? [],
            displayedMemberIDs: memberIDs,
            effectiveIDs: effective,
            explicitIDs: explicit,
            coveringSeriesByMember: covering
        )
        guard !plan.actions.isEmpty else { return }
        for action in plan.actions {
            switch action {
            case .clearExclusions:
                if let flag = flags[seriesID] {
                    flags[seriesID] = SeriesCollectionFlag(seriesID: seriesID, seriesName: flag.seriesName,
                                                          memberIDs: flag.memberIDs, exclusions: [])
                }
            case .clearFlag:
                flags[seriesID] = nil
            case .clearExplicit(let ids):
                if collectionID == SystemCollectionID.readLater {
                    session.explicitReadLaterIDs.subtract(ids)
                } else {
                    session.explicitLikedIDs.subtract(ids)
                }
            case .setFlag:
                flags[seriesID] = SeriesCollectionFlag(seriesID: seriesID, seriesName: series.seriesName,
                                                      memberIDs: memberIDs, exclusions: [])
            }
        }
        if collectionID == SystemCollectionID.readLater {
            session.readLaterSeriesFlags = flags
        } else {
            session.likedSeriesFlags = flags
        }
        session.recomputeEffectiveFlags(collectionID: collectionID, calibreIDs: memberIDs)
        session.noteOptimisticCollectionMutation()

        let queueKey = "\(collectionID)|\(seriesID)"
        pendingSeriesActions[queueKey, default: []].append(contentsOf: plan.actions)
        inFlightSeriesFlagKeys.insert(queueKey)
        if let onRefresh { pendingSeriesRefreshes[queueKey, default: []].append(onRefresh) }
        guard seriesActionTasks[queueKey] == nil else { return }
        let targetStore = session.collectionStore
        let taskToken = UUID()
        seriesActionTaskTokens[queueKey] = taskToken
        seriesActionTasks[queueKey] = Task { @MainActor in
            while !Task.isCancelled, session.collectionStore === targetStore {
                await Task.yield()
                guard !Task.isCancelled, session.collectionStore === targetStore else { break }
                let actions = pendingSeriesActions.removeValue(forKey: queueKey) ?? []
                if actions.isEmpty { break }
                let refreshes = pendingSeriesRefreshes.removeValue(forKey: queueKey) ?? []
                _ = try? await targetStore?.applySeriesActions(
                    collectionID: collectionID, seriesID: seriesID, actions: actions
                )
                guard !Task.isCancelled, session.collectionStore === targetStore else { break }
                session.noteCollectionMutationPersisted()
                for refresh in refreshes { await refresh() }
            }
            if seriesActionTaskTokens[queueKey] == taskToken {
                seriesActionTaskTokens[queueKey] = nil
                seriesActionTasks[queueKey] = nil
                pendingSeriesRefreshes[queueKey] = nil
                inFlightSeriesFlagKeys.remove(queueKey)
            }
        }
    }
}
