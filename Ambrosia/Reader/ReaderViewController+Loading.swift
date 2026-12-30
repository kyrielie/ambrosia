import AmbrosiaShared
import AppKit
import WebKit
import SwiftUI
import Combine

extension ReaderViewController {
    // MARK: - EPUB loading

    /// Per-work data produced by parsing the reading target's EPUB(s) from
    /// disk. `workIDs[i]` is the calibreID owning `parsers[i]`.
    struct LoadedWorks {
        let parsers: [EPUBParser]
        let imageBaseURLs: [URL]
        let ao3Records: [AO3MetadataRecord?]
        let workIDs: [Int]
    }

    func loadEPUB() async {
        let sessionPath = await MainActor.run { AppDelegate.shared?.session.activePath }
        guard let pathStr = sessionPath ?? LibraryRegistry.shared.activePath else {
            await MainActor.run { self.showError("No library open.") }; return
        }
        let libraryRoot = URL(fileURLWithPath: pathStr)
        do {
            guard !Task.isCancelled else { return }
            let record = await fetchAO3Record()
            guard !Task.isCancelled else { return }
            let loaded = try await loadWorks(for: target, libraryRoot: libraryRoot, primaryAO3Record: record)
            guard !Task.isCancelled else { return }
            var fetchedStates: [Int: BookState] = [:]
            if let metaDB = await MainActor.run(body: { AppDelegate.shared?.session.metaDB }) {
                fetchedStates = await metaDB.bookStates(for: loaded.workIDs)
            }
            guard !Task.isCancelled else { return }

            let renderSnapshot = await MainActor.run { [weak self] () -> (
                isTornDown: Bool,
                mode: ReadingMode,
                userCSS: String,
                cssRuleGate: ReaderPreferences.CSSRuleGate,
                removeParagraphIndents: Bool,
                collapseSpacerParagraphs: Bool,
                ao3Order: AO3WorkLayoutOrder,
                hideStandardAO3Afterword: Bool,
                showChapterCommentLinks: Bool
            )? in
                guard let self, !self.isTornDown else { return nil }
                let prefs = ReaderPreferences.shared
                return (
                    isTornDown: self.isTornDown,
                    mode: self.currentMode,
                    userCSS: prefs.css,
                    cssRuleGate: prefs.cssRuleGate,
                    removeParagraphIndents: prefs.removeParagraphIndents,
                    collapseSpacerParagraphs: prefs.collapseSpacerParagraphs,
                    ao3Order: prefs.ao3WorkLayoutOrder,
                    hideStandardAO3Afterword: !prefs.showStandardAO3Afterword,
                    showChapterCommentLinks: prefs.showChapterCommentLinks
                )
            }
            guard let renderSnapshot, !renderSnapshot.isTornDown, !Task.isCancelled else { return }

            let prebuiltScrollHTML: String
            if renderSnapshot.mode == .scroll {
                prebuiltScrollHTML = try Self.buildScrollHTML(
                    target: target,
                    workParsers: loaded.parsers,
                    workImageBaseURLs: loaded.imageBaseURLs,
                    workAO3Records: loaded.ao3Records,
                    userCSS: renderSnapshot.userCSS,
                    removeParagraphIndents: renderSnapshot.removeParagraphIndents,
                    collapseSpacerParagraphs: renderSnapshot.collapseSpacerParagraphs,
                    ao3Order: renderSnapshot.ao3Order,
                    hideStandardAO3Afterword: renderSnapshot.hideStandardAO3Afterword,
                    showChapterCommentLinks: renderSnapshot.showChapterCommentLinks
                )
            } else {
                prebuiltScrollHTML = ""
            }
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, !self.isTornDown else { return }
                for (cid, st) in fetchedStates {
                    self.bookStates[cid] = st
                }
                self.startReadingHistoryIfNeeded()
                self.ao3Record         = record
                self.workParsers       = loaded.parsers
                self.workImageBaseURLs = loaded.imageBaseURLs
                self.workAO3Records    = loaded.ao3Records
                self.archivePool.removeAll()
                self.cachedGlobalTOC = nil
                self.spineMap = SeriesSpineMap(
                    workIDs: loaded.workIDs,
                    spineCounts: loaded.parsers.map { $0.spine.count }
                )
                self.builtCSSRuleGate = renderSnapshot.cssRuleGate
                self.currentHTML = prebuiltScrollHTML
                self.loadCurrentHTML()
                if loaded.parsers.contains(where: \.isFixedLayout) {
                    self.showHUD("Fixed-layout EPUBs may not paginate as expected")
                }
            }
        } catch {
            if error is CancellationError || Task.isCancelled { return }
            await MainActor.run { self.showError(error.localizedDescription) }
        }
    }

    func fetchAO3Record() async -> AO3MetadataRecord? {
        guard let metaDB = await MainActor.run(body: { AppDelegate.shared?.session.metaDB }) else { return nil }
        let id = book.id
        let map = (try? await metaDB.ao3Metadata(for: [id])) ?? [:]
        return map[id]
    }

    private static func resolveSeriesNavigation(for calibreID: Int) async -> [AO3SeriesNavigationEntry] {
        let (metaDB, library, duplicateLosers) = await MainActor.run { () -> (AmbrosiaMetaDB?, CalibreLibrary?, Set<Int>) in
            guard let session = AppDelegate.shared?.session else { return (nil, nil, []) }
            return (session.metaDB, session.library, session.cachedDuplicateLoserIDs)
        }
        guard let metaDB, let library else { return [] }
        guard let ownEntries = try? await metaDB.seriesEntries(for: [calibreID]),
              !ownEntries.isEmpty else {
            return []
        }
        let keys = Array(Set(ownEntries.map(\.seriesKey)))
        let allEntries = (try? await metaDB.seriesEntries(keys: keys)) ?? ownEntries
        let siblingIDs = Array(Set(allEntries.map(\.calibreID)))
        let summaries = await library.bookSummaries(for: siblingIDs)
        let titlesByID = Dictionary(uniqueKeysWithValues: summaries.map { ($0.id, $0.displayTitle) })
        return AO3SeriesNavigationResolver.resolve(
            currentCalibreID: calibreID,
            memberships: ownEntries,
            allSeriesEntries: allEntries,
            titlesByCalibreID: titlesByID,
            duplicateLosers: duplicateLosers
        )
    }

    private func resolveEPUBURL(for book: CalibreBook, libraryRoot: URL) async -> URL? {
        if let direct = book.epubURL(libraryRoot: libraryRoot) {
            return direct
        }
        let library = await MainActor.run { AppDelegate.shared?.session.library }
        return await library?.epubURL(calibreID: book.id)
    }

    /// Parses every work's EPUB from disk and extracts its images. Pure I/O —
    /// does not touch `self`'s stored properties (those are assigned once,
    /// on the main actor, by loadEPUB()).
    func loadWorks(for target: ReadingTarget, libraryRoot: URL, primaryAO3Record: AO3MetadataRecord?) async throws -> LoadedWorks {
        switch target {
        case .singleBook(let book):
            let resolvedURL = await resolveEPUBURL(for: book, libraryRoot: libraryRoot)
            guard let epubURL = resolvedURL,
                  FileManager.default.fileExists(atPath: epubURL.path) else {
                throw NSError(domain: "Ambrosia.Reader", code: 1, userInfo: [NSLocalizedDescriptionKey: "EPUB file not found: \(book.displayTitle)"])
            }
            var parser = EPUBParser(epubURL: epubURL)
            try parser.parse()
            parser.ao3Record = primaryAO3Record
            parser.seriesNavigation = await Self.resolveSeriesNavigation(for: book.id)
            let imgBase = try EPUBParser.extractImages(from: epubURL, calibreID: book.id)
            return LoadedWorks(parsers: [parser], imageBaseURLs: [imgBase], ao3Records: [primaryAO3Record], workIDs: [book.id])

        case .series(let series):
            // Batch-fetch ao3 records for all works so each gets its own endmatter.
            let allIDs = series.works.map(\.id)
            let metaDB = await MainActor.run { AppDelegate.shared?.session.metaDB }
            let recordMap = (try? await metaDB?.ao3Metadata(for: allIDs)) ?? [:]

            struct LoadedSeriesWork: Sendable {
                let index: Int
                let parser: EPUBParser
                let imageBase: URL
                let record: AO3MetadataRecord?
            }
            let works = series.works
            let maxConcurrency = 4
            var loadedByIndex: [Int: LoadedSeriesWork] = [:]
            loadedByIndex.reserveCapacity(works.count)
            try await withThrowingTaskGroup(of: LoadedSeriesWork.self) { group in
                var nextIndex = 0
                func enqueue(_ idx: Int) {
                    let work = works[idx]
                    let record = recordMap[work.id]
                    group.addTask {
                        try Task.checkCancellation()
                        let resolvedURL = await self.resolveEPUBURL(for: work, libraryRoot: libraryRoot)
                        guard let epubURL = resolvedURL,
                              FileManager.default.fileExists(atPath: epubURL.path) else {
                            throw NSError(
                                domain: "Ambrosia.Reader",
                                code: 2,
                                userInfo: [NSLocalizedDescriptionKey: "EPUB file not found: \(work.displayTitle)"]
                            )
                        }
                        var parser = EPUBParser(epubURL: epubURL)
                        try parser.parse()
                        parser.ao3Record = record
                        let imageBase = try EPUBParser.extractImages(from: epubURL, calibreID: work.id)
                        return LoadedSeriesWork(index: idx, parser: parser, imageBase: imageBase, record: record)
                    }
                }
                while nextIndex < min(maxConcurrency, works.count) {
                    enqueue(nextIndex)
                    nextIndex += 1
                }
                for try await result in group {
                    loadedByIndex[result.index] = result
                    if nextIndex < works.count {
                        enqueue(nextIndex)
                        nextIndex += 1
                    }
                }
            }
            let ordered = (0..<works.count).compactMap { loadedByIndex[$0] }
            return LoadedWorks(
                parsers: ordered.map(\.parser),
                imageBaseURLs: ordered.map(\.imageBase),
                ao3Records: ordered.map(\.record),
                workIDs: works.map(\.id)
            )
        }
    }

    /// Rebuilds the scroll-mode merged HTML for the current target from the
    /// already-parsed `workParsers` (no disk re-read). Used both by the
    /// initial load and by reloadHTML() (style-only preference changes), so
    /// a series' full multi-work content is rebuilt correctly on every
    /// preference change instead of only the first work's — the previous
    /// reloadHTML() went through `parser.mergedHTML(...)` where `parser` was
    /// only ever the first work, silently dropping the rest of the series on
    /// any font/color/spacing change. See ambrosia_series_fix_plan.md Task 2c.
    ///
    /// Each work's own content is wrapped in a `.ambrosia-work` container
    /// tagged with its calibreID. This lets scroll-mode JS (HighlightBridge,
    /// position-save) scope character-offset counting to a single work
    /// instead of the whole multi-work merge — required so offsets stored
    /// for a work read as part of a series match what the same work would
    /// record read standalone (Task 2c's per-work keying design). A
    /// single-book target's one work isn't wrapped; its content already *is*
    /// the whole document, so document.body is already the correct scope
    /// (see HighlightBridge's ambrosiaWorkRootFor fallback).
    func buildScrollHTML() throws -> String {
        let prefs = ReaderPreferences.shared
        builtCSSRuleGate = prefs.cssRuleGate
        return try Self.buildScrollHTML(
            target: target,
            workParsers: workParsers,
            workImageBaseURLs: workImageBaseURLs,
            workAO3Records: workAO3Records,
            userCSS: prefs.css,
            removeParagraphIndents: prefs.removeParagraphIndents,
            collapseSpacerParagraphs: prefs.collapseSpacerParagraphs,
            ao3Order: prefs.ao3WorkLayoutOrder,
            hideStandardAO3Afterword: !prefs.showStandardAO3Afterword,
            showChapterCommentLinks: prefs.showChapterCommentLinks
        )
    }

    // swiftlint:disable:next function_parameter_count
    nonisolated static func buildScrollHTML(
        target: ReadingTarget,
        workParsers: [EPUBParser],
        workImageBaseURLs: [URL],
        workAO3Records: [AO3MetadataRecord?],
        userCSS: String,
        removeParagraphIndents: Bool,
        collapseSpacerParagraphs: Bool,
        ao3Order: AO3WorkLayoutOrder,
        hideStandardAO3Afterword: Bool,
        showChapterCommentLinks: Bool = true
    ) throws -> String {
        try Task.checkCancellation()
        guard case .series(let series) = target else {
            guard let firstParser = workParsers.first else { return "" }
            return try firstParser.mergedHTML(
                userCSS: userCSS,
                ao3Record: workAO3Records.first.flatMap { $0 },
                removeParagraphIndents: removeParagraphIndents,
                collapseSpacerParagraphs: collapseSpacerParagraphs,
                ao3Order: ao3Order,
                hideStandardAO3Afterword: hideStandardAO3Afterword,
                showChapterCommentLinks: showChapterCommentLinks
            )
        }

        var parts: [String] = []
        var spineIndexOffset = 0
        for (offset, workParser) in workParsers.enumerated() {
            try Task.checkCancellation()
            guard series.works.indices.contains(offset) else { continue }
            let work = series.works[offset]
            let record = workAO3Records.indices.contains(offset) ? workAO3Records[offset] : nil
            let displayIndex = series.displayIndex(for: work) ?? offset + 1
            let breakHTML = """
            <div class="ambrosia-series-break" data-work-index="\(displayIndex)" aria-hidden="true"></div>
            """
            let workImageBase = workImageBaseURLs.indices.contains(offset) ? workImageBaseURLs[offset] : nil
            let workSections = try workParser.mergedBodySections(
                ao3Record: record,
                spineIndexOffset: spineIndexOffset,
                imageBaseOverride: workImageBase,
                removeParagraphIndents: removeParagraphIndents,
                collapseSpacerParagraphs: collapseSpacerParagraphs,
                ao3Order: ao3Order,
                hideStandardAO3Afterword: hideStandardAO3Afterword,
                showChapterCommentLinks: showChapterCommentLinks
            )
            let wrappedWorkHTML = """
            <div class="ambrosia-work" data-work-calibre-id="\(work.id)">
            \(workSections)
            </div>
            """
            parts.append(breakHTML + wrappedWorkHTML)
            spineIndexOffset += workParser.spine.count
        }
        let mergedSeriesBody = parts.joined(separator: "\n")
        let htmlLang = EPUBParser.resolvedHTMLLang(
            opfLanguage: workParsers.first?.opfLanguage,
            ao3Language: workAO3Records.first.flatMap { $0 }?.language
        )
        return """
        <!DOCTYPE html>
        <html lang="\(htmlLang)">
        <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
        \(userCSS)
        </style>
        </head>
        <body>
        \(mergedSeriesBody)
        </body>
        </html>
        """
    }

    // MARK: - HTML reload

    func reloadHTML() {
        guard !workParsers.isEmpty else { return }
        if currentMode == .paginated {
            clearErrorView()
            isReaderContentReady = false
            currentHTML = ""
            if let engine = paginationEngine, engine.isReady {
                let expectedGeneration = renderGeneration
                engine.currentFraction { [weak self] fraction in
                    guard let self, !self.isTornDown,
                          self.renderGeneration == expectedGeneration,
                          self.currentMode == .paginated else { return }
                    self.loadSpineItem(index: self.currentSpineIndex, restorePosition: .fraction(fraction))
                }
            } else {
                let fraction = bookState?.lastScrollOffset ?? 0
                loadSpineItem(index: currentSpineIndex, restorePosition: .fraction(fraction))
            }
            return
        }
        let prefs = ReaderPreferences.shared
        builtCSSRuleGate = prefs.cssRuleGate
        let targetSnapshot = target
        let parsersSnapshot = workParsers
        let imageBasesSnapshot = workImageBaseURLs
        let ao3RecordsSnapshot = workAO3Records
        let userCSS = prefs.css
        let removeIndents = prefs.removeParagraphIndents
        let collapseSpacers = prefs.collapseSpacerParagraphs
        let ao3Order = prefs.ao3WorkLayoutOrder
        let hideAfterword = !prefs.showStandardAO3Afterword
        let showChapterCommentLinks = prefs.showChapterCommentLinks

        renderGeneration &+= 1
        let generation = renderGeneration
        renderTask?.cancel()
        renderTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let html = try Self.buildScrollHTML(
                    target: targetSnapshot,
                    workParsers: parsersSnapshot,
                    workImageBaseURLs: imageBasesSnapshot,
                    workAO3Records: ao3RecordsSnapshot,
                    userCSS: userCSS,
                    removeParagraphIndents: removeIndents,
                    collapseSpacerParagraphs: collapseSpacers,
                    ao3Order: ao3Order,
                    hideStandardAO3Afterword: hideAfterword,
                    showChapterCommentLinks: showChapterCommentLinks
                )
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, !self.isTornDown, self.renderGeneration == generation, self.currentMode == .scroll else { return }
                    self.currentHTML = html
                    self.loadCurrentHTML()
                }
            } catch {
                #if DEBUG
                print("[ReaderVC] reloadHTML error: \(error)")
                #endif
            }
        }
    }

    /// Loads `currentHTML` into the webView, prepending column CSS if in paginated mode.
    func loadCurrentHTML() {
        guard !isTornDown else { return }
        clearErrorView()
        isReaderContentReady = false
        if currentMode == .paginated {
            loadPaginatedHTML()
        } else {
            let htmlToLoad = currentHTML
            currentHTML = ""
            webView.loadHTMLString(htmlToLoad, baseURL: workImageBaseURLs.first)
        }
    }

    // MARK: - Paginated HTML loading

    /// Determines the global spine index + fraction to resume into for a
    /// (possibly multi-work) reading target: the first work in series order
    /// whose own BookState isn't fully read, falling back to the last work
    /// if every work is already finished. This intentionally introduces no
    /// new series-level persisted state (per ambrosia_series_fix_plan.md
    /// Task 2c's per-work recommendation) — it composes entirely from each
    /// work's own BookState, so reading a work standalone and reading it as
    /// part of a series share the same progress row.
    func resumeSpinePosition() -> (globalIndex: Int, fraction: Double) {
        guard !spineMap.workIDs.isEmpty else { return (0, 0) }
        var candidateWorkIndex = spineMap.workIDs.count - 1
        for (workIndex, calibreID) in spineMap.workIDs.enumerated() where bookState(for: calibreID).totalReadPercent < 1.0 {
            candidateWorkIndex = workIndex
            break
        }
        let calibreID = spineMap.workIDs[candidateWorkIndex]
        let state = bookState(for: calibreID)
        let localSpineCount = workParsers.indices.contains(candidateWorkIndex) ? workParsers[candidateWorkIndex].spine.count : 1
        let localIndex = min(max(0, state.lastSpineIndex), max(0, localSpineCount - 1))
        let globalIndex = spineMap.globalIndex(workIndex: candidateWorkIndex, localIndex: localIndex) ?? 0
        return (globalIndex, min(max(state.lastScrollOffset, 0), 1))
    }

    /// Builds the HTML string for paginated mode by prepending a <style> block
    /// containing the column layout CSS, then loads it. The column CSS is sized
    /// to the current webView bounds. If bounds aren't ready yet, defers briefly.
    func loadPaginatedHTML() {
        let (globalIndex, fraction) = resumeSpinePosition()
        loadSpineItem(index: globalIndex, restorePosition: .fraction(fraction))
    }

    /// Loads a single spine item in paginated mode, addressed by its global
    /// spine index (series-wide; see GlobalSpineRef). Resolves the owning
    /// work via spineMap, loads that work's own HTML/image base, and updates
    /// that work's own BookState.lastSpineIndex (local, not global — Task
    /// 2c). The column layout CSS is computed from the webView's current
    /// bounds and injected into the HTML string BEFORE loadHTMLString is
    /// called, so the browser never renders an un-paginated flash (invariant
    /// 2). Column geometry is always recomputed here — never cached — so a
    /// resize-triggered reload picks up the new viewport size automatically.
    func loadSpineItem(index: Int, restorePosition: RestorePosition = .fraction(0)) {
        guard let ref = spineMap.ref(atGlobalIndex: index),
              workParsers.indices.contains(ref.workIndex) else { return }
        let workParser = workParsers[ref.workIndex]
        guard ref.localIndex >= 0, ref.localIndex < workParser.spine.count else { return }

        guard isLayoutReady, view.window != nil else {
            pendingSpineLoad = (index, restorePosition)
            return
        }

        currentSpineIndex = index
        currentColumn = 0
        let calibreID = spineMap.workIDs[ref.workIndex]
        var state = bookState(for: calibreID)
        state.lastSpineIndex = ref.localIndex
        bookStates[calibreID] = state

        let item = workParser.spine[ref.localIndex]
        let bounds = webView.bounds
        lastPaginatedViewportSize = CGSize(
            width: bounds.width.rounded(),
            height: bounds.height.rounded()
        )
        let prefs = ReaderPreferences.shared
        let colCSS = prefs.paginatedColumnCSS(
            viewportWidth: bounds.width,
            viewportHeight: bounds.height
        )
        #if DEBUG
        let backingScale = view.window?.backingScaleFactor ?? -1
        print("""
        [Pagination] loadSpineItem globalIndex=\(index) work=\(ref.workIndex) \
        local=\(ref.localIndex) bounds=\(bounds) backingScale=\(backingScale) \
        restorePosition=\(restorePosition)
        """)
        #endif
        builtCSSRuleGate = prefs.cssRuleGate
        let baseCSS = prefs.css(paginated: true)
        let combinedCSS = baseCSS + "\n" + colCSS
        let removeIndents = prefs.removeParagraphIndents
        let collapseSpacers = prefs.collapseSpacerParagraphs
        let ao3Order = prefs.ao3WorkLayoutOrder
        let hideAfterword = !prefs.showStandardAO3Afterword
        let showChapterCommentLinks = prefs.showChapterCommentLinks
        let colsPerScreen = prefs.colsPerScreen
        let imageBase = workImageBaseURLs.indices.contains(ref.workIndex) ? workImageBaseURLs[ref.workIndex] : nil

        isReaderContentReady = false
        paginationEngine?.setColsPerScreen(colsPerScreen)
        pendingRestorePosition = restorePosition

        renderGeneration &+= 1
        let generation = renderGeneration
        let archivePool = self.archivePool
        renderTask?.cancel()
        renderTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let html = try archivePool.withArchive(for: workParser.epubURL) { archive in
                    try workParser.html(
                        for: item,
                        userCSS: combinedCSS,
                        globalSpineIndex: index,
                        removeParagraphIndents: removeIndents,
                        collapseSpacerParagraphs: collapseSpacers,
                        ao3Order: ao3Order,
                        hideStandardAO3Afterword: hideAfterword,
                        showChapterCommentLinks: showChapterCommentLinks,
                        archive: archive
                    )
                }
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, !self.isTornDown, self.renderGeneration == generation, self.currentMode == .paginated else { return }
                    self.webView.loadHTMLString(html, baseURL: imageBase)
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, !self.isTornDown, self.renderGeneration == generation else { return }
                    self.showError(error.localizedDescription)
                }
            }
        }
    }

    // MARK: - Preferences subscription

    func subscribeToPreferences() {
        // Blanket `objectWillChange` sink removed — `preferenceChangeKind`
        // (sent once per `didSet`, classified `.cosmetic`/`.structural`)
        // replaces it entirely, so every change fires exactly one of the two
        // sinks below rather than both.
        ReaderPreferences.shared.preferenceChangeKind
            .filter { $0 == .cosmetic }
            .sink { [weak self] _ in
                guard let self else { return }
                // Cheap and correct as an immediate apply, per the design
                // doc — stays outside the debounce below.
                if let bg = NSColor(hex: ReaderPreferences.shared.readerBackgroundColor) {
                    self.webView.underPageBackgroundColor = bg
                    self.view.layer?.backgroundColor = bg.cgColor
                }
                self.cosmeticCSSDebounce.schedule { [weak self] in
                    guard let self, !self.isTornDown else { return }
                    self.applyCosmeticCSSUpdate()
                }
                // The variables above are live, but a `p` rule that was not
                // emitted at build time (alignment or indent moving off or
                // onto its default) can only appear via a rebuild.
                if let built = self.builtCSSRuleGate, built != ReaderPreferences.shared.cssRuleGate {
                    self.preferencesReloadDebounce.schedule { [weak self] in
                        self?.reloadHTML()
                    }
                }
            }
            .store(in: &prefsCancellables)

        ReaderPreferences.shared.preferenceChangeKind
            .filter { $0 == .structural }
            .sink { [weak self] _ in
                // A ColorPicker-style drag can emit a rapid stream of updates
                // while a control is open, not one commit at the end. Each
                // one previously queued its own full buildScrollHTML() +
                // webView.loadHTMLString — debounce so a drag produces one
                // reload after the user settles, not one per intermediate
                // sample (design-philosophy audit, Finding 3).
                self?.preferencesReloadDebounce.schedule { [weak self] in
                    self?.reloadHTML()
                }
            }
            .store(in: &prefsCancellables)

        ReaderPreferences.shared.readingModeDidChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newMode in
                self?.applyReadingModeLocally(newMode)
            }
            .store(in: &prefsCancellables)
    }

    /// Applies a cosmetic-only preference change (see `PreferenceChangeKind`)
    /// to the already-loaded document by replacing a standalone
    /// `<style id="ambrosia-vars">` element's `textContent` with the current
    /// `:root` variable declarations, instead of a full reload. Per
    /// Invariant 8, this call needs no return value, so completionHandler is
    /// nil.
    func applyCosmeticCSSUpdate() {
        let prefs = ReaderPreferences.shared
        let declarations = prefs.cssVariableDeclarations
        let geometryKey = [
            prefs.fontFamily,
            "\(prefs.fontSize)",
            "\(prefs.lineHeight)",
            "\(prefs.paragraphSpacing)",
            "\(prefs.paddingH)",
            "\(prefs.paddingV)",
            "\(prefs.maxWidth)",
            prefs.paragraphIndent.map { String($0) } ?? "nil",
            prefs.textAlignment.rawValue
        ].joined(separator: "|")
        let geometryChanged = lastCosmeticGeometryKey != nil && lastCosmeticGeometryKey != geometryKey
        lastCosmeticGeometryKey = geometryKey
        guard let data = try? JSONEncoder().encode(declarations),
              let jsStringLiteral = String(data: data, encoding: .utf8) else { return }
        let refreshJS = geometryChanged
            ? """
            if (window.ambrosiaRefreshColumnCount) { window.ambrosiaRefreshColumnCount(); }
            if (window.ambrosiaInvalidateSectionCache) { window.ambrosiaInvalidateSectionCache(); }
            """
            : ""
        let js = """
        (function() {
            var style = document.getElementById('ambrosia-vars');
            if (!style) {
                style = document.createElement('style');
                style.id = 'ambrosia-vars';
                document.head.appendChild(style);
            }
            style.textContent = ':root {' + \(jsStringLiteral) + '}';
            \(refreshJS)
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - Mode switching

    func setReadingMode(_ mode: ReadingMode) {
        if ReaderPreferences.shared.defaultReadingMode != mode {
            ReaderPreferences.shared.defaultReadingMode = mode
        } else {
            applyReadingModeLocally(mode)
        }
    }

    func applyReadingModeLocally(_ mode: ReadingMode) {
        guard mode != currentMode else { return }
        switch mode {
        case .scroll: switchToScrollMode()
        case .paginated: switchToPaginatedMode()
        }
    }

    func switchToScrollMode() {
        renderGeneration &+= 1
        let expectedGeneration = renderGeneration
        saveCurrentPositionSync { [weak self] in
            guard let self, !self.isTornDown, self.renderGeneration == expectedGeneration else { return }
            self.currentMode = .scroll
            self.currentSpineIndex = 0
            self.pendingAnnotationJump = nil
            self.reloadHTML()
        }
    }

    func switchToPaginatedMode() {
        renderGeneration &+= 1
        let expectedGeneration = renderGeneration
        saveCurrentPositionSync { [weak self] in
            guard let self, !self.isTornDown, self.renderGeneration == expectedGeneration else { return }
            self.currentMode = .paginated
            // saveCurrentPositionSync (scroll-mode branch) just updated
            // self.currentSpineIndex to the fresh global position and wrote
            // it into the owning work's BookState, so it's safe to resume
            // from directly here rather than re-deriving via
            // resumeSpinePosition()'s cross-work heuristic (which is for
            // the cold-start case, before any position is known).
            let maxGlobal = max(0, self.spineMap.count - 1)
            let savedSpine = min(max(0, self.currentSpineIndex), maxGlobal)
            let restorePosition: RestorePosition = .fraction(self.bookState?.lastScrollOffset ?? 0)
            self.loadSpineItem(index: savedSpine, restorePosition: restorePosition)
        }
    }
}
