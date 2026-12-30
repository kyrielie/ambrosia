import AmbrosiaShared
import Foundation
import SQLite
@preconcurrency import ZIPFoundation

// MARK: - NectarBackupImporter
//
// Reads a Nectar Backup .zip archive (manifest.json + Accounts/*/DB.sqlite3).
// For Settings > Data import, use `inspectBackupMetadataOnly(zipURL:)` and
// `previewMetadataImport(...)` so only AO3 metadata and remote update status
// are imported (EPUB files, reading progress, and annotations stay untouched).

enum NectarBackupImporter {

    struct ImportedAnnotation: Sendable, Equatable {
        let annotationID: String
        let workID: String
        let quoteExact: String
        let quotePrefix: String?
        let quoteSuffix: String?
        let note: String?
        let color: String?
        let chapterTitle: String?
        let hasHighlight: Bool
        let originalText: String?
        let replacementText: String?
        let createdAt: Double
        let updatedAt: Double
    }

    struct ImportedWork: Sendable, Equatable {
        let workID: String
        let ambrosiaCalibreID: Int?
        let ao3WorkID: String?
        let storyURL: String?
        let title: String
        let primaryAuthor: String?
        let language: String?
        let publishedDate: String?
        let updatedDate: String?
        let wordCount: Int?
        let chapterCurrent: Int?
        let chapterTotal: Int?
        let isComplete: Bool?
        let commentCount: Int?
        let kudosCount: Int?
        let bookmarkCount: Int?
        let hitCount: Int?
        let isRestricted: Bool?
        let rating: String?
        let warnings: [String]
        let fandoms: [String]
        let relationships: [String]
        let characters: [String]
        let additionalTags: [String]
        let categories: [String]
        let ao3Collections: [String]
        let series: [AO3MetadataRecord.SeriesEntry]
        let readingProgress: Double?
        let isRead: Bool
        let isStarred: Bool
        let isLoved: Bool
        let lastOpenedAt: Double?
        let decompressedHTML: String?
        let annotations: [ImportedAnnotation]

        init(
            workID: String,
            ambrosiaCalibreID: Int?,
            ao3WorkID: String?,
            storyURL: String? = nil,
            title: String,
            primaryAuthor: String?,
            language: String? = nil,
            publishedDate: String? = nil,
            updatedDate: String? = nil,
            wordCount: Int?,
            chapterCurrent: Int?,
            chapterTotal: Int?,
            isComplete: Bool?,
            commentCount: Int? = nil,
            kudosCount: Int?,
            bookmarkCount: Int? = nil,
            hitCount: Int? = nil,
            isRestricted: Bool?,
            rating: String? = nil,
            warnings: [String] = [],
            fandoms: [String] = [],
            relationships: [String] = [],
            characters: [String] = [],
            additionalTags: [String] = [],
            categories: [String] = [],
            ao3Collections: [String] = [],
            series: [AO3MetadataRecord.SeriesEntry] = [],
            readingProgress: Double? = nil,
            isRead: Bool = false,
            isStarred: Bool = false,
            isLoved: Bool = false,
            lastOpenedAt: Double? = nil,
            decompressedHTML: String? = nil,
            annotations: [ImportedAnnotation] = []
        ) {
            self.workID = workID
            self.ambrosiaCalibreID = ambrosiaCalibreID
            self.ao3WorkID = ao3WorkID
            self.storyURL = storyURL
            self.title = title
            self.primaryAuthor = primaryAuthor
            self.language = language
            self.publishedDate = publishedDate
            self.updatedDate = updatedDate
            self.wordCount = wordCount
            self.chapterCurrent = chapterCurrent
            self.chapterTotal = chapterTotal
            self.isComplete = isComplete
            self.commentCount = commentCount
            self.kudosCount = kudosCount
            self.bookmarkCount = bookmarkCount
            self.hitCount = hitCount
            self.isRestricted = isRestricted
            self.rating = rating
            self.warnings = warnings
            self.fandoms = fandoms
            self.relationships = relationships
            self.characters = characters
            self.additionalTags = additionalTags
            self.categories = categories
            self.ao3Collections = ao3Collections
            self.series = series
            self.readingProgress = readingProgress
            self.isRead = isRead
            self.isStarred = isStarred
            self.isLoved = isLoved
            self.lastOpenedAt = lastOpenedAt
            self.decompressedHTML = decompressedHTML
            self.annotations = annotations
        }
    }

    struct BackupInspection: Sendable, Equatable {
        let archiveFilename: String
        let exportedAt: Date?
        let works: [ImportedWork]
    }

    enum MatchConfidence: Sendable, Equatable {
        case exactCalibreID(Int)
        case exactAO3WorkID(Int)
        case titleAuthorCandidate(Int)
        case unmatched

        var matchedCalibreID: Int? {
            switch self {
            case .exactCalibreID(let id), .exactAO3WorkID(let id), .titleAuthorCandidate(let id):
                return id
            case .unmatched:
                return nil
            }
        }
    }

    struct MatchResult: Sendable, Equatable {
        let imported: ImportedWork
        let confidence: MatchConfidence

        var requiresUserConfirmation: Bool {
            if case .titleAuthorCandidate = confidence { return true }
            return false
        }
    }

    struct OutdatedEPUBDelta: Sendable, Equatable {
        let localChapterCurrent: Int?
        let localChapterTotal: Int?
        let localWordCount: Int?
        let localIsComplete: Bool
        let remoteChapterCurrent: Int?
        let remoteChapterTotal: Int?
        let remoteWordCount: Int?
        let remoteIsComplete: Bool?

        var summaryDescription: String {
            var parts: [String] = []
            if let rCh = remoteChapterCurrent {
                let lCh = localChapterCurrent.map(String.init) ?? "?"
                let total = (remoteChapterTotal ?? localChapterTotal).map(String.init) ?? "?"
                if localChapterCurrent != rCh {
                    parts.append("Ch \(lCh) -> \(rCh)/\(total)")
                }
            }
            if let rWords = remoteWordCount, let lWords = localWordCount, rWords > lWords {
                parts.append("\(lWords.formatted()) -> \(rWords.formatted()) words")
            }
            if remoteIsComplete == true && !localIsComplete {
                parts.append("WIP -> Complete")
            }
            return parts.isEmpty ? "Newer on AO3" : parts.joined(separator: " · ")
        }
    }

    struct MetadataMatchItem: Identifiable, Sendable, Equatable {
        var id: String { "\(calibreID):\(imported.workID)" }
        let calibreID: Int
        let bookTitle: String
        let bookAuthor: String
        let imported: ImportedWork
        let confidence: MatchConfidence
        let fieldsToBackfill: [String]
        let outdatedDelta: OutdatedEPUBDelta?

        var isCandidate: Bool {
            if case .titleAuthorCandidate = confidence { return true }
            return false
        }

        var canonicalAO3URL: String? {
            if let url = imported.storyURL, !url.isEmpty { return url }
            if let wid = imported.ao3WorkID, !wid.isEmpty {
                return "https://archiveofourown.org/works/\(wid)"
            }
            return nil
        }
    }

    struct NectarMetadataImportPreview: Identifiable, Sendable, Equatable {
        let id = UUID()
        let archiveFilename: String
        let exportedAt: Date?
        let totalWorksInBackup: Int
        let exactMatches: [MetadataMatchItem]
        let candidateMatches: [MetadataMatchItem]
        let unmatchedCount: Int

        var outdatedItems: [MetadataMatchItem] {
            (exactMatches + candidateMatches).filter { $0.outdatedDelta != nil }
        }
    }

    enum ImportError: LocalizedError {
        case archiveOpenFailed
        case missingDatabase

        var errorDescription: String? {
            switch self {
            case .archiveOpenFailed:
                return "Could not open Nectar backup zip archive."
            case .missingDatabase:
                return "No Accounts/*/DB.sqlite3 database found inside backup archive."
            }
        }
    }

    /// Fast metadata-only inspection for Ambrosia Settings > Data.
    /// Reads only `manifest.json` and the `works` table; skips `workContent`, `workState`, and `annotations`.
    static func inspectBackupMetadataOnly(zipURL: URL) throws -> BackupInspection {
        try inspectArchive(zipURL: zipURL, includeContentAndState: false)
    }

    /// Full backup inspection (used by round-trip tests and diagnostics).
    static func inspectBackup(zipURL: URL) throws -> [ImportedWork] {
        try inspectArchive(zipURL: zipURL, includeContentAndState: true).works
    }

    private static func inspectArchive(zipURL: URL, includeContentAndState: Bool) throws -> BackupInspection {
        let archive: Archive
        do {
            archive = try Archive(url: zipURL, accessMode: .read, pathEncoding: nil)
        } catch {
            throw ImportError.archiveOpenFailed
        }
        guard let dbEntry = archive.first(where: { $0.path.hasPrefix("Accounts/") && $0.path.hasSuffix("/DB.sqlite3") }) else {
            throw ImportError.missingDatabase
        }

        let exportedAt = readManifestExportDate(from: archive)

        let tempDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("nectar-import-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: tempDB) }
        try BoundedArchiveExtractor.extractToFile(dbEntry, from: archive, to: tempDB, maxBytes: BoundedArchiveExtractor.defaultBackupDBMaxBytes)

        let db = try Connection(tempDB.path, readonly: true)
        let annotationsByWork = includeContentAndState ? readAnnotations(from: db) : [:]
        let contentByWork = includeContentAndState ? readWorkContent(from: db) : [:]
        let stateByWork = includeContentAndState ? readWorkState(from: db) : [:]

        let columns = existingColumns(in: db, table: "works")
        func col(_ name: String) -> String { columns.contains(name) ? name : "NULL" }

        let query = """
        SELECT workID, title, authors, wordCount, chapterCurrent, chapterTotal, isComplete, kudosCount, bookKey,
               \(col("ambrosiaCalibreID")),
               \(col("commentCount")),
               \(col("bookmarkCount")),
               \(col("hitCount")),
               \(col("isRestricted")),
               \(col("url")),
               \(col("language")),
               \(col("datePublished")),
               \(col("dateModified")),
               \(col("ratings")),
               \(col("warnings")),
               \(col("fandoms")),
               \(col("relationships")),
               \(col("characters")),
               \(col("additionalTags")),
               \(col("categories")),
               \(col("collections")),
               \(col("series"))
        FROM works;
        """

        var results: [ImportedWork] = []
        for row in try db.prepare(query) {
            guard let workID = row[0] as? String else { continue }
            let title = (row[1] as? String) ?? ""
            let authorsJSON = row[2] as? String
            let wordCount = (row[3] as? Int64).map(Int.init)
            let chapterCurrent = (row[4] as? Int64).map(Int.init)
            let chapterTotal = (row[5] as? Int64).map(Int.init)
            let isComplete = (row[6] as? Int64).map { $0 != 0 }
            let kudosCount = (row[7] as? Int64).map(Int.init)
            let bookKey = row[8] as? String
            let calibreID = (row[9] as? Int64).map(Int.init)
            let commentCount = (row[10] as? Int64).map(Int.init)
            let bookmarkCount = (row[11] as? Int64).map(Int.init)
            let hitCount = (row[12] as? Int64).map(Int.init)
            let isRestricted = (row[13] as? Int64).map { $0 != 0 }
            let rawURL = row[14] as? String
            let language = (row[15] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let publishedDate = parseFlexibleDateString(row[16])
            let updatedDate = parseFlexibleDateString(row[17])
            let ratings = decodeStringArrayJSON(row[18] as? String)
            let warnings = decodeStringArrayJSON(row[19] as? String)
            let fandoms = decodeStringArrayJSON(row[20] as? String)
            let relationships = decodeStringArrayJSON(row[21] as? String)
            let characters = decodeStringArrayJSON(row[22] as? String)
            let additionalTags = decodeStringArrayJSON(row[23] as? String)
            let categories = decodeStringArrayJSON(row[24] as? String)
            let ao3Collections = decodeStringArrayJSON(row[25] as? String)
            let series = decodeSeriesJSON(row[26] as? String)

            let ao3WorkID = extractAO3WorkID(workID: workID, bookKey: bookKey, url: rawURL)
            let storyURL: String? = {
                if let rawURL, !rawURL.isEmpty, let parsed = URL(string: rawURL), AO3LinkParser.isAO3URL(parsed) {
                    return rawURL
                }
                if let ao3WorkID, !ao3WorkID.isEmpty {
                    return "https://archiveofourown.org/works/\(ao3WorkID)"
                }
                return nil
            }()
            let primaryAuthor = extractPrimaryAuthor(from: authorsJSON)
            let state = stateByWork[workID]

            results.append(ImportedWork(
                workID: workID,
                ambrosiaCalibreID: calibreID,
                ao3WorkID: ao3WorkID,
                storyURL: storyURL,
                title: title,
                primaryAuthor: primaryAuthor,
                language: language,
                publishedDate: publishedDate,
                updatedDate: updatedDate,
                wordCount: wordCount,
                chapterCurrent: chapterCurrent,
                chapterTotal: chapterTotal,
                isComplete: isComplete,
                commentCount: commentCount,
                kudosCount: kudosCount,
                bookmarkCount: bookmarkCount,
                hitCount: hitCount,
                isRestricted: isRestricted,
                rating: ratings.first,
                warnings: warnings,
                fandoms: fandoms,
                relationships: relationships,
                characters: characters,
                additionalTags: additionalTags,
                categories: categories,
                ao3Collections: ao3Collections,
                series: series,
                readingProgress: state?.readingProgress,
                isRead: state?.isRead ?? false,
                isStarred: state?.isStarred ?? false,
                isLoved: state?.isLoved ?? false,
                lastOpenedAt: state?.lastOpenedAt,
                decompressedHTML: contentByWork[workID],
                annotations: annotationsByWork[workID] ?? []
            ))
        }
        return BackupInspection(
            archiveFilename: zipURL.lastPathComponent,
            exportedAt: exportedAt,
            works: results
        )
    }

    static func match(
        importedWorks: [ImportedWork],
        against libraryBooks: [(book: CalibreBook, ao3WorkID: String?)]
    ) -> [MatchResult] {
        let byCalibreID = Dictionary(uniqueKeysWithValues: libraryBooks.map { ($0.book.id, $0.book.id) })
        var byAO3ID: [String: Int] = [:]
        var byTitleAuthor: [String: Int] = [:]

        for entry in libraryBooks {
            if let ao3ID = entry.ao3WorkID, !ao3ID.isEmpty {
                byAO3ID[ao3ID] = entry.book.id
            }
            let normKey = normalizedTitleAuthorKey(title: entry.book.displayTitle, author: entry.book.authors.first)
            if !normKey.isEmpty {
                byTitleAuthor[normKey] = entry.book.id
            }
        }

        return importedWorks.map { work in
            if let cid = work.ambrosiaCalibreID, let matched = byCalibreID[cid] {
                return MatchResult(imported: work, confidence: .exactCalibreID(matched))
            }
            if let ao3ID = work.ao3WorkID, let matched = byAO3ID[ao3ID] {
                return MatchResult(imported: work, confidence: .exactAO3WorkID(matched))
            }
            let key = normalizedTitleAuthorKey(title: work.title, author: work.primaryAuthor)
            if !key.isEmpty, let matched = byTitleAuthor[key] {
                return MatchResult(imported: work, confidence: .titleAuthorCandidate(matched))
            }
            return MatchResult(imported: work, confidence: .unmatched)
        }
    }

    /// Computes a preview of AO3 metadata backfills and outdated local EPUBs without mutating MetaDB.
    static func previewMetadataImport(
        inspection: BackupInspection,
        libraryBooks: [CalibreBook],
        existingAO3Metadata: [Int: AO3MetadataRecord]
    ) -> NectarMetadataImportPreview {
        let booksByID = Dictionary(uniqueKeysWithValues: libraryBooks.map { ($0.id, $0) })
        let matchInput = libraryBooks.map { book in
            (book: book, ao3WorkID: existingAO3Metadata[book.id]?.workID)
        }
        let matches = match(importedWorks: inspection.works, against: matchInput)

        var exact: [MetadataMatchItem] = []
        var candidates: [MetadataMatchItem] = []
        var unmatched = 0

        for result in matches {
            guard let calibreID = result.confidence.matchedCalibreID,
                  let book = booksByID[calibreID] else {
                unmatched += 1
                continue
            }
            let existing = existingAO3Metadata[calibreID]
            let fields = computeFieldsToBackfill(existing: existing, incoming: result.imported)
            let isOutdated = AmbrosiaMetaDB.isOutdatedAgainstRemote(
                local: AmbrosiaMetaDB.AO3ComparisonSnapshot(
                    chapterCurrent: existing?.chapterCurrent,
                    wordCount: existing?.wordCount ?? book.wordCount,
                    isComplete: existing?.isComplete ?? false,
                    updatedDate: existing?.updatedDate
                ),
                remote: AmbrosiaMetaDB.AO3ComparisonSnapshot(
                    chapterCurrent: result.imported.chapterCurrent,
                    wordCount: result.imported.wordCount,
                    isComplete: result.imported.isComplete,
                    updatedDate: result.imported.updatedDate
                )
            )
            let delta: OutdatedEPUBDelta? = isOutdated ? OutdatedEPUBDelta(
                localChapterCurrent: existing?.chapterCurrent,
                localChapterTotal: existing?.chapterTotal,
                localWordCount: existing?.wordCount ?? book.wordCount,
                localIsComplete: existing?.isComplete ?? false,
                remoteChapterCurrent: result.imported.chapterCurrent,
                remoteChapterTotal: result.imported.chapterTotal,
                remoteWordCount: result.imported.wordCount,
                remoteIsComplete: result.imported.isComplete
            ) : nil

            let item = MetadataMatchItem(
                calibreID: calibreID,
                bookTitle: book.displayTitle,
                bookAuthor: book.displayAuthors,
                imported: result.imported,
                confidence: result.confidence,
                fieldsToBackfill: fields,
                outdatedDelta: delta
            )
            if item.isCandidate {
                candidates.append(item)
            } else {
                exact.append(item)
            }
        }

        return NectarMetadataImportPreview(
            archiveFilename: inspection.archiveFilename,
            exportedAt: inspection.exportedAt,
            totalWorksInBackup: inspection.works.count,
            exactMatches: exact,
            candidateMatches: candidates,
            unmatchedCount: unmatched
        )
    }

    static func applyMetadataImport(
        selectedItems: [MetadataMatchItem],
        metaDB: AmbrosiaMetaDB,
        checkedAt: Date = Date()
    ) async throws -> NectarMetadataImportResult {
        let batch = selectedItems.map { (calibreID: $0.calibreID, work: $0.imported) }
        return try await metaDB.applyNectarMetadataBatch(batch, checkedAt: checkedAt)
    }

    // MARK: - Private helpers

    private static func computeFieldsToBackfill(
        existing: AO3MetadataRecord?,
        incoming: ImportedWork
    ) -> [String] {
        var fields: [String] = []
        if (existing?.workID ?? "").isEmpty, !(incoming.ao3WorkID ?? "").isEmpty { fields.append("AO3 ID") }
        if (existing?.storyURL ?? "").isEmpty, !(incoming.storyURL ?? "").isEmpty { fields.append("Story URL") }
        if (existing?.rating ?? "").isEmpty, !(incoming.rating ?? "").isEmpty { fields.append("Rating") }
        if (existing?.warnings ?? []).isEmpty, !incoming.warnings.isEmpty { fields.append("Warnings") }
        if (existing?.fandoms ?? []).isEmpty, !incoming.fandoms.isEmpty { fields.append("Fandoms") }
        if (existing?.relationships ?? []).isEmpty, !incoming.relationships.isEmpty { fields.append("Relationships") }
        if (existing?.characters ?? []).isEmpty, !incoming.characters.isEmpty { fields.append("Characters") }
        if (existing?.additionalTags ?? []).isEmpty, !incoming.additionalTags.isEmpty { fields.append("Tags") }
        if (existing?.categories ?? []).isEmpty, !incoming.categories.isEmpty { fields.append("Categories") }
        if (existing?.ao3Collections ?? []).isEmpty, !incoming.ao3Collections.isEmpty { fields.append("Collections") }
        if (existing?.series ?? []).isEmpty, !incoming.series.isEmpty { fields.append("Series") }
        if (existing?.language ?? "").isEmpty, !(incoming.language ?? "").isEmpty { fields.append("Language") }
        if (existing?.publishedDate ?? "").isEmpty, !(incoming.publishedDate ?? "").isEmpty { fields.append("Published") }
        if let kudos = incoming.kudosCount, existing?.kudosCount == nil || kudos > (existing?.kudosCount ?? -1) {
            fields.append("Kudos")
        }
        if let restricted = incoming.isRestricted, existing?.isRestricted != restricted {
            fields.append("Restricted")
        }
        return fields
    }

    private static func readManifestExportDate(from archive: Archive) -> Date? {
        guard let manifestEntry = archive["manifest.json"] else { return nil }
        guard let data = try? BoundedArchiveExtractor.extractData(
            manifestEntry,
            from: archive,
            maxBytes: BoundedArchiveExtractor.defaultManifestMaxBytes
        ) else { return nil }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exportedStr = json["exportedAt"] as? String else { return nil }
        return DateFormatters.parseISO8601(exportedStr)
    }

    private static func parseFlexibleDateString(_ binding: Binding?) -> String? {
        if let str = binding as? String, !str.isEmpty {
            return str
        }
        if let epoch = binding as? Double, epoch > 0 {
            return DateFormatters.utcDateString(from: Date(timeIntervalSince1970: epoch))
        }
        if let epochInt = binding as? Int64, epochInt > 0 {
            return parseFlexibleDateString(Double(epochInt))
        }
        return nil
    }

    private static func decodeStringArrayJSON(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8) else { return [] }
        if let arr = try? JSONDecoder().decode([String].self, from: data) {
            return arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        return []
    }

    private static func decodeSeriesJSON(_ raw: String?) -> [AO3MetadataRecord.SeriesEntry] {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8) else { return [] }
        if let decoded = try? JSONDecoder().decode([AO3MetadataRecord.SeriesEntry].self, from: data) {
            return decoded
        }
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { dict in
            guard let name = dict["name"] as? String, !name.isEmpty else { return nil }
            let index = (dict["index"] as? Int) ?? (dict["part"] as? Int) ?? 1
            let ao3ID = (dict["ao3ID"] as? String) ?? (dict["ao3_id"] as? String) ?? (dict["id"] as? String)
            return AO3MetadataRecord.SeriesEntry(name: name, index: index, ao3ID: ao3ID)
        }
    }

    private struct WorkStateRow {
        let isRead: Bool
        let isStarred: Bool
        let isLoved: Bool
        let readingProgress: Double?
        let lastOpenedAt: Double?
    }

    private static func existingColumns(in db: Connection, table: String) -> Set<String> {
        var cols = Set<String>()
        if let rows = try? db.prepare("PRAGMA table_info(\(table));") {
            for row in rows {
                if let name = row[1] as? String {
                    cols.insert(name)
                }
            }
        }
        return cols
    }

    private static func readWorkContent(from db: Connection) -> [String: String] {
        var map: [String: String] = [:]
        guard let rows = try? db.prepare("SELECT workID, contentHTML FROM workContent WHERE contentHTML IS NOT NULL;") else {
            return map
        }
        for row in rows {
            guard let workID = row[0] as? String else { continue }
            if let blob = row[1] as? Blob {
                let data = Data(blob.bytes)
                if let decompressed = try? (data as NSData).decompressed(using: .lzfse) as Data,
                   let html = String(data: decompressed, encoding: .utf8) {
                    map[workID] = html
                } else if let plain = String(data: data, encoding: .utf8) {
                    map[workID] = plain
                }
            } else if let text = row[1] as? String {
                // Support legacy Base64-encoded LZFSE payloads as well as raw HTML strings.
                if let rawData = Data(base64Encoded: text),
                   let decompressed = try? (rawData as NSData).decompressed(using: .lzfse) as Data,
                   let html = String(data: decompressed, encoding: .utf8) {
                    map[workID] = html
                } else {
                    map[workID] = text
                }
            }
        }
        return map
    }

    private static func readWorkState(from db: Connection) -> [String: WorkStateRow] {
        var map: [String: WorkStateRow] = [:]
        let cols = existingColumns(in: db, table: "workState")
        let hasStarred = cols.contains("starred")
        let hasLoved = cols.contains("loved")
        let sql = "SELECT workID, read, \(hasStarred ? "starred" : "0"), \(hasLoved ? "loved" : "0"), readingProgress, lastOpenedAt FROM workState;"
        guard let rows = try? db.prepare(sql) else {
            return map
        }
        for row in rows {
            guard let workID = row[0] as? String else { continue }
            let isRead = ((row[1] as? Int64) ?? 0) != 0
            let isStarred = ((row[2] as? Int64) ?? 0) != 0
            let isLoved = ((row[3] as? Int64) ?? 0) != 0
            let progress = row[4] as? Double
            let lastOpened = row[5] as? Double
            map[workID] = WorkStateRow(isRead: isRead, isStarred: isStarred, isLoved: isLoved, readingProgress: progress, lastOpenedAt: lastOpened)
        }
        return map
    }

    private static func readAnnotations(from db: Connection) -> [String: [ImportedAnnotation]] {
        var map: [String: [ImportedAnnotation]] = [:]
        let cols = existingColumns(in: db, table: "annotations")
        let hasOriginalText = cols.contains("originalText")
        let hasReplacementText = cols.contains("replacementText")
        let sql = """
            SELECT annotationID, articleID, quoteExact, quotePrefix, quoteSuffix, note, color, chapterTitle, hasHighlight,
                   \(hasOriginalText ? "originalText" : "NULL"),
                   \(hasReplacementText ? "replacementText" : "NULL"),
                   createdAt, updatedAt
            FROM annotations;
        """
        guard let rows = try? db.prepare(sql) else {
            return map
        }
        for row in rows {
            guard let annID = row[0] as? String,
                  let workID = row[1] as? String,
                  let quoteExact = row[2] as? String else { continue }
            let item = ImportedAnnotation(
                annotationID: annID,
                workID: workID,
                quoteExact: quoteExact,
                quotePrefix: row[3] as? String,
                quoteSuffix: row[4] as? String,
                note: row[5] as? String,
                color: row[6] as? String,
                chapterTitle: row[7] as? String,
                hasHighlight: ((row[8] as? Int64) ?? 1) != 0,
                originalText: row[9] as? String,
                replacementText: row[10] as? String,
                createdAt: (row[11] as? Double) ?? 0,
                updatedAt: (row[12] as? Double) ?? 0
            )
            map[workID, default: []].append(item)
        }
        return map
    }

    private static func extractAO3WorkID(workID: String, bookKey: String?, url: String? = nil) -> String? {
        if workID.hasPrefix("ao3-work:") {
            return String(workID.dropFirst("ao3-work:".count))
        }
        if let bookKey, bookKey.hasPrefix("ao3-work:") {
            return String(bookKey.dropFirst("ao3-work:".count))
        }
        if let url, let parsed = URL(string: url),
           case .work(let id, _) = AO3LinkParser.parse(parsed) {
            return id
        }
        return nil
    }

    private static func extractPrimaryAuthor(from authorsJSON: String?) -> String? {
        guard let authorsJSON, let data = authorsJSON.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        return parsed.first?["name"] as? String
    }

    private static func normalizedTitleAuthorKey(title: String, author: String?) -> String {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedAuthor = (author ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedTitle.isEmpty else { return "" }
        return "\(normalizedTitle)|\(normalizedAuthor)"
    }
}
