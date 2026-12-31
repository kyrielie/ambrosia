// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension AO3PrefaceCardBuilder {
    static func buildPrefaceHTML(
        record: AO3MetadataRecord,
        title: String?,
        summaryHTML: String? = nil,
        seriesNavigation: [AO3SeriesNavigationEntry] = []
    ) -> String {
        buildPrefaceHTML(
            record: record.toEPUBWorkMetadata(),
            title: title,
            summaryHTML: summaryHTML,
            seriesNavigation: seriesNavigation
        )
    }
}

extension EPUBParser.DOMTransformOptions {
    init(
        isFirstSpineItem: Bool = false,
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true,
        ao3Record: AO3MetadataRecord?,
        seriesNavigation: [AO3SeriesNavigationEntry] = []
    ) {
        self.init(
            isFirstSpineItem: isFirstSpineItem,
            removeParagraphIndents: removeParagraphIndents,
            collapseSpacerParagraphs: collapseSpacerParagraphs,
            ao3Order: ao3Order,
            hideStandardAO3Afterword: hideStandardAO3Afterword,
            showChapterCommentLinks: showChapterCommentLinks,
            ao3Record: ao3Record?.toEPUBWorkMetadata(),
            seriesNavigation: seriesNavigation
        )
    }
}

extension EPUBParser {
    static func sanitise(
        _ xhtml: String,
        userCSS: String,
        spineIndex: Int,
        isFirstSpineItem: Bool? = nil,
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true,
        ao3Record: AO3MetadataRecord?,
        seriesNavigation: [AO3SeriesNavigationEntry] = []
    ) -> String {
        sanitise(
            xhtml,
            userCSS: userCSS,
            spineIndex: spineIndex,
            isFirstSpineItem: isFirstSpineItem,
            removeParagraphIndents: removeParagraphIndents,
            collapseSpacerParagraphs: collapseSpacerParagraphs,
            ao3Order: ao3Order,
            hideStandardAO3Afterword: hideStandardAO3Afterword,
            showChapterCommentLinks: showChapterCommentLinks,
            ao3Record: ao3Record?.toEPUBWorkMetadata(),
            seriesNavigation: seriesNavigation
        )
    }

    static func extractBodyContent(
        from xhtml: String,
        isFirstSpineItem: Bool,
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true,
        ao3Record: AO3MetadataRecord?,
        seriesNavigation: [AO3SeriesNavigationEntry] = []
    ) -> String {
        extractBodyContent(
            from: xhtml,
            isFirstSpineItem: isFirstSpineItem,
            removeParagraphIndents: removeParagraphIndents,
            collapseSpacerParagraphs: collapseSpacerParagraphs,
            ao3Order: ao3Order,
            hideStandardAO3Afterword: hideStandardAO3Afterword,
            showChapterCommentLinks: showChapterCommentLinks,
            ao3Record: ao3Record?.toEPUBWorkMetadata(),
            seriesNavigation: seriesNavigation
        )
    }

    static func buildAO3Endmatter(
        record: AO3MetadataRecord,
        workURL: String,
        seriesNavigation: [AO3SeriesNavigationEntry] = []
    ) -> String {
        buildAO3Endmatter(
            record: record.toEPUBWorkMetadata(),
            workURL: workURL,
            seriesNavigation: seriesNavigation
        )
    }

    func mergedBodySections(
        ao3Record: AO3MetadataRecord?,
        spineIndexOffset: Int = 0,
        imageBaseOverride: URL? = nil,
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true
    ) throws -> String {
        try mergedBodySections(
            ao3Record: ao3Record?.toEPUBWorkMetadata(),
            spineIndexOffset: spineIndexOffset,
            imageBaseOverride: imageBaseOverride,
            removeParagraphIndents: removeParagraphIndents,
            collapseSpacerParagraphs: collapseSpacerParagraphs,
            ao3Order: ao3Order,
            hideStandardAO3Afterword: hideStandardAO3Afterword,
            showChapterCommentLinks: showChapterCommentLinks
        )
    }

    func mergedHTML(
        userCSS: String,
        ao3Record: AO3MetadataRecord?,
        spineIndexOffset: Int = 0,
        imageBaseOverride: URL? = nil,
        removeParagraphIndents: Bool = false,
        collapseSpacerParagraphs: Bool = false,
        ao3Order: AO3WorkLayoutOrder = .ao3Web,
        hideStandardAO3Afterword: Bool = false,
        showChapterCommentLinks: Bool = true
    ) throws -> String {
        try mergedHTML(
            userCSS: userCSS,
            ao3Record: ao3Record?.toEPUBWorkMetadata(),
            spineIndexOffset: spineIndexOffset,
            imageBaseOverride: imageBaseOverride,
            removeParagraphIndents: removeParagraphIndents,
            collapseSpacerParagraphs: collapseSpacerParagraphs,
            ao3Order: ao3Order,
            hideStandardAO3Afterword: hideStandardAO3Afterword,
            showChapterCommentLinks: showChapterCommentLinks
        )
    }
}
