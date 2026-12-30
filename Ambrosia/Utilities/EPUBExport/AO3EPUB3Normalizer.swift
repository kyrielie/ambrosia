import Foundation
import SwiftSoup
import ZIPFoundation

/// Orchestrates the normalization and packaging of raw AO3 / Calibre EPUB 2 files
/// into standards-compliant EPUB 3.0 containers adhering to the `epub-otwarchive` spec.
/// Credit: Based on research and templates by Timothy Cyrus (tcyrus, https://archiveofourown.org/works/89438831)
/// and Nectar's EPUB 3.3 generation engine.
enum AO3EPUB3Normalizer {

    enum NormalizerError: LocalizedError {
        case sourceArchiveUnreadable
        case destinationArchiveCreationFailed
        case missingContent
        case packagingFailed(String)

        var errorDescription: String? {
            switch self {
            case .sourceArchiveUnreadable:
                return "Failed to open and read the source EPUB archive."
            case .destinationArchiveCreationFailed:
                return "Could not create the target EPUB 3 archive."
            case .missingContent:
                return "The source EPUB does not contain any readable content chapters."
            case .packagingFailed(let msg):
                return "EPUB 3 packaging failed: \(msg)"
            }
        }
    }

    /// Normalizes a source EPUB into a clean EPUB 3 container at the destination path.
    static func normalize( // swiftlint:disable:this function_body_length cyclomatic_complexity
        sourceEPUB: URL,
        destinationEPUB: URL,
        metadata: AO3MetadataRecord?,
        bookTitle: String? = nil,
        authors: [String] = [],
        targetSeries: (name: String, index: Int)? = nil
    ) throws {
        guard let sourceArchive = try? Archive(url: sourceEPUB, accessMode: .read, pathEncoding: nil) else {
            throw NormalizerError.sourceArchiveUnreadable
        }

        // 1. Initialize EPUBParser to read spine and structure
        var parser = EPUBParser(epubURL: sourceEPUB)
        try parser.parse()
        exportLogger.debug("Normalizing '\(bookTitle ?? "Untitled")': \(parser.spine.count) spine items")

        let title = metadata.flatMap { record in
            record.storyURL != nil ? bookTitle : nil
        } ?? parser.title.nilIfEmpty ?? bookTitle ?? "Untitled Work"

        let authorEntries: [AO3AuthorEntry] = {
            if let metaAuthors = metadata?.authors, !metaAuthors.isEmpty {
                return metaAuthors
            }
            if !authors.isEmpty {
                return authors.map { AO3AuthorEntry(username: $0, pseud: nil, profileURL: nil, source: .calibre) }
            }
            if !parser.opfCreators.isEmpty {
                return parser.opfCreators.map { AO3AuthorEntry(username: $0, pseud: nil, profileURL: nil, source: .opfCreator) }
            }
            return [AO3AuthorEntry(username: "Anonymous", pseud: nil, profileURL: nil, source: .calibre)]
        }()

        let language = metadata?.language ?? "en"

        // 2. Extract chapters and images from the source archive
        var chapters: [AO3EPUB3Builder.ChapterItem] = []
        var imageEntries: [(path: String, data: Data, mediaType: String)] = []
        var extractedPrefaceHTML: String?

        // Extract images and assets
        // SVG is intentionally excluded because embedded SVGs can carry active scripts.
        let imageExtensions: [String: String] = [
            "jpg": "image/jpeg",
            "jpeg": "image/jpeg",
            "png": "image/png",
            "gif": "image/gif",
            "webp": "image/webp",
            "avif": "image/avif"
        ]

        let maxSingleImageBytes = AO3OmnibusBuilder.maxSingleImageBytes
        let maxTotalImageBytes = AO3OmnibusBuilder.maxTotalImageBytes
        var totalImageBytes = 0
        var usedImageNames: Set<String> = []
        var imageNameByEntryPath: [String: String] = [:]
        for entry in sourceArchive {
            guard entry.type == .file else { continue }
            let ext = (entry.path as NSString).pathExtension.lowercased()
            if let mediaType = imageExtensions[ext] {
                if entry.uncompressedSize > UInt64(maxSingleImageBytes)
                    || totalImageBytes + Int(min(entry.uncompressedSize, UInt64(Int.max))) > maxTotalImageBytes {
                    continue
                }
                var imgData = Data()
                var exceededLimit = false
                _ = try sourceArchive.extract(entry) { chunk in
                    if exceededLimit { return }
                    if imgData.count + chunk.count > maxSingleImageBytes
                        || totalImageBytes + imgData.count + chunk.count > maxTotalImageBytes {
                        exceededLimit = true
                        imgData.removeAll(keepingCapacity: false)
                        return
                    }
                    imgData.append(chunk)
                }
                if !exceededLimit, !imgData.isEmpty {
                    totalImageBytes += imgData.count
                    let baseName = (entry.path as NSString).lastPathComponent
                    var uniqueName = baseName
                    var suffix = 2
                    while usedImageNames.contains(uniqueName) {
                        let stem = (baseName as NSString).deletingPathExtension
                        uniqueName = ext.isEmpty ? "\(stem)_\(suffix)" : "\(stem)_\(suffix).\(ext)"
                        suffix += 1
                    }
                    usedImageNames.insert(uniqueName)
                    imageNameByEntryPath[entry.path] = uniqueName
                    imageNameByEntryPath[baseName] = imageNameByEntryPath[baseName] ?? uniqueName
                    imageEntries.append(("images/\(uniqueName)", imgData, mediaType))
                }
            }
        }

        // Intermediate representation of spine documents for normalization, deduplication, and link rewriting
        struct SpineDocItem {
            let originalHref: String
            let originalFilename: String
            let targetFilename: String
            let isPreface: Bool
            let doc: SwiftSoup.Document
            let chapTitle: String
            let chapterID: String
        }

        var spineDocItems: [SpineDocItem] = []
        var spineToTargetMap: [String: String] = [:]
        var idToTargetMap: [String: String] = [:]
        var foundPreface = false
        var chapterIndex = 1

        for spineItem in parser.spine {
            guard let entry = sourceArchive[spineItem.href] else { continue }
            let entryData = try BoundedArchiveExtractor.extractData(
                entry,
                from: sourceArchive,
                maxBytes: BoundedArchiveExtractor.defaultSpineHTMLMaxBytes
            )
            guard !entryData.isEmpty else {
                throw EPUBParser.EPUBError.missingSpineItem(spineItem.href)
            }

            let rawHTML = String(data: entryData, encoding: .utf8)
                ?? String(data: entryData, encoding: .isoLatin1)
                ?? ""

            let doc = try SwiftSoup.parse(rawHTML)
            _ = doc.outputSettings().syntax(syntax: .xml)

            // Skip Calibre title page or empty spine items
            if rawHTML.contains("calibre_title_page") {
                continue
            }
            if let body = doc.body() {
                if body.children().isEmpty && ((try? body.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    continue
                }
            }

            let originalFilename = (spineItem.href as NSString).lastPathComponent
            let isAO3PrefaceCard = (try? doc.getElementById("preface")) != nil || (try? doc.getElementsByClass("tags").first()) != nil

            if isAO3PrefaceCard && !foundPreface && parser.spine.count > 1 {
                foundPreface = true
                let targetFilename = "preface.xhtml"
                spineToTargetMap[originalFilename] = targetFilename
                spineToTargetMap[spineItem.href] = targetFilename

                if let elementsWithId = try? doc.getElementsByAttribute("id") {
                    for el in elementsWithId {
                        if let id = try? el.attr("id"), !id.isEmpty {
                            idToTargetMap[id] = targetFilename
                        }
                    }
                }

                spineDocItems.append(SpineDocItem(
                    originalHref: spineItem.href,
                    originalFilename: originalFilename,
                    targetFilename: targetFilename,
                    isPreface: true,
                    doc: doc,
                    chapTitle: "Preface",
                    chapterID: "preface"
                ))
            } else {
                let targetFilename = "chapter_\(chapterIndex).xhtml"
                let chapterID = "chapter_\(chapterIndex)"
                spineToTargetMap[originalFilename] = targetFilename
                spineToTargetMap[spineItem.href] = targetFilename

                // Derive chapter title using direct tag lookup without slow CSS selectors
                let headingEl = (try? doc.getElementsByTag("h1").first()) ??
                    (try? doc.getElementsByTag("h2").first()) ??
                    (try? doc.getElementsByTag("h3").first())
                let chapTitle: String = {
                    if let heading = try? headingEl?.text(), !heading.isEmpty {
                        return heading
                    }
                    if parser.spine.count == 1 {
                        return title
                    }
                    return "Chapter \(chapterIndex)"
                }()

                // If the heading had an anchor id, preserve it as an anchor span before removing the heading element
                if let headingID = try? headingEl?.attr("id"), !headingID.isEmpty {
                    let escapedID = xmlEscapeIncludingApostrophe(headingID)
                    _ = try? headingEl?.before("<span id=\"\(escapedID)\"></span>")
                }

                // Remove extracted heading from document body so chapter headings are not duplicated
                _ = try? headingEl?.remove()

                if let elementsWithId = try? doc.getElementsByAttribute("id") {
                    for el in elementsWithId {
                        if let id = try? el.attr("id"), !id.isEmpty {
                            idToTargetMap[id] = targetFilename
                        }
                    }
                }

                spineDocItems.append(SpineDocItem(
                    originalHref: spineItem.href,
                    originalFilename: originalFilename,
                    targetFilename: targetFilename,
                    isPreface: false,
                    doc: doc,
                    chapTitle: chapTitle,
                    chapterID: chapterID
                ))
                chapterIndex += 1
            }
        }

        // Rewrite internal cross-references across all extracted documents using direct tag matching
        for item in spineDocItems {
            if let links = try? item.doc.getElementsByTag("a") {
                for link in links {
                    guard let href = try? link.attr("href"), !href.isEmpty else { continue }
                    if href.contains("://") || href.hasPrefix("mailto:") || href.hasPrefix("javascript:") {
                        continue
                    }

                    if href.hasPrefix("#") {
                        let fragment = String(href.dropFirst())
                        if let targetFile = idToTargetMap[fragment] {
                            if targetFile != item.targetFilename {
                                _ = try? link.attr("href", "\(targetFile)#\(fragment)")
                            }
                        }
                    } else {
                        let components = href.components(separatedBy: "#")
                        let filePart = (components[0] as NSString).lastPathComponent
                        let fragmentPart = components.count > 1 ? "#\(components[1])" : ""

                        if let targetFile = spineToTargetMap[filePart] {
                            _ = try? link.attr("href", "\(targetFile)\(fragmentPart)")
                        } else if components.count > 1, let targetFile = idToTargetMap[components[1]] {
                            _ = try? link.attr("href", "\(targetFile)#\(components[1])")
                        }
                    }
                }
            }

            if let images = try? item.doc.getElementsByTag("img") {
                for img in images {
                    guard let src = try? img.attr("src"), !src.isEmpty else { continue }
                    if src.contains("://") || src.hasPrefix("data:") { continue }
                    let filename = (src as NSString).lastPathComponent
                    let mapped = imageNameByEntryPath[filename] ?? filename
                    _ = try? img.attr("src", "../images/\(mapped)")
                }
            }

            if let body = item.doc.body() {
                sanitizeEPUBDOM(body)
            } else {
                sanitizeEPUBDOM(item.doc)
            }

            if item.isPreface {
                if let body = item.doc.body() {
                    extractedPrefaceHTML = try body.html()
                } else {
                    extractedPrefaceHTML = try item.doc.html()
                }
            } else {
                let bodyHTML: String
                if let body = item.doc.body() {
                    bodyHTML = try body.html()
                } else {
                    bodyHTML = try item.doc.html()
                }
                chapters.append(AO3EPUB3Builder.ChapterItem(
                    id: item.chapterID,
                    title: item.chapTitle,
                    htmlBody: bodyHTML
                ))
            }
        }

        if chapters.isEmpty {
            // Fallback for one-shot or non-standard spine
            chapters.append(AO3EPUB3Builder.ChapterItem(
                id: "chapter_1",
                title: title,
                htmlBody: "<p>\(xmlEscapeIncludingApostrophe(title))</p>"
            ))
        }

        let hasPreface = extractedPrefaceHTML != nil
        let hasImprint = !hasPreface

        // 3. Prepare EPUB 3 content files
        let containerXMLData = Data(AO3EPUB3Builder.containerXML().utf8)
        let stylesheetData = Data(AO3EPUB3Builder.ao3Stylesheet().utf8)
        let pageStylesData = Data(AO3EPUB3Builder.pageStylesCSS().utf8)
        let prefaceData = extractedPrefaceHTML.map {
            Data(AO3EPUB3Builder.buildPreface(content: $0, language: language).utf8)
        }
        let imprintData = hasImprint ? Data(AO3EPUB3Builder.buildImprint(
            title: title,
            authors: authorEntries,
            metadata: metadata,
            language: language
        ).utf8) : nil
        let tocData = Data(AO3EPUB3Builder.buildTOC(
            title: title,
            chapters: chapters,
            language: language,
            hasImprint: hasImprint,
            hasPreface: hasPreface
        ).utf8)
        let ncxData = Data(AO3EPUB3Builder.buildNCX(
            title: title,
            chapters: chapters,
            workID: metadata?.workID,
            hasImprint: hasImprint,
            hasPreface: hasPreface
        ).utf8)

        var additionalManifestItems: [(id: String, href: String, mediaType: String, properties: String?)] = []
        for (idx, img) in imageEntries.enumerated() {
            // Strictly NO COVERS: Never inject synthetic cover properties
            additionalManifestItems.append((
                id: "image_\(idx)",
                href: img.path,
                mediaType: img.mediaType,
                properties: nil
            ))
        }

        let opfData = Data(AO3EPUB3Builder.buildPackageOPF(options: AO3EPUB3Builder.PackageOPFOptions(
            title: title,
            workID: metadata?.workID,
            authors: authorEntries,
            metadata: metadata,
            language: language,
            chapters: chapters,
            hasImprint: hasImprint,
            hasPreface: hasPreface,
            primarySeries: targetSeries ?? metadata?.series.first.map { ($0.name, $0.index) },
            additionalManifestItems: additionalManifestItems
        )).utf8)

        // 4. Construct destination EPUB 3 zip archive in a same-volume temporary file to avoid corrupting or deleting source
        let destinationDir = destinationEPUB.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        let tempDestination = destinationDir
            .appendingPathComponent(".ambrosia_norm_\(UUID().uuidString).tmp.epub")
        defer {
            try? FileManager.default.removeItem(at: tempDestination)
        }

        do {
            guard let destArchive = try? Archive(url: tempDestination, accessMode: .create, pathEncoding: nil) else {
                throw NormalizerError.destinationArchiveCreationFailed
            }

            // OCF Rule: mimetype MUST be entry #1, stored uncompressed
            let mimetypeData = Data("application/epub+zip".utf8)
            try destArchive.addEntry(
                with: "mimetype",
                type: .file,
                uncompressedSize: Int64(mimetypeData.count),
                compressionMethod: .none
            ) { position, size in
                mimetypeData.subdata(in: Int(position)..<(Int(position) + size))
            }

            // Entry 2: META-INF/container.xml
            try destArchive.addEntry(
                with: "META-INF/container.xml",
                type: .file,
                uncompressedSize: Int64(containerXMLData.count),
                compressionMethod: .deflate
            ) { position, size in
                containerXMLData.subdata(in: Int(position)..<(Int(position) + size))
            }

            // Entry 3: EPUB/content.opf
            try destArchive.addEntry(
                with: "EPUB/content.opf",
                type: .file,
                uncompressedSize: Int64(opfData.count),
                compressionMethod: .deflate
            ) { position, size in
                opfData.subdata(in: Int(position)..<(Int(position) + size))
            }

            // Entry 4: EPUB/toc.xhtml
            try destArchive.addEntry(
                with: "EPUB/toc.xhtml",
                type: .file,
                uncompressedSize: Int64(tocData.count),
                compressionMethod: .deflate
            ) { position, size in
                tocData.subdata(in: Int(position)..<(Int(position) + size))
            }

            // Entry 5: EPUB/toc.ncx
            try destArchive.addEntry(
                with: "EPUB/toc.ncx",
                type: .file,
                uncompressedSize: Int64(ncxData.count),
                compressionMethod: .deflate
            ) { position, size in
                ncxData.subdata(in: Int(position)..<(Int(position) + size))
            }

            // Entry 6: EPUB/css/stylesheet.css
            try destArchive.addEntry(
                with: "EPUB/css/stylesheet.css",
                type: .file,
                uncompressedSize: Int64(stylesheetData.count),
                compressionMethod: .deflate
            ) { position, size in
                stylesheetData.subdata(in: Int(position)..<(Int(position) + size))
            }

            // Entry 7: EPUB/css/page_styles.css
            try destArchive.addEntry(
                with: "EPUB/css/page_styles.css",
                type: .file,
                uncompressedSize: Int64(pageStylesData.count),
                compressionMethod: .deflate
            ) { position, size in
                pageStylesData.subdata(in: Int(position)..<(Int(position) + size))
            }

            // Entry 8: EPUB/text/preface.xhtml or EPUB/text/imprint.xhtml
            if let prefaceData {
                try destArchive.addEntry(
                    with: "EPUB/text/preface.xhtml",
                    type: .file,
                    uncompressedSize: Int64(prefaceData.count),
                    compressionMethod: .deflate
                ) { position, size in
                    prefaceData.subdata(in: Int(position)..<(Int(position) + size))
                }
            } else if let imprintData {
                try destArchive.addEntry(
                    with: "EPUB/text/imprint.xhtml",
                    type: .file,
                    uncompressedSize: Int64(imprintData.count),
                    compressionMethod: .deflate
                ) { position, size in
                    imprintData.subdata(in: Int(position)..<(Int(position) + size))
                }
            }

            // Entry 9+: EPUB/text/chapter_*.xhtml
            for chapter in chapters {
                let chapHTML = AO3EPUB3Builder.buildChapter(chapter: chapter, language: language)
                let chapData = Data(chapHTML.utf8)
                try destArchive.addEntry(
                    with: "EPUB/text/\(chapter.id).xhtml",
                    type: .file,
                    uncompressedSize: Int64(chapData.count),
                    compressionMethod: .deflate
                ) { position, size in
                    chapData.subdata(in: Int(position)..<(Int(position) + size))
                }
            }

            // Image entries
            for img in imageEntries {
                try destArchive.addEntry(
                    with: "EPUB/\(img.path)",
                    type: .file,
                    uncompressedSize: Int64(img.data.count),
                    compressionMethod: .deflate
                ) { position, size in
                    img.data.subdata(in: Int(position)..<(Int(position) + size))
                }
            }
        }

        // Safely install the verified archive at the destination path
        try AO3OmnibusBuilder.installStagedEPUB(from: tempDestination, to: destinationEPUB)
    }

    // MARK: - EPUB 3 DOM Sanitization (Nectar Parity)

    private static func sanitizeInlineStyle(_ raw: String) -> String {
        let noImports = stripCSSImportRules(from: raw)
        let unescaped = noImports.replacingOccurrences(of: "\\", with: "")
        let lower = unescaped.lowercased()
        let forbidden = ["url(", "expression(", "behavior:", "-moz-binding", "javascript:", "vbscript:"]
        if forbidden.contains(where: { lower.contains($0) }) {
            let safeDecls = noImports
                .split(separator: ";")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { decl in
                    let dl = decl.replacingOccurrences(of: "\\", with: "").lowercased()
                    return !decl.isEmpty && !forbidden.contains(where: { dl.contains($0) })
                }
            return safeDecls.joined(separator: "; ")
        }
        return noImports
    }

    static func stripCSSImportRules(from css: String) -> String {
        let withoutComments = css.replacingOccurrences(
            of: #"/\*[\s\S]*?\*/"#,
            with: "",
            options: .regularExpression
        )
        return withoutComments.replacingOccurrences(
            of: #"(?im)@import\s+(?:url\([^)]*\)|"[^"]*"|'[^']*')[^;]*;?"#,
            with: "",
            options: .regularExpression
        )
    }

    static func sanitizeEPUBDOM(_ root: Element) {
        _ = try? root.select("script, iframe, object, embed, form, input, button, base, meta, style, link, svg, math, textarea, select").remove()

        if let allElements = try? root.getAllElements() {
            for el in allElements.array() {
                if let attrs = el.getAttributes() {
                    for attr in attrs.asList() {
                        let key = attr.getKey()
                        let lowerKey = key.lowercased()
                        if lowerKey.hasPrefix("on") {
                            _ = try? el.removeAttr(key)
                        } else if lowerKey == "style" {
                            let cleaned = sanitizeInlineStyle(attr.getValue())
                            if cleaned.isEmpty {
                                _ = try? el.removeAttr(key)
                            } else if cleaned != attr.getValue() {
                                _ = try? el.attr(key, cleaned)
                            }
                        } else if lowerKey == "xlink:href" || lowerKey == "formaction" {
                            let val = attr.getValue().trimmingCharacters(in: .whitespacesAndNewlines)
                            if let scheme = extractedURLScheme(from: val),
                               !["http", "https", "mailto"].contains(scheme) {
                                _ = try? el.removeAttr(key)
                            }
                        }
                    }
                }
            }
        }

        if let links = try? root.select("a[href]") {
            for link in links.array() {
                guard let href = try? link.attr("href") else { continue }
                let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
                if let scheme = extractedURLScheme(from: trimmed),
                   !["http", "https", "mailto"].contains(scheme) {
                    _ = try? link.removeAttr("href")
                }
            }
        }

        if let images = try? root.select("img[src]") {
            for img in images.array() {
                guard let src = try? img.attr("src") else { continue }
                let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
                if let scheme = extractedURLScheme(from: trimmed) {
                    if scheme == "http" || scheme == "https" {
                        continue
                    }
                    if scheme == "data", isAllowedRasterDataImageURI(trimmed) {
                        continue
                    }
                    _ = try? img.removeAttr("src")
                } else if trimmed.lowercased().hasSuffix(".svg") {
                    _ = try? img.removeAttr("src")
                }
            }
        }
    }

    static func isAllowedRasterDataImageURI(_ value: String) -> Bool {
        let lower = value.lowercased()
        return lower.hasPrefix("data:image/png;base64,")
            || lower.hasPrefix("data:image/jpeg;base64,")
            || lower.hasPrefix("data:image/jpg;base64,")
            || lower.hasPrefix("data:image/gif;base64,")
            || lower.hasPrefix("data:image/webp;base64,")
            || lower.hasPrefix("data:image/avif;base64,")
    }

    static func extractedURLScheme(from value: String) -> String? {
        let cleaned = value.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
        }
        let normalized = String(String.UnicodeScalarView(cleaned))
        guard let colonIndex = normalized.firstIndex(of: ":") else { return nil }
        let prefix = normalized[..<colonIndex]
        if prefix.contains("/") || prefix.contains("?") || prefix.contains("#") {
            return nil
        }
        return prefix.lowercased()
    }
}
