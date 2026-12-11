import WebKit
import XCTest
import ZIPFoundation
@testable import Ambrosia

final class PR6HighlightAndEPUBTests: XCTestCase {

    private final class NavWaiter: NSObject, WKNavigationDelegate {
        private var continuation: CheckedContinuation<Void, Never>?

        @MainActor
        func load(_ html: String, in webView: WKWebView) async {
            await withCheckedContinuation { cont in
                self.continuation = cont
                webView.navigationDelegate = self
                webView.loadHTMLString(html, baseURL: nil)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor
    func testCrossParagraphElementSelectionAndEditOnlyNonOverlapAndBatchSpeed() async throws {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let waiter = NavWaiter()
        let paragraphs = (0..<220).map { idx in
            "<p id=\"p\(idx)\">Paragraph \(idx) with enough sample text to host a highlight cleanly.</p>"
        }.joined(separator: "\n")
        let html = """
        <!DOCTYPE html>
        <html><body>
        <section data-spine-index="3">
            \(paragraphs)
        </section>
        </body></html>
        """
        await waiter.load(html, in: webView)
        _ = try await webView.evaluateJavaScript(AnnotationEngineJS.script)
        _ = try await webView.evaluateJavaScript(HighlightBridge.selectionListenerJS)

        let idxMapBefore = try await webView.evaluateJavaScript(
            "window.ambrosiaAnnotationEngine.buildTextIndex(document.querySelector('section[data-spine-index=\"3\"]')).fullText"
        ) as? String ?? ""
        let expectedStart = try XCTUnwrap(idxMapBefore.range(of: "Paragraph 0")?.lowerBound.utf16Offset(in: idxMapBefore))

        // 1. Cross-paragraph Element-node selection via resolveRangeEndpoints
        let resolvedOffsets = try await webView.evaluateJavaScript("""
        (function() {
            var r = document.createRange();
            r.setStart(document.getElementById('p0'), 0);
            r.setEnd(document.getElementById('p1'), 1);
            var res = window.ambrosiaAnnotationEngine.resolveRangeEndpoints(r);
            return [res.startOffset, res.endOffset];
        })();
        """) as? [Int]
        XCTAssertNotNil(resolvedOffsets)
        XCTAssertEqual(resolvedOffsets?.first, expectedStart)
        XCTAssertGreaterThan(resolvedOffsets?.last ?? 0, expectedStart + 50)

        // 2. Edit-only item does not trigger data-overlap="underline" on adjacent highlight
        let editAnn = Annotation(
            id: UUID(), spineIndex: 3, startChar: expectedStart, endChar: expectedStart + 11,
            selectedText: "Paragraph 0", note: "", colorKey: .yellow,
            hasHighlight: false, originalText: "Paragraph 0", replacementText: "Paragraph 0"
        )
        let realAnn = Annotation(
            id: UUID(), spineIndex: 3, startChar: expectedStart, endChar: expectedStart + 11,
            selectedText: "Paragraph 0", note: "", colorKey: .blue,
            hasHighlight: true
        )
        let report1: HighlightBridge.BatchRenderReport? = await withCheckedContinuation { cont in
            HighlightBridge.restoreHighlights([editAnn, realAnn], into: webView) { rep in
                cont.resume(returning: rep)
            }
        }
        XCTAssertNotNil(report1)
        let overlapAttr = try await webView.evaluateJavaScript(
            "document.querySelector('mark.ambrosia-highlight')?.getAttribute('data-overlap')"
        ) as? String
        XCTAssertNil(overlapAttr)

        // 3. 200 highlights render fast (O(N))
        let idxMap = try await webView.evaluateJavaScript(
            "window.ambrosiaAnnotationEngine.buildTextIndex(document.querySelector('section[data-spine-index=\"3\"]')).fullText"
        ) as? String ?? ""
        var batch: [Annotation] = []
        for idx in 1...200 {
            let needle = "Paragraph \(idx) "
            if let range = idxMap.range(of: needle) {
                let start = range.lowerBound.utf16Offset(in: idxMap)
                let end = range.upperBound.utf16Offset(in: idxMap)
                batch.append(Annotation(
                    id: UUID(), spineIndex: 3, startChar: start, endChar: end,
                    selectedText: needle, note: "", colorKey: .green, hasHighlight: true
                ))
            }
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let report2: HighlightBridge.BatchRenderReport? = await withCheckedContinuation { cont in
            HighlightBridge.restoreHighlights(batch, into: webView) { rep in
                cont.resume(returning: rep)
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        XCTAssertNotNil(report2)
        XCTAssertLessThan(elapsed, 1.0)
    }

    func testSanitisePreservesPrefaceCardWhenIsFirstSpineItemWithGlobalIndex() {
        let xhtml = """
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>Work Two</title></head>
        <body>
            <div id="preface">
                <h1>Work Two</h1>
                <div class="byline">by <a rel="author" href="#">Author</a></div>
                <dl class="tags"><dt>Rating:</dt><dd>General Audiences</dd></dl>
            </div>
        </body>
        </html>
        """
        let output = EPUBParser.sanitise(
            xhtml,
            userCSS: "",
            spineIndex: 12,
            isFirstSpineItem: true,
            ao3Order: .ao3Web
        )
        XCTAssertTrue(output.contains("window.currentSpineIndex = 12;"))
        XCTAssertTrue(output.contains("dl class=\"tags\"") || output.contains("ao3-preface-card"))
        XCTAssertFalse(output.contains("ao3-title-page"))
    }

    func testNCXParserPreservesNestedNavPointHierarchyAndOrder() {
        let ncx = """
        <?xml version="1.0" encoding="utf-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            <navPoint id="p1" playOrder="1">
              <navLabel><text>Part 1</text></navLabel>
              <content src="part1.xhtml"/>
              <navPoint id="c1" playOrder="2">
                <navLabel><text>Chapter 1</text></navLabel>
                <content src="ch1.xhtml"/>
                <navPoint id="s1" playOrder="3">
                  <navLabel><text>Scene 1.1</text></navLabel>
                  <content src="ch1.xhtml#s1"/>
                </navPoint>
              </navPoint>
              <navPoint id="c2" playOrder="4">
                <navLabel><text>Chapter 2</text></navLabel>
                <content src="ch2.xhtml"/>
              </navPoint>
            </navPoint>
          </navMap>
        </ncx>
        """
        let parser = NCXParser()
        let xml = XMLParser(data: Data(ncx.utf8))
        xml.delegate = parser
        XCTAssertTrue(xml.parse())

        XCTAssertEqual(parser.entries.map(\.id), ["p1", "c1", "s1", "c2"])
        XCTAssertEqual(parser.entries.map(\.title), ["Part 1", "Chapter 1", "Scene 1.1", "Chapter 2"])
        XCTAssertEqual(parser.entries.map(\.depth), [0, 1, 2, 1])
        XCTAssertEqual(parser.entries.map(\.href), ["part1.xhtml", "ch1.xhtml", "ch1.xhtml#s1", "ch2.xhtml"])
    }

    @MainActor
    func testPlainTextMatchesJSTreeWalkerUTF16Offsets() async throws {
        let epubDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlainTextParity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: epubDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: epubDir) }

        let epubURL = epubDir.appendingPathComponent("test.epub")
        let chapterXHTML = "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
            + "<html xmlns=\"http://www.w3.org/1999/xhtml\">"
            + "<head><title>Hidden Title</title><style>p { color: red; }</style></head>"
            + "<body><p>Hello &mdash; world 👋!</p></body></html>"
        let opf = """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Test</dc:title></metadata>
          <manifest>
            <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="evil" href="../../evil.png" media-type="image/png"/>
          </manifest>
          <spine><itemref idref="ch1"/></spine>
        </package>
        """
        let container = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let archive = try Archive(url: epubURL, accessMode: .create)
        for (path, str) in [
            ("META-INF/container.xml", container),
            ("content.opf", opf),
            ("ch1.xhtml", chapterXHTML),
            ("../../evil.png", "bad")
        ] {
            let data = Data(str.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { pos, size in
                data.subdata(in: Int(pos)..<(Int(pos) + size))
            }
        }

        var parser = EPUBParser(epubURL: epubURL)
        try parser.parse()
        let swiftPlain = try parser.plainText(for: parser.spine[0])

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let waiter = NavWaiter()
        await waiter.load(chapterXHTML, in: webView)
        _ = try await webView.evaluateJavaScript(AnnotationEngineJS.script)
        let jsFullText = try await webView.evaluateJavaScript(
            "window.ambrosiaAnnotationEngine.buildTextIndex(document.body).fullText"
        ) as? String

        XCTAssertEqual(swiftPlain, jsFullText)
        XCTAssertEqual(swiftPlain.utf16.count, jsFullText?.utf16.count)

        // Zip Slip guard: ../../evil.png must not be written outside tmp dir
        let imgBase = try EPUBParser.extractImages(from: epubURL, calibreID: 999999)
        let escapedTarget = imgBase.appendingPathComponent("../../evil.png").standardizedFileURL
        XCTAssertFalse(FileManager.default.fileExists(atPath: escapedTarget.path))
        try? FileManager.default.removeItem(at: imgBase)
    }

    @MainActor
    func testRenderBatchEncodedTranslatesPageStartOffsets() async throws {
        let html = "<!DOCTYPE html><html><body><p>Hello target highlight world</p></body></html>"
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let waiter = NavWaiter()
        await waiter.load(html, in: webView)
        _ = try await webView.evaluateJavaScript(AnnotationEngineJS.script)

        // Page starts at global offset 50; "target" is at local [6, 12) -> global [56, 62).
        let payload: [String: Any] = [
            "annotations": [[
                "id": UUID().uuidString,
                "startChar": 56,
                "endChar": 62,
                "quotePrefix": "Hello ",
                "quoteSuffix": " highlight",
                "selectedText": "target",
                "colorHex": "#FFD60A"
            ]]
        ]
        let payloadData = try JSONSerialization.data(withJSONObject: payload)
        let b64 = payloadData.base64EncodedString()
        let reportJSON = try await webView.evaluateJavaScript(
            """
            window._ambrosiaPageStart = 50;
            window._ambrosiaPageEnd = 100;
            window.ambrosiaAnnotationEngine.renderBatchEncoded("\(b64)");
            """
        ) as? String
        let reportData = try XCTUnwrap(reportJSON?.data(using: .utf8))
        let report = try XCTUnwrap(try JSONSerialization.jsonObject(with: reportData) as? [String: Any])
        let reanchored = report["reanchored"] as? [[String: Any]] ?? []
        let orphanedIDs = report["orphanedIDs"] as? [String] ?? []
        XCTAssertTrue(reanchored.isEmpty, "Unmoved highlight with _ambrosiaPageStart=50 should not reanchor")
        XCTAssertTrue(orphanedIDs.isEmpty, "Highlight with _ambrosiaPageStart=50 should not be orphaned")
        let markText = try await webView.evaluateJavaScript(
            "document.querySelector('mark.ambrosia-highlight')?.textContent || ''"
        ) as? String
        XCTAssertEqual(markText, "target")
    }
}
