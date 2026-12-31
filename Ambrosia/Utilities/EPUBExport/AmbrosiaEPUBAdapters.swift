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
            publishedDate: publishedDate,
            updatedDate: updatedDate,
            rating: rating,
            warnings: warnings,
            fandoms: fandoms,
            relationships: relationships,
            characters: characters,
            additionalTags: additionalTags,
            series: series.map { EPUBSeriesReference(name: $0.name, index: $0.index) },
            wordCount: wordCount,
            chapterCurrent: chapterCurrent,
            chapterTotal: chapterTotal,
            storyURL: storyURL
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
