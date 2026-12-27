import Foundation
import XCTest
import ZIPFoundation
@testable import Ambrosia

final class NectarBackupRoundTripTests: XCTestCase {

    func testExportAndImportRoundTripWithLZFSECompression() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let zipURL = tmpDir.appendingPathComponent("test-nectar-backup.zip")
        let book = CalibreBook(
            id: 108,
            title: "Round Trip Story",
            wordCount: 25000,
            kudos: 412,
            relativePath: "Author/Round Trip Story (108)",
            authors: ["Writer One"],
            tags: ["Mature"],
            comment: "<p>A test summary.</p>"
        )
        let collection = NectarBackupExporter.ExportCollection(
            id: "col-1",
            name: "Favorites",
            feedURL: "http://192.168.1.5:8765/feed/collection/col-1.json?mode=summary",
            calibreIDs: [108]
        )
        let sampleHTML = "<p>Chapter 1</p><p>Hello <em>Nectar</em>!</p>"
        let annotation = Annotation(
            spineIndex: 1,
            startChar: 10,
            endChar: 22,
            selectedText: "Hello Nectar",
            quotePrefix: "Chapter 1 ",
            quoteSuffix: "!",
            chapterTitle: "Chapter 1",
            note: "Great opener",
            colorKey: .blue,
            hasHighlight: true,
            originalText: "Hello Nectar",
            replacementText: "Hello Ambrosia"
        )
        let item = NectarBackupExporter.ExportItem(
            book: book,
            ao3: nil,
            mergedHTML: sampleHTML,
            contentURL: "http://192.168.1.5:8765/book/108.html",
            contentHash: "v1:1700000000:9876",
            readProgress: 0.45,
            lastOpenedDate: Date(timeIntervalSince1970: 1_700_000_500),
            isStarred: true,
            isLoved: true,
            annotations: [annotation]
        )

        try NectarBackupExporter.buildArchive(
            collections: [collection],
            items: [item],
            destinationURL: zipURL
        )

        // Verify zip structure, schemaVersion 2 manifest, and absence of -wal/-shm sidecars
        let archive = try XCTUnwrap(try? Archive(url: zipURL, accessMode: .read))
        let paths = Set(archive.map(\.path))
        XCTAssertTrue(paths.contains("manifest.json"))
        XCTAssertTrue(paths.contains("Accounts/OnMyMac/Subscriptions.opml"))
        XCTAssertTrue(paths.contains("Accounts/OnMyMac/DB.sqlite3"))
        XCTAssertFalse(paths.contains { $0.hasSuffix("-wal") || $0.hasSuffix("-shm") })

        let manifestEntry = try XCTUnwrap(archive["manifest.json"])
        var manifestData = Data()
        _ = try archive.extract(manifestEntry) { manifestData.append($0) }
        let manifest = try JSONDecoder().decode(NectarBackupExporter.Manifest.self, from: manifestData)
        XCTAssertEqual(manifest.schemaVersion, 2)

        // Verify importer reads LZFSE HTML, starred/loved flags, and annotations with text edits
        let imported = try NectarBackupImporter.inspectBackup(zipURL: zipURL)
        XCTAssertEqual(imported.count, 1)
        XCTAssertEqual(imported[0].ambrosiaCalibreID, 108)
        XCTAssertEqual(imported[0].decompressedHTML, sampleHTML)
        XCTAssertEqual(imported[0].readingProgress ?? 0, 0.45, accuracy: 0.001)
        XCTAssertTrue(imported[0].isStarred)
        XCTAssertTrue(imported[0].isLoved)
        XCTAssertEqual(imported[0].annotations.count, 1)
        XCTAssertEqual(imported[0].annotations[0].quoteExact, "Hello Nectar")
        XCTAssertEqual(imported[0].annotations[0].originalText, "Hello Nectar")
        XCTAssertEqual(imported[0].annotations[0].replacementText, "Hello Ambrosia")
        XCTAssertEqual(imported[0].annotations[0].color, "blue")

        // Verify deterministic matching
        let matches = NectarBackupImporter.match(
            importedWorks: imported,
            against: [(book: book, ao3WorkID: nil)]
        )
        XCTAssertEqual(matches.first?.confidence, .exactCalibreID(108))
        XCTAssertEqual(matches.first?.requiresUserConfirmation, false)
    }
}
