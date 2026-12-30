// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import Foundation
import XCTest
@testable import Ambrosia

final class Phase5ReaderNetworkingSystemTests: XCTestCase {

    // MARK: - P5-04: Accept-Encoding negotiation

    func testAcceptsGzipNegotiation() {
        XCTAssertTrue(LocalFeedServer.acceptsGzip("gzip"))
        XCTAssertTrue(LocalFeedServer.acceptsGzip("deflate, gzip, br"))
        XCTAssertTrue(LocalFeedServer.acceptsGzip("br;q=1.0, gzip;q=0.5"))
        XCTAssertTrue(LocalFeedServer.acceptsGzip("x-gzip"))
        XCTAssertFalse(LocalFeedServer.acceptsGzip("gzip;q=0"))
        XCTAssertFalse(LocalFeedServer.acceptsGzip("gzip; q=0.0"))
        XCTAssertFalse(LocalFeedServer.acceptsGzip("deflate, br"))
        XCTAssertFalse(LocalFeedServer.acceptsGzip(""))
        XCTAssertFalse(LocalFeedServer.acceptsGzip(nil))
    }

    // MARK: - P5-12: Pre-1970 non-negative daily index

    func testDailyIndexHandlesNegativeSeeds() {
        XCTAssertEqual(LocalFeedServer.dailyIndex(seed: 0, count: 7), 0)
        XCTAssertEqual(LocalFeedServer.dailyIndex(seed: 10, count: 7), 3)
        XCTAssertEqual(LocalFeedServer.dailyIndex(seed: -1, count: 7), 6)
        XCTAssertEqual(LocalFeedServer.dailyIndex(seed: -15, count: 7), 6)
        XCTAssertEqual(LocalFeedServer.dailyIndex(seed: -7, count: 7), 0)
    }

    // MARK: - P5-07: XML escaping in AO3EPUB3Builder

    func testBuildPackageOPFEscapesPropertiesAndPublishedDate() {
        let meta = AO3MetadataRecord(
            storyURL: "https://archiveofourown.org/works/12345",
            workID: "12345",
            authors: [],
            kudosCount: nil,
            wordCount: 1000,
            chapterCurrent: 1,
            chapterTotal: 1,
            isComplete: true,
            language: "English",
            publishedDate: "2024-01-01<bad>&\"'",
            updatedDate: nil,
            fandoms: [],
            relationships: [],
            characters: [],
            additionalTags: [],
            categories: [],
            ao3Collections: [],
            series: [],
            rating: "General Audiences",
            warnings: [],
            extractedAt: "2024-01-01T00:00:00Z",
            isRestricted: false
        )
        let opf = AO3EPUB3Builder.buildPackageOPF(options: AO3EPUB3Builder.PackageOPFOptions(
            title: "Test Work",
            workID: "12345",
            authors: [],
            metadata: meta,
            language: "English",
            chapters: [],
            additionalManifestItems: [
                (id: "img1", href: "images/a.png", mediaType: "image/png", properties: "cover-image\" onload=\"x")
            ]
        ))

        XCTAssertTrue(opf.contains("properties=\"cover-image&quot; onload=&quot;x\""))
        XCTAssertTrue(opf.contains("<dc:date>2024-01-01&lt;bad&gt;&amp;&quot;&apos;</dc:date>"))
    }

    // MARK: - P5-03: Staged EPUB install helper

    func testInstallStagedEPUBCreatesAndReplacesDestination() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-p5-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dest = dir.appendingPathComponent("output.epub")
        let temp1 = dir.appendingPathComponent(".staged1.tmp.epub")
        try Data("v1".utf8).write(to: temp1)
        try AO3OmnibusBuilder.installStagedEPUB(from: temp1, to: dest)
        XCTAssertEqual(try Data(contentsOf: dest), Data("v1".utf8))

        let temp2 = dir.appendingPathComponent(".staged2.tmp.epub")
        try Data("v2".utf8).write(to: temp2)
        try AO3OmnibusBuilder.installStagedEPUB(from: temp2, to: dest)
        XCTAssertEqual(try Data(contentsOf: dest), Data("v2".utf8))
    }

    func testInstallStagedEPUBPreservesDestinationWhenSourceMissing() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-p5-preserve-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dest = dir.appendingPathComponent("existing.epub")
        try Data("original-epub".utf8).write(to: dest)
        let missingTemp = dir.appendingPathComponent(".does-not-exist.tmp.epub")

        XCTAssertThrowsError(try AO3OmnibusBuilder.installStagedEPUB(from: missingTemp, to: dest))
        XCTAssertEqual(try Data(contentsOf: dest), Data("original-epub".utf8))
    }

    // MARK: - P6-03: Settings bundle validation

    @MainActor
    func testSettingsBundleValidationRejectsOutOfRangeTypographyAndInvalidColors() {
        let valid = ReaderPreferences.shared.exportSettingsBundle()
        XCTAssertNoThrow(try valid.validate())

        var badFontSize = valid
        badFontSize.reader.fontSize = 200
        XCTAssertThrowsError(try badFontSize.validate())

        var badLineHeight = valid
        badLineHeight.reader.lineHeight = .nan
        XCTAssertThrowsError(try badLineHeight.validate())

        var badColor = valid
        badColor.reader.readerBackgroundColor = "red; background:url(javascript:alert(1))"
        XCTAssertThrowsError(try badColor.validate())

        var badFontFamily = valid
        badFontFamily.reader.fontFamily = "Georgia; } body { display: none"
        XCTAssertThrowsError(try badFontFamily.validate())
    }

    // MARK: - P6-10: Shell quoting for copied CLI path

    @MainActor
    func testShellQuotedPathEscapesSpecialCharacters() {
        let path = "/Users/alex/Books' \"$(rm -rf /)\" `id`"
        let quoted = DataTab.shellQuotedPath(path)
        XCTAssertEqual(quoted, "'/Users/alex/Books'\\'' \"$(rm -rf /)\" `id`'")
    }

    // MARK: - P6-07: Synchronized widget cursor increments

    func testWidgetCursorConcurrentIncrements() async {
        let key = "test.widget.cursor.\(UUID().uuidString)"
        defer { WidgetSnapshotStore.cursorDefaults.removeObject(forKey: key) }

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<50 {
                group.addTask {
                    WidgetSnapshotStore.incrementCursor(forKey: key)
                }
            }
        }

        XCTAssertEqual(WidgetSnapshotStore.cursor(forKey: key), 50)
        XCTAssertNil(
            UserDefaults.standard.object(forKey: key),
            "WidgetSnapshotStore cursor must not write to UserDefaults.standard during tests"
        )
    }
}
