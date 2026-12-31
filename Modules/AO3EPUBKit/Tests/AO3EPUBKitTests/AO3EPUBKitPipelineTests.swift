// SPDX-License-Identifier: GPL-3.0-only
import AO3EPUBKit
import Foundation
import Testing

@Suite("AO3EPUBKit Pipeline")
struct AO3EPUBKitPipelineTests {

    @Test("AO3LinkParser parses works, chapters, series, and round-trips tag segments")
    func linkParserCoverage() throws {
        let workURL = try #require(URL(string: "https://archiveofourown.org/works/12345/chapters/67890"))
        #expect(AO3LinkParser.parse(workURL) == .work(id: "12345", chapterID: "67890"))

        let commentURL = try #require(URL(string: "https://archiveofourown.org/works/12345?show_comments=true#comments"))
        #expect(AO3LinkParser.parse(commentURL) == nil)

        let seriesURL = try #require(URL(string: "https://archiveofourown.org/series/555"))
        #expect(AO3LinkParser.parse(seriesURL) == .series(id: "555"))

        let encoded = try #require(AO3LinkParser.tagURL(for: "A/B & C.D"))
        #expect(encoded.absoluteString.contains("*s*"))
        #expect(encoded.absoluteString.contains("*a*"))
        #expect(encoded.absoluteString.contains("*d*"))
        #expect(AO3LinkParser.decodeAO3TagSegment("A*s*B%20*a*%20C*d*D") == "A/B & C.D")
    }

    @Test("AO3PrefaceCardBuilder renders tags, stats, and custom series nav scheme")
    func prefaceCardRendering() {
        let meta = EPUBWorkMetadata(
            authors: [EPUBAuthorEntry(username: "author1", pseud: "DisplayPseud")],
            publishedDate: "2026-01-01",
            updatedDate: "2026-02-01",
            rating: "General Audiences",
            warnings: ["No Archive Warnings Apply"],
            categories: ["Gen"],
            fandoms: ["Original Work"],
            additionalTags: ["Found Family"],
            language: "English",
            isComplete: true,
            series: [EPUBSeriesReference(name: "My Series", index: 2, ao3ID: "777")],
            wordCount: 12345,
            chapterCurrent: 3,
            chapterTotal: 3,
            workID: "42",
            storyURL: "https://archiveofourown.org/works/42"
        )
        let nav = [
            AO3SeriesNavigationEntry(
                seriesName: "My Series",
                ao3SeriesID: "777",
                currentPartIndex: 2,
                totalLocalParts: 3,
                previousWork: AO3SeriesAdjacentWork(calibreID: 10, title: "Part One", partIndex: 1),
                nextWork: AO3SeriesAdjacentWork(calibreID: 12, title: "Part Three", partIndex: 3),
                firstWork: nil,
                hasGapBefore: false,
                hasGapAfter: false
            )
        ]

        let html = AO3PrefaceCardBuilder.buildPrefaceHTML(
            record: meta,
            title: "Part Two",
            summaryHTML: "<p>A summary.</p>",
            seriesNavigation: nav
        )
        #expect(html.contains("id="preface""))
        #expect(html.contains("DisplayPseud"))
        #expect(html.contains("Completed: 2026-02-01"))
        #expect(html.contains("Chapters: 3/3"))
        #expect(html.contains("ambrosia://book/10"))

        let customNav = AO3PrefaceCardBuilder.buildSeriesNavigationHTML(
            entries: nav,
            bookLinkBuilder: { "honeycrisp://work/\($0.calibreID)" }
        )
        #expect(customNav.contains("honeycrisp://work/10"))
        #expect(customNav.contains("honeycrisp://work/12"))
    }

    @Test("EPUBParser sanitizer strips scripts/styles and builds AO3 endmatter")
    func sanitizerAndEndmatter() {
        let raw = "<html><head><style>body{color:red}</style><script>alert(1)</script></head><body><p style=\"color:blue\">Hello world</p></body></html>"
        let clean = EPUBParser.sanitise(raw, userCSS: "body { font-size: 16px; }", spineIndex: 0)
        #expect(!clean.contains("<script"))
        #expect(!clean.contains("color:red"))
        #expect(clean.contains("Hello world"))
        #expect(clean.contains("font-size: 16px"))

        let plain = EPUBParser.plainText(fromXHTML: raw)
        #expect(plain.contains("Hello world"))

        let meta = EPUBWorkMetadata(
            series: [EPUBSeriesReference(name: "Test Series", index: 1, ao3ID: "888")],
            storyURL: "https://archiveofourown.org/works/99"
        )
        let endmatter = EPUBParser.buildAO3Endmatter(record: meta, workURL: "https://archiveofourown.org/works/99")
        #expect(endmatter.contains("Read on AO3"))
        #expect(endmatter.contains("https://archiveofourown.org/series/888"))
        #expect(EPUBParser.resolvedHTMLLang(opfLanguage: nil, ao3Language: "English") == "en")
    }

    @Test("AO3EPUB3Normalizer CSS and URI helpers filter unsafe inputs")
    func normalizerHelpers() {
        let css = "@import url('https://evil.example/x.css');\np { margin: 0; }"
        let stripped = AO3EPUB3Normalizer.stripCSSImportRules(from: css)
        #expect(!stripped.contains("@import"))
        #expect(stripped.contains("margin: 0"))

        #expect(AO3EPUB3Normalizer.isAllowedRasterDataImageURI("data:image/png;base64,AAAA"))
        #expect(!AO3EPUB3Normalizer.isAllowedRasterDataImageURI("data:image/svg+xml;base64,AAAA"))
        #expect(AO3EPUB3Normalizer.extractedURLScheme(from: "javascript:alert(1)") == "javascript")
    }

    @Test("AO3OmnibusBuilder enforces empty, incomplete, and unfinished series policies")
    func omnibusPolicies() {
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("test-omnibus-\(UUID().uuidString).epub")
        let empty = EPUBSeriesInput(seriesName: "Empty", isComplete: true)
        #expect(throws: AO3OmnibusBuilder.OmnibusError.self) {
            try AO3OmnibusBuilder.buildOmnibus(input: empty, destinationEPUB: dest)
        }

        let work = EPUBSeriesWorkInput(id: 1, displayTitle: "Part 1", epubURL: nil)
        let incomplete = EPUBSeriesInput(
            seriesName: "Gapped",
            isComplete: true,
            presentIndices: [1],
            missingIndices: [2],
            totalKnownParts: 2,
            works: [work]
        )
        #expect(throws: AO3OmnibusBuilder.OmnibusError.self) {
            try AO3OmnibusBuilder.buildOmnibus(input: incomplete, incompletePolicy: .skip, destinationEPUB: dest)
        }
        #expect(throws: AO3OmnibusBuilder.OmnibusError.self) {
            try AO3OmnibusBuilder.buildOmnibus(input: incomplete, incompletePolicy: .warnWithManifest, destinationEPUB: dest)
        }

        let unfinished = EPUBSeriesInput(
            seriesName: "WIP",
            isComplete: false,
            presentIndices: [1],
            totalKnownParts: 1,
            works: [work]
        )
        #expect(throws: AO3OmnibusBuilder.OmnibusError.self) {
            try AO3OmnibusBuilder.buildOmnibus(input: unfinished, unfinishedPolicy: .requireComplete, destinationEPUB: dest)
        }
    }
}
