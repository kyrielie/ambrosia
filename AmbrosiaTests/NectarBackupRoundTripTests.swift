import Foundation
import XCTest
import SQLite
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
        let archive = try Archive(url: zipURL, accessMode: .read, pathEncoding: nil)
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

    func testExportEnforcesNotNullDefaultsAndMatchesNectarBookKey() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let book = CalibreBook(
            id: 42,
            title: "Book Key Test",
            relativePath: "Author/Book Key Test (42)",
            authors: ["Author"]
        )
        XCTAssertEqual(
            NectarBackupExporter.nectarBookKey(book: book, ao3: nil),
            "ambrosia-book-42"
        )
        XCTAssertEqual(
            NectarBackupExporter.nectarBookKey(book: book, ao3: nil, ao3SeriesID: "999"),
            "ao3-series:999"
        )
        XCTAssertEqual(
            NectarBackupExporter.nectarBookKey(book: book, ao3: nil, isAnthology: true, seriesName: "My Series"),
            "calibre-series:My Series"
        )

        let ann = Annotation(
            spineIndex: 0,
            startChar: 1,
            endChar: 5,
            selectedText: "Text",
            quotePrefix: "",
            quoteSuffix: "",
            chapterTitle: nil,
            note: nil,
            colorKey: .yellow,
            hasHighlight: true
        )
        let item = NectarBackupExporter.ExportItem(
            book: book,
            ao3: nil,
            mergedHTML: "<p>Text</p>",
            contentURL: "http://127.0.0.1:8765/book/42.html",
            contentHash: "h1",
            readProgress: nil,
            lastOpenedDate: nil,
            isStarred: false,
            isLoved: false,
            annotations: [ann]
        )

        let zipURL = tmpDir.appendingPathComponent("schema-check.zip")
        try NectarBackupExporter.buildArchive(collections: [], items: [item], destinationURL: zipURL)

        let archive = try Archive(url: zipURL, accessMode: .read, pathEncoding: nil)
        let dbEntry = try XCTUnwrap(archive["Accounts/OnMyMac/DB.sqlite3"])
        let dbURL = tmpDir.appendingPathComponent("DB.sqlite3")
        _ = try archive.extract(dbEntry, to: dbURL)

        let db = try Connection(dbURL.path, readonly: true)
        let workStateCols = try db.prepare("PRAGMA table_info(workState)").compactMap { $0[1] as? String }
        XCTAssertFalse(workStateCols.contains("dateArrived"))
        XCTAssertTrue(workStateCols.contains("readAt"))
        XCTAssertTrue(workStateCols.contains("starredAt"))
        XCTAssertTrue(workStateCols.contains("lovedAt"))

        let scrollPos = try db.scalar("SELECT scrollPosition FROM workState WHERE workID = 'ambrosia:ambrosia-book-42'") as? Double
        XCTAssertEqual(scrollPos, 0.0)

        for row in try db.prepare("SELECT quotePrefix, quoteSuffix, color FROM annotations") {
            XCTAssertEqual(row[0] as? String, "")
            XCTAssertEqual(row[1] as? String, "")
            XCTAssertEqual(row[2] as? String, "yellow")
        }
    }

    func testMetadataOnlyImportBackfillsAO3MetadataAndTracksOutdatedEPUBs() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let book = CalibreBook(
            id: 501,
            title: "Longfic",
            wordCount: 40000,
            kudos: 100,
            relativePath: "Author/Longfic (501)",
            authors: ["Author One"],
            tags: ["Mature"]
        )
        let incomingAO3 = AO3MetadataRecord(
            storyURL: "https://archiveofourown.org/works/999001",
            workID: "999001",
            authors: [],
            kudosCount: 850,
            wordCount: 72000,
            chapterCurrent: 18,
            chapterTotal: 20,
            isComplete: false,
            language: "English",
            publishedDate: "2025-01-10",
            updatedDate: "2026-12-01",
            fandoms: ["Original Work"],
            relationships: ["A/B"],
            characters: ["A", "B"],
            additionalTags: ["Slow Burn"],
            categories: ["M/M"],
            ao3Collections: ["Best2026"],
            series: [AO3MetadataRecord.SeriesEntry(name: "Saga", index: 1, ao3ID: "123")],
            rating: "Mature",
            warnings: ["No Archive Warnings Apply"],
            extractedAt: "2026-12-01T00:00:00Z",
            isRestricted: true
        )
        let item = NectarBackupExporter.ExportItem(
            book: book,
            ao3: incomingAO3,
            mergedHTML: "<p>Should not be loaded in metadata-only mode</p>",
            contentURL: "http://127.0.0.1:8765/book/501.html",
            contentHash: "h501",
            readProgress: 0.9,
            lastOpenedDate: Date(),
            isStarred: true,
            isLoved: true,
            annotations: [
                Annotation(
                    spineIndex: 0,
                    startChar: 0,
                    endChar: 4,
                    selectedText: "Should",
                    quotePrefix: "",
                    quoteSuffix: "",
                    chapterTitle: nil,
                    note: "Untouched",
                    colorKey: .yellow,
                    hasHighlight: true
                )
            ]
        )
        let zipURL = tmpDir.appendingPathComponent("nectar-meta-only.zip")
        try NectarBackupExporter.buildArchive(collections: [], items: [item], destinationURL: zipURL)

        let inspection = try NectarBackupImporter.inspectBackupMetadataOnly(zipURL: zipURL)
        XCTAssertEqual(inspection.works.count, 1)
        XCTAssertNil(inspection.works[0].decompressedHTML)
        XCTAssertTrue(inspection.works[0].annotations.isEmpty)
        XCTAssertFalse(inspection.works[0].isStarred)
        XCTAssertEqual(inspection.works[0].fandoms, ["Original Work"])
        XCTAssertEqual(inspection.works[0].additionalTags, ["Slow Burn"])

        let metaDB = try AmbrosiaMetaDB(libraryURL: tmpDir)
        let localBaseline = AO3MetadataRecord(
            storyURL: nil,
            workID: "999001",
            authors: [],
            kudosCount: 100,
            wordCount: 40000,
            chapterCurrent: 10,
            chapterTotal: 20,
            isComplete: false,
            language: nil,
            publishedDate: nil,
            updatedDate: "2025-06-01",
            fandoms: [],
            relationships: [],
            characters: [],
            additionalTags: [],
            categories: [],
            ao3Collections: [],
            series: [],
            rating: nil,
            warnings: [],
            extractedAt: "2025-06-01T00:00:00Z",
            isRestricted: nil
        )
        try await metaDB.insert(localBaseline, calibreID: 501)

        let existingMap = try await metaDB.ao3Metadata(for: [501])
        let preview = NectarBackupImporter.previewMetadataImport(
            inspection: inspection,
            libraryBooks: [book],
            existingAO3Metadata: existingMap
        )
        XCTAssertEqual(preview.exactMatches.count, 1)
        XCTAssertNotNil(preview.exactMatches[0].outdatedDelta)
        XCTAssertTrue(preview.exactMatches[0].fieldsToBackfill.contains("Fandoms"))

        let result = try await NectarBackupImporter.applyMetadataImport(
            selectedItems: preview.exactMatches,
            metaDB: metaDB,
            checkedAt: Date(timeIntervalSince1970: 1_765_000_000)
        )
        XCTAssertEqual(result.updatedBooksCount, 1)
        XCTAssertEqual(result.outdatedEPUBsDetectedCount, 1)

        // Verify local EPUB baseline is preserved while missing AO3 metadata is backfilled.
        let updatedMap = try await metaDB.ao3Metadata(for: [501])
        let updated = try XCTUnwrap(updatedMap[501])
        XCTAssertEqual(updated.chapterCurrent, 10)
        XCTAssertEqual(updated.wordCount, 40000)
        XCTAssertEqual(updated.fandoms, ["Original Work"])
        XCTAssertEqual(updated.additionalTags, ["Slow Burn"])
        XCTAssertEqual(updated.kudosCount, 850)

        // Verify annotations were NOT imported.
        let storedAnnotations = try await metaDB.annotations(for: 501)
        XCTAssertTrue(storedAnnotations.isEmpty)

        // Verify outdated EPUB is reported, and clears once local EPUB catches up.
        let outdatedBefore = try await metaDB.fetchOutdatedEPUBs()
        XCTAssertEqual(outdatedBefore.map(\.calibreID), [501])

        var refreshedLocal = updated
        refreshedLocal.chapterCurrent = 18
        refreshedLocal.wordCount = 72000
        try await metaDB.insert(refreshedLocal, calibreID: 501)
        let outdatedAfter = try await metaDB.fetchOutdatedEPUBs()
        XCTAssertTrue(outdatedAfter.isEmpty)
    }
}
