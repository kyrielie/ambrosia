import Darwin
import Foundation
import SQLite

/// Assembles immutable suggestion snapshots off-actor using an independent read-only SQLite connection.
public enum SuggestionSnapshotBuilder {

    /// Opens an independent read-only SQLite connection to `metadata.db` and builds
    /// snapshots for tags, authors, and series.
    public static func buildSnapshots(
        calibreRoot: URL,
        tagTypes: [String: (primaryRole: AO3TagRole, roleMask: UInt8)] = [:]
    ) throws -> (tags: SuggestionSnapshot, authors: SuggestionSnapshot, series: SuggestionSnapshot) {
        let dbURL = calibreRoot.appendingPathComponent("metadata.db")
        let db = try Connection(dbURL.path, readonly: true)
        db.busyTimeout = 5.0

        // 1. Tags query (scoped so temporary row arrays release before authors/series)
        try Task.checkCancellation()
        let tagSnapshot: SuggestionSnapshot = try {
            let tagsSQL = """
                SELECT t.name, COUNT(btl.book) AS freq
                FROM tags t
                JOIN books_tags_link btl ON btl.tag = t.id
                GROUP BY t.id
                HAVING freq > 0
                ORDER BY freq DESC, t.name COLLATE NOCASE ASC, t.id ASC
                """
            var tagNames: [String] = []
            var tagFreqs: [Int] = []
            var primaryRoles: [AO3TagRole] = []
            var roleMasks: [UInt8] = []

            let tagsStmt = try db.prepare(tagsSQL)
            while let row = try tagsStmt.failableNext() {
                guard let name = row[0] as? String else { continue }
                let freq = (row[1] as? Int64).map(Int.init) ?? 1
                let roleInfo = tagTypes[name] ?? (primaryRole: .unknown, roleMask: 0)
                tagNames.append(name)
                tagFreqs.append(freq)
                primaryRoles.append(roleInfo.primaryRole)
                roleMasks.append(roleInfo.roleMask)
            }
            return SuggestionSnapshot(
                originals: tagNames,
                frequencies: tagFreqs,
                primaryRoles: primaryRoles,
                roleMasks: roleMasks
            )
        }()

        // 2. Authors query
        try Task.checkCancellation()
        let authorSnapshot: SuggestionSnapshot = try {
            let authorsSQL = """
                SELECT a.name, COUNT(bal.book) AS freq
                FROM authors a
                JOIN books_authors_link bal ON bal.author = a.id
                GROUP BY a.id
                HAVING freq > 0
                ORDER BY freq DESC, a.name COLLATE NOCASE ASC, a.id ASC
                """
            var authorNames: [String] = []
            var authorFreqs: [Int] = []

            let authorsStmt = try db.prepare(authorsSQL)
            while let row = try authorsStmt.failableNext() {
                guard let name = row[0] as? String else { continue }
                let freq = (row[1] as? Int64).map(Int.init) ?? 1
                authorNames.append(name)
                authorFreqs.append(freq)
            }
            return SuggestionSnapshot(originals: authorNames, frequencies: authorFreqs)
        }()

        // 3. Series query
        try Task.checkCancellation()
        let seriesSnapshot: SuggestionSnapshot = try {
            let seriesSQL = """
                SELECT s.name, COUNT(bsl.book) AS freq
                FROM series s
                JOIN books_series_link bsl ON bsl.series = s.id
                GROUP BY s.id
                HAVING freq > 0
                ORDER BY freq DESC, s.name COLLATE NOCASE ASC, s.id ASC
                """
            var seriesNames: [String] = []
            var seriesFreqs: [Int] = []

            let seriesStmt = try db.prepare(seriesSQL)
            while let row = try seriesStmt.failableNext() {
                guard let name = row[0] as? String else { continue }
                let freq = (row[1] as? Int64).map(Int.init) ?? 1
                seriesNames.append(name)
                seriesFreqs.append(freq)
            }
            return SuggestionSnapshot(originals: seriesNames, frequencies: seriesFreqs)
        }()

        // Return transient MALLOC_LARGE/NANO build slabs from postings maps immediately.
        Darwin.malloc_zone_pressure_relief(nil, 0)

        return (tags: tagSnapshot, authors: authorSnapshot, series: seriesSnapshot)
    }
}
