// SPDX-License-Identifier: GPL-3.0-only
import AO3EPUBKit
import Foundation
import Testing

@Suite("AO3EPUBKitLogic")
struct AO3EPUBKitLogicTests {

    @Test("FullOPFParser parses title, language, manifest, and spine from generated OPF")
    func opfRoundTripParsing() {
        let options = AO3EPUB3Builder.PackageOPFOptions(
            title: "OPF Round Trip",
            workID: "42",
            epubAuthors: [EPUBAuthorEntry(username: "author1")],
            language: "en",
            chapters: [
                AO3EPUB3Builder.ChapterItem(id: "ch1", title: "One", htmlBody: "<p>One</p>"),
                AO3EPUB3Builder.ChapterItem(id: "ch2", title: "Two", htmlBody: "<p>Two</p>")
            ]
        )
        let opf = AO3EPUB3Builder.buildPackageOPF(options: options)
        let xmlParser = XMLParser(data: Data(opf.utf8))
        let delegate = FullOPFParser()
        xmlParser.delegate = delegate
        #expect(xmlParser.parse())
        #expect(delegate.dcTitle == "OPF Round Trip")
        #expect(delegate.dcLanguage == "en")
        #expect(!delegate.spineIdrefs.isEmpty)
    }
}
