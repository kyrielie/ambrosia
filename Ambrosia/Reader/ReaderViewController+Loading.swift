import AmbrosiaShared
import AppKit
import WebKit
import SwiftUI
import Combine

extension ReaderViewController {
    // MARK: - EPUB loading

    typealias LoadedWorks = ReaderDocumentLoader.LoadedWorks

    func loadEPUB() async {
        let sessionPath = await MainActor.run { self.hostContext.libraryPath }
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
            if let metaDB = await MainActor.run(body: { self.hostContext.metaDB }) {
                fetchedStates = await metaDB.readingHistoryStore.bookStates(for: loaded.workIDs)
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
        let metaDB = await MainActor.run { self.hostContext.metaDB }
        return await ReaderDocumentLoader.fetchAO3Record(for: book.id, metaDB: metaDB)
    }

    func loadWorks(for target: ReadingTarget, libraryRoot: URL, primaryAO3Record: AO3MetadataRecord?) async throws -> LoadedWorks {
        let dependencies = await MainActor.run {
            (
                metaDB: self.hostContext.metaDB,
                library: self.hostContext.library,
                duplicateLosers: self.hostContext.session?.cachedDuplicateLoserIDs ?? []
            )
        }
        return try await ReaderDocumentLoader.loadWorks(
            for: target,
            libraryRoot: libraryRoot,
            primaryAO3Record: primaryAO3Record,
            metaDB: dependencies.metaDB,
            library: dependencies.library,
            duplicateLosers: dependencies.duplicateLosers
        )
    }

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
        return try ReaderDocumentLoader.buildScrollHTML(
            target: target,
            workParsers: workParsers,
            workImageBaseURLs: workImageBaseURLs,
            workAO3Records: workAO3Records,
            userCSS: userCSS,
            removeParagraphIndents: removeParagraphIndents,
            collapseSpacerParagraphs: collapseSpacerParagraphs,
            ao3Order: ao3Order,
            hideStandardAO3Afterword: hideStandardAO3Afterword,
            showChapterCommentLinks: showChapterCommentLinks
        )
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

        webBridge.advanceGeneration()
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

    func resumeSpinePosition() -> (globalIndex: Int, fraction: Double) {
        ReaderDocumentLoader.resumeSpinePosition(
            spineMap: spineMap,
            workParsers: workParsers,
            bookState: { self.bookState(for: $0) }
        )
    }

    func loadPaginatedHTML() {
        let (globalIndex, fraction) = resumeSpinePosition()
        loadSpineItem(index: globalIndex, restorePosition: .fraction(fraction))
    }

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

        webBridge.advanceGeneration()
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
        ReaderPreferences.shared.preferenceChangeKind
            .filter { $0 == .cosmetic }
            .sink { [weak self] _ in
                guard let self else { return }
                if let bg = NSColor(hex: ReaderPreferences.shared.readerBackgroundColor) {
                    self.webView.underPageBackgroundColor = bg
                    self.view.layer?.backgroundColor = bg.cgColor
                }
                self.cosmeticCSSDebounce.schedule { [weak self] in
                    guard let self, !self.isTornDown else { return }
                    self.applyCosmeticCSSUpdate()
                }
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

    func applyCosmeticCSSUpdate() {
        let prefs = ReaderPreferences.shared
        let geometryKey = ReaderStyleInjector.geometryKey(for: prefs)
        let geometryChanged = lastCosmeticGeometryKey != nil && lastCosmeticGeometryKey != geometryKey
        lastCosmeticGeometryKey = geometryKey
        guard let js = ReaderStyleInjector.makeCosmeticCSSUpdateScript(
            declarations: prefs.cssVariableDeclarations,
            geometryChanged: geometryChanged
        ) else { return }
        webBridge.evaluate(js)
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
        webBridge.advanceGeneration()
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
        webBridge.advanceGeneration()
        let expectedGeneration = renderGeneration
        saveCurrentPositionSync { [weak self] in
            guard let self, !self.isTornDown, self.renderGeneration == expectedGeneration else { return }
            self.currentMode = .paginated
            let maxGlobal = max(0, self.spineMap.count - 1)
            let savedSpine = min(max(0, self.currentSpineIndex), maxGlobal)
            let restorePosition: RestorePosition = .fraction(self.bookState?.lastScrollOffset ?? 0)
            self.loadSpineItem(index: savedSpine, restorePosition: restorePosition)
        }
    }
}
