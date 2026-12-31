import Foundation
import XCTest
@testable import Ambrosia

final class AmbrosiaMetaDBWALConcurrencyTests: XCTestCase {
    func testReaderActorExecutesConcurrentlyWithMetaDB() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AmbrosiaMetaDBWALTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let metaDB = try AmbrosiaMetaDB(libraryURL: tempDir)
        _ = try await metaDB.addVisibilityRule(
            ruleType: .block,
            field: .tag,
            value: "WalTestTag",
            matchMode: .exact,
            enabled: true
        )

        async let rules = metaDB.allVisibilityRules()
        async let count = metaDB.annotationCount(for: 999)
        async let snapshot = metaDB.allAO3MetaCacheSnapshot()

        let (fetchedRules, fetchedCount, fetchedSnapshot) = await (rules, count, snapshot)
        XCTAssertEqual(fetchedRules.count, 1)
        XCTAssertEqual(fetchedRules.first?.value, "WalTestTag")
        XCTAssertEqual(fetchedCount, 0)
        XCTAssertTrue(fetchedSnapshot.wordCounts.isEmpty)
    }
}
