// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import Foundation

/// Pure EPUB work-loading, series-navigation resolution, resume-position, and
/// scroll HTML assembly helpers extracted from `ReaderViewController+Loading`.
enum ReaderDocumentLoader {

    /// Per-work data produced by parsing the reading target's EPUB(s) from
    /// disk. `workIDs[i]` is the calibreID owning `parsers[i]`.
    struct LoadedWorks: Sendable {
        let parsers: [EPUBParser]
        let imageBaseURLs: [URL]
        let ao3Records: [AO3MetadataRecord?]
        let workIDs: [Int]
    }

    static func fetchAO3Record(
        for calibreID: Int,
        metaDB: AmbrosiaMetaDB?
    ) async -> AO3MetadataRecord? {
        guard let metaDB else { return nil }
        let map = (try? await metaDB.ao3MetadataStore.ao3Metadata(for: [calibreID])) ?? [:]
        return map[calibreID]
    }

    static func resolveSeriesNavigation(
        for calibreID: Int,
        metaDB: AmbrosiaMetaDB?,
        library: CalibreLibrary?,
        duplicateLosers: Set<Int>
    ) async -> [AO3SeriesNavigationEntry] {
        guard let metaDB, let library else { return [] }
        guard let ownEntries = try? await metaDB.seriesStore.seriesEntries(for: [calibreID]),
              !ownEntries.isEmpty else {
            return []
        }
        let keys = Array(Set(ownEntries.map(\.seriesKey)))
        let allEntries = (try? await metaDB.seriesStore.seriesEntries(keys: keys)) ?? ownEntries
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

    static func resolveEPUBURL(
        for book: CalibreBook,
        libraryRoot: URL,
        library: CalibreLibrary?
    ) async -> URL? {
        if let direct = book.epubURL(libraryRoot: libraryRoot) {
            return direct
        }
        return await library?.epubURL(calibreID: book.id)
    }

    // swiftlint:disable:next function_parameter_count
    static func loadWorks(
        for target: ReadingTarget,
        libraryRoot: URL,
        primaryAO3Record: AO3MetadataRecord?,
        metaDB: AmbrosiaMetaDB?,
        library: CalibreLibrary?,
        duplicateLosers: Set<Int>
    ) async throws -> LoadedWorks {
        switch target {
        case .singleBook(let book):
            let resolvedURL = await resolveEPUBURL(for: book, libraryRoot: libraryRoot, library: library)
            guard let epubURL = resolvedURL,
                  FileManager.default.fileExists(atPath: epubURL.path) else {
                throw NSError(
                    domain: "Ambrosia.Reader",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "EPUB file not found: \(book.displayTitle)"]
                )
            }
            var parser = EPUBParser(epubURL: epubURL)
            try parser.parse()
            parser.ao3Record = primaryAO3Record?.toEPUBWorkMetadata()
            parser.seriesNavigation = await resolveSeriesNavigation(
                for: book.id,
                metaDB: metaDB,
                library: library,
                duplicateLosers: duplicateLosers
            )
            let imgBase = try EPUBParser.extractImages(from: epubURL, calibreID: book.id)
            return LoadedWorks(parsers: [parser], imageBaseURLs: [imgBase], ao3Records: [primaryAO3Record], workIDs: [book.id])

        case .series(let series):
            let allIDs = series.works.map(\.id)
            let recordMap = (try? await metaDB?.ao3MetadataStore.ao3Metadata(for: allIDs)) ?? [:]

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
                        let resolvedURL = await resolveEPUBURL(for: work, libraryRoot: libraryRoot, library: library)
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
                        parser.ao3Record = record?.toEPUBWorkMetadata()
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

    static func resumeSpinePosition(
        spineMap: SeriesSpineMap,
        workParsers: [EPUBParser],
        bookState: (Int) -> BookState
    ) -> (globalIndex: Int, fraction: Double) {
        guard !spineMap.workIDs.isEmpty else { return (0, 0) }
        var candidateWorkIndex = spineMap.workIDs.count - 1
        for (workIndex, calibreID) in spineMap.workIDs.enumerated() where bookState(calibreID).totalReadPercent < 1.0 {
            candidateWorkIndex = workIndex
            break
        }
        let calibreID = spineMap.workIDs[candidateWorkIndex]
        let state = bookState(calibreID)
        let localSpineCount = workParsers.indices.contains(candidateWorkIndex) ? workParsers[candidateWorkIndex].spine.count : 1
        let localIndex = min(max(0, state.lastSpineIndex), max(0, localSpineCount - 1))
        let globalIndex = spineMap.globalIndex(workIndex: candidateWorkIndex, localIndex: localIndex) ?? 0
        return (globalIndex, min(max(state.lastScrollOffset, 0), 1))
    }

    // swiftlint:disable:next function_parameter_count
    static func buildScrollHTML(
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
}
