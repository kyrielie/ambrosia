// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Focused facade over `AmbrosiaMetaDB` for AO3 metadata, diagnostics, tag canon, and series cache.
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

    func seriesEntries(for calibreIDs: [Int]) async throws -> [SeriesCacheEntry] {
        try await metaDB.seriesEntries(for: calibreIDs)
    }

    func seriesEntries(keys: [String]) async throws -> [SeriesCacheEntry] {
        try await metaDB.seriesEntries(keys: keys)
    }

    func allSeriesCacheEntries() async -> [SeriesCacheEntry] {
        await metaDB.allSeriesCacheEntries()
    }

    func singletonNonLeadingSeriesEntries(for calibreIDs: [Int]) async throws -> [Int: [SingletonSeriesWarning]] {
        try await metaDB.singletonNonLeadingSeriesEntries(for: calibreIDs)
    }

    func allAO3Diagnostics(failedOnly: Bool = false) async throws -> [AO3ExtractionDiagnostic] {
        try await metaDB.allAO3Diagnostics(failedOnly: failedOnly)
    }

    func ao3ExtractionDiagnostics(for calibreIDs: [Int]) async throws -> [Int: AO3ExtractionDiagnostic] {
        try await metaDB.ao3ExtractionDiagnostics(for: calibreIDs)
    }

    func ao3CompletionStatusIDs(_ status: AO3CompletionStatus) async throws -> Set<Int> {
        try await metaDB.ao3CompletionStatusIDs(status)
    }

    func leadsAtLeastOneSeriesIDs() async throws -> Set<Int> {
        try await metaDB.leadsAtLeastOneSeriesIDs()
    }

    func canonicalTerm(for term: String) async -> String {
        await metaDB.canonicalTerm(for: term)
    }

    func clearAO3TagSynonymCacheAndReloadSeeds() async throws {
        try await metaDB.clearAO3TagSynonymCacheAndReloadSeeds()
    }

    func ao3TagSeedCounts() async throws -> AO3TagSeedDatabaseConfig.Counts {
        try await metaDB.ao3TagSeedCounts()
    }

    func existingAO3MetadataIDs() async throws -> Set<Int> {
        try await metaDB.existingAO3MetadataIDs()
    }

    func attemptedAO3ExtractionIDs() async throws -> Set<Int> {
        try await metaDB.attemptedAO3ExtractionIDs()
    }

    func syncTagCanonicalMapIfNeeded(seedURL: URL? = nil, explicitIdentity: String? = nil) async throws -> Bool {
        try await metaDB.syncTagCanonicalMapIfNeeded(seedURL: seedURL, explicitIdentity: explicitIdentity)
    }
}

extension AmbrosiaMetaDB {
    nonisolated var ao3MetadataStore: AO3MetadataStore { AO3MetadataStore(metaDB: self) }
}
