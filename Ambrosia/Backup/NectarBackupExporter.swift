import AmbrosiaShared
import FlyingFox
import Foundation
import SQLite
@preconcurrency import ZIPFoundation

// MARK: - NectarBackupExporter
//
// Job 3: Exports Ambrosia books/collections into Nectar's native Backup .zip
// format (manifest.json + Accounts/OnMyMac/Subscriptions.opml + Accounts/OnMyMac/DB.sqlite3)
// so Nectar's BackupManager + BackupSQLiteImportTable can merge them additively
// with zero custom transfer protocol.

enum NectarBackupExporter {

    struct Manifest: Codable, Equatable {
        let schemaVersion: Int
        let appVersion: String
        let appBuild: String
        let exportDate: String
        let accountFolderNames: [String]
        let settingsIncluded: Bool
    }

    struct ExportCollection: Sendable {
        let id: String
        let name: String
        let feedURL: String
        let calibreIDs: [Int]
    }

    struct ExportItem: Sendable {
        let book: CalibreBook
        let ao3: AO3MetadataRecord?
        let mergedHTML: String
        let contentURL: String?
        let contentHash: String?
        let readProgress: Double?
        let lastOpenedDate: Date?
        let isStarred: Bool
        let isLoved: Bool
        let annotations: [Annotation]

        init(
            book: CalibreBook,
            ao3: AO3MetadataRecord?,
            mergedHTML: String,
            contentURL: String?,
            contentHash: String?,
            readProgress: Double?,
            lastOpenedDate: Date?,
            isStarred: Bool = false,
            isLoved: Bool = false,
            annotations: [Annotation] = []
        ) {
            self.book = book
            self.ao3 = ao3
            self.mergedHTML = mergedHTML
            self.contentURL = contentURL
            self.contentHash = contentHash
            self.readProgress = readProgress
            self.lastOpenedDate = lastOpenedDate
            self.isStarred = isStarred
            self.isLoved = isLoved
            self.annotations = annotations
        }
    }

    enum ExportError: LocalizedError {
        case compressionFailed(calibreID: Int)
        case archiveCreationFailed

        var errorDescription: String? {
            switch self {
            case .compressionFailed(let id):
                return "Failed to LZFSE-compress content for book \(id)."
            case .archiveCreationFailed:
                return "Could not create Nectar backup zip archive."
            }
        }
    }

    static let accountFolderName = "OnMyMac"

    /// Builds a Nectar-compatible `.zip` backup archive at `destinationURL`.
    @discardableResult
    static func buildArchive(
        collections: [ExportCollection],
        items: [ExportItem],
        appVersion: String = "Ambrosia",
        appBuild: String = "1",
        destinationURL: URL
    ) throws -> URL {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("nectar-export-\(UUID().uuidString)")
        let accountDir = stagingDir.appendingPathComponent("Accounts").appendingPathComponent(accountFolderName)
        try fm.createDirectory(at: accountDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        // 1. Write manifest.json
        let manifest = Manifest(
            schemaVersion: 2,
            appVersion: appVersion,
            appBuild: appBuild,
            exportDate: DateFormatters.iso8601String(),
            accountFolderNames: [accountFolderName],
            settingsIncluded: false
        )
        let manifestEncoder = JSONEncoder()
        manifestEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try manifestEncoder.encode(manifest)
        let manifestURL = stagingDir.appendingPathComponent("manifest.json")
        try manifestData.write(to: manifestURL, options: .atomic)

        // 2. Write Accounts/OnMyMac/Subscriptions.opml
        let opmlURL = accountDir.appendingPathComponent("Subscriptions.opml")
        let opmlXML = buildSubscriptionsOPML(collections: collections)
        try Data(opmlXML.utf8).write(to: opmlURL, options: .atomic)

        // 3. Build Accounts/OnMyMac/DB.sqlite3 (Nectar Schema v7)
        let dbURL = accountDir.appendingPathComponent("DB.sqlite3")
        try buildSQLiteDatabase(at: dbURL, collections: collections, items: items)

        // 4. Zip contents at archive root (manifest.json and Accounts/...)
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        let archive: Archive
        do {
            archive = try Archive(url: destinationURL, accessMode: .create, pathEncoding: nil)
        } catch {
            throw ExportError.archiveCreationFailed
        }
        try archive.addEntry(with: "manifest.json", relativeTo: stagingDir, compressionMethod: .deflate)
        try archive.addEntry(with: "Accounts/\(accountFolderName)/Subscriptions.opml", relativeTo: stagingDir, compressionMethod: .deflate)
        try archive.addEntry(with: "Accounts/\(accountFolderName)/DB.sqlite3", relativeTo: stagingDir, compressionMethod: .deflate)

        return destinationURL
    }

    static func buildSubscriptionsOPML(collections: [ExportCollection]) -> String {
        let now = DateFormatters.iso8601String()
        let outlines = collections.map { col in
            """
            <outline type="rss" text="\(xmlEscape(col.name))" title="\(xmlEscape(col.name))" xmlUrl="\(xmlEscape(col.feedURL))"/>
            """
        }.joined(separator: "\n    ")
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="2.0">
          <head>
            <title>Ambrosia Export</title>
            <dateCreated>\(now)</dateCreated>
          </head>
          <body>
            \(outlines)
          </body>
        </opml>
        """
    }

    static func nectarWorkID(book: CalibreBook, ao3: AO3MetadataRecord?) -> String {
        if let workID = ao3?.workID, !workID.isEmpty {
            return "ao3-work:\(workID)"
        }
        return "ambrosia:ambrosia-book-\(book.id)"
    }

    static func nectarBookKey(
        book: CalibreBook,
        ao3: AO3MetadataRecord?,
        ao3SeriesID: String? = nil,
        isAnthology: Bool = false,
        seriesName: String? = nil
    ) -> String {
        if let sid = ao3SeriesID, !sid.isEmpty {
            return "ao3-series:\(sid)"
        }
        if isAnthology, let name = seriesName, !name.isEmpty {
            return "calibre-series:\(name)"
        }
        if let workID = ao3?.workID, !workID.isEmpty {
            return "ao3-work:\(workID)"
        }
        return "ambrosia-book-\(book.id)"
    }

    static func compressLZFSE(_ html: String) throws -> Data {
        let raw = Data(html.utf8)
        let compressed = try (raw as NSData).compressed(using: .lzfse) as Data
        return compressed
    }

    private static func buildSQLiteDatabase(
        at url: URL,
        collections: [ExportCollection],
        items: [ExportItem]
    ) throws {
        let db = try Connection(url.path)
        try db.execute("PRAGMA journal_mode = OFF;")
        try db.execute("PRAGMA synchronous = OFF;")
        try db.execute("PRAGMA temp_store = MEMORY;")

        try db.execute("""
        CREATE TABLE works (
            workID TEXT PRIMARY KEY,
            uniqueID TEXT NOT NULL,
            title TEXT,
            url TEXT,
            externalURL TEXT,
            summary TEXT,
            datePublished REAL,
            dateModified REAL,
            authors TEXT,
            wordCount INTEGER,
            chapterCurrent INTEGER,
            chapterTotal INTEGER,
            isComplete INTEGER,
            fandoms TEXT,
            relationships TEXT,
            characters TEXT,
            ratings TEXT,
            warnings TEXT,
            categories TEXT,
            additionalTags TEXT,
            series TEXT,
            kudosCount INTEGER,
            isRestricted INTEGER,
            language TEXT,
            collections TEXT,
            isAmbrosiaItem INTEGER NOT NULL DEFAULT 1,
            bookKey TEXT NOT NULL,
            firstAddedAt REAL,
            searchRowID INTEGER,
            activeContentHash TEXT,
            activeContentSource TEXT,
            isRevisionPinned INTEGER NOT NULL DEFAULT 0,
            ambrosiaContentURL TEXT,
            ambrosiaContentHash TEXT,
            ambrosiaCalibreID INTEGER
        );
        CREATE TABLE workContent (
            workID TEXT PRIMARY KEY,
            contentBytes INTEGER NOT NULL DEFAULT 0,
            pendingUpdateBytes INTEGER NOT NULL DEFAULT 0,
            contentHTML BLOB,
            pendingUpdateContentHTML BLOB,
            chapterHashesJSON TEXT
        );
        CREATE TABLE shelfMemberships (
            feedID TEXT NOT NULL,
            workID TEXT NOT NULL,
            dateAdded REAL NOT NULL,
            sourceUniqueID TEXT,
            isAmbrosiaSource INTEGER NOT NULL DEFAULT 1,
            PRIMARY KEY (feedID, workID)
        );
        CREATE TABLE workState (
            workID TEXT PRIMARY KEY,
            read INTEGER NOT NULL DEFAULT 0,
            starred INTEGER NOT NULL DEFAULT 0,
            loved INTEGER NOT NULL DEFAULT 0,
            readAt REAL,
            starredAt REAL,
            lovedAt REAL,
            readingProgress REAL,
            scrollPosition REAL NOT NULL DEFAULT 0,
            lastOpenedAt REAL,
            updatedAt REAL
        );
        CREATE TABLE annotations (
            annotationID TEXT PRIMARY KEY,
            articleID TEXT NOT NULL,
            bookKey TEXT NOT NULL,
            rootSelector TEXT NOT NULL,
            quoteExact TEXT NOT NULL,
            quotePrefix TEXT NOT NULL DEFAULT '',
            quoteSuffix TEXT NOT NULL DEFAULT '',
            note TEXT,
            color TEXT NOT NULL DEFAULT 'yellow',
            chapterTitle TEXT,
            hasHighlight INTEGER NOT NULL DEFAULT 1,
            originalText TEXT,
            replacementText TEXT,
            startOffset INTEGER NOT NULL DEFAULT 0,
            endOffset INTEGER NOT NULL DEFAULT 0,
            createdAt REAL NOT NULL,
            updatedAt REAL NOT NULL,
            orphanedAt REAL,
            lastReanchoredAt REAL
        );
        """)

        let insertWork = try db.prepare("""
        INSERT OR REPLACE INTO works (
            workID, uniqueID, title, url, externalURL, summary,
            datePublished, dateModified, authors,
            wordCount, chapterCurrent, chapterTotal, isComplete,
            fandoms, relationships, characters, ratings, warnings, categories,
            additionalTags, series, kudosCount, isRestricted, language, collections,
            isAmbrosiaItem, bookKey, firstAddedAt, searchRowID,
            activeContentHash, activeContentSource, isRevisionPinned,
            ambrosiaContentURL, ambrosiaContentHash, ambrosiaCalibreID
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?, NULL, ?, 'ambrosia', 0, ?, ?, ?);
        """)

        let insertContent = try db.prepare("""
        INSERT OR REPLACE INTO workContent (
            workID, contentBytes, pendingUpdateBytes, contentHTML, pendingUpdateContentHTML, chapterHashesJSON
        ) VALUES (?, ?, 0, ?, NULL, NULL);
        """)

        let insertState = try db.prepare("""
        INSERT OR REPLACE INTO workState (
            workID, read, starred, loved, readAt, starredAt, lovedAt, readingProgress, scrollPosition, lastOpenedAt, updatedAt
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0.0, ?, ?);
        """)

        let insertAnnotation = try db.prepare("""
        INSERT OR REPLACE INTO annotations (
            annotationID, articleID, bookKey, quoteExact, quotePrefix, quoteSuffix,
            rootSelector, startOffset, endOffset, color, note, createdAt, updatedAt,
            orphanedAt, lastReanchoredAt, chapterTitle, hasHighlight, originalText, replacementText
        ) VALUES (?, ?, ?, ?, ?, ?, '.articleBody', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """)

        let insertMembership = try db.prepare("""
        INSERT OR IGNORE INTO shelfMemberships (
            feedID, workID, dateAdded, sourceUniqueID, isAmbrosiaSource
        ) VALUES (?, ?, ?, ?, 1);
        """)

        let now = Date().timeIntervalSince1970
        let jsonEncoder = JSONEncoder()
        func encodeJSON<T: Encodable>(_ value: T?) -> String? {
            guard let value, let data = try? jsonEncoder.encode(value) else { return nil }
            return String(data: data, encoding: .utf8)
        }

        var workIDByCalibreID: [Int: String] = [:]

        // Commit in 250-item chunks to keep memory flat.
        let chunkSize = 250
        for chunkStart in stride(from: 0, to: items.count, by: chunkSize) {
            let chunkEnd = min(chunkStart + chunkSize, items.count)
            try db.transaction {
                for idx in chunkStart..<chunkEnd {
                    let item = items[idx]
                    let workID = nectarWorkID(book: item.book, ao3: item.ao3)
                    let bookKey = nectarBookKey(book: item.book, ao3: item.ao3)
                    workIDByCalibreID[item.book.id] = workID

                    let datePub: Double? = item.ao3?.publishedDate.flatMap { FeedDateFormatter.parseFlexibleDate($0)?.timeIntervalSince1970 }
                        ?? item.book.publishedDate.flatMap { $0 > FeedDateFormatter.calibrePubdateSentinel ? $0.timeIntervalSince1970 : nil }
                    let dateMod: Double? = item.ao3?.updatedDate.flatMap { FeedDateFormatter.parseFlexibleDate($0)?.timeIntervalSince1970 }

                    let authorsJSON = encodeJSON(item.book.authors.map { ["name": $0] })
                    let buckets = AO3TagBuckets.from(tags: item.book.tags)
                    let ratings = AO3Rating.highest(among: item.book.tags).map { [$0.rawValue] }
                    let seriesPayload = item.ao3?.series.map { JSONFeedSeriesEntry(name: $0.name, index: $0.index, ao3ID: $0.ao3ID) }

                    try insertWork.run(
                        workID,
                        "ambrosia-book-\(item.book.id)",
                        item.book.displayTitle,
                        item.ao3?.storyURL ?? item.contentURL,
                        item.ao3?.storyURL != nil ? item.contentURL : nil,
                        item.book.comment,
                        datePub,
                        dateMod,
                        authorsJSON,
                        item.ao3?.wordCount ?? item.book.wordCount,
                        item.ao3?.chapterCurrent,
                        item.ao3?.chapterTotal,
                        item.ao3.map { $0.isComplete ? 1 : 0 },
                        encodeJSON(item.ao3?.fandoms),
                        encodeJSON(item.ao3?.relationships),
                        encodeJSON(item.ao3?.characters),
                        encodeJSON(ratings),
                        encodeJSON(buckets.warnings.isEmpty ? nil : buckets.warnings),
                        encodeJSON(item.ao3?.categories),
                        encodeJSON(item.ao3?.additionalTags),
                        encodeJSON(seriesPayload),
                        item.ao3?.kudosCount ?? item.book.kudos,
                        item.ao3?.isRestricted.map { $0 ? 1 : 0 },
                        item.ao3?.language,
                        encodeJSON(item.ao3?.ao3Collections),
                        bookKey,
                        now,
                        item.contentHash,
                        item.contentURL,
                        item.contentHash,
                        item.book.id
                    )

                    if !item.mergedHTML.isEmpty {
                        let compressed = try autoreleasepool {
                            try compressLZFSE(item.mergedHTML)
                        }
                        try insertContent.run(workID, compressed.count, Blob(bytes: [UInt8](compressed)))
                    }

                    let isRead = (item.readProgress ?? 0) >= 0.98 ? 1 : 0
                    let lastOpened = item.lastOpenedDate.flatMap { $0.timeIntervalSince1970 > 0 ? $0.timeIntervalSince1970 : nil }
                    let readAt: Double? = isRead == 1 ? (lastOpened ?? now) : nil
                    let starredAt: Double? = item.isStarred ? now : nil
                    let lovedAt: Double? = item.isLoved ? now : nil
                    try insertState.run(
                        workID,
                        isRead,
                        item.isStarred ? 1 : 0,
                        item.isLoved ? 1 : 0,
                        readAt,
                        starredAt,
                        lovedAt,
                        item.readProgress,
                        lastOpened,
                        lastOpened ?? now
                    )

                    for ann in item.annotations {
                        let normalizedColor = ann.colorKey.rawValue.isEmpty ? "yellow" : ann.colorKey.rawValue
                        try insertAnnotation.run(
                            ann.id.uuidString,
                            workID,
                            bookKey,
                            ann.selectedText,
                            ann.quotePrefix,
                            ann.quoteSuffix,
                            ann.startChar,
                            ann.endChar,
                            normalizedColor,
                            ann.note,
                            ann.createdDate.timeIntervalSince1970,
                            ann.updatedAt.timeIntervalSince1970,
                            ann.orphanedAt?.timeIntervalSince1970,
                            ann.lastReanchoredAt?.timeIntervalSince1970,
                            ann.chapterTitle,
                            ann.hasHighlight ? 1 : 0,
                            ann.originalText,
                            ann.replacementText
                        )
                    }
                }
            }
        }

        try db.transaction {
            for col in collections {
                for calibreID in col.calibreIDs {
                    guard let workID = workIDByCalibreID[calibreID] else { continue }
                    try insertMembership.run(col.feedURL, workID, now, "ambrosia-book-\(calibreID)")
                }
            }
        }

        try db.execute("PRAGMA journal_mode = DELETE;")
    }
}

// MARK: - LocalFeedServer LAN endpoint for Job 3

extension LocalFeedServer {

    func handleNectarBackupZip(request: HTTPRequest) async throws -> HTTPResponse {
        guard let library else {
            return HTTPResponse(statusCode: .serviceUnavailable)
        }
        let baseURL = localNetworkURLSync ?? "http://localhost:\(port)"
        let excluded = excludedCollectionIDs()
        let allCollections = ((try? await collectionStore?.collections()) ?? [])
            .filter { !excluded.contains($0.id) }

        let targetCollections: [CollectionRow]
        if let requestedID = request.query["collection"], !requestedID.isEmpty {
            guard let found = allCollections.first(where: { $0.id == requestedID }) else {
                return HTTPResponse(statusCode: .notFound)
            }
            targetCollections = [found]
        } else {
            targetCollections = allCollections
        }

        var exportCollections: [NectarBackupExporter.ExportCollection] = []
        var uniqueIDs: [Int] = []
        var seenIDs = Set<Int>()
        for col in targetCollections {
            let ids = (try? await collectionStore?.members(of: col.id)) ?? []
            let encodedID = col.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? col.id
            exportCollections.append(.init(
                id: col.id,
                name: col.name,
                feedURL: "\(baseURL)/feed/collection/\(encodedID).json?mode=summary",
                calibreIDs: ids
            ))
            for id in ids where seenIDs.insert(id).inserted {
                uniqueIDs.append(id)
            }
        }

        let pairs = await fetchFeedBooks(calibreIDs: uniqueIDs, context: "export:nectar-zip")
        let starredIDs = Set((try? await collectionStore?.members(of: SystemCollectionID.readLater)) ?? [])
        let lovedIDs = Set((try? await collectionStore?.members(of: SystemCollectionID.liked)) ?? [])
        let prefsSnapshot = await currentReaderPrefsSnapshot()
        var exportItems: [NectarBackupExporter.ExportItem] = []
        for pair in pairs {
            let html = await cachedMergedHTML(book: pair.book, library: library, prefsSnapshot: prefsSnapshot)
            let epubURL = pair.book.epubURL(libraryRoot: library.root)
            let hash = FeedContentFingerprint.compute(for: epubURL)
            let state = await metaDB?.bookState(for: pair.book.id)
            let annotations = (try? await metaDB?.annotations(for: pair.book.id)) ?? []
            exportItems.append(.init(
                book: pair.book,
                ao3: pair.ao3,
                mergedHTML: html,
                contentURL: "\(baseURL)/book/\(pair.book.id).html",
                contentHash: hash,
                readProgress: state?.totalReadPercent,
                lastOpenedDate: state?.lastOpenedDate,
                isStarred: starredIDs.contains(pair.book.id),
                isLoved: lovedIDs.contains(pair.book.id),
                annotations: annotations
            ))
        }

        let tempZip = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-nectar-backup-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: tempZip) }

        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Ambrosia"
        let appBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        try NectarBackupExporter.buildArchive(
            collections: exportCollections,
            items: exportItems,
            appVersion: "Ambrosia-\(appVersion)",
            appBuild: appBuild,
            destinationURL: tempZip
        )
        let zipData = try Data(contentsOf: tempZip)
        return HTTPResponse(
            statusCode: .ok,
            headers: [
                .contentType: "application/zip",
                HTTPHeader("Content-Disposition"): "attachment; filename=\"ambrosia-nectar-backup.zip\"",
                HTTPHeader("Content-Length"): "\(zipData.count)"
            ],
            body: zipData
        )
    }
}
