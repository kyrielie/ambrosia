// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension AO3AuthorEntry {
    func toEPUBAuthorEntry() -> EPUBAuthorEntry {
        EPUBAuthorEntry(username: username, pseud: pseud)
    }
}

extension AO3MetadataRecord {
    func toEPUBWorkMetadata() -> EPUBWorkMetadata {
        EPUBWorkMetadata(
            authors: authors.map { $0.toEPUBAuthorEntry() },
            publishedDate: publishedDate,
            updatedDate: updatedDate,
            rating: rating,
            warnings: warnings,
            categories: categories,
            fandoms: fandoms,
            relationships: relationships,
            characters: characters,
            additionalTags: additionalTags,
            ao3Collections: ao3Collections,
            language: language,
            isComplete: isComplete,
            series: series.map { EPUBSeriesReference(name: $0.name, index: $0.index, ao3ID: $0.ao3ID) },
            wordCount: wordCount,
            chapterCurrent: chapterCurrent,
            chapterTotal: chapterTotal,
            storyURL: storyURL
        )
    }
}

extension SeriesGroup {
    func toEPUBSeriesInput(
        libraryRoot: URL,
        metadataByID: [Int: AO3MetadataRecord],
        gapReport: SeriesGapReport
    ) -> EPUBSeriesInput {
        EPUBSeriesInput(
            seriesName: seriesName,
            isComplete: isComplete,
            ao3SeriesID: gapReport.ao3SeriesID,
            allAuthors: allAuthors,
            allFandoms: allFandoms,
            allRelationships: allRelationships,
            allCharacters: allCharacters,
            totalWordCount: totalWordCount,
            presentIndices: gapReport.presentIndices,
            missingIndices: gapReport.missingIndices,
            hiddenIndices: gapReport.hiddenIndices,
            totalKnownParts: gapReport.totalKnownParts,
            works: works.map { work in
                EPUBSeriesWorkInput(
                    id: work.id,
                    displayTitle: work.displayTitle,
                    epubURL: work.epubURL(libraryRoot: libraryRoot),
                    metadata: metadataByID[work.id]?.toEPUBWorkMetadata()
                )
            }
        )
    }
}

extension AO3EPUB3Builder.PackageOPFOptions {
    init(
        title: String,
        workID: String? = nil,
        authors: [AO3AuthorEntry] = [],
        metadata: AO3MetadataRecord? = nil,
        language: String = "en",
        chapters: [AO3EPUB3Builder.ChapterItem] = [],
        hasImprint: Bool = true,
        hasPreface: Bool = false,
        hasAfterword: Bool = false,
        primarySeries: (name: String, index: Int)? = nil,
        additionalManifestItems: [(id: String, href: String, mediaType: String, properties: String?)] = [],
        identifierURLOverride: String? = nil
    ) {
        self.init(
            title: title,
            workID: workID,
            epubAuthors: authors.map { $0.toEPUBAuthorEntry() },
            workMetadata: metadata?.toEPUBWorkMetadata(),
            language: language,
            chapters: chapters,
            hasImprint: hasImprint,
            hasPreface: hasPreface,
            hasAfterword: hasAfterword,
            primarySeries: primarySeries,
            additionalManifestItems: additionalManifestItems,
            identifierURLOverride: identifierURLOverride
        )
    }
}

extension AO3EPUB3Builder {
    static func buildImprint(
        title: String,
        authors: [AO3AuthorEntry],
        metadata: AO3MetadataRecord?,
        language: String
    ) -> String {
        buildImprint(
            title: title,
            epubAuthors: authors.map { $0.toEPUBAuthorEntry() },
            workMetadata: metadata?.toEPUBWorkMetadata(),
            language: language,
            tagURL: { AO3LinkParser.tagURL(for: $0) }
        )
    }
}

extension AO3EPUB3Normalizer {
    static func normalize(
        sourceEPUB: URL,
        destinationEPUB: URL,
        metadata: AO3MetadataRecord?,
        bookTitle: String? = nil,
        authors: [String] = [],
        targetSeries: (name: String, index: Int)? = nil
    ) throws {
        try normalize(
            sourceEPUB: sourceEPUB,
            destinationEPUB: destinationEPUB,
            metadata: metadata?.toEPUBWorkMetadata(),
            bookTitle: bookTitle,
            authors: authors,
            targetSeries: targetSeries
        )
    }
}

extension AO3OmnibusBuilder {
    static func buildOmnibus(
        series: SeriesGroup,
        libraryRoot: URL,
        metadataByID: [Int: AO3MetadataRecord],
        incompletePolicy: IncompleteSeriesPolicy = .includeWithPlaceholders,
        unfinishedPolicy: UnfinishedSeriesPolicy = .tagAsWIP,
        destinationEPUB: URL
    ) throws {
        let report = SeriesGapAnalyzer.analyze(series: series, metadataByID: metadataByID)
        let input = series.toEPUBSeriesInput(
            libraryRoot: libraryRoot,
            metadataByID: metadataByID,
            gapReport: report
        )
        try buildOmnibus(
            input: input,
            incompletePolicy: incompletePolicy,
            unfinishedPolicy: unfinishedPolicy,
            manifestBuilder: { SeriesGapManifestBuilder.generateTextManifest(report: report) },
            destinationEPUB: destinationEPUB
        )
    }
}
