import Foundation
import os

// MARK: - LibraryCacheCoordinator

extension LibrarySession {

    /// Captures the collection membership inputs used to evaluate the visible
    /// result snapshot. System Like collections are sourced from the session
    /// sets so a pending optimistic update is pinned consistently too.
    func pinnableCollectionMembership() -> [String: Set<Int>] {
        var membership = collectionMembershipByName
        membership["Liked"] = effectiveLikedIDs
        membership["Read Later"] = effectiveReadLaterIDs
        return membership
    }

    /// §Phase1: Single source of truth for the six visibility ID sets.
    /// Replaces the two independent per-surface refresh functions previously
    /// duplicated in LibraryRootView (`refreshBookStates()`) and
    /// EmailLibraryViewController (`refreshCollectionSnapshots()`), of which
    /// only the former reliably wrote all six `cachedX` sets back here — the
    /// latter only wrote `cachedAnthologyIDs`. Visibility sets and collection
    /// membership are versioned separately so a Like press does not invalidate
    /// the current result snapshot.
    func refreshCollectionSnapshots() async {
        let snapshotSignpost = LaunchSignposts.begin("refreshCollectionSnapshots")
        defer { LaunchSignposts.end("refreshCollectionSnapshots", snapshotSignpost) }
        let snapshotRevisionAtStart = collectionSnapshotRevision
        let expectedLibrary = library
        guard let collectionStore else { return }
        let collections: [CollectionRow]
        let membershipByID: [String: Set<Int>]
        let currentLiked: Set<Int>
        let currentReadLater: Set<Int>
        let currentExplicitLiked: Set<Int>
        let currentExplicitReadLater: Set<Int>
        var resolvedLikedSeriesFlags: [Int: SeriesCollectionFlag]
        var resolvedReadLaterSeriesFlags: [Int: SeriesCollectionFlag]
        do {
            let bundle = try await collectionStore.snapshotBundle()
            collections = bundle.collections
            membershipByID = bundle.membershipByID
            currentLiked = bundle.likedIDs
            currentReadLater = bundle.readLaterIDs
            currentExplicitLiked = bundle.explicitLikedIDs
            currentExplicitReadLater = bundle.explicitReadLaterIDs
            resolvedLikedSeriesFlags = bundle.likedSeriesFlags
            resolvedReadLaterSeriesFlags = bundle.readLaterSeriesFlags
        } catch {
            // Preserve last known good snapshots on transient SQLite errors instead of blanking UI state.
            #if DEBUG
            AmbrosiaLog.debug("[LibrarySession] refreshCollectionSnapshots aborted due to DB error: \(error)")
            #endif
            return
        }
        let currentSkipped = membershipByID[SystemCollectionID.skipped] ?? []
        let currentSeriesOrMerged = membershipByID[SystemCollectionID.seriesOrMerged] ?? []
        let currentAO3PublisherIDs = await library?.ao3PublisherBookIDs() ?? []
        let currentAnthologyIDs = await library?.anthologyBookIDs() ?? []
        let currentDuplicateLoserIDs = await library?.duplicateLoserBookIDs() ?? []
        let currentVisibilityRules = (await metaDB?.allVisibilityRules()) ?? []

        guard self.library === expectedLibrary else { return }

        let collectionSnapshotIsCurrent = snapshotRevisionAtStart == collectionSnapshotRevision
        var resolvedLiked = collectionSnapshotIsCurrent ? currentLiked : effectiveLikedIDs
        var resolvedReadLater = collectionSnapshotIsCurrent ? currentReadLater : effectiveReadLaterIDs
        var resolvedExplicitLiked = collectionSnapshotIsCurrent ? currentExplicitLiked : explicitLikedIDs
        var resolvedExplicitReadLater = collectionSnapshotIsCurrent ? currentExplicitReadLater : explicitReadLaterIDs
        let inFlightLikedSeries = CollectionAssignment.inFlightSeriesIDs(collectionID: SystemCollectionID.liked)
        let inFlightReadLaterSeries = CollectionAssignment.inFlightSeriesIDs(collectionID: SystemCollectionID.readLater)
        for seriesID in inFlightLikedSeries { resolvedLikedSeriesFlags[seriesID] = likedSeriesFlags[seriesID] }
        for seriesID in inFlightReadLaterSeries { resolvedReadLaterSeriesFlags[seriesID] = readLaterSeriesFlags[seriesID] }
        if collectionSnapshotIsCurrent {
            for pendingID in CollectionAssignment.inFlightLikedIDs {
                if explicitLikedIDs.contains(pendingID) {
                    resolvedExplicitLiked.insert(pendingID)
                } else {
                    resolvedExplicitLiked.remove(pendingID)
                }
                if effectiveLikedIDs.contains(pendingID) {
                    resolvedLiked.insert(pendingID)
                } else {
                    resolvedLiked.remove(pendingID)
                }
            }
            for pendingID in CollectionAssignment.inFlightReadLaterIDs {
                if explicitReadLaterIDs.contains(pendingID) {
                    resolvedExplicitReadLater.insert(pendingID)
                } else {
                    resolvedExplicitReadLater.remove(pendingID)
                }
                if effectiveReadLaterIDs.contains(pendingID) {
                    resolvedReadLater.insert(pendingID)
                } else {
                    resolvedReadLater.remove(pendingID)
                }
            }
            var resolvedLikedState = (resolvedExplicit: resolvedExplicitLiked, effective: resolvedLiked)
            Self.reconcileOptimisticSeriesMembership(
                seriesIDs: inFlightLikedSeries, flags: resolvedLikedSeriesFlags,
                previousFlags: likedSeriesFlags, explicitIDs: explicitLikedIDs,
                state: &resolvedLikedState
            )
            var resolvedReadLaterState = (resolvedExplicit: resolvedExplicitReadLater, effective: resolvedReadLater)
            Self.reconcileOptimisticSeriesMembership(
                seriesIDs: inFlightReadLaterSeries, flags: resolvedReadLaterSeriesFlags,
                previousFlags: readLaterSeriesFlags, explicitIDs: explicitReadLaterIDs,
                state: &resolvedReadLaterState
            )
            resolvedExplicitLiked = resolvedLikedState.resolvedExplicit
            resolvedLiked = resolvedLikedState.effective
            resolvedExplicitReadLater = resolvedReadLaterState.resolvedExplicit
            resolvedReadLater = resolvedReadLaterState.effective
        }

        let visibilityChanged = cachedSkippedIDs != currentSkipped
            || cachedSeriesOrMergedIDs != currentSeriesOrMerged
            || cachedAO3PublisherIDs != currentAO3PublisherIDs
            || cachedAnthologyIDs != currentAnthologyIDs
            || cachedDuplicateLoserIDs != currentDuplicateLoserIDs
        let newMembershipByName = LibraryQueryHelpers.indexed(collections.map { collection in
            (collection.name, membershipByID[collection.id] ?? [])
        })
        // Custom-collection edits made through a path that forgets to call
        // `bumpCollectionVersion()` are still detected here. The live version
        // moves; the pinned version used by the visible results does not.
        let collectionChanged = explicitLikedIDs != resolvedExplicitLiked
            || explicitReadLaterIDs != resolvedExplicitReadLater
            || effectiveLikedIDs != resolvedLiked
            || effectiveReadLaterIDs != resolvedReadLater
            || likedSeriesFlags != resolvedLikedSeriesFlags
            || readLaterSeriesFlags != resolvedReadLaterSeriesFlags
            || collectionMembershipByName != newMembershipByName

        explicitLikedIDs = resolvedExplicitLiked
        explicitReadLaterIDs = resolvedExplicitReadLater
        effectiveLikedIDs = resolvedLiked
        effectiveReadLaterIDs = resolvedReadLater
        likedSeriesFlags = resolvedLikedSeriesFlags
        readLaterSeriesFlags = resolvedReadLaterSeriesFlags
        cachedSkippedIDs = currentSkipped
        cachedSeriesOrMergedIDs = currentSeriesOrMerged
        cachedAO3PublisherIDs = currentAO3PublisherIDs
        cachedAnthologyIDs = currentAnthologyIDs
        cachedDuplicateLoserIDs = currentDuplicateLoserIDs
        cachedVisibilityRules = currentVisibilityRules

        collectionMembershipByName = newMembershipByName

        let blocklistChanged = await recomputeBlockedIDs(
            explicitProtectedIDs: resolvedExplicitLiked.union(resolvedExplicitReadLater)
        )

        guard self.library === expectedLibrary else { return }

        if visibilityChanged || blocklistChanged { bumpVisibilityVersion() }
        if collectionChanged { bumpCollectionVersion() }
    }

    /// Recomputes `cachedBlockedIDs` and `cachedBlockedProtectedCount` from

    @discardableResult
    func recomputeBlockedIDs(explicitProtectedIDs: Set<Int>? = nil) async -> Bool {
        let signpost = LaunchSignposts.begin("recomputeBlockedIDs")
        defer { LaunchSignposts.end("recomputeBlockedIDs", signpost) }
        #if DEBUG
        let startTime = CFAbsoluteTimeGetCurrent()
        #endif

        let expectedLibrary = library
        let protectedIDs = explicitProtectedIDs ?? explicitLikedIDs.union(explicitReadLaterIDs)
        let keepInteracted = ReaderPreferences.shared.keepInteractedWorksVisible
        let rules = cachedVisibilityRules
        let enabledRules = rules.filter(\.enabled)
        let enabledBlockRules = enabledRules.filter { $0.ruleType == .block }
        let metaRevision = await metaDB?.visibilityInputsRevision ?? 0

        guard self.library === expectedLibrary else { return false }

        let signature = VisibilityRecomputeSignature(
            enabledRules: enabledRules,
            protectedIDs: protectedIDs,
            keepInteracted: keepInteracted,
            visibilityInputsRevision: metaRevision,
            libraryContentRevision: libraryContentRevision
        )

        if enabledBlockRules.isEmpty && cachedBlockedIDs.isEmpty {
            lastVisibilityRecomputeSignature = signature
            cachedBlockedProtectedCount = 0
            return false
        }

        if signature == lastVisibilityRecomputeSignature {
            return false
        }

        let rawSignature = RawVisibilitySignature(
            enabledRules: enabledRules,
            visibilityInputsRevision: metaRevision,
            libraryContentRevision: libraryContentRevision
        )

        let newResult: (blockedIDs: Set<Int>, protectedCount: Int)
        if enabledBlockRules.isEmpty || library == nil {
            cachedRawBlockedIDs = []
            lastRawVisibilitySignature = rawSignature
            newResult = ([], 0)
        } else if rawSignature == lastRawVisibilitySignature {
            let protectedMatches = keepInteracted ? cachedRawBlockedIDs.intersection(protectedIDs) : []
            let effectiveBlocked = keepInteracted ? cachedRawBlockedIDs.subtracting(protectedIDs) : cachedRawBlockedIDs
            newResult = (effectiveBlocked, protectedMatches.count)
        } else {
            let fingerprint = await expectedLibrary?.libraryFingerprint()
            let currentSeedIdentity = await metaDB?.libraryState(LibraryStateKey.tagCanonicalSeedIdentity) ?? ""
            let cachedPersistedRaw: Set<Int>? = await {
                guard let fingerprint,
                      let rawJSON = await metaDB?.libraryState(Self.rawBlockedCacheStateKey),
                      let data = rawJSON.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode(PersistedRawBlockedCache.self, from: data),
                      decoded.visibilityInputsRevision == metaRevision,
                      decoded.tagCanonicalSeedIdentity == currentSeedIdentity,
                      decoded.fileModified == fingerprint.fileModified,
                      decoded.fileSize == fingerprint.fileSize,
                      decoded.bookCount == fingerprint.bookCount,
                      decoded.maxBookID == fingerprint.maxBookID,
                      decoded.maxLastModified == fingerprint.maxLastModified,
                      decoded.rules == enabledRules else {
                    return nil
                }
                return Set(decoded.blockedIDs)
            }()

            let rawBlocked: Set<Int>
            if let cachedPersistedRaw {
                rawBlocked = cachedPersistedRaw
            } else {
                let inputs = await visibilityWorkInputs()
                let tagExpansions = await TagExpansionResolver.visibilityTagExpansions(for: rules, metaDB: metaDB)
                rawBlocked = await Task.detached(priority: .userInitiated) {
                    VisibilityRuleEngine.evaluateBlockedIDs(
                        works: inputs,
                        rules: rules,
                        protectedIDs: [],
                        keepInteractedWorksVisible: false,
                        tagExpansions: tagExpansions
                    ).blockedIDs
                }.value

                if let fingerprint, let metaDB = self.metaDB, self.library === expectedLibrary {
                    let payload = PersistedRawBlockedCache(
                        rules: enabledRules,
                        visibilityInputsRevision: metaRevision,
                        tagCanonicalSeedIdentity: currentSeedIdentity,
                        fileModified: fingerprint.fileModified,
                        fileSize: fingerprint.fileSize,
                        bookCount: fingerprint.bookCount,
                        maxBookID: fingerprint.maxBookID,
                        maxLastModified: fingerprint.maxLastModified,
                        blockedIDs: Array(rawBlocked)
                    )
                    if let data = try? JSONEncoder().encode(payload),
                       let text = String(data: data, encoding: .utf8) {
                        try? await metaDB.setLibraryState(Self.rawBlockedCacheStateKey, text)
                    }
                }
            }

            guard self.library === expectedLibrary,
                  self.cachedVisibilityRules == rules,
                  ReaderPreferences.shared.keepInteractedWorksVisible == keepInteracted else {
                return false
            }

            cachedRawBlockedIDs = rawBlocked
            lastRawVisibilitySignature = rawSignature
            let protectedMatches = keepInteracted ? rawBlocked.intersection(protectedIDs) : []
            let effectiveBlocked = keepInteracted ? rawBlocked.subtracting(protectedIDs) : rawBlocked
            newResult = (effectiveBlocked, protectedMatches.count)
        }

        let changed = cachedBlockedIDs != newResult.blockedIDs
        cachedBlockedIDs = newResult.blockedIDs
        cachedBlockedProtectedCount = newResult.protectedCount
        lastVisibilityRecomputeSignature = signature
        #if DEBUG
        let elapsedMS = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
        AmbrosiaLog.debug(String(format: "[Visibility] recomputeBlockedIDs: %.1f ms (blocked=%d)", elapsedMS, newResult.blockedIDs.count))
        #endif
        return changed
    }

    /// Reloads visibility rules from `AmbrosiaMetaDB`, recomputes `cachedBlockedIDs`,
    /// and bumps `visibilityVersion` if the hidden set changed.
    func visibilityWorkInputs() async -> [VisibilityRuleEngine.WorkInput] {
        guard let expectedLibrary = library else { return [] }
        let bookInputs = await expectedLibrary.allVisibilityBookInputs()
        let metaProjection = await metaDB?.allVisibilityMetadata()
        let ao3ByID = metaProjection?.ao3ByID ?? [:]
        let seriesByID = metaProjection?.seriesByID ?? [:]

        return await Task.detached(priority: .userInitiated) {
            bookInputs.map { book -> VisibilityRuleEngine.WorkInput in
                let ao3 = ao3ByID[book.id]
                var seriesNames = seriesByID[book.id] ?? []
                seriesNames.append(contentsOf: book.series)

                var warnings = ao3?.warnings ?? []
                for tag in book.tags {
                    if case .warning = AO3TagKind.classify(tag) {
                        warnings.append(tag)
                    }
                }

                var allTags = book.tags
                if let ao3 {
                    allTags.append(contentsOf: ao3.fandoms)
                    allTags.append(contentsOf: ao3.relationships)
                    allTags.append(contentsOf: ao3.characters)
                    allTags.append(contentsOf: ao3.additionalTags)
                    allTags.append(contentsOf: ao3.categories)
                }

                var allAuthors = book.authors
                if let ao3Authors = ao3?.authors {
                    for entry in ao3Authors {
                        allAuthors.append(entry.username)
                        if let pseud = entry.pseud {
                            allAuthors.append(pseud)
                        }
                    }
                }

                let rating = ao3?.rating ?? AO3Rating.highest(among: book.tags)?.rawValue
                return VisibilityRuleEngine.WorkInput(
                    calibreID: book.id,
                    tags: Array(Set(allTags)),
                    authors: Array(Set(allAuthors)),
                    seriesNames: Array(Set(seriesNames)),
                    workID: ao3?.workID,
                    rating: rating,
                    warnings: Array(Set(warnings)),
                    title: book.title
                )
            }
        }.value
    }

    func refreshVisibilityRules() async {
        cachedVisibilityRules = (await metaDB?.allVisibilityRules()) ?? []
        if await recomputeBlockedIDs() {
            bumpVisibilityVersion()
        }
    }

    static func reconcileOptimisticSeriesMembership(
        seriesIDs: Set<Int>,
        flags: [Int: SeriesCollectionFlag],
        previousFlags: [Int: SeriesCollectionFlag],
        explicitIDs: Set<Int>,
        state: inout (resolvedExplicit: Set<Int>, effective: Set<Int>)
    ) {
        let affected = seriesIDs.reduce(into: Set<Int>()) { result, seriesID in
            result.formUnion(flags[seriesID]?.memberIDs ?? [])
            result.formUnion(previousFlags[seriesID]?.memberIDs ?? [])
        }
        for calibreID in affected {
            if explicitIDs.contains(calibreID) {
                state.resolvedExplicit.insert(calibreID)
            } else {
                state.resolvedExplicit.remove(calibreID)
            }
            let covered = flags.values.contains { $0.memberIDs.contains(calibreID) && !$0.exclusions.contains(calibreID) }
            if state.resolvedExplicit.contains(calibreID) || covered {
                state.effective.insert(calibreID)
            } else {
                state.effective.remove(calibreID)
            }
        }
    }

    func seriesLikeState(for series: SeriesGroup, collectionID: String) -> SeriesLikeState {
        let flags = collectionID == SystemCollectionID.readLater ? readLaterSeriesFlags : likedSeriesFlags
        let effective = collectionID == SystemCollectionID.readLater ? effectiveReadLaterIDs : effectiveLikedIDs
        let memberIDs = Set(series.works.map(\.id))
        if let seriesID = series.seriesID, let flag = flags[seriesID] {
            return SeriesPressPlanner.state(flagIsSet: true, exclusions: flag.exclusions,
                                            memberIDs: memberIDs, effectiveIDs: effective)
        }
        return SeriesPressPlanner.state(flagIsSet: false, exclusions: [],
                                        memberIDs: memberIDs, effectiveIDs: effective)
    }

    func recomputeEffectiveFlags(collectionID: String, calibreIDs: Set<Int>) {
        let flags = collectionID == SystemCollectionID.readLater ? readLaterSeriesFlags : likedSeriesFlags
        let explicit = collectionID == SystemCollectionID.readLater ? explicitReadLaterIDs : explicitLikedIDs
        for id in calibreIDs {
            let covered = flags.values.contains { $0.memberIDs.contains(id) && !$0.exclusions.contains(id) }
            let effective = explicit.contains(id) || covered
            if collectionID == SystemCollectionID.readLater {
                if effective { effectiveReadLaterIDs.insert(id) } else { effectiveReadLaterIDs.remove(id) }
            } else {
                if effective { effectiveLikedIDs.insert(id) } else { effectiveLikedIDs.remove(id) }
            }
        }
    }

    func registerCachePressureHandlerIfNeeded() {
        guard cacheRegistration == nil else { return }
        cacheRegistration = CacheRegistry.shared.registerHandle(name: "LibrarySession") { [weak self] level in
            await self?.trimCaches(level: level)
        }
    }

    func trimCaches(level: CacheRegistry.MemoryPressureLevel) async {
        HTMLStripper.clearCache()
        BadgeColorTable.clearCache()
        String.clearRegexCache()
        AO3TagSeedDatabaseConfig.shared.closeCachedConnection()
        await feedServer?.trimCaches(level: level)
        await library?.trimCaches(level: level)
        let aggressive = (level == .critical || level == .backgroundIdle)
        await metaDB?.trimCaches(aggressive: aggressive)
        if aggressive {
            filterResultCache.removeAll()
            ruleMatchCache.removeAll()
            wholeLibraryFacetCache.removeAll()
            wholeLibraryRatingCache = nil
            resolvedFulltextCache.removeAll()
            await semanticEngine?.unloadInMemoryState()
            semanticEngine = nil
            await detachPassageDB()
            await detachFTSLibrary(preserveAvailabilityFlag: true)
        } else {
            await passageDB?.shrinkMemory()
            await ftsLibrary?.shrinkMemory()
            ruleMatchCache.trim(toFraction: 0.5)
        }
    }

    /// Reloads bulk AO3 metadata caches into `CalibreLibrary` if they were evicted
    /// during a prior `.backgroundIdle` or `.critical` trim. Concurrent callers coalesce.
    func rehydrateEvictedCachesIfNeeded() async {
        if let existing = ao3RehydrateTask {
            await existing.value
            return
        }
        guard let library, let metaDB else { return }
        guard await library.ao3MetaCachesEvicted else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.loadAO3MetaCaches(library: library, metaDB: metaDB)
        }
        ao3RehydrateTask = task
        await task.value
        ao3RehydrateTask = nil
    }

    // MARK: - §7: Filter result cache

    /// Look up a cached FilterResult. Returns nil on cache miss.
    /// `visibilitySignature` is `LibraryVisibilityPolicy.signature(...)` for the four
    /// preferences that were applied to the cached ID list.
    func cachedFilterResult(for expression: FilterExpression, visibilitySignature: String,
                            pinnedCollectionVersion: Int? = nil) -> FilterResult? {
        let key = FilterResultCacheKey(expression: expression,
                                       visibilityVersion: visibilityVersion,
                                       pinnedCollectionVersion: pinnedCollectionVersion ?? collectionVersion,
                                       visibilitySignature: visibilitySignature,
                                       bookTagsRevision: bookTagsRevision)
        return filterResultCache.get(key)
    }

    /// Store a FilterResult in the LRU cache.
    /// `bookTagsRevision` is the value captured when the evaluation started; nil
    /// means the current one (for callers that did not span an await).
    func rememberFilterResult(_ result: FilterResult, for expression: FilterExpression,
                              visibilitySignature: String, pinnedCollectionVersion: Int? = nil,
                              bookTagsRevision: Int? = nil) {
        let key = FilterResultCacheKey(expression: expression,
                                       visibilityVersion: visibilityVersion,
                                       pinnedCollectionVersion: pinnedCollectionVersion ?? collectionVersion,
                                       visibilitySignature: visibilitySignature,
                                       bookTagsRevision: bookTagsRevision ?? self.bookTagsRevision)
        filterResultCache.set(result, for: key)
    }

    /// Finds a cached result that `expression` can be narrowed from (plan PR I).
    ///
    /// Tries every eligible split from `IncrementalFilterPlanner`, looks each base
    /// up under the same membership version and visibility signature, and returns
    /// the hit with the fewest IDs (the cheapest candidate set). Only complete
    /// explicit-ID results are ever stored in `filterResultCache`; the
    /// `isSQLBacked` check is a guard, not an expected case.
    func narrowingBase(for expression: FilterExpression,
                       visibilitySignature: String,
                       pinnedCollectionVersion: Int? = nil) -> (base: FilterResult, delta: FilterRule)? {
        var best: (base: FilterResult, delta: FilterRule)?
        for split in IncrementalFilterPlanner.splits(of: expression) {
            let key = FilterResultCacheKey(expression: split.base,
                                           visibilityVersion: visibilityVersion,
                                           pinnedCollectionVersion: pinnedCollectionVersion ?? collectionVersion,
                                           visibilitySignature: visibilitySignature,
                                           bookTagsRevision: bookTagsRevision)
            guard let hit = filterResultCache.get(key), !hit.isSQLBacked else { continue }
            if let current = best, current.base.calibreIDs.count <= hit.calibreIDs.count { continue }
            best = (hit, split.delta)
        }
        return best
    }

    /// Records the `book_tags` revision reported by `AmbrosiaMetaDB` after an extraction
    /// flush. Called from the background extraction task, hence a main-actor method
    /// rather than a direct write to the `private(set)` property.
    func adoptBookTagsRevision(_ revision: Int) {
        if revision != bookTagsRevision {
            bookTagsRevision = revision
            wholeLibraryFacetCache.removeAll()
            wholeLibraryRatingCache = nil
        }
    }

    /// Increment the visibility version, invalidating cached results that depend
    /// on visibility sets (Skipped, Series or Merged, AO3 publisher, anthology,
    /// duplicate losers). Call after: skip toggle, series sync, visibility
    /// preference changes. Liked, Read Later and custom-collection edits bump
    /// `collectionVersion` instead; an AO3 extraction flush advances
    /// `bookTagsRevision`.
    func bumpVisibilityVersion(caller: String = #function) {
        visibilityVersion &+= 1
        LaunchSignposts.membershipBump(
            caller: caller, visibilityVersion: visibilityVersion, collectionVersion: collectionVersion
        )
        NotificationCenter.default.post(name: .visibilityRulesDidChange, object: nil)
    }

    func bumpCollectionVersion(caller: String = #function) {
        collectionVersion &+= 1
        LaunchSignposts.membershipBump(
            caller: caller, visibilityVersion: visibilityVersion, collectionVersion: collectionVersion
        )
        NotificationCenter.default.post(name: .collectionsDidChange, object: nil)
    }

    func noteOptimisticCollectionMutation(caller: String = #function) {
        collectionSnapshotRevision &+= 1
        bumpCollectionVersion(caller: caller)
    }

    func noteCollectionMutationPersisted() {
        collectionSnapshotRevision &+= 1
    }

    func clearInMemoryCachesForTeardown() {
        resolvedFulltextCache.removeAll()
        fulltextIndexStamp = nil
        lastFulltextError = nil
        failedFulltextKeys.removeAll()
        lastSearchError = nil
        filterResultCache.removeAll()
        ruleMatchCache.removeAll()
        wholeLibraryFacetCache.removeAll()
        wholeLibraryRatingCache = nil
        bookTagsRevision = 0
        visibilityVersion = 0
        collectionVersion = 0
        explicitLikedIDs = []
        effectiveLikedIDs = []
        likedSeriesFlags = [:]
        cachedSkippedIDs = []
        cachedSeriesOrMergedIDs = []
        explicitReadLaterIDs = []
        effectiveReadLaterIDs = []
        readLaterSeriesFlags = [:]
        cachedAO3PublisherIDs = []
        cachedAnthologyIDs = []
        cachedDuplicateLoserIDs = []
        cachedBlockedIDs = []
        cachedBlockedProtectedCount = 0
        cachedVisibilityRules = []
        collectionMembershipByName = [:]
    }

    /// Loads the persisted Library Health summary from `AmbrosiaMetaDB` and
    /// compares its stored fingerprint against the live library fingerprint.
    func refreshCachedHealthSummary() async {
        guard let metaDB else {
            cachedHealthSummary = nil
            isHealthSummaryOutdated = false
            return
        }
        let summary = await metaDB.savedLibraryHealthSummary()
        if knownFingerprint == nil, let library {
            if let fp = await library.libraryFingerprint(), self.library === library {
                knownFingerprint = fp
            }
        }
        cachedHealthSummary = summary
        updateHealthSummaryOutdatedFlag()
    }

    /// Updates in-memory cached health summary immediately after a completed scan.
    func applyHealthSummary(_ summary: LibraryHealthSummary, currentFingerprint: LibraryFingerprint?) {
        if let currentFingerprint {
            knownFingerprint = currentFingerprint
        }
        cachedHealthSummary = summary
        updateHealthSummaryOutdatedFlag()
    }

    func updateHealthSummaryOutdatedFlag() {
        guard let summary = cachedHealthSummary else {
            isHealthSummaryOutdated = false
            return
        }
        if let known = knownFingerprint {
            isHealthSummaryOutdated = !summary.isUpToDate(for: known)
        } else {
            isHealthSummaryOutdated = false
        }
    }
}
