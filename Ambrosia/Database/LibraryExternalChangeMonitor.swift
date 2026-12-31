import AppKit
import Foundation
import os

// MARK: - LibraryExternalChangeMonitor

extension LibrarySession {

    func installActivationObserverIfNeeded() {
        guard activationObserver == nil else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.checkForLibraryChanges() }
        }
    }

    /// Called by the series seed with the fingerprint it computed for this
    /// open. Only fills an empty baseline, so it never overwrites a newer value
    /// a check already recorded.
    func adoptFingerprintIfUnknown(_ fingerprint: LibraryFingerprint, library: CalibreLibrary) {
        guard self.library === library, knownFingerprint == nil else { return }
        knownFingerprint = fingerprint
        updateHealthSummaryOutdatedFlag()
    }

    /// Picks up works added or edited in Calibre while the app runs. Runs on
    /// app activation. Reopens `metadata.db` if the file was replaced, then
    /// recomputes the fingerprint. On a change it drops the query and filter
    /// caches, refreshes the total, re-runs the fingerprint-gated series seed
    /// and extraction scan (the stored markers differ, so both run), and, for a
    /// content change, posts `.libraryContentsDidChange` so the surfaces
    /// revalidate. An unchanged fingerprint does nothing and posts nothing.
    func checkForLibraryChanges(force: Bool = false) async {
        guard snapshotsReady, !isCheckingLibrary, let library, metaDB != nil else { return }
        if !force, let last = lastLibraryCheckAt, Date().timeIntervalSince(last) < Self.libraryCheckMinimumInterval { return }
        isCheckingLibrary = true
        defer { isCheckingLibrary = false }
        let checkSignpost = LaunchSignposts.begin("libraryChange.check")
        let reopened = await library.reopenIfFileReplaced()
        let fingerprint = await library.libraryFingerprint()
        LaunchSignposts.end("libraryChange.check", checkSignpost)
        guard self.library === library, let current = fingerprint else { return }
        lastLibraryCheckAt = Date()
        var change = LibraryChange.classify(known: knownFingerprint, current: current)
        // A replaced file has unknown contents even if the aggregates match.
        if reopened { change = .content }
        knownFingerprint = current
        updateHealthSummaryOutdatedFlag()
        guard change != .none else { return }
        LaunchSignposts.event("libraryChange.detected")
        libraryContentRevision &+= 1

        filterResultCache.removeAll()
        ruleMatchCache.removeAll()
        wholeLibraryFacetCache.removeAll()
        wholeLibraryRatingCache = nil
        resolvedFulltextCache.removeAll()
        failedFulltextKeys.removeAll()
        await library.clearQueryCaches()
        library.suggestionStore.invalidate()
        warmSuggestionSnapshots()
        let newCount = await library.bookCount()
        guard self.library === library else { return }
        totalCount = newCount

        // Both scans compare the new fingerprint with their stored marker and so
        // run. The seed alone gates the Series or Merged sync, as on open.
        let seriesSyncGen = beginCoordinatedSeriesSync(awaiting: 1)
        startAO3Extraction(seriesSyncGeneration: seriesSyncGen, followsSeedSync: true)
        seedCalibreSeriesCache(seriesSyncGeneration: seriesSyncGen)

        if change == .content {
            NotificationCenter.default.post(name: .libraryContentsDidChange, object: nil)
        }
    }

    func handleActiveVolumeDisconnected(volumeURL: URL) {
        guard let path = activePath, URL(fileURLWithPath: path).isInsideVolume(volumeURL) else { return }
        openGeneration &+= 1
        isVolumeDisconnected = true
        disconnectedVolumeName = volumeURL.lastPathComponent
        ReaderWindowController.closeAllWindows()
        CollectionAssignment.flushAndReset(for: self)
        cancelBackgroundTasks()
        let server = feedServerController.detachForTeardown()
        Task { await server?.stop() }
        let oldFTS = ftsLibrary
        let oldPassage = passageDB
        oldFTS?.control.swap(handle: nil)
        library = nil
        ftsLibrary = nil
        passageDB = nil
        if oldFTS != nil || oldPassage != nil {
            Task {
                await oldFTS?.close()
                await oldPassage?.close()
            }
        }
        semanticEngine = nil
        collectionStore = nil
        metaDB = nil
        snapshotsReady = false
        clearInMemoryCachesForTeardown()
        NotificationCenter.default.post(name: .libraryVolumeDidDisconnect, object: nil)
    }

    func handleVolumeReconnected(libraryURL: URL) async {
        isVolumeDisconnected = false
        disconnectedVolumeName = nil
        isLibraryMissing = false
        missingLibraryName = nil
        await open(url: libraryURL)
        if library != nil {
            NotificationCenter.default.post(name: .libraryVolumeDidReconnect, object: nil)
        }
    }
}
