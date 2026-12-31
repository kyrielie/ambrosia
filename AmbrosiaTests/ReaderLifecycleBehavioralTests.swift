// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Ambrosia

@Suite("ReaderLifecycleBehavioral")
struct ReaderLifecycleBehavioralTests {

    @Test("Reader open, progress persistence, annotation CRUD, and reopen round-trip cleanly")
    func readerLifecycleRoundTrip() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-reader-lifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let metaDB = try AmbrosiaMetaDB(libraryURL: tempDir)
        let historyStore = metaDB.readingHistoryStore
        let annotationStore = metaDB.annotationStore
        let calibreID = 777

        // Simulate open + reading time accumulation
        try await historyStore.markBookOpened(calibreID: calibreID)
        try await historyStore.addReadingTime(calibreID: calibreID, seconds: 245)

        // Simulate highlight creation via AnnotationStore
        let annotation = Annotation(
            spineIndex: 1,
            spineHref: "OEBPS/chapters/ch2.xhtml",
            startChar: 120,
            endChar: 185,
            selectedText: "A memorable passage from chapter two.",
            chapterTitle: "Chapter 2",
            note: "Check pacing here",
            colorKey: .yellow,
            colorHex: "#FFF3A3"
        )
        try await annotationStore.insertAnnotation(annotation, calibreID: calibreID)

        let countAfterInsert = await annotationStore.annotationCount(for: calibreID)
        #expect(countAfterInsert == 1)
        let fetched = try await annotationStore.annotations(for: calibreID, spineIndex: 1)
        #expect(fetched.count == 1)
        #expect(fetched.first?.id == annotation.id)
        #expect(fetched.first?.note == "Check pacing here")

        // Verify navigation/search collaborators agree on normalized href and match count
        #expect(ReaderProgressTracker.normalizedSpineHref("OEBPS/./chapters/../chapters/ch2.xhtml") == "OEBPS/chapters/ch2.xhtml")
        #expect(ReaderSearchCoordinator.countLiteralMatches(of: "chapter", in: annotation.selectedText) == 1)

        // Simulate delete and verify state survives reopen
        try await annotationStore.deleteAnnotation(id: annotation.id, calibreID: calibreID)
        #expect(await annotationStore.annotationCount(for: calibreID) == 0)

        let reopenedDB = try AmbrosiaMetaDB(libraryURL: tempDir)
        let reopenedState = await reopenedDB.readingHistoryStore.bookState(for: calibreID)
        #expect(reopenedState.totalReadingTimeSeconds >= 245)
        #expect(await reopenedDB.annotationStore.annotationCount(for: calibreID) == 0)
    }
}
