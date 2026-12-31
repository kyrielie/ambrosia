// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Focused facade over `AmbrosiaMetaDB` for AO3 metadata, health snapshots, and series cache.
struct AO3MetadataStore: Sendable {
    let metaDB: AmbrosiaMetaDB

    func ao3Metadata(for calibreIDs: [Int]) async throws -> [Int: AO3MetadataRecord] {
        try await metaDB.ao3Metadata(for: calibreIDs)
    }

    func allAO3HealthSnapshots() async -> [AmbrosiaMetaDB.AO3HealthSnapshot] {
        await metaDB.allAO3HealthSnapshots()
    }

    func allAnthologyCacheIDs() async -> Set<Int> {
        await metaDB.allAnthologyCacheIDs()
    }

    func allAO3WorkIDs() async -> [Int: String] {
        await metaDB.allAO3WorkIDs()
    }

    func invalidateAO3Metadata(for calibreID: Int) async throws {
        try await metaDB.invalidateAO3Metadata(for: calibreID)
    }
}

extension AmbrosiaMetaDB {
    nonisolated var ao3MetadataStore: AO3MetadataStore { AO3MetadataStore(metaDB: self) }
}
