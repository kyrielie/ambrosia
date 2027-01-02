import Foundation
import os
import SwiftSoup
import ZIPFoundation

// MARK: - LibraryAO3ExtractionCoordinator

extension LibrarySession {

    func reextractAO3Metadata() {
        guard let metaDB, let expectedLibrary = library else { return }
        extractionTask?.cancel()
        let task = Task {
            guard !Task.isCancelled, self.library === expectedLibrary else { return }
            do {
                try await metaDB.clearAO3Metadata()
                guard !Task.isCancelled, self.library === expectedLibrary else { return }
                await MainActor.run {
                    guard self.library === expectedLibrary else { return }
                    let gen = self.beginCoordinatedSeriesSync(awaiting: 2)
                    self.seedCalibreSeriesCache(seriesSyncGeneration: gen)
                    // The person is watching the progress bar, so run at user-initiated priority.
                    self.startAO3Extraction(forceAll: true, seriesSyncGeneration: gen, priority: .userInitiated)
                }
            } catch {
                #if DEBUG
                AmbrosiaLog.debug("[LibrarySession] AO3 metadata reset failed: \(error)")
                #endif
            }
        }
        trackBackgroundTask(task)
    }

    /// `followsSeedSync`: true when the series seed owns the first sync for
    /// `seriesSyncGeneration` (library open). Extraction then does not count as a
    /// completion; it runs one extra sync after it finishes only if it wrote
    /// data. False keeps the old behavior where extraction's completion is one
    /// of the awaited completions (re-extract).
    func startAO3Extraction(forceAll: Bool = false, seriesSyncGeneration: Int? = nil, // swiftlint:disable:this function_body_length
                            followsSeedSync: Bool = false,
                            priority: TaskPriority = .utility) {
        extractionTask?.cancel()
        let generation = seriesSyncGeneration ?? beginCoordinatedSeriesSync(awaiting: 1)
        guard let library, let metaDB else {
            Task { await self.extractionFinished(generation: generation, followsSeedSync: followsSeedSync,
                                                 wroteSeriesAffectingData: false) }
            return
        }

        extractionProgress.completed = 0
        extractionProgress.total = 0
        extractionProgress.isRunning = true

        extractionTask = Task(priority: priority) { [weak self, library, metaDB] in
            // Skip the scan when nothing changed since a run that finished with
            // nothing left to extract. `forceAll` (re-extract) always scans.
            let fingerprint = await library.libraryFingerprint()
            if !forceAll, let fingerprint {
                let stored = LibraryFingerprint.decode(await metaDB.libraryState(LibraryStateKey.extractionScanFingerprint))
                if LibraryFingerprint.isUnchanged(stored: stored, current: fingerprint) {
                    LaunchSignposts.event("extraction.scanSkippedUnchanged")
                    await MainActor.run { [weak self] in
                        self?.extractionProgress.total = 0
                        self?.extractionProgress.completed = 0
                        self?.extractionProgress.isRunning = false
                    }
                    await self?.extractionFinished(generation: generation, followsSeedSync: followsSeedSync,
                                                   wroteSeriesAffectingData: false)
                    return
                }
            }
            let scanSignpost = LaunchSignposts.begin("extraction.scan")
            let allIDs: [Int]
            do {
                allIDs = try await library.tryAllBookIDs()
            } catch {
                LaunchSignposts.end("extraction.scan", scanSignpost)
                Self.logger.error("Aborting AO3 extraction scan because allBookIDs failed: \(error.localizedDescription, privacy: .public)")
                await MainActor.run { [weak self] in
                    self?.extractionProgress.isRunning = false
                }
                await self?.extractionFinished(generation: generation, followsSeedSync: followsSeedSync,
                                               wroteSeriesAffectingData: false)
                return
            }
            let existing = (try? await metaDB.existingAO3MetadataIDs()) ?? []
            let attempted = (try? await metaDB.attemptedAO3ExtractionIDs()) ?? []
            // §7.3 (Phase 6): a book that reaches `.indexed` writes to neither
            // ao3_metadata nor ao3_extraction_diagnostics, so without this third
            // exclusion set every non-AO3 book would be fully re-decompressed and
            // re-parsed on every single library open, forever.
            let indexed = (try? await metaDB.existingBookIndexIDs()) ?? []
            let missing = forceAll ? allIDs : allIDs.filter {
                !existing.contains($0) && !attempted.contains($0) && !indexed.contains($0)
            }
            LaunchSignposts.end("extraction.scan", scanSignpost)

            await MainActor.run { [weak self] in
                self?.extractionProgress.total = missing.count
                self?.extractionProgress.completed = 0
                self?.extractionProgress.isRunning = !missing.isEmpty
            }

            guard !missing.isEmpty else {
                if let fingerprint {
                    do {
                        try await metaDB.setLibraryState(LibraryStateKey.extractionScanFingerprint, fingerprint.encoded())
                    } catch {
                        Self.logger.error("Failed to save extraction scan fingerprint: \(error.localizedDescription, privacy: .public)")
                    }
                }
                await self?.extractionFinished(generation: generation, followsSeedSync: followsSeedSync,
                                               wroteSeriesAffectingData: false)
                return
            }

            // Process in batches: parse EPUBs individually (CPU-bound, off-actor),
            // then flush accumulated results to the DB in one transaction per batch.
            // Yielding between batches lets higher-priority actor calls (e.g. filter
            // queries from the UI) cut in without waiting for the full extraction run.
            //
            // Quitting (applicationWillTerminate) does not cancel or flush this task —
            // that's deliberate, since flushing is async and not safe to force
            // synchronously during termination. Instead, batchSize and flushInterval
            // together bound how much already-completed work a quit can discard: at
            // most batchSize books, or flushInterval seconds' worth, whichever comes
            // first. Anything not flushed simply gets re-attempted on next launch,
            // since `missing` above is always recomputed from what's actually in the
            // DB — there is no separate "resume point" to track.
            let batchSize = ExtractionBatchPolicy.batchSize
            let flushInterval = ExtractionBatchPolicy.flushInterval
            var pendingSuccess: [(AO3MetadataRecord, Int)] = []
            var pendingFailure: [AO3ExtractionDiagnostic] = []
            var pendingIndexed: [(BookIndexRecord, Int)] = []
            var lastFlushAt = Date()
            var wroteSeriesAffectingData = false

            func flushPendingBatch(
                success: inout [(AO3MetadataRecord, Int)],
                failure: inout [AO3ExtractionDiagnostic],
                indexed: inout [(BookIndexRecord, Int)]
            ) async -> (wrote: Bool, revision: Int?) {
                guard !success.isEmpty || !failure.isEmpty || !indexed.isEmpty else { return (false, nil) }
                var wrote = false
                var revision: Int?
                do {
                    let wroteBookTags = !success.isEmpty
                    try await metaDB.insertBatch(success, diagnostics: failure, indexed: indexed)
                    if wroteBookTags { wrote = true; revision = await metaDB.bookTagsRevision }
                    success.removeAll(); failure.removeAll(); indexed.removeAll()
                } catch {
                    #if DEBUG
                    AmbrosiaLog.debug("[LibrarySession] AO3 batch flush failed, will retry next flush: \(error)")
                    #endif
                }
                return (wrote, revision)
            }

            // A single book's parse + extract, factored out so it can run as an
            // independent task in the group below. Identical logic to the former
            // serial loop body — only the fan-out changed, not what each book does.
            enum ExtractionOutcome {
                // A nil `BookIndexRecord` means "keep the stored book_index row" (re-extract of an
                // already indexed book that has no AO3 stated word count).
                case success(AO3MetadataRecord, BookIndexRecord?, Int)
                case indexed(BookIndexRecord?, AO3ExtractionDiagnostic)     // parsed fine, no AO3 preface found
                case failure(AO3ExtractionDiagnostic)
            }

            // Concurrency is capped rather than unbounded: each task holds a parsed
            // EPUB DOM in memory for the duration of its parse, so fanning out to
            // every available core on a large library risks memory pressure rather
            // than a proportional speedup. 8 is a conservative starting cap.
            let concurrency = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))
            // Re-extract only: books that already have a book_index row are not recounted.
            // `clearAO3Metadata()` leaves book_index alone, so their stored word count stays valid.
            let reuseIndexIDs: Set<Int> = forceAll ? indexed : []
            var nextIndex = 0
            var completedCount = 0
            #if DEBUG
            let runStartedAt = Date()
            #endif

            @Sendable
            func extractOneBook(id: Int) async -> ExtractionOutcome {
                var failureReason: String?
                var failureStatus = "skipped"
                var diagnosticEPUB: URL?
                var spineItemsChecked: Int?
                var indexedRecord: BookIndexRecord?
                var bookParsed = false
                // epubURL is an actor-isolated (async) CalibreLibrary call now, and
                // autoreleasepool's closure is synchronous, so resolve it first —
                // the CPU-bound parse/extract work below never touches `library`.
                let urlSignpost = LaunchSignposts.begin("extraction.book.epubURL")
                let epub = await library.epubURL(calibreID: id)
                LaunchSignposts.end("extraction.book.epubURL", urlSignpost)
                let metadata: AO3MetadataRecord?
                if let epub {
                    diagnosticEPUB = epub
                    metadata = autoreleasepool { () -> AO3MetadataRecord? in
                        var parser = EPUBParser(epubURL: epub)
                        var archiveForCount: Archive?
                        var statedWords: Int?
                        // §7.3 (Phase 6): book_index gets a row for every book where parse()
                        // succeeds, AO3 or not. Decided once, on every exit path (AO3 hit, no
                        // preface, thrown error): AO3's stated word count when there is one,
                        // otherwise keep the stored row on re-extract, otherwise count the text.
                        defer {
                            if bookParsed {
                                if let statedWords {
                                    indexedRecord = makeBookIndexRecord(from: parser, wordCount: statedWords)
                                } else if reuseIndexIDs.contains(id) {
                                    indexedRecord = nil
                                } else {
                                    let words = LaunchSignposts.measure("extraction.book.wordCount") {
                                        archiveForCount.flatMap { countWords(in: parser, archive: $0) }
                                    }
                                    indexedRecord = makeBookIndexRecord(from: parser, wordCount: words)
                                }
                            }
                        }
                        do {
                            try LaunchSignposts.measure("extraction.book.parse") { try parser.parse(skipTOC: true) }
                            bookParsed = true
                            // One archive handle for the whole book; spine items are read raw
                            // (no reader sanitising) and each is parsed by SwiftSoup once.
                            let archive = try parser.openArchive()
                            archiveForCount = archive
                            // AO3 EPUBs always place the preface (dl.tags metadata block) in
                            // spine[0]. Try it first as the fast path; scan up to 8 items
                            // for external generators (FicLab, FicHub, FanFicFare) where title,
                            // cover, or TOC items precede the frontmatter summary.
                            var checked = 0
                            var detectedNonAO3Reason: String?
                            for item in parser.spine.prefix(8) {
                                checked += 1
                                let html = try parser.rawXHTML(for: item, archive: archive)
                                guard let doc = try? SwiftSoup.parse(html) else { continue }
                                let outcome = AO3MetadataExtractor.extractDetailed(from: doc)
                                if case .nonAO3Source(let source) = outcome {
                                    detectedNonAO3Reason = "non-AO3 source (\(source))"
                                }
                                if case .ao3(var metadata) = outcome {
                                    AO3MetadataExtractor.applyOPFFallbacks(to: &metadata, parser: parser)
                                    spineItemsChecked = checked
                                    let prefaceIndex = checked - 1

                                    // Byline is the very next spine item in every observed
                                    // case; scan a couple further only in case something
                                    // non-standard sits between preface and chapter 1. Do
                                    // NOT reuse the wide prefix(5) preface scan here — this
                                    // runs on ~70k books, and the covers/TOC pages that
                                    // justify a wide scan before the preface don't exist
                                    // after it (window: 2 preserves the 2-candidate scan).
                                    let bylineAuthors = AO3MetadataExtractor.findBylineAuthors(
                                        spineCount: parser.spine.count,
                                        after: prefaceIndex,
                                        window: 2
                                    ) { candidateIndex in
                                        try? parser.rawXHTML(for: parser.spine[candidateIndex], archive: archive)
                                    }
                                    if !bylineAuthors.isEmpty {
                                        metadata.authors = bylineAuthors
                                    }

                                    // Tier 2: EPUB's own dc:creator — free, already parsed,
                                    // no Calibre dependency. One dc:creator element may hold
                                    // a comma-joined name list (observed AO3 export shape).
                                    if metadata.authors.isEmpty {
                                        let names = parser.opfCreators
                                            .flatMap { $0.components(separatedBy: ", ") }
                                            .map { $0.trimmingCharacters(in: .whitespaces) }
                                            .filter { !$0.isEmpty }
                                        metadata.authors = names.map {
                                            AO3AuthorEntry(username: $0, pseud: nil, profileURL: nil, source: .opfCreator)
                                        }
                                    }
                                    statedWords = metadata.wordCount
                                    return metadata
                                }
                            }
                            spineItemsChecked = checked
                            failureReason = detectedNonAO3Reason ?? "no recognized AO3 preface metadata in first \(checked) spine items"
                            return nil
                        } catch {
                            failureStatus = "failed"
                            failureReason = error.localizedDescription
                            return nil
                        }
                    }
                } else {
                    failureReason = "no EPUB found"
                    metadata = nil
                }
                if var metadata {
                    // Tier 3: Calibre's own author field, last resort. Deliberately
                    // resolved here rather than inside the inner scan above — this is
                    // the one dependency we're trying to phase out (see 3.4), kept as
                    // a single, isolated, easy-to-delete-later call site.
                    if metadata.authors.isEmpty {
                        let calibreAuthors = await library.booksForIDs([id]).first?.authors ?? []
                        metadata.authors = calibreAuthors.map {
                            AO3AuthorEntry(username: $0, pseud: nil, profileURL: nil, source: .calibre)
                        }
                    }
                    // bookParsed is always true here: metadata is only non-nil when parse()
                    // succeeded above. Guarded rather than force-unwrapped per Invariant 12
                    // (overview.md): if that is ever broken by a future refactor, this book is
                    // skipped (logged) instead of crashing the whole extraction batch.
                    guard bookParsed else {
                        #if DEBUG
                        AmbrosiaLog.debug("extractOneBook: bookParsed unexpectedly false for id \(id) despite non-nil metadata; skipping")
                        #endif
                        return .failure(AO3ExtractionDiagnostic(
                            calibreID: id,
                            status: "failed",
                            reason: "internal inconsistency: book not parsed despite extracted metadata",
                            epubPath: diagnosticEPUB?.path,
                            epubFilename: diagnosticEPUB?.lastPathComponent,
                            spineItemsChecked: spineItemsChecked,
                            attemptedAt: Date.ISO8601FormatStyle().format(Date())
                        ))
                    }
                    return .success(metadata, indexedRecord, id)
                } else {
                    let diagnostic = AO3ExtractionDiagnostic(
                        calibreID: id,
                        status: failureStatus,
                        reason: failureReason ?? "no dl.tags AO3 preface metadata found",
                        epubPath: diagnosticEPUB?.path,
                        epubFilename: diagnosticEPUB?.lastPathComponent,
                        spineItemsChecked: spineItemsChecked,
                        attemptedAt: Date.ISO8601FormatStyle().format(Date())
                    )
                    if bookParsed {
                        return .indexed(indexedRecord, diagnostic)
                    } else {
                        return .failure(diagnostic)
                    }
                }
            }

            await withTaskGroup(of: ExtractionOutcome.self) { group in
                func addNextTask() {
                    guard !Task.isCancelled, nextIndex < missing.count else { return }
                    let id = missing[nextIndex]
                    nextIndex += 1
                    group.addTask { await extractOneBook(id: id) }
                }

                for _ in 0..<concurrency { addNextTask() }

                while let result = await group.next() {
                    switch result {
                    case .success(let metadata, let indexRecord, let id):
                        pendingSuccess.append((metadata, id))
                        if let indexRecord { pendingIndexed.append((indexRecord, id)) }
                    case .indexed(let record, let diagnostic):
                        if let record { pendingIndexed.append((record, diagnostic.calibreID)) }
                        pendingFailure.append(diagnostic)
                    case .failure(let diagnostic):
                        pendingFailure.append(diagnostic)
                        if diagnostic.status == "failed" {
                            try? await metaDB.logError(
                                subsystem: "AO3MetadataExtractor",
                                operation: "extractOneBook",
                                message: "calibreID \(diagnostic.calibreID): \(diagnostic.reason)",
                                calibreID: diagnostic.calibreID
                            )
                        }
                        #if DEBUG
                        AmbrosiaLog.debug("[LibrarySession] AO3 extraction skipped calibreID=\(diagnostic.calibreID): \(diagnostic.reason)")
                        #endif
                    }
                    completedCount += 1
                    if completedCount % 25 == 0 || completedCount == missing.count {
                        let snapshotCount = completedCount
                        await MainActor.run { [weak self] in
                            self?.extractionProgress.completed = snapshotCount
                        }
                    }
                    // Refill the slot before a possible flush so the group stays at
                    // `concurrency` books in flight while the transaction commits.
                    addNextTask()
                    // Flush and yield every batchSize books, or every flushInterval
                    // seconds if a batch of slow-parsing EPUBs takes longer than that,
                    // so read queries can cut in and a quit mid-run loses little.
                    if ExtractionBatchPolicy.shouldFlush(completedCount: completedCount,
                                                         secondsSinceLastFlush: Date().timeIntervalSince(lastFlushAt),
                                                         batchSize: batchSize, flushInterval: flushInterval) {
                        let flushed = await flushPendingBatch(success: &pendingSuccess, failure: &pendingFailure, indexed: &pendingIndexed)
                        if flushed.wrote { wroteSeriesAffectingData = true }
                        if let rev = flushed.revision { await self?.adoptBookTagsRevision(rev) }
                        lastFlushAt = Date()
                        await Task.yield()
                        #if DEBUG
                        let elapsed = Date().timeIntervalSince(runStartedAt)
                        if elapsed > 0 {
                            AmbrosiaLog.debug(String(format: "[LibrarySession] extraction %d/%d books, %.1f books/s",
                                         completedCount, missing.count, Double(completedCount) / elapsed))
                        }
                        #endif
                    }
                }
            }
            // Flush any remaining records.
            let finalFlush = await flushPendingBatch(success: &pendingSuccess, failure: &pendingFailure, indexed: &pendingIndexed)
            if finalFlush.wrote { wroteSeriesAffectingData = true }
            if let rev = finalFlush.revision { await self?.adoptBookTagsRevision(rev) }
            lastFlushAt = Date()
            do {
                try await metaDB.pruneResolvedDiagnostics()
            } catch {
                Self.logger.error("Failed to prune resolved extraction diagnostics: \(error.localizedDescription, privacy: .public)")
            }
            // A run that was not cancelled and flushed everything leaves nothing
            // to extract for this fingerprint, so the next launch can skip the
            // scan. A cancelled or partially flushed run is not recorded.
            if let fingerprint, !Task.isCancelled,
               pendingSuccess.isEmpty, pendingFailure.isEmpty, pendingIndexed.isEmpty {
                do {
                    try await metaDB.setLibraryState(LibraryStateKey.extractionScanFingerprint, fingerprint.encoded())
                } catch {
                    Self.logger.error("Failed to save extraction scan fingerprint: \(error.localizedDescription, privacy: .public)")
                }
            }

            await MainActor.run { [weak self] in
                self?.extractionProgress.isRunning = false
            }
            await self?.extractionFinished(generation: generation, followsSeedSync: followsSeedSync,
                                           wroteSeriesAffectingData: wroteSeriesAffectingData)
            self?.refreshAO3MetaCaches()
        }
    }

    /// Extraction's completion hook. Standalone runs (re-extract) count as one of
    /// the awaited completions. A run that follows the series seed never gates the
    /// first sync; it only re-syncs when it actually wrote data, and only if its
    /// batch was not superseded.
    func extractionFinished(generation: Int, followsSeedSync: Bool,
                            wroteSeriesAffectingData: Bool) async {
        _ = try? await metaDB?.syncTagCanonicalMapIfNeeded()
        if followsSeedSync {
            guard wroteSeriesAffectingData, seriesSyncCoordinator.isCurrent(generation) else { return }
            await syncSeriesOrMergedCollection()
        } else {
            await completeCoordinatedSeriesSync(generation: generation)
        }
    }

    func importAO3TagSeeds() {
        guard let metaDB else { return }
        let task = Task.detached(priority: .background) {
            guard !Task.isCancelled else { return }
            let seedSignpost = LaunchSignposts.begin("importAO3TagSeeds")
            defer { LaunchSignposts.end("importAO3TagSeeds", seedSignpost) }
            do {
                let isEnabled = await MainActor.run { AO3TagSeedDatabaseConfig.shared.isEnabled }
                guard isEnabled else { return }
                _ = try await metaDB.syncTagCanonicalMapIfNeeded()
                let counts = try await metaDB.ao3TagSeedCounts()
                #if DEBUG
                AmbrosiaLog.debug("""
                [LibrarySession] AO3 tag seeds ready: \(counts.canonicalTags) canonical tags, \
                \(counts.synonyms) synonyms, \(counts.hierarchyEdges) hierarchy edges
                """)
                #endif
            } catch {
                #if DEBUG
                AmbrosiaLog.debug("[LibrarySession] AO3 tag seed import failed: \(error)")
                #endif
            }
        }
        trackBackgroundTask(task)
    }

    func seedCalibreSeriesCache(seriesSyncGeneration: Int? = nil) {
        let generation = seriesSyncGeneration ?? beginCoordinatedSeriesSync(awaiting: 1)
        guard let library, let metaDB else {
            Task { await self.completeCoordinatedSeriesSync(generation: generation) }
            return
        }
        let task = Task.detached(priority: .background) { [weak self, library, metaDB] in
            guard !Task.isCancelled else { return }
            // Fingerprint first, before any scan: if the library changes while
            // the seed runs, the stored value is older than the library and the
            // next launch re-seeds instead of wrongly skipping.
            let fingerprint = await library.libraryFingerprint()
            if let fingerprint {
                await self?.adoptFingerprintIfUnknown(fingerprint, library: library)
                let stored = LibraryFingerprint.decode(await metaDB.libraryState(LibraryStateKey.seriesSeedFingerprint))
                if LibraryFingerprint.isUnchanged(stored: stored, current: fingerprint) {
                    LaunchSignposts.event("seed.skippedUnchanged")
                    await self?.completeCoordinatedSeriesSync(generation: generation)
                    return
                }
            }
            let rewriteCount = await metaDB.seriesRewriteCount
            var succeeded = true
            // Walk book-id windows instead of one whole-library call. Each
            // `await library...` is a separate actor turn, so page fetches queued
            // behind the seed run between windows rather than after the whole scan.
            let windowSize = 5_000
            let maxID = fingerprint?.maxBookID ?? Int.max
            var lower = 0
            while lower < maxID {
                guard !Task.isCancelled else { return }
                let upper = fingerprint == nil ? nil : lower + windowSize
                let scanSignpost = LaunchSignposts.begin("seed.calibreSeriesEntries")
                let entries = await library.calibreSeriesEntries(bookIDsAfter: lower, through: upper)
                LaunchSignposts.end("seed.calibreSeriesEntries", scanSignpost)
                let insertSignpost = LaunchSignposts.begin("seed.insertCalibreSeriesFallback")
                do {
                    try await metaDB.insertCalibreSeriesFallback(entries)
                } catch {
                    succeeded = false
                    #if DEBUG
                    AmbrosiaLog.debug("[LibrarySession] Calibre series cache seed failed: \(error)")
                    #endif
                }
                LaunchSignposts.end("seed.insertCalibreSeriesFallback", insertSignpost)
                guard let upper else { break }   // no fingerprint: one unbounded pass
                lower = upper
                await Task.yield()
            }
            // Record completion only for a clean pass over a known fingerprint,
            // and only if no extraction write rewrote series rows meanwhile.
            guard !Task.isCancelled else { return }
            if succeeded, let fingerprint {
                _ = try? await metaDB.markSeriesSeeded(fingerprint, ifRewriteCountIs: rewriteCount)
            }
            await self?.completeCoordinatedSeriesSync(generation: generation)
        }
        trackBackgroundTask(task)
    }

    func syncSeriesOrMergedCollection() async {
        guard let library, let metaDB, let collectionStore else { return }
        let syncSignpost = LaunchSignposts.begin("syncSeriesOrMerged")
        defer { LaunchSignposts.end("syncSeriesOrMerged", syncSignpost) }
        do {
            let neverLeadsIDs = try await metaDB.neverLeadsSeriesIDs()
            // CalibreLibrary is actor-isolated, so these calls serialize
            // automatically with any other in-flight query against it —
            // no MainActor hop needed.
            let anthologyIDs = await library.anthologyBookIDs()
            let totalLibraryBooks = await library.bookCount()
            var ids = neverLeadsIDs
            ids.formUnion(anthologyIDs)
            LibraryFilterDebug.log("syncSeriesOrMerged.compute", [
                "neverLeadsSeriesIDs": neverLeadsIDs.count,
                "anthologyBookIDs": anthologyIDs.count,
                "unionTotal": ids.count,
                "totalLibraryBooks": totalLibraryBooks,
                "fractionOfLibrary": totalLibraryBooks > 0
                    ? String(format: "%.1f%%", Double(ids.count) / Double(totalLibraryBooks) * 100)
                    : "n/a"
            ])
            let readSignpost = LaunchSignposts.begin("syncSeriesOrMerged.readCurrent")
            let currentMembers = Set(try await collectionStore.members(of: SystemCollectionID.seriesOrMerged))
            LaunchSignposts.end("syncSeriesOrMerged.readCurrent", readSignpost)
            let delta = MembershipDelta(current: currentMembers, computed: ids)
            let applySignpost = LaunchSignposts.begin("syncSeriesOrMerged.applyDelta")
            try await collectionStore.applyMemberDelta(
                of: SystemCollectionID.seriesOrMerged,
                adding: delta.toAdd,
                removing: delta.toRemove
            )
            LaunchSignposts.end("syncSeriesOrMerged.applyDelta", applySignpost)
            LibraryFilterDebug.log("syncSeriesOrMerged.persisted", [
                "added": delta.toAdd.count,
                "removed": delta.toRemove.count,
                "unchanged": ids.count - delta.toAdd.count
            ])
            // Nothing changed: the surfaces already loaded with these exact sets
            // (snapshots are hydrated before the first load), so a reload would
            // only repeat work.
            guard !delta.isEmpty else { return }
            await MainActor.run {
                NotificationCenter.default.post(name: .seriesOrMergedCollectionDidChange, object: nil)
            }
        } catch {
            #if DEBUG
            AmbrosiaLog.debug("[LibrarySession] Series or Merged sync failed: \(error)")
            #endif
        }
    }
}

/// `EPUBParser`. The OPF fields come from the parse pass; `wordCount` is supplied by
/// the caller (AO3's stated count, a text count from `countWords`, or nil).
private func makeBookIndexRecord(from parser: EPUBParser, wordCount: Int?) -> BookIndexRecord {
    let subject = parser.opfSubjects.isEmpty ? nil : parser.opfSubjects.joined(separator: ", ")
    return BookIndexRecord(
        title: parser.title.isEmpty ? nil : parser.title,
        description: parser.opfDescription,
        wordCount: wordCount,
        pubDate: parser.opfDate,
        publisher: parser.opfPublisher,
        subject: subject,
        indexedAt: Date.ISO8601FormatStyle().format(Date())
    )
}

/// Word count over the spine's markup using one already-open archive (no per-chapter
/// reopen, no regex). Per-item read failures are skipped; nil only if no item was readable.
private func countWords(in parser: EPUBParser, archive: Archive) -> Int? {
    var total = 0
    var anyRead = false
    for item in parser.spine {
        guard let entry = archive[item.href],
              let data = EPUBParser.extract(entry, from: archive) else { continue }
        anyRead = true
        total += EPUBWordCounter.wordCount(inMarkup: data)
    }
    return anyRead ? total : nil
}
