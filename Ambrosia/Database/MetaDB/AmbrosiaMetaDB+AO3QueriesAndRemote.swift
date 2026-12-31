import CryptoKit
import Foundation
@preconcurrency import SQLite

extension AmbrosiaMetaDB {

    // MARK: - Bulk AO3 metadata reads
    //
    // These three methods are the sole owners of cross-database AO3 metadata
    // reads (Invariant 10). `CalibreLibrary` previously opened its own
    // read-only `Connection` to this same file to serve these queries; that
    // connection has been removed. `LibrarySession` calls these on the actor
    // and pushes the results into `CalibreLibrary`'s in-memory caches via
    // `updateAO3MetaCaches`.

    struct AO3MetaCacheSnapshot: Sendable {
        let wordCounts: [Int: Int]
        let kudos: [Int: Int]
        let dates: [Int: (published: String?, updated: String?)]
        let crossoverIDs: Set<Int>
        let workIDs: [Int: String]
    }

    /// Loads all five AO3 bulk caches in a single streaming pass over `book_index`
    /// and `ao3_metadata` instead of five separate full-table scans.
    nonisolated func allAO3MetaCacheSnapshot() async -> AO3MetaCacheSnapshot {
        await reader.withConnection { readDB in
            var wordCounts: [Int: Int] = [:]
            var kudos: [Int: Int] = [:]
            var dates: [Int: (published: String?, updated: String?)] = [:]
            var crossoverIDs: Set<Int> = []
            var workIDs: [Int: String] = [:]

            let indexSQL = "SELECT calibre_id, word_count FROM book_index WHERE word_count IS NOT NULL AND word_count > 0"
            if let stmt = try? readDB.prepare(indexSQL) {
                defer { stmt.reset() }
                while let row = try? stmt.failableNext() {
                    if let id64 = row[0] as? Int64, let wc64 = row[1] as? Int64 {
                        wordCounts[Int(id64)] = Int(wc64)
                    }
                }
            }

            let ao3SQL = """
                SELECT calibre_id, word_count, kudos_count, published_date, updated_date, ao3_work_id,
                       CASE WHEN json_valid(fandoms_json) AND json_array_length(fandoms_json) > 1 THEN 1 ELSE 0 END
                FROM ao3_metadata
                """
            if let stmt = try? readDB.prepare(ao3SQL) {
                defer { stmt.reset() }
                while let row = try? stmt.failableNext() {
                    guard let id64 = row[0] as? Int64 else { continue }
                    let cid = Int(id64)
                    if let wc64 = row[1] as? Int64 {
                        wordCounts[cid] = Int(wc64)
                    }
                    if let kc64 = row[2] as? Int64 {
                        kudos[cid] = Int(kc64)
                    }
                    dates[cid] = (row[3] as? String, row[4] as? String)
                    if let workID = row[5] as? String, !workID.isEmpty {
                        workIDs[cid] = workID
                    }
                    if let isCrossover = row[6] as? Int64, isCrossover != 0 {
                        crossoverIDs.insert(cid)
                    }
                }
            }

            return AO3MetaCacheSnapshot(
                wordCounts: wordCounts,
                kudos: kudos,
                dates: dates,
                crossoverIDs: crossoverIDs,
                workIDs: workIDs
            )
        }
    }

    nonisolated func allAO3WordCounts() async -> [Int: Int] {
        await reader.withConnection { readDB in
            var result: [Int: Int] = [:]
            // Base: non-AO3 EPUB word counts from book_index
            let indexSQL = "SELECT calibre_id, word_count FROM book_index WHERE word_count IS NOT NULL AND word_count > 0"
            if let indexRows = try? readDB.prepare(indexSQL) {
                for row in indexRows {
                    if let idBind = row[0] as? Int64, let wc = row[1] as? Int64 {
                        result[Int(idBind)] = Int(wc)
                    }
                }
            }
            // Overlay: AO3 stated word counts take precedence
            let ao3SQL = "SELECT calibre_id, word_count FROM ao3_metadata WHERE word_count IS NOT NULL"
            if let ao3Rows = try? readDB.prepare(ao3SQL) {
                for row in ao3Rows {
                    if let idBind = row[0] as? Int64, let wc = row[1] as? Int64 {
                        result[Int(idBind)] = Int(wc)
                    }
                }
            }
            return result
        }
    }

    /// §2.2a: mirrors allAO3WordCounts() exactly, for the kudos fallback cache.
    nonisolated func allAO3Kudos() async -> [Int: Int] {
        await reader.withConnection { readDB in
            let sql = "SELECT calibre_id, kudos_count FROM ao3_metadata WHERE kudos_count IS NOT NULL"
            guard let rows = try? readDB.prepare(sql).map({ $0 }) else { return [:] }
            var result: [Int: Int] = [:]
            for row in rows {
                if let idBind = row[0] as? Int64, let kc = row[1] as? Int64 {
                    result[Int(idBind)] = Int(kc)
                }
            }
            return result
        }
    }

    nonisolated func allAO3Dates() async -> [Int: (published: String?, updated: String?)] {
        await reader.withConnection { readDB in
            let sql = "SELECT calibre_id, published_date, updated_date FROM ao3_metadata"
            guard let rows = try? readDB.prepare(sql).map({ $0 }) else { return [:] }
            var result: [Int: (published: String?, updated: String?)] = [:]
            for row in rows {
                guard let id = (row[0] as? Int64).map(Int.init) else { continue }
                result[id] = (row[1] as? String, row[2] as? String)
            }
            return result
        }
    }

    /// Bulk-fetches every calibre_id -> ao3_work_id mapping with a non-null,
    /// non-empty work id. Used by `DuplicateBookDetector` to find calibre
    /// rows that share the same AO3 work (see `LibrarySession.refreshAO3MetaCaches()`).
    nonisolated func allAO3WorkIDs() async -> [Int: String] {
        await reader.withConnection { readDB in
            let sql = """
            SELECT calibre_id, ao3_work_id
            FROM ao3_metadata
            WHERE ao3_work_id IS NOT NULL AND ao3_work_id != ''
            """
            guard let rows = try? readDB.prepare(sql).map({ $0 }) else { return [:] }
            var result: [Int: String] = [:]
            for row in rows {
                guard let id = (row[0] as? Int64).map(Int.init), let workID = row[1] as? String else { continue }
                result[id] = workID
            }
            return result
        }
    }

    struct VisibilityAO3MetadataRow: Sendable {
        let calibreID: Int
        let workID: String?
        let authors: [AO3AuthorEntry]
        let fandoms: [String]
        let relationships: [String]
        let characters: [String]
        let additionalTags: [String]
        let categories: [String]
        let rating: String?
        let warnings: [String]
    }

    /// Cache-free bulk projection of visibility-relevant AO3 metadata and series names.
    /// Bypasses LRU caches and `SQLIDList` chunking so whole-library visibility scans
    /// never thrash active-page caches.
    nonisolated func allVisibilityMetadata() async -> (ao3ByID: [Int: VisibilityAO3MetadataRow], seriesByID: [Int: [String]]) {
        await reader.withConnection { readDB in
        var ao3ByID: [Int: VisibilityAO3MetadataRow] = [:]
        let ao3SQL = """
            SELECT calibre_id, ao3_work_id, authors_json, fandoms_json, relationships_json,
                   characters_json, additional_tags_json, category_json, rating, warnings_json
            FROM ao3_metadata
            """
        let decoder = JSONDecoder()
        func decodeAuthors(_ raw: Binding?) -> [AO3AuthorEntry] {
            guard let text = raw as? String, text.count > 2 else { return [] }
            return (try? decoder.decode([AO3AuthorEntry].self, from: Data(text.utf8))) ?? []
        }
        if let stmt = try? readDB.prepare(ao3SQL) {
            defer { stmt.reset() }
            while let row = try? stmt.failableNext() {
                guard let id64 = row[0] as? Int64 else { continue }
                let cid = Int(id64)
                let workID = row[1] as? String
                ao3ByID[cid] = VisibilityAO3MetadataRow(
                    calibreID: cid,
                    workID: workID,
                    authors: decodeAuthors(row[2]),
                    fandoms: Self.decodeStrings(from: row[3], decoder: decoder),
                    relationships: Self.decodeStrings(from: row[4], decoder: decoder),
                    characters: Self.decodeStrings(from: row[5], decoder: decoder),
                    additionalTags: Self.decodeStrings(from: row[6], decoder: decoder),
                    categories: Self.decodeStrings(from: row[7], decoder: decoder),
                    rating: row[8] as? String,
                    warnings: Self.decodeStrings(from: row[9], decoder: decoder)
                )
            }
        }

        var seriesByID: [Int: [String]] = [:]
        let seriesSQL = "SELECT m.calibre_id, s.name FROM series_cache m JOIN series s ON s.series_id = m.series_id"
        if let sStmt = try? readDB.prepare(seriesSQL) {
            defer { sStmt.reset() }
            while let row = try? sStmt.failableNext() {
                guard let id64 = row[0] as? Int64, let name = row[1] as? String else { continue }
                seriesByID[Int(id64), default: []].append(name)
            }
        }
        return (ao3ByID, seriesByID)
        }
    }

    /// Returns freeform tags with distinct work counts restricted to `allowedBookIDs`.
    func freeformTagCounts(
        allowedBookIDs: Set<Int>,
        minWorkCount: Int? = nil,
        maxWorkCount: Int? = nil,
        orderByRandom: Bool = false,
        limit: Int = 200
    ) throws -> [(tag: String, count: Int)] {
        guard !allowedBookIDs.isEmpty, limit > 0 else { return [] }
        var havingClauses: [String] = []
        var bindings: [Binding?] = [SQLIDList.binding(Array(allowedBookIDs))]
        if let minWorkCount {
            havingClauses.append("COUNT(DISTINCT calibre_id) >= ?")
            bindings.append(minWorkCount)
        }
        if let maxWorkCount {
            havingClauses.append("COUNT(DISTINCT calibre_id) <= ?")
            bindings.append(maxWorkCount)
        }
        let havingSQL = havingClauses.isEmpty ? "" : "HAVING " + havingClauses.joined(separator: " AND ")
        let orderSQL = orderByRandom ? "ORDER BY RANDOM()" : "ORDER BY work_count DESC, tag_name ASC"
        bindings.append(limit)
        let sql = """
        SELECT tag_name, COUNT(DISTINCT calibre_id) AS work_count
        FROM book_tags
        WHERE tag_type = 'freeform'
          AND \(SQLIDList.clause(column: "calibre_id"))
        GROUP BY tag_name
        \(havingSQL)
        \(orderSQL)
        LIMIT ?
        """
        let rows = try prepare(sql, bindings)
        var results: [(tag: String, count: Int)] = []
        for row in rows {
            guard let tag = row[metaSafe: 0] as? String,
                  !tag.isEmpty,
                  let count = row.int(at: 1),
                  count > 0 else { continue }
            results.append((tag: tag, count: count))
        }
        return results
    }
}

// MARK: - Remote AO3 Status & Nectar Metadata-Only Import

struct AO3RemoteStatus: Sendable, Equatable {
    let chapterCurrent: Int?
    let chapterTotal: Int?
    let wordCount: Int?
    let isComplete: Bool?
    let updatedDate: String?
    let checkedAt: Date
    let source: String
}

struct OutdatedEPUBRecord: Identifiable, Sendable, Equatable {
    var id: Int { calibreID }
    let calibreID: Int
    let ao3WorkID: String?
    let storyURL: String?
    let localChapterCurrent: Int?
    let localChapterTotal: Int?
    let localWordCount: Int?
    let localIsComplete: Bool
    let localUpdatedDate: String?
    let remoteChapterCurrent: Int?
    let remoteChapterTotal: Int?
    let remoteWordCount: Int?
    let remoteIsComplete: Bool?
    let remoteUpdatedDate: String?
    let remoteCheckedAt: Date?
    let remoteSource: String?

    var canonicalAO3URL: String? {
        if let storyURL, !storyURL.isEmpty { return storyURL }
        if let ao3WorkID, !ao3WorkID.isEmpty { return "https://archiveofourown.org/works/\(ao3WorkID)" }
        return nil
    }
}

struct NectarMetadataImportResult: Sendable, Equatable {
    let updatedBooksCount: Int
    let backfilledFieldsCount: Int
    let outdatedEPUBsDetectedCount: Int
    let skippedCount: Int
}

extension AmbrosiaMetaDB {

    struct AO3ComparisonSnapshot: Sendable, Equatable {
        let chapterCurrent: Int?
        let wordCount: Int?
        let isComplete: Bool?
        let updatedDate: String?
    }

    /// Pure comparison helper determining whether a local EPUB baseline is behind a remote AO3 snapshot.
    nonisolated static func isOutdatedAgainstRemote(
        local: AO3ComparisonSnapshot,
        remote: AO3ComparisonSnapshot
    ) -> Bool {
        if let remoteCh = remote.chapterCurrent, let localCh = local.chapterCurrent, remoteCh > localCh {
            return true
        }
        if let remoteWords = remote.wordCount, let localWords = local.wordCount, localWords > 0, remoteWords > localWords {
            return true
        }
        if remote.isComplete == true && local.isComplete != true {
            return true
        }
        if local.chapterCurrent == nil && local.wordCount == nil,
           let remoteDate = remote.updatedDate, !remoteDate.isEmpty,
           let localDate = local.updatedDate, !localDate.isEmpty,
           remoteDate > localDate {
            return true
        }
        return false
    }

    /// Fetches all books whose recorded remote AO3 status is ahead of their local EPUB baseline.
    func fetchOutdatedEPUBs() throws -> [OutdatedEPUBRecord] {
        let rows = try prepare(
            """
            SELECT calibre_id, ao3_work_id, story_url,
                   chapter_current, chapter_total, word_count, is_complete, updated_date,
                   remote_chapter_current, remote_chapter_total, remote_word_count,
                   remote_is_complete, remote_updated_date, remote_checked_at, remote_source
            FROM ao3_metadata
            WHERE remote_checked_at IS NOT NULL
            ORDER BY calibre_id ASC
            """
        )
        var results: [OutdatedEPUBRecord] = []
        for row in rows {
            guard let calibreID = row.int(at: 0) else { continue }
            let localCh = row.int(at: 3)
            let localTotal = row.int(at: 4)
            let localWords = row.int(at: 5)
            let localComplete = (row.int(at: 6) ?? 0) != 0
            let localUpdated = row[metaSafe: 7] as? String
            let remoteCh = row.int(at: 8)
            let remoteTotal = row.int(at: 9)
            let remoteWords = row.int(at: 10)
            let remoteComplete = row.int(at: 11).map { $0 != 0 }
            let remoteUpdated = row[metaSafe: 12] as? String
            let remoteChecked = (row[metaSafe: 13] as? Double).map { Date(timeIntervalSince1970: $0) }
            let remoteSource = row[metaSafe: 14] as? String

            guard Self.isOutdatedAgainstRemote(
                local: AO3ComparisonSnapshot(
                    chapterCurrent: localCh,
                    wordCount: localWords,
                    isComplete: localComplete,
                    updatedDate: localUpdated
                ),
                remote: AO3ComparisonSnapshot(
                    chapterCurrent: remoteCh,
                    wordCount: remoteWords,
                    isComplete: remoteComplete,
                    updatedDate: remoteUpdated
                )
            ) else { continue }

            results.append(OutdatedEPUBRecord(
                calibreID: calibreID,
                ao3WorkID: row[metaSafe: 1] as? String,
                storyURL: row[metaSafe: 2] as? String,
                localChapterCurrent: localCh,
                localChapterTotal: localTotal,
                localWordCount: localWords,
                localIsComplete: localComplete,
                localUpdatedDate: localUpdated,
                remoteChapterCurrent: remoteCh,
                remoteChapterTotal: remoteTotal,
                remoteWordCount: remoteWords,
                remoteIsComplete: remoteComplete,
                remoteUpdatedDate: remoteUpdated,
                remoteCheckedAt: remoteChecked,
                remoteSource: remoteSource
            ))
        }
        return results
    }

    func outdatedEPUBCount() throws -> Int {
        try fetchOutdatedEPUBs().count
    }

    /// Applies an additive AO3 metadata-only update from a Nectar backup for a single matched Calibre book.
    /// Never overwrites local EPUB content baseline (`chapter_current`, `chapter_total`, `word_count`,
    /// `is_complete`, `updated_date`), reading progress, or annotations.
    @discardableResult
    func applyNectarMetadataUpdate(
        calibreID: Int,
        work: NectarBackupImporter.ImportedWork,
        checkedAt: Date,
        source: String = "nectar-backup"
    ) throws -> (backfilledFields: Int, isOutdated: Bool) {
        let encoder = JSONEncoder()
        func encodeStringArray(_ arr: [String]) -> String? {
            guard !arr.isEmpty, let data = try? encoder.encode(arr) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        func encodeSeries(_ arr: [AO3MetadataRecord.SeriesEntry]) -> String? {
            guard !arr.isEmpty, let data = try? encoder.encode(arr) else { return nil }
            return String(data: data, encoding: .utf8)
        }

        let existing = try fetchAO3Metadata(for: [calibreID])[calibreID]
        let nowISO = Date.ISO8601FormatStyle().format(checkedAt)
        let checkedAtEpoch = checkedAt.timeIntervalSince1970
        let derivedStoryURL = work.storyURL ?? work.ao3WorkID.map { "https://archiveofourown.org/works/\($0)" }

        var backfilledCount = 0

        if let existing {
            var merged = existing
            if (merged.workID ?? "").isEmpty, let wid = work.ao3WorkID, !wid.isEmpty {
                merged.workID = wid
                backfilledCount += 1
            }
            if (merged.storyURL ?? "").isEmpty, let url = derivedStoryURL, !url.isEmpty {
                merged.storyURL = url
                backfilledCount += 1
            }
            if (merged.rating ?? "").isEmpty, let rating = work.rating, !rating.isEmpty {
                merged.rating = rating
                backfilledCount += 1
            }
            if merged.warnings.isEmpty, !work.warnings.isEmpty {
                merged.warnings = work.warnings
                backfilledCount += 1
            }
            if merged.fandoms.isEmpty, !work.fandoms.isEmpty {
                merged.fandoms = work.fandoms
                backfilledCount += 1
            }
            if merged.relationships.isEmpty, !work.relationships.isEmpty {
                merged.relationships = work.relationships
                backfilledCount += 1
            }
            if merged.characters.isEmpty, !work.characters.isEmpty {
                merged.characters = work.characters
                backfilledCount += 1
            }
            if merged.additionalTags.isEmpty, !work.additionalTags.isEmpty {
                merged.additionalTags = work.additionalTags
                backfilledCount += 1
            }
            if merged.categories.isEmpty, !work.categories.isEmpty {
                merged.categories = work.categories
                backfilledCount += 1
            }
            if merged.ao3Collections.isEmpty, !work.ao3Collections.isEmpty {
                merged.ao3Collections = work.ao3Collections
                backfilledCount += 1
            }
            if merged.series.isEmpty, !work.series.isEmpty {
                merged.series = work.series
                backfilledCount += 1
            }
            if (merged.language ?? "").isEmpty, let lang = work.language, !lang.isEmpty {
                merged.language = lang
                backfilledCount += 1
            }
            if (merged.publishedDate ?? "").isEmpty, let pub = work.publishedDate, !pub.isEmpty {
                merged.publishedDate = pub
                backfilledCount += 1
            }
            if let kudos = work.kudosCount, merged.kudosCount == nil || kudos > (merged.kudosCount ?? -1) {
                merged.kudosCount = kudos
                backfilledCount += 1
            }
            if let restricted = work.isRestricted, merged.isRestricted != restricted {
                merged.isRestricted = restricted
                backfilledCount += 1
            }

            let existingRemoteChecked = (try prepare(
                "SELECT remote_checked_at FROM ao3_metadata WHERE calibre_id = ?",
                [calibreID]
            ).first?[0] as? Double)
            let shouldUpdateRemote = existingRemoteChecked == nil || checkedAtEpoch >= (existingRemoteChecked ?? 0)

            try run(
                """
                UPDATE ao3_metadata
                SET story_url = ?,
                    ao3_work_id = ?,
                    kudos_count = ?,
                    language = ?,
                    published_date = ?,
                    fandoms_json = ?,
                    relationships_json = ?,
                    characters_json = ?,
                    additional_tags_json = ?,
                    category_json = ?,
                    ao3_collections_json = ?,
                    series_json = ?,
                    rating = ?,
                    warnings_json = ?,
                    is_restricted = ?,
                    remote_chapter_current = CASE WHEN ? THEN ? ELSE remote_chapter_current END,
                    remote_chapter_total = CASE WHEN ? THEN ? ELSE remote_chapter_total END,
                    remote_word_count = CASE WHEN ? THEN ? ELSE remote_word_count END,
                    remote_is_complete = CASE WHEN ? THEN ? ELSE remote_is_complete END,
                    remote_updated_date = CASE WHEN ? THEN ? ELSE remote_updated_date END,
                    remote_checked_at = CASE WHEN ? THEN ? ELSE remote_checked_at END,
                    remote_source = CASE WHEN ? THEN ? ELSE remote_source END
                WHERE calibre_id = ?
                """,
                [
                    merged.storyURL,
                    merged.workID,
                    merged.kudosCount,
                    merged.language,
                    merged.publishedDate,
                    encodeStringArray(merged.fandoms),
                    encodeStringArray(merged.relationships),
                    encodeStringArray(merged.characters),
                    encodeStringArray(merged.additionalTags),
                    encodeStringArray(merged.categories),
                    encodeStringArray(merged.ao3Collections),
                    encodeSeries(merged.series),
                    merged.rating,
                    encodeStringArray(merged.warnings),
                    merged.isRestricted.map { $0 ? 1 : 0 },
                    shouldUpdateRemote ? 1 : 0, work.chapterCurrent,
                    shouldUpdateRemote ? 1 : 0, work.chapterTotal,
                    shouldUpdateRemote ? 1 : 0, work.wordCount,
                    shouldUpdateRemote ? 1 : 0, work.isComplete.map { $0 ? 1 : 0 },
                    shouldUpdateRemote ? 1 : 0, work.updatedDate,
                    shouldUpdateRemote ? 1 : 0, checkedAtEpoch,
                    shouldUpdateRemote ? 1 : 0, source,
                    calibreID
                ]
            )
            try writeBookTags(merged, calibreID: calibreID)
            invalidateAO3MetadataCaches(for: calibreID)

            let isOutdated = Self.isOutdatedAgainstRemote(
                local: AO3ComparisonSnapshot(
                    chapterCurrent: existing.chapterCurrent, wordCount: existing.wordCount,
                    isComplete: existing.isComplete, updatedDate: existing.updatedDate
                ),
                remote: AO3ComparisonSnapshot(
                    chapterCurrent: work.chapterCurrent, wordCount: work.wordCount,
                    isComplete: work.isComplete, updatedDate: work.updatedDate
                )
            )
            return (backfilledCount, isOutdated)
        } else {
            // No local ao3_metadata row yet: insert backfilled AO3 metadata + remote status,
            // keeping local EPUB baseline fields (chapter_current, word_count, updated_date) nil.
            let nonEmptyChecks: [Bool] = [
                !(work.ao3WorkID ?? "").isEmpty,
                !(derivedStoryURL ?? "").isEmpty,
                !(work.rating ?? "").isEmpty,
                !work.warnings.isEmpty,
                !work.fandoms.isEmpty,
                !work.relationships.isEmpty,
                !work.characters.isEmpty,
                !work.additionalTags.isEmpty,
                !work.categories.isEmpty,
                !work.ao3Collections.isEmpty,
                !work.series.isEmpty,
                !(work.language ?? "").isEmpty,
                !(work.publishedDate ?? "").isEmpty,
                work.kudosCount != nil,
                work.isRestricted != nil
            ]
            backfilledCount = nonEmptyChecks.filter { $0 }.count

            try run(
                """
                INSERT INTO ao3_metadata
                (calibre_id, story_url, ao3_work_id, authors_json, author_names_json, kudos_count, word_count,
                 chapter_current, chapter_total, is_complete, language, published_date, updated_date,
                 fandoms_json, relationships_json, characters_json, additional_tags_json, category_json,
                 ao3_collections_json, series_json, rating, warnings_json, extracted_at, is_restricted,
                 remote_chapter_current, remote_chapter_total, remote_word_count, remote_is_complete,
                 remote_updated_date, remote_checked_at, remote_source)
                VALUES (?, ?, ?, NULL, NULL, ?, NULL, NULL, NULL, 0, ?, ?, NULL,
                        ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?,
                        ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    calibreID,
                    derivedStoryURL,
                    work.ao3WorkID,
                    work.kudosCount,
                    work.language,
                    work.publishedDate,
                    encodeStringArray(work.fandoms),
                    encodeStringArray(work.relationships),
                    encodeStringArray(work.characters),
                    encodeStringArray(work.additionalTags),
                    encodeStringArray(work.categories),
                    encodeStringArray(work.ao3Collections),
                    encodeSeries(work.series),
                    work.rating,
                    encodeStringArray(work.warnings),
                    nowISO,
                    work.isRestricted.map { $0 ? 1 : 0 },
                    work.chapterCurrent,
                    work.chapterTotal,
                    work.wordCount,
                    work.isComplete.map { $0 ? 1 : 0 },
                    work.updatedDate,
                    checkedAtEpoch,
                    source
                ]
            )
            let insertedRecord = AO3MetadataRecord(
                storyURL: derivedStoryURL,
                workID: work.ao3WorkID,
                authors: [],
                kudosCount: work.kudosCount,
                wordCount: nil,
                chapterCurrent: nil,
                chapterTotal: nil,
                isComplete: false,
                language: work.language,
                publishedDate: work.publishedDate,
                updatedDate: nil,
                fandoms: work.fandoms,
                relationships: work.relationships,
                characters: work.characters,
                additionalTags: work.additionalTags,
                categories: work.categories,
                ao3Collections: work.ao3Collections,
                series: work.series,
                rating: work.rating,
                warnings: work.warnings,
                extractedAt: nowISO,
                isRestricted: work.isRestricted
            )
            try writeBookTags(insertedRecord, calibreID: calibreID)
            invalidateAO3MetadataCaches(for: calibreID)

            let isOutdated = Self.isOutdatedAgainstRemote(
                local: AO3ComparisonSnapshot(chapterCurrent: nil, wordCount: nil, isComplete: false, updatedDate: nil),
                remote: AO3ComparisonSnapshot(
                    chapterCurrent: work.chapterCurrent, wordCount: work.wordCount,
                    isComplete: work.isComplete, updatedDate: work.updatedDate
                )
            )
            return (backfilledCount, isOutdated)
        }
    }

    func applyNectarMetadataBatch(
        _ items: [(calibreID: Int, work: NectarBackupImporter.ImportedWork)],
        checkedAt: Date,
        source: String = "nectar-backup"
    ) throws -> NectarMetadataImportResult {
        var updatedBooks = 0
        var totalBackfilled = 0
        var outdatedDetected = 0
        var skipped = 0

        try transaction {
            for item in items {
                let outcome = try applyNectarMetadataUpdate(
                    calibreID: item.calibreID,
                    work: item.work,
                    checkedAt: checkedAt,
                    source: source
                )
                if outcome.backfilledFields > 0 || item.work.chapterCurrent != nil || item.work.wordCount != nil || item.work.isComplete != nil {
                    updatedBooks += 1
                } else {
                    skipped += 1
                }
                totalBackfilled += outcome.backfilledFields
                if outcome.isOutdated {
                    outdatedDetected += 1
                }
            }
        }
        return NectarMetadataImportResult(
            updatedBooksCount: updatedBooks,
            backfilledFieldsCount: totalBackfilled,
            outdatedEPUBsDetectedCount: outdatedDetected,
            skippedCount: skipped
        )
    }
}
