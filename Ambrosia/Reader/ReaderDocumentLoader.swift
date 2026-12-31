// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure document-assembly helpers extracted from `ReaderViewController+Loading`.
enum ReaderDocumentLoader {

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
