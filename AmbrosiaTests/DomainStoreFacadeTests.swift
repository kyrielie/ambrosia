// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Ambrosia

@Suite("DomainStoreFacades")
struct DomainStoreFacadeTests {

    @Test("Domain store facades read and write cleanly against AmbrosiaMetaDB")
    func domainStoreFacadesRoundTrip() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-domain-stores-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let metaDB = try AmbrosiaMetaDB(libraryURL: tempDir)

        let historyStore = metaDB.readingHistoryStore
        try await historyStore.markBookOpened(calibreID: 101)
        try await historyStore.addReadingTime(calibreID: 101, seconds: 120)
        let state = await historyStore.bookState(for: 101)
        #expect(state.totalReadingTimeSeconds >= 120)

        let maintenanceStore = metaDB.maintenanceStore
        try await maintenanceStore.dismissMaintenanceItem(kind: "stale_wip", targetKey: "work-101")
        let dismissed = await maintenanceStore.dismissedMaintenanceKeys(kind: "stale_wip")
        #expect(dismissed.contains("work-101"))

        try await maintenanceStore.undismissMaintenanceItem(kind: "stale_wip", targetKey: "work-101")
        let afterUndismiss = await maintenanceStore.dismissedMaintenanceKeys(kind: "stale_wip")
        #expect(!afterUndismiss.contains("work-101"))

        let visibilityStore = metaDB.visibilityRuleStore
        let rules = await visibilityStore.allEnabledVisibilityRules()
        #expect(rules.isEmpty)
    }
}
