// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Ambrosia

@Suite("MetaDBMigrationRoundTrip")
struct MetaDBMigrationRoundTripTests {

    @Test("Fresh bootstrap, idempotent reopen, and concurrent WAL reads under write bursts")
    func bootstrapReopenAndConcurrentWALReads() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-metadb-roundtrip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let firstOpen = try AmbrosiaMetaDB(libraryURL: tempDir)
        _ = try await firstOpen.addVisibilityRule(
            ruleType: .block,
            field: .tag,
            value: "RoundTripTag",
            matchMode: .exact,
            enabled: true
        )
        try await firstOpen.maintenanceStore.dismissMaintenanceItem(kind: "series_sequel", targetKey: "series-9")

        // Reopen against the same library URL to verify idempotent migrations and view rebuild
        let reopened = try AmbrosiaMetaDB(libraryURL: tempDir)
        let rulesStore = reopened.visibilityRuleStore
        let maintenanceStore = reopened.maintenanceStore

        async let fetchedRules = rulesStore.allEnabledVisibilityRules()
        async let fetchedDismissed = maintenanceStore.dismissedMaintenanceKeys(kind: "series_sequel")
        async let fetchedMeta = rulesStore.allVisibilityMetadata()
        try await reopened.readingHistoryStore.markBookOpened(calibreID: 505)

        let (rules, dismissed, visibilityMeta) = await (fetchedRules, fetchedDismissed, fetchedMeta)
        #expect(rules.count == 1)
        #expect(rules.first?.value == "RoundTripTag")
        #expect(dismissed.contains("series-9"))
        #expect(visibilityMeta.ao3ByID.isEmpty)
    }
}
