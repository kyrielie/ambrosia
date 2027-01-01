// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

protocol AnnotationStoring: Sendable {
    func annotations(for calibreID: Int, spineIndex: Int?) async throws -> [Annotation]
    func annotationCount(for calibreID: Int) async -> Int
    func insertAnnotation(_ annotation: Annotation, calibreID: Int) async throws
    func deleteAnnotation(id: UUID, calibreID: Int) async throws
}

/// Owns SQLite queries and mutations for `annotations` and collection activity,
/// running reads concurrently on `AmbrosiaMetaDBReader` and writes on `AmbrosiaMetaDB`.
struct AnnotationStore: AnnotationStoring, Sendable {
    let metaDB: AmbrosiaMetaDB

    struct ReanchorUpdate: Sendable {
        let spineIndex: Int
        let spineHref: String
        let startChar: Int
        let endChar: Int
        let quotePrefix: String
        let quoteSuffix: String
        let chapterTitle: String?
    }

    struct AnnotationDetailsUpdate: Sendable {
        let note: String?
        let colorKey: AnnotationColor
        let colorHex: String
        let hasHighlight: Bool
        let originalText: String?
        let replacementText: String?
    }

    enum AnnotationFilterType: String, CaseIterable, Identifiable, Sendable {
        case all = "All"
        case highlights = "Highlights"
        case withNotes = "With Notes"
        case textEdits = "Text Edits"
        case bookmarks = "Bookmarks"
        case orphaned = "Orphaned"

        var id: String { rawValue }
    }

    // MARK: - Async Store API

    func annotations(for calibreID: Int, spineIndex: Int? = nil) async throws -> [Annotation] {
        try await metaDB.reader.withConnection { readDB in
            try Self.fetchAnnotations(for: calibreID, spineIndex: spineIndex, on: readDB)
        }
    }

    func annotations(byIDs ids: [String]) async throws -> [String: Annotation] {
        guard !ids.isEmpty else { return [:] }
        return try await metaDB.reader.withConnection { readDB in
            try Self.fetchAnnotations(byIDs: ids, on: readDB)
        }
    }

    func annotationCount(for calibreID: Int) async -> Int {
        await metaDB.reader.withConnection { readDB in
            Self.fetchAnnotationCount(for: calibreID, on: readDB)
        }
    }

    func annotationCounts(for calibreIDs: [Int]) async -> [Int: Int] {
        guard !calibreIDs.isEmpty else { return [:] }
        return await metaDB.reader.withConnection { readDB in
            Self.fetchAnnotationCounts(for: calibreIDs, on: readDB)
        }
    }

    func insertAnnotation(_ annotation: Annotation, calibreID: Int) async throws {
        try await metaDB.inWriteTransaction { db in
            try Self.insertAnnotationRow(annotation, calibreID: calibreID, on: db)
        }
        await metaDB.notifyMutation(.annotationsDidChange)
    }

    func reanchorAnnotation(id: UUID, update: ReanchorUpdate) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.reanchorAnnotationRow(id: id, update: update, on: db)
        }
    }

    func markAnnotationOrphaned(id: UUID) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.markAnnotationOrphanedRow(id: id, on: db)
        }
    }

    func markBookAnnotationsNeedsReanchor(calibreID: Int) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.markBookAnnotationsNeedsReanchorRows(calibreID: calibreID, on: db)
        }
    }

    func updateAnnotationAnchorContext(
        id: UUID,
        spineHref: String,
        quotePrefix: String,
        quoteSuffix: String,
        chapterTitle: String?
    ) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.updateAnnotationAnchorContextRow(
                id: id,
                spineHref: spineHref,
                quotePrefix: quotePrefix,
                quoteSuffix: quoteSuffix,
                chapterTitle: chapterTitle,
                on: db
            )
        }
    }

    func updateAnnotationDetails(id: UUID, update: AnnotationDetailsUpdate) async throws {
        try await metaDB.withWriteConnection { db in
            try Self.updateAnnotationDetailsRow(id: id, update: update, on: db)
        }
        await metaDB.notifyMutation(.annotationsDidChange)
    }

    func shiftAnnotationOffsets(
        _ shifts: [(id: UUID, startChar: Int, endChar: Int, quotePrefix: String?, quoteSuffix: String?)]
    ) async throws {
        guard !shifts.isEmpty else { return }
        try await metaDB.inWriteTransaction { db in
            try Self.shiftAnnotationOffsetRows(shifts, on: db)
        }
    }

    func deleteAnnotation(id: UUID, calibreID: Int) async throws {
        try await metaDB.inWriteTransaction { db in
            try Self.deleteAnnotationRow(id: id, calibreID: calibreID, on: db)
        }
        await metaDB.notifyMutation(.annotationsDidChange)
    }

    func recentAnnotations(limit: Int = 250) async throws -> [(annotation: Annotation, calibreID: Int)] {
        try await metaDB.reader.withConnection { readDB in
            try Self.fetchRecentAnnotations(limit: limit, on: readDB)
        }
    }

    func allAnnotations() async throws -> [(annotation: Annotation, calibreID: Int)] {
        try await metaDB.reader.withConnection { readDB in
            try Self.fetchAllAnnotations(on: readDB)
        }
    }

    func searchAnnotations(
        query: String,
        scopeCalibreID: Int? = nil,
        scopeSpineIndex: Int? = nil,
        filterType: AnnotationFilterType = .all,
        colorKey: AnnotationColor? = nil
    ) async throws -> [(annotation: Annotation, calibreID: Int)] {
        try await metaDB.reader.withConnection { readDB in
            try Self.fetchSearchedAnnotations(
                query: query,
                scopeCalibreID: scopeCalibreID,
                scopeSpineIndex: scopeSpineIndex,
                filterType: filterType,
                colorKey: colorKey,
                on: readDB
            )
        }
    }

    func recentCollectionActivity(limit: Int = 250) async throws -> [CollectionActivityEntry] {
        try await metaDB.reader.withConnection { readDB in
            try Self.fetchRecentCollectionActivity(limit: limit, on: readDB)
        }
    }

    // MARK: - Direct SQL Operations

    static func fetchAnnotations(
        for calibreID: Int,
        spineIndex: Int? = nil,
        on db: Connection
    ) throws -> [Annotation] {
        let iso = ISO8601DateFormatter()
        let sql: String
        let args: [Binding?]
        if let spineIndex {
            sql = """
            SELECT \(AmbrosiaMetaDB.annotationSelectColumns)
            FROM annotations
            WHERE calibre_id = ? AND spine_index = ?
            ORDER BY start_char, id
            """
            args = [calibreID, spineIndex]
        } else {
            sql = """
            SELECT \(AmbrosiaMetaDB.annotationSelectColumns)
            FROM annotations
            WHERE calibre_id = ?
            ORDER BY spine_index, start_char, id
            """
            args = [calibreID]
        }
        return try db.prepareRows(sql, args).compactMap {
            AmbrosiaMetaDB.decodeAnnotationRow($0, iso: iso)?.annotation
        }
    }

    static func fetchAnnotations(byIDs ids: [String], on db: Connection) throws -> [String: Annotation] {
        guard !ids.isEmpty else { return [:] }
        let iso = ISO8601DateFormatter()
        var result: [String: Annotation] = [:]
        for start in stride(from: 0, to: ids.count, by: 500) {
            let chunk = Array(ids[start..<min(start + 500, ids.count)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let sql = """
            SELECT \(AmbrosiaMetaDB.annotationSelectColumns)
            FROM annotations
            WHERE id IN (\(placeholders))
            """
            let args: [Binding?] = chunk.map { $0 as Binding? }
            for row in try db.prepareRows(sql, args) {
                if let decoded = AmbrosiaMetaDB.decodeAnnotationRow(row, iso: iso) {
                    result[decoded.annotation.id.uuidString] = decoded.annotation
                }
            }
        }
        return result
    }

    static func fetchAnnotationCount(for calibreID: Int, on db: Connection) -> Int {
        let count = try? db.scalar(
            "SELECT COUNT(*) FROM annotations WHERE calibre_id = ?",
            calibreID
        ) as? Int64
        return Int(count ?? 0)
    }

    static func fetchAnnotationCounts(for calibreIDs: [Int], on db: Connection) -> [Int: Int] {
        guard !calibreIDs.isEmpty else { return [:] }
        var counts: [Int: Int] = [:]
        for start in stride(from: 0, to: calibreIDs.count, by: 900) {
            let chunk = Array(calibreIDs[start..<min(start + 900, calibreIDs.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let sql = """
            SELECT calibre_id, COUNT(*)
            FROM annotations
            WHERE calibre_id IN (\(placeholders))
            GROUP BY calibre_id
            """
            let args: [Binding?] = chunk.map { $0 as Binding? }
            guard let rows = try? db.prepareRows(sql, args) else { continue }
            for row in rows {
                if let cid = row.int(at: 0), let count = row.int(at: 1), count > 0 {
                    counts[cid] = count
                }
            }
        }
        return counts
    }

    static func insertAnnotationRow(
        _ annotation: Annotation,
        calibreID: Int,
        on db: Connection
    ) throws {
        let iso = ISO8601DateFormatter()
        let effectiveHasHighlight = (annotation.hasHighlight || annotation.originalText == nil) ? 1 : 0
        try db.run(
            """
            INSERT OR REPLACE INTO annotations (
                id, calibre_id, spine_index, start_char, end_char, selected_text,
                note, color_hex, color_key, created_at,
                spine_href, quote_prefix, quote_suffix, chapter_title,
                needs_reanchor, last_reanchored_at, orphaned_at,
                has_highlight, original_text, replacement_text, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                annotation.id.uuidString,
                calibreID,
                annotation.spineIndex,
                annotation.startChar,
                annotation.endChar,
                annotation.selectedText,
                annotation.note,
                annotation.colorHex,
                annotation.colorKey.rawValue,
                iso.string(from: annotation.createdDate),
                annotation.spineHref,
                annotation.quotePrefix,
                annotation.quoteSuffix,
                annotation.chapterTitle,
                annotation.needsReanchor ? 1 : 0,
                annotation.lastReanchoredAt.map { iso.string(from: $0) },
                annotation.orphanedAt.map { iso.string(from: $0) },
                effectiveHasHighlight,
                annotation.originalText,
                annotation.replacementText,
                iso.string(from: annotation.updatedAt)
            ]
        )
        try db.run(
            "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
            [SystemCollectionID.hasAnnotations, calibreID, iso.string(from: Date())]
        )
        let annPayload: [String: Any] = [
            "selected_text": String(annotation.selectedText.prefix(200)),
            "note": String((annotation.note ?? "").prefix(120)),
            "color_key": annotation.colorKey.rawValue,
            "spine_index": annotation.spineIndex,
            "is_point": annotation.isPointAnnotation
        ]
        if let data = try? JSONSerialization.data(withJSONObject: annPayload, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            try db.run(
                """
                INSERT INTO activity_events (kind, occurred_at, calibre_id, entity_id, payload_json)
                VALUES (?, ?, ?, ?, ?)
                """,
                [
                    ActivityEventKind.annotation.rawValue,
                    annotation.createdDate.timeIntervalSince1970,
                    calibreID,
                    annotation.id.uuidString,
                    json
                ]
            )
        }
    }

    static func reanchorAnnotationRow(id: UUID, update: ReanchorUpdate, on db: Connection) throws {
        let now = Date.ISO8601FormatStyle().format(Date())
        try db.run(
            """
            UPDATE annotations
            SET spine_index = ?, spine_href = ?, start_char = ?, end_char = ?,
                quote_prefix = ?, quote_suffix = ?, chapter_title = COALESCE(?, chapter_title),
                needs_reanchor = 0, last_reanchored_at = ?, orphaned_at = NULL, updated_at = ?
            WHERE id = ?
            """,
            [
                update.spineIndex, update.spineHref, update.startChar, update.endChar,
                update.quotePrefix, update.quoteSuffix, update.chapterTitle,
                now, now, id.uuidString
            ]
        )
    }

    static func markAnnotationOrphanedRow(id: UUID, on db: Connection) throws {
        let now = Date.ISO8601FormatStyle().format(Date())
        try db.run(
            "UPDATE annotations SET orphaned_at = COALESCE(orphaned_at, ?), needs_reanchor = 0 WHERE id = ?",
            [now, id.uuidString]
        )
    }

    static func markBookAnnotationsNeedsReanchorRows(calibreID: Int, on db: Connection) throws {
        try db.run("UPDATE annotations SET needs_reanchor = 1 WHERE calibre_id = ?", [calibreID])
    }

    // swiftlint:disable:next function_parameter_count
    static func updateAnnotationAnchorContextRow(
        id: UUID,
        spineHref: String,
        quotePrefix: String,
        quoteSuffix: String,
        chapterTitle: String?,
        on db: Connection
    ) throws {
        try db.run(
            """
            UPDATE annotations
            SET spine_href = ?, quote_prefix = ?, quote_suffix = ?,
                chapter_title = COALESCE(?, chapter_title)
            WHERE id = ?
            """,
            [spineHref, quotePrefix, quoteSuffix, chapterTitle, id.uuidString]
        )
    }

    static func updateAnnotationDetailsRow(
        id: UUID,
        update: AnnotationDetailsUpdate,
        on db: Connection
    ) throws {
        let now = Date.ISO8601FormatStyle().format(Date())
        let effectiveHasHighlight = (update.hasHighlight || update.originalText == nil) ? 1 : 0
        try db.run(
            """
            UPDATE annotations
            SET note = ?, color_key = ?, color_hex = ?,
                has_highlight = ?, original_text = ?, replacement_text = ?, updated_at = ?
            WHERE id = ?
            """,
            [
                update.note, update.colorKey.rawValue, update.colorHex,
                effectiveHasHighlight, update.originalText, update.replacementText, now, id.uuidString
            ]
        )
    }

    static func shiftAnnotationOffsetRows(
        _ shifts: [(id: UUID, startChar: Int, endChar: Int, quotePrefix: String?, quoteSuffix: String?)],
        on db: Connection
    ) throws {
        let now = Date.ISO8601FormatStyle().format(Date())
        for shift in shifts {
            try db.run(
                """
                UPDATE annotations
                SET start_char = ?, end_char = ?,
                    quote_prefix = COALESCE(?, quote_prefix),
                    quote_suffix = COALESCE(?, quote_suffix),
                    updated_at = ?
                WHERE id = ?
                """,
                [
                    shift.startChar, shift.endChar,
                    shift.quotePrefix, shift.quoteSuffix,
                    now, shift.id.uuidString
                ]
            )
        }
    }

    static func deleteAnnotationRow(id: UUID, calibreID: Int, on db: Connection) throws {
        try db.run("DELETE FROM annotations WHERE id = ?", [id.uuidString])
        let count = try db.scalar("SELECT COUNT(*) FROM annotations WHERE calibre_id = ?", [calibreID])
        let remaining = (count as? Int64).map(Int.init) ?? (count as? Int) ?? 0
        if remaining == 0 {
            try db.run(
                "DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                [SystemCollectionID.hasAnnotations, calibreID]
            )
        }
    }

    static func fetchRecentAnnotations(
        limit: Int = 250,
        on db: Connection
    ) throws -> [(annotation: Annotation, calibreID: Int)] {
        let iso = ISO8601DateFormatter()
        let rows = try db.prepareRows(
            """
            SELECT \(AmbrosiaMetaDB.annotationSelectColumns)
            FROM annotations
            ORDER BY created_at DESC, rowid DESC
            LIMIT ?
            """,
            [limit as Binding?]
        )
        return rows.compactMap { AmbrosiaMetaDB.decodeAnnotationRow($0, iso: iso) }
    }

    static func fetchAllAnnotations(
        on db: Connection
    ) throws -> [(annotation: Annotation, calibreID: Int)] {
        let iso = ISO8601DateFormatter()
        let rows = try db.prepareRows(
            """
            SELECT \(AmbrosiaMetaDB.annotationSelectColumns)
            FROM annotations
            ORDER BY created_at DESC, rowid DESC
            """
        )
        return rows.compactMap { AmbrosiaMetaDB.decodeAnnotationRow($0, iso: iso) }
    }

    static func fetchSearchedAnnotations(
        query: String,
        scopeCalibreID: Int? = nil,
        scopeSpineIndex: Int? = nil,
        filterType: AnnotationFilterType = .all,
        colorKey: AnnotationColor? = nil,
        on db: Connection
    ) throws -> [(annotation: Annotation, calibreID: Int)] {
        let iso = ISO8601DateFormatter()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var conditions: [String] = []
        var args: [Binding?] = []

        let fromClause: String
        let ftsTokens = trimmed
            .split(whereSeparator: { $0.isWhitespace })
            .compactMap { token -> String? in
                let cleaned = token.replacingOccurrences(of: "\"", with: "")
                guard !cleaned.isEmpty else { return nil }
                return "\"\(cleaned)\"*"
            }
            .joined(separator: " ")
        if !ftsTokens.isEmpty {
            fromClause = "FROM annotations a JOIN annotations_fts ON a.rowid = annotations_fts.rowid"
            conditions.append("annotations_fts MATCH ?")
            args.append(ftsTokens)
        } else {
            fromClause = "FROM annotations a"
        }

        if let calibreID = scopeCalibreID {
            conditions.append("a.calibre_id = ?")
            args.append(calibreID)
        }
        if let spineIndex = scopeSpineIndex {
            conditions.append("a.spine_index = ?")
            args.append(spineIndex)
        }
        switch filterType {
        case .all:
            break
        case .highlights:
            conditions.append("a.has_highlight = 1 AND a.start_char != a.end_char")
        case .withNotes:
            conditions.append("a.note IS NOT NULL AND TRIM(a.note) != ''")
        case .textEdits:
            conditions.append("a.original_text IS NOT NULL")
        case .bookmarks:
            conditions.append("a.start_char = a.end_char")
        case .orphaned:
            conditions.append("a.orphaned_at IS NOT NULL")
        }
        if let colorKey {
            conditions.append("a.color_key = ?")
            args.append(colorKey.rawValue)
        }

        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let columns = AmbrosiaMetaDB.annotationSelectColumns
            .split(separator: ",")
            .map { "a." + $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: ", ")

        let sql = """
        SELECT \(columns)
        \(fromClause)
        \(whereClause)
        ORDER BY a.updated_at DESC, a.created_at DESC, a.rowid DESC
        """
        return try db.prepareRows(sql, args).compactMap { AmbrosiaMetaDB.decodeAnnotationRow($0, iso: iso) }
    }

    static func fetchRecentCollectionActivity(
        limit: Int = 250,
        on db: Connection
    ) throws -> [CollectionActivityEntry] {
        let iso = ISO8601DateFormatter()
        let rows = try db.prepareRows(
            """
            SELECT cm.collection_id, c.name, c.kind, c.is_system, cm.calibre_id, cm.added_at
            FROM collection_members cm
            JOIN collections c ON c.id = cm.collection_id
            WHERE cm.collection_id NOT IN (
                '00000000-0000-0000-0000-000000000007',
                '00000000-0000-0000-0000-000000000005'
            )
            ORDER BY cm.added_at DESC, cm.rowid DESC
            LIMIT ?
            """,
            [limit as Binding?]
        )
        return rows.compactMap { row in
            guard let collectionID = row[metaSafe: 0] as? String,
                  let name         = row[metaSafe: 1] as? String,
                  let kind         = row[metaSafe: 2] as? String,
                  let calibreID    = row.int(at: 4),
                  let dateStr      = row[metaSafe: 5] as? String,
                  let date         = iso.date(from: dateStr)
            else { return nil }

            let isSystem: Bool
            if let systemFlag64 = row[metaSafe: 3] as? Int64 {
                isSystem = systemFlag64 != 0
            } else if let systemFlag = row[metaSafe: 3] as? Int {
                isSystem = systemFlag != 0
            } else {
                isSystem = false
            }

            return CollectionActivityEntry(
                id: "\(collectionID)-\(calibreID)",
                collectionID: collectionID,
                collectionName: name,
                kind: kind,
                calibreID: calibreID,
                addedAt: date,
                isSystem: isSystem
            )
        }
    }
}

extension AmbrosiaMetaDB {
    nonisolated var annotationStore: AnnotationStore { AnnotationStore(metaDB: self) }
}
