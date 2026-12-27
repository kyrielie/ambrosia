import Foundation
import SQLite
import ZIPFoundation

// MARK: - NectarBackupImporter
//
// Reads a Nectar Backup .zip archive (manifest.json + Accounts/*/DB.sqlite3)
// so Ambrosia can back-import updated AO3 metadata, reading state, annotations,
// and newly fetched chapters with deterministic 3-tier matching.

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
        let title: String
        let primaryAuthor: String?
        let wordCount: Int?
        let chapterCurrent: Int?
        let chapterTotal: Int?
        let isComplete: Bool?
        let commentCount: Int?
        let kudosCount: Int?
        let bookmarkCount: Int?
        let hitCount: Int?
        let isRestricted: Bool?
        let readingProgress: Double?
        let isRead: Bool
        let isStarred: Bool
        let isLoved: Bool
        let lastOpenedAt: Double?
        let decompressedHTML: String?
        let annotations: [ImportedAnnotation]
    }

    enum MatchConfidence: Sendable, Equatable {
        case exactCalibreID(Int)
        case exactAO3WorkID(Int)
        case titleAuthorCandidate(Int)
        case unmatched
    }

    struct MatchResult: Sendable, Equatable {
        let imported: ImportedWork
        let confidence: MatchConfidence

        var requiresUserConfirmation: Bool {
            if case .titleAuthorCandidate = confidence { return true }
            return false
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

    static func inspectBackup(zipURL: URL) throws -> [ImportedWork] {
        guard let archive = try? Archive(url: zipURL, accessMode: .read) else {
            throw ImportError.archiveOpenFailed
        }
        guard let dbEntry = archive.first(where: { $0.path.hasPrefix("Accounts/") && $0.path.hasSuffix("/DB.sqlite3") }) else {
            throw ImportError.missingDatabase
        }

        let tempDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("nectar-import-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: tempDB) }
        _ = try archive.extract(dbEntry, to: tempDB)

        let db = try Connection(tempDB.path, readonly: true)
        let annotationsByWork = readAnnotations(from: db)
        let contentByWork = readWorkContent(from: db)
        let stateByWork = readWorkState(from: db)
        let columns = existingColumns(in: db, table: "works")
        let hasCalibreID = columns.contains("ambrosiaCalibreID")
        let hasCommentCount = columns.contains("commentCount")
        let hasBookmarkCount = columns.contains("bookmarkCount")
        let hasHitCount = columns.contains("hitCount")
        let hasIsRestricted = columns.contains("isRestricted")

        let query = """
        SELECT workID, title, authors, wordCount, chapterCurrent, chapterTotal, isComplete, kudosCount, bookKey,
               \(hasCalibreID ? "ambrosiaCalibreID" : "NULL"),
               \(hasCommentCount ? "commentCount" : "NULL"),
               \(hasBookmarkCount ? "bookmarkCount" : "NULL"),
               \(hasHitCount ? "hitCount" : "NULL"),
               \(hasIsRestricted ? "isRestricted" : "NULL")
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

            let ao3WorkID = extractAO3WorkID(workID: workID, bookKey: bookKey)
            let primaryAuthor = extractPrimaryAuthor(from: authorsJSON)
            let state = stateByWork[workID]

            results.append(ImportedWork(
                workID: workID,
                ambrosiaCalibreID: calibreID,
                ao3WorkID: ao3WorkID,
                title: title,
                primaryAuthor: primaryAuthor,
                wordCount: wordCount,
                chapterCurrent: chapterCurrent,
                chapterTotal: chapterTotal,
                isComplete: isComplete,
                commentCount: commentCount,
                kudosCount: kudosCount,
                bookmarkCount: bookmarkCount,
                hitCount: hitCount,
                isRestricted: isRestricted,
                readingProgress: state?.readingProgress,
                isRead: state?.isRead ?? false,
                isStarred: state?.isStarred ?? false,
                isLoved: state?.isLoved ?? false,
                lastOpenedAt: state?.lastOpenedAt,
                decompressedHTML: contentByWork[workID],
                annotations: annotationsByWork[workID] ?? []
            ))
        }
        return results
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

    // MARK: - Private helpers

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
                map[workID] = text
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

    private static func extractAO3WorkID(workID: String, bookKey: String?) -> String? {
        if workID.hasPrefix("ao3-work:") {
            return String(workID.dropFirst("ao3-work:".count))
        }
        if let bookKey, bookKey.hasPrefix("ao3-work:") {
            return String(bookKey.dropFirst("ao3-work:".count))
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
