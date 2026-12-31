// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Ambrosia

@Suite("MetaDomainStoresBehavioral")
struct MetaDomainStoresBehavioralTests {

    @Test("LibrarySession exposes all five typed domain stores backed by the active metaDB")
    @MainActor
    func sessionStoreExposure() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-session-stores-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let session = LibrarySession()
        #expect(session.annotationStore == nil)
        #expect(session.ao3MetadataStore == nil)
        #expect(session.readingHistoryStore == nil)
        #expect(session.visibilityRuleStore == nil)
        #expect(session.maintenanceStore == nil)

        session.metaDB = try AmbrosiaMetaDB(libraryURL: tempDir)
        let historyStore = try #require(session.readingHistoryStore)
        let maintenanceStore = try #require(session.maintenanceStore)
        let annotationStore = try #require(session.annotationStore)
        let ao3Store = try #require(session.ao3MetadataStore)
        let visibilityStore = try #require(session.visibilityRuleStore)

        try await historyStore.markBookOpened(calibreID: 77)
        let states = await historyStore.bookStates(for: [77])
        #expect(states[77]?.lastOpenedDate != nil)

        try await maintenanceStore.dismissMaintenanceItem(kind: "wip", targetKey: "k-77")
        let keys = await maintenanceStore.dismissedMaintenanceKeys(kind: "wip")
        #expect(keys.contains("k-77"))

        let annCounts = await annotationStore.annotationCounts(for: [77])
        #expect((annCounts[77] ?? 0) == 0)

        let meta = try await ao3Store.ao3Metadata(for: [77])
        #expect(meta.isEmpty)

        let rules = await visibilityStore.allVisibilityRules()
        #expect(rules.isEmpty)
    }
}
