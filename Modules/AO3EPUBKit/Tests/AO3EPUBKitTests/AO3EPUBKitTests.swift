// SPDX-License-Identifier: GPL-3.0-only
import AO3EPUBKit
import Foundation
import Testing

@Suite("AO3EPUBKit")
struct AO3EPUBKitTests {

    @Test("AO3LanguageMap maps AO3 codes and falls back safely on malformed input")
    func languageMapping() {
        #expect(AO3LanguageMap.bcp47Tag(for: "en") == "en")
        #expect(AO3LanguageMap.bcp47Tag(for: "div") == "dv")
        #expect(AO3LanguageMap.bcp47Tag(for: "qnv") == "art-x-navi")
        #expect(AO3LanguageMap.bcp47Tag(for: nil) == "en")
    }

    @Test("xmlEscape and xmlEscapeIncludingApostrophe escape special XML entities")
    func xmlEscaping() {
        #expect(xmlEscape("A & B <C> \"D\"") == "A &amp; B &lt;C&gt; &quot;D&quot;")
        #expect(xmlEscapeIncludingApostrophe("It's <ok>") == "It&apos;s &lt;ok&gt;")
    }

    @Test("AO3EPUB3Builder builds valid OPF and imprint from app-agnostic DTOs")
    func builderDTOGeneration() {
        let meta = EPUBWorkMetadata(
            publishedDate: "2026-01-01",
            rating: "Teen And Up Audiences",
            warnings: ["No Archive Warnings Apply"],
            fandoms: ["Original Work"],
            additionalTags: ["Slow Burn"],
            series: [EPUBSeriesReference(name: "Test Series", index: 1)],
            wordCount: 5000,
            chapterCurrent: 2,
            chapterTotal: 2
        )
        let options = AO3EPUB3Builder.PackageOPFOptions(
            title: "Sample Work",
            workID: "999",
            epubAuthors: [EPUBAuthorEntry(username: "writer", pseud: "Pen Name")],
            workMetadata: meta,
            language: "en",
            chapters: [AO3EPUB3Builder.ChapterItem(id: "ch1", title: "Chapter 1", htmlBody: "<p>Hello</p>")]
        )
        let opf = AO3EPUB3Builder.buildPackageOPF(options: options)
        #expect(opf.contains("<dc:title>Sample Work</dc:title>"))
        #expect(opf.contains("Test Series"))

        let imprint = AO3EPUB3Builder.buildImprint(
            title: "Sample Work",
            epubAuthors: [EPUBAuthorEntry(username: "writer", pseud: "Pen Name")],
            workMetadata: meta,
            language: "en"
        )
        #expect(imprint.contains("Pen Name"))
        #expect(imprint.contains("Part 1 of Test Series"))
    }

    @Test("ContainerParser extracts rootfile path from container.xml")
    func containerXMLParsing() {
        let xml = AO3EPUB3Builder.containerXML()
        let parser = XMLParser(data: Data(xml.utf8))
        let delegate = ContainerParser()
        parser.delegate = delegate
        #expect(parser.parse())
        #expect(delegate.rootfilePath == "OEBPS/content.opf")
    }
}
