import Foundation
import SQLite

struct CollectionRow: Identifiable, Equatable {
    var id: String
    var name: String
    var kind: String
    var isSystem: Bool
    var createdAt: String
    var sortOrder: Int
}

actor CollectionStore {
    private let db: AmbrosiaMetaDB

    init(db: AmbrosiaMetaDB) {
        self.db = db
    }

    private static func makeCollectionEventPayload(
        db: isolated AmbrosiaMetaDB,
        collectionID: String
    ) throws -> String? {
        let row = try db.prepare(
            "SELECT name, is_system FROM collections WHERE id = ? LIMIT 1",
            [collectionID]
        ).first
        let name = (row?[metaSafe: 0] as? String) ?? collectionID
        let isSystem = (row?.int(at: 1) ?? 0) != 0
        let payload: [String: Any] = [
            "collection_id": collectionID,
            "collection_name": name,
            "is_system": isSystem
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return json
    }

    private static func recordCollectionEvent(
        db: isolated AmbrosiaMetaDB,
        kind: ActivityEventKind,
        collectionID: String,
        calibreID: Int,
        cachedPayloadJSON: String? = nil
    ) throws {
        guard let json = try cachedPayloadJSON ?? makeCollectionEventPayload(db: db, collectionID: collectionID) else {
            return
        }
        _ = try db.recordActivityEvent(
            kind: kind,
            calibreID: calibreID,
            entityID: collectionID,
            payloadJSON: json
        )
    }

    func skip(calibreIDs: [Int]) async throws {
        guard !calibreIDs.isEmpty else { return }
        let now = Date.ISO8601FormatStyle().format(Date())
        try await db.transaction { db in
            for calibreID in calibreIDs {
                try db.run("INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                           [SystemCollectionID.skipped, calibreID, now])
                try Self.removeWorkFromFlaggedCollection(db: db,
                                                        collectionID: SystemCollectionID.readLater,
                                                        calibreID: calibreID)
            }
        }
    }

    func createCollection(name: String, calibreIDs: [Int] = []) async throws -> CollectionRow {
        let id = UUID().uuidString
        let order = try await nextSortOrder()
        let now = Date.ISO8601FormatStyle().format(Date())
        try await db.transaction { db in
            try db.run(
                """
                INSERT INTO collections (id, name, kind, is_system, created_at, sort_order)
                VALUES (?, ?, 'manual', 0, ?, ?)
                """,
                [id, name, now, order]
            )
            let eventPayload = calibreIDs.isEmpty ? nil : try Self.makeCollectionEventPayload(db: db, collectionID: id)
            for calibreID in calibreIDs {
                try db.run(
                    "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                    [id, calibreID, now]
                )
                if db.db.changes > 0 {
                    try Self.recordCollectionEvent(
                        db: db,
                        kind: .collectionAdd,
                        collectionID: id,
                        calibreID: calibreID,
                        cachedPayloadJSON: eventPayload
                    )
                }
            }
        }
        return CollectionRow(id: id, name: name, kind: "manual", isSystem: false, createdAt: now, sortOrder: order)
    }

    func renameCollection(id: String, name: String) async throws {
        try await db.run(
            "UPDATE collections SET name = ? WHERE id = ? AND is_system = 0",
            [name, id]
        )
    }

    func deleteCollection(id: String) async throws {
        try await db.transaction { db in
            let isCustom = ((try? db.scalar(
                "SELECT 1 FROM collections WHERE id = ? AND is_system = 0 LIMIT 1", [id]
            )) as? Int64) != nil
            guard isCustom else { return }
            try db.run("DELETE FROM collection_members WHERE collection_id = ?", [id])
            try db.run("DELETE FROM collections WHERE id = ? AND is_system = 0", [id])
        }
        await db.invalidateSeriesFlagsCache()
    }

    func remove(calibreID: Int, from collectionID: String) async throws {
        try await db.transaction { db in
            try db.run(
                "DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                [collectionID, calibreID]
            )
            if db.db.changes > 0 {
                try Self.recordCollectionEvent(
                    db: db,
                    kind: .collectionRemove,
                    collectionID: collectionID,
                    calibreID: calibreID
                )
            }
        }
    }

    func bulkRemove(calibreIDs: [Int], from collectionID: String) async throws {
        guard !calibreIDs.isEmpty else { return }
        try await db.transaction { db in
            let eventPayload = try Self.makeCollectionEventPayload(db: db, collectionID: collectionID)
            for id in calibreIDs {
                try db.run(
                    "DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                    [collectionID, id]
                )
                if db.db.changes > 0 {
                    try Self.recordCollectionEvent(
                        db: db,
                        kind: .collectionRemove,
                        collectionID: collectionID,
                        calibreID: id,
                        cachedPayloadJSON: eventPayload
                    )
                }
            }
        }
    }

    func toggle(calibreID: Int, in collectionID: String) async throws {
        if try await isMember(calibreID: calibreID, of: collectionID) {
            try await remove(calibreID: calibreID, from: collectionID)
        } else {
            try await bulkAdd(calibreIDs: [calibreID], to: collectionID)
        }
    }

    func toggleLiked(calibreID: Int) async throws {
        try await toggle(calibreID: calibreID, in: SystemCollectionID.liked)
    }

    func setLiked(calibreIDs: [Int], liked: Bool) async throws {
        if liked {
            try await bulkAdd(calibreIDs: calibreIDs, to: SystemCollectionID.liked)
        } else {
            try await bulkRemove(calibreIDs: calibreIDs, from: SystemCollectionID.liked)
        }
    }

    func setLiked(states: [Int: Bool]) async throws {
        try await setMembershipStates(states, in: SystemCollectionID.liked)
    }

    func setReadLater(calibreIDs: [Int], inReadLater: Bool) async throws {
        if inReadLater {
            try await bulkAdd(calibreIDs: calibreIDs, to: SystemCollectionID.readLater)
        } else {
            try await bulkRemove(calibreIDs: calibreIDs, from: SystemCollectionID.readLater)
        }
    }

    func setReadLater(states: [Int: Bool]) async throws {
        try await setMembershipStates(states, in: SystemCollectionID.readLater)
    }

    @discardableResult
    func setWorkFlags(collectionID: String, desired: [Int: Bool]) async throws -> MembershipDelta {
        let IDs = Array(desired.keys)
        guard !IDs.isEmpty else { return MembershipDelta(current: [], computed: []) }
        let before = try await effectiveMembers(collectionID: collectionID, IDs: IDs)
        let desiredIDs = Set(desired.compactMap { $0.value ? $0.key : nil })
        if try await db.hasSeriesFlags() == false {
            let states = Dictionary(uniqueKeysWithValues: desired.map { ($0.key, $0.value) })
            try await setMembershipStates(states, in: collectionID)
        } else {
            let now = Date.ISO8601FormatStyle().format(Date())
            try await db.transaction { db in
                let eventPayload = try Self.makeCollectionEventPayload(db: db, collectionID: collectionID)
                for (calibreID, shouldBeMember) in desired {
                    let currentlyMember = before.contains(calibreID)
                    guard currentlyMember != shouldBeMember else { continue }
                    if shouldBeMember {
                        try db.run(
                            "DELETE FROM series_collection_exclusions WHERE collection_id = ? AND calibre_id = ?",
                            [collectionID, calibreID]
                        )
                        try db.run("INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                                   [collectionID, calibreID, now])
                        if db.db.changes > 0 {
                            try Self.recordCollectionEvent(
                                db: db,
                                kind: .collectionAdd,
                                collectionID: collectionID,
                                calibreID: calibreID,
                                cachedPayloadJSON: eventPayload
                            )
                        }
                    } else {
                        try Self.removeWorkFromFlaggedCollection(db: db, collectionID: collectionID, calibreID: calibreID)
                        try Self.recordCollectionEvent(
                            db: db,
                            kind: .collectionRemove,
                            collectionID: collectionID,
                            calibreID: calibreID,
                            cachedPayloadJSON: eventPayload
                        )
                    }
                }
            }
        }
        let after = try await effectiveMembers(collectionID: collectionID, IDs: IDs)
        _ = desiredIDs
        return MembershipDelta(current: before, computed: after)
    }

    func seriesFlagSnapshot(collectionID: String) async throws -> [Int: SeriesCollectionFlag] {
        let rows = try await db.prepare("""
            SELECT f.series_id, s.name, m.calibre_id, x.calibre_id
            FROM series_collection_members f
            JOIN series s ON s.series_id = f.series_id
            LEFT JOIN series_cache m ON m.series_id = f.series_id
            LEFT JOIN series_collection_exclusions x
              ON x.collection_id = f.collection_id AND x.series_id = f.series_id
             AND x.calibre_id = m.calibre_id
            WHERE f.collection_id = ?
            ORDER BY f.series_id, x.calibre_id
            """, [collectionID])
        var members: [Int: Set<Int>] = [:]
        var exclusions: [Int: Set<Int>] = [:]
        var names: [Int: String] = [:]
        for row in rows {
            guard let seriesID = (row[safe: 0] as? Int64).map(Int.init) ?? (row[safe: 0] as? Int) else { continue }
            let seriesName = row[safe: 1] as? String ?? ""
            if let memberID = (row[safe: 2] as? Int64).map(Int.init) ?? (row[safe: 2] as? Int) {
                members[seriesID, default: []].insert(memberID)
            }
            exclusions[seriesID, default: []].formUnion(
                [(row[safe: 3] as? Int64).map(Int.init) ?? (row[safe: 3] as? Int)].compactMap { $0 }
            )
            names[seriesID] = seriesName
        }
        return Dictionary(uniqueKeysWithValues: exclusions.map { entry in
            let id = entry.key
            return (id, SeriesCollectionFlag(seriesID: id, seriesName: names[id] ?? "",
                                             memberIDs: members[id] ?? [], exclusions: entry.value))
        })
    }

    @discardableResult
    func applySeriesActions(collectionID: String, seriesID: Int, actions: [SeriesPressAction]) async throws -> MembershipDelta {
        guard !actions.isEmpty else { return MembershipDelta(current: [], computed: []) }
        var affectedIDs = Set<Int>()
        for action in actions {
            switch action {
            case .clearExclusions, .clearFlag, .setFlag:
                let rows = try await db.prepare("SELECT calibre_id FROM series_cache WHERE series_id = ?", [seriesID])
                affectedIDs.formUnion(rows.compactMap { ($0[safe: 0] as? Int64).map(Int.init) ?? ($0[safe: 0] as? Int) })
            case .clearExplicit(let ids): affectedIDs.formUnion(ids)
            }
        }
        let before = try await effectiveMembers(collectionID: collectionID, IDs: Array(affectedIDs))
        try await db.transaction { db in
            for action in actions {
                switch action {
                case .clearExclusions:
                    try db.run("DELETE FROM series_collection_exclusions WHERE collection_id = ? AND series_id = ?", [collectionID, seriesID])
                case .clearFlag:
                    try db.run("DELETE FROM series_collection_members WHERE collection_id = ? AND series_id = ?", [collectionID, seriesID])
                case .clearExplicit(let ids):
                    for id in ids {
                        try db.run("DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?", [collectionID, id])
                    }
                case .setFlag:
                    let query = """
                        SELECT COUNT(*) FROM series
                        WHERE series_id = ? AND (ao3_series_id IS NOT NULL OR calibre_series_id IS NOT NULL)
                        """
                    let eligible = (try db.scalar(query, [seriesID]) as? Int64) ?? 0
                    guard eligible > 0 else {
                        throw NSError(domain: "CollectionStore", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: "Name-only series cannot be flagged"])
                    }
                    try db.run("INSERT OR IGNORE INTO series_collection_members (collection_id, series_id, added_at) VALUES (?, ?, ?)",
                               [collectionID, seriesID, Date.ISO8601FormatStyle().format(Date())])
                }
            }
        }
        await db.invalidateSeriesFlagsCache()
        let after = try await effectiveMembers(collectionID: collectionID, IDs: Array(affectedIDs))
        return MembershipDelta(current: before, computed: after)
    }

    private func setMembershipStates(_ states: [Int: Bool], in collectionID: String) async throws {
        let adding = states.compactMap { $0.value ? $0.key : nil }.sorted()
        let removing = states.compactMap { $0.value ? nil : $0.key }.sorted()
        guard !adding.isEmpty || !removing.isEmpty else { return }
        let addedAt = Date.ISO8601FormatStyle().format(Date())
        try await db.transaction { db in
            let eventPayload = try Self.makeCollectionEventPayload(db: db, collectionID: collectionID)
            for calibreID in removing {
                try db.run(
                    "DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                    [collectionID, calibreID]
                )
                if db.db.changes > 0 {
                    try Self.recordCollectionEvent(
                        db: db,
                        kind: .collectionRemove,
                        collectionID: collectionID,
                        calibreID: calibreID,
                        cachedPayloadJSON: eventPayload
                    )
                }
            }
            for calibreID in adding {
                try db.run(
                    "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                    [collectionID, calibreID, addedAt]
                )
                if db.db.changes > 0 {
                    try Self.recordCollectionEvent(
                        db: db,
                        kind: .collectionAdd,
                        collectionID: collectionID,
                        calibreID: calibreID,
                        cachedPayloadJSON: eventPayload
                    )
                }
            }
        }
    }

    func bulkAdd(calibreIDs: [Int], to collectionID: String) async throws {
        guard !calibreIDs.isEmpty else { return }
        let now = Date.ISO8601FormatStyle().format(Date())
        try await db.transaction { db in
            let eventPayload = try Self.makeCollectionEventPayload(db: db, collectionID: collectionID)
            for id in calibreIDs {
                try db.run(
                    "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                    [collectionID, id, now]
                )
                if db.db.changes > 0 {
                    try Self.recordCollectionEvent(
                        db: db,
                        kind: .collectionAdd,
                        collectionID: collectionID,
                        calibreID: id,
                        cachedPayloadJSON: eventPayload
                    )
                }
            }
        }
    }

    func replaceMembers(of collectionID: String, with calibreIDs: Set<Int>) async throws {
        let sortedIDs = Array(calibreIDs).sorted()
        let now = Date.ISO8601FormatStyle().format(Date())
        try await db.transaction { db in
            try db.run(
                "DELETE FROM collection_members WHERE collection_id = ?",
                [collectionID]
            )
            for id in sortedIDs {
                try db.run(
                    "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                    [collectionID, id, now]
                )
            }
        }
    }

    /// Applies a membership change as removals plus additions in one
    /// transaction, leaving every other row (and its `added_at`) untouched.
    /// Use instead of `replaceMembers` when the caller already knows the
    /// difference, so an unchanged 40k-row collection is not deleted and
    /// re-inserted. A no-op delta does not open a transaction.
    func applyMemberDelta(of collectionID: String, adding: [Int], removing: [Int]) async throws {
        guard !adding.isEmpty || !removing.isEmpty else { return }
        let now = Date.ISO8601FormatStyle().format(Date())
        try await db.transaction { db in
            for id in removing {
                try db.run(
                    "DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                    [collectionID, id]
                )
            }
            for id in adding {
                try db.run(
                    "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                    [collectionID, id, now]
                )
            }
        }
    }

    @discardableResult
    func syncAutomatedCollection(collectionID: String, calibreID: Int, shouldBeMember: Bool) async throws -> Bool {
        let wasMember = (try? await db.scalar(
            "SELECT 1 FROM collection_members WHERE collection_id = ? AND calibre_id = ? LIMIT 1",
            [collectionID, calibreID]
        ) as? Int64) != nil
        guard wasMember != shouldBeMember else { return false }
        try await db.transaction { db in
            if shouldBeMember {
                try db.run(
                    "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                    [collectionID, calibreID, Date.ISO8601FormatStyle().format(Date())]
                )
                if db.db.changes > 0 {
                    try Self.recordCollectionEvent(
                        db: db,
                        kind: .collectionAdd,
                        collectionID: collectionID,
                        calibreID: calibreID
                    )
                }
            } else {
                try db.run(
                    "DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                    [collectionID, calibreID]
                )
                if db.db.changes > 0 {
                    try Self.recordCollectionEvent(
                        db: db,
                        kind: .collectionRemove,
                        collectionID: collectionID,
                        calibreID: calibreID
                    )
                }
            }
        }
        return true
    }

    func syncReadingCollections(calibreIDs: [Int], isFinished: Bool) async throws {
        guard !calibreIDs.isEmpty else { return }
        let now = Date.ISO8601FormatStyle().format(Date())
        try await db.transaction { db in
            let finishedPayload = try Self.makeCollectionEventPayload(
                db: db,
                collectionID: SystemCollectionID.finished
            )
            let inProgressPayload = try Self.makeCollectionEventPayload(
                db: db,
                collectionID: SystemCollectionID.inProgress
            )
            for calibreID in calibreIDs {
                if isFinished {
                    try db.run(
                        "INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)",
                        [SystemCollectionID.finished, calibreID, now]
                    )
                    if db.db.changes > 0 {
                        try Self.recordCollectionEvent(
                            db: db,
                            kind: .collectionAdd,
                            collectionID: SystemCollectionID.finished,
                            calibreID: calibreID,
                            cachedPayloadJSON: finishedPayload
                        )
                    }
                } else {
                    try db.run(
                        "DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                        [SystemCollectionID.finished, calibreID]
                    )
                    if db.db.changes > 0 {
                        try Self.recordCollectionEvent(
                            db: db,
                            kind: .collectionRemove,
                            collectionID: SystemCollectionID.finished,
                            calibreID: calibreID,
                            cachedPayloadJSON: finishedPayload
                        )
                    }
                }
                try db.run(
                    "DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                    [SystemCollectionID.inProgress, calibreID]
                )
                if db.db.changes > 0 {
                    try Self.recordCollectionEvent(
                        db: db,
                        kind: .collectionRemove,
                        collectionID: SystemCollectionID.inProgress,
                        calibreID: calibreID,
                        cachedPayloadJSON: inProgressPayload
                    )
                }
            }
        }
    }

    func members(of collectionID: String) async throws -> [Int] {
        let hasFlags = try await db.hasSeriesFlags()
        let readSignpost = LaunchSignposts.begin(hasFlags ? "collection.read.effectiveView" : "collection.read.explicitRows")
        defer { LaunchSignposts.end(hasFlags ? "collection.read.effectiveView" : "collection.read.explicitRows", readSignpost) }
        let source = hasFlags ? "effective_collection_members" : "collection_members"
        let rows = try await db.prepare(
            "SELECT calibre_id FROM \(source) WHERE collection_id = ? ORDER BY added_at, calibre_id ASC",
            [collectionID]
        )
        return rows.compactMap { row in
            if let id = row[safe: 0] as? Int64 { return Int(id) }
            return row[safe: 0] as? Int
        }
    }

    func memberAddedDates(for collectionID: String) async throws -> [Int: Date] {
        let iso = ISO8601DateFormatter()
        let hasFlags = try await db.hasSeriesFlags()
        let readSignpost = LaunchSignposts.begin(hasFlags ? "collection.dates.effectiveView" : "collection.dates.explicitRows")
        defer { LaunchSignposts.end(hasFlags ? "collection.dates.effectiveView" : "collection.dates.explicitRows", readSignpost) }
        let sql = hasFlags
            ? "SELECT calibre_id, MIN(added_at) FROM effective_collection_members WHERE collection_id = ? GROUP BY calibre_id"
            : "SELECT calibre_id, added_at FROM collection_members WHERE collection_id = ?"
        let rows = try await db.prepare(
            sql,
            [collectionID]
        )
        return rows.reduce(into: [Int: Date]()) { dict, row in
            guard let id = (row[safe: 0] as? Int64).map(Int.init) ?? (row[safe: 0] as? Int),
                  let dateStr = row[safe: 1] as? String else { return }
            dict[id] = iso.date(from: dateStr)
        }
    }

    func collections() async throws -> [CollectionRow] {
        let rows = try await db.prepare(
            """
            SELECT id, name, kind, is_system, created_at, sort_order
            FROM collections
            ORDER BY sort_order, name
            """
        )
        return rows.compactMap { row in
            guard let id = row[safe: 0] as? String,
                  let name = row[safe: 1] as? String,
                  let kind = row[safe: 2] as? String,
                  let createdAt = row[safe: 4] as? String else { return nil }
            let systemValue = (row[safe: 3] as? Int64).map(Int.init) ?? (row[safe: 3] as? Int) ?? 0
            let sortOrder = (row[safe: 5] as? Int64).map(Int.init) ?? (row[safe: 5] as? Int) ?? 0
            return CollectionRow(
                id: id,
                name: name,
                kind: kind,
                isSystem: systemValue != 0,
                createdAt: createdAt,
                sortOrder: sortOrder
            )
        }
    }

    func membershipMap() async throws -> [String: Set<Int>] {
        let hasFlags = try await db.hasSeriesFlags()
        let readSignpost = LaunchSignposts.begin(hasFlags ? "collection.map.effectiveView" : "collection.map.explicitRows")
        defer { LaunchSignposts.end(hasFlags ? "collection.map.effectiveView" : "collection.map.explicitRows", readSignpost) }
        let source = hasFlags ? "effective_collection_members" : "collection_members"
        let rows = try await db.prepare(
            """
            SELECT c.name, cm.calibre_id
            FROM collections c
            JOIN \(source) cm ON cm.collection_id = c.id
            ORDER BY c.name
            """
        )
        return rows.reduce(into: [String: Set<Int>]()) { partial, row in
            guard let name = row[safe: 0] as? String else { return }
            let id = (row[safe: 1] as? Int64).map(Int.init) ?? (row[safe: 1] as? Int)
            guard let id else { return }
            partial[name, default: []].insert(id)
        }
    }

    struct CollectionSnapshotBundle: Sendable {
        let collections: [CollectionRow]
        let membershipByID: [String: Set<Int>]
        let likedIDs: Set<Int>
        let readLaterIDs: Set<Int>
        let explicitLikedIDs: Set<Int>
        let explicitReadLaterIDs: Set<Int>
        let likedSeriesFlags: [Int: SeriesCollectionFlag]
        let readLaterSeriesFlags: [Int: SeriesCollectionFlag]
    }

    /// Reads all collection snapshot sets needed by `LibrarySession.refreshCollectionSnapshots()`
    /// while avoiding duplicate full scans of `effective_collection_members` / `collection_members`.
    func snapshotBundle() async throws -> CollectionSnapshotBundle {
        let hasFlags = try await db.hasSeriesFlags()
        let allCollections = try await collections()
        let source = hasFlags ? "effective_collection_members" : "collection_members"
        let membershipRows = try await db.prepare(
            """
            SELECT collection_id, calibre_id
            FROM \(source)
            ORDER BY collection_id
            """
        )
        let membershipByID = membershipRows.reduce(into: [String: Set<Int>]()) { partial, row in
            guard let id = row[safe: 0] as? String else { return }
            let calibreID = (row[safe: 1] as? Int64).map(Int.init) ?? (row[safe: 1] as? Int)
            guard let calibreID else { return }
            partial[id, default: []].insert(calibreID)
        }
        let liked = membershipByID[SystemCollectionID.liked] ?? []
        let readLater = membershipByID[SystemCollectionID.readLater] ?? []
        if !hasFlags {
            return CollectionSnapshotBundle(
                collections: allCollections,
                membershipByID: membershipByID,
                likedIDs: liked,
                readLaterIDs: readLater,
                explicitLikedIDs: liked,
                explicitReadLaterIDs: readLater,
                likedSeriesFlags: [:],
                readLaterSeriesFlags: [:]
            )
        }
        let explicitRows = try await db.prepare(
            """
            SELECT collection_id, calibre_id
            FROM collection_members
            WHERE collection_id IN (?, ?)
            """,
            [SystemCollectionID.liked, SystemCollectionID.readLater]
        )
        var explicitLiked: Set<Int> = []
        var explicitReadLater: Set<Int> = []
        for row in explicitRows {
            guard let cid = row[safe: 0] as? String else { continue }
            let bookID = (row[safe: 1] as? Int64).map(Int.init) ?? (row[safe: 1] as? Int)
            guard let bookID else { continue }
            if cid == SystemCollectionID.liked {
                explicitLiked.insert(bookID)
            } else if cid == SystemCollectionID.readLater {
                explicitReadLater.insert(bookID)
            }
        }
        let likedFlags = try await seriesFlagSnapshot(collectionID: SystemCollectionID.liked)
        let readLaterFlags = try await seriesFlagSnapshot(collectionID: SystemCollectionID.readLater)
        return CollectionSnapshotBundle(
            collections: allCollections,
            membershipByID: membershipByID,
            likedIDs: liked,
            readLaterIDs: readLater,
            explicitLikedIDs: explicitLiked,
            explicitReadLaterIDs: explicitReadLater,
            likedSeriesFlags: likedFlags,
            readLaterSeriesFlags: readLaterFlags
        )
    }

    func membershipByCollectionID() async throws -> [String: Set<Int>] {
        let hasFlags = try await db.hasSeriesFlags()
        let readSignpost = LaunchSignposts.begin(hasFlags ? "collection.byID.effectiveView" : "collection.byID.explicitRows")
        defer { LaunchSignposts.end(hasFlags ? "collection.byID.effectiveView" : "collection.byID.explicitRows", readSignpost) }
        let source = hasFlags ? "effective_collection_members" : "collection_members"
        let rows = try await db.prepare(
            """
            SELECT collection_id, calibre_id
            FROM \(source)
            ORDER BY collection_id
            """
        )
        return rows.reduce(into: [String: Set<Int>]()) { partial, row in
            guard let id = row[safe: 0] as? String else { return }
            let calibreID = (row[safe: 1] as? Int64).map(Int.init) ?? (row[safe: 1] as? Int)
            guard let calibreID else { return }
            partial[id, default: []].insert(calibreID)
        }
    }

    func likedIDs() async throws -> Set<Int> {
        Set(try await members(of: SystemCollectionID.liked))
    }

    func explicitMembers(of collectionID: String) async throws -> [Int] {
        let rows = try await db.prepare(
            "SELECT calibre_id FROM collection_members WHERE collection_id = ? ORDER BY added_at, calibre_id ASC",
            [collectionID]
        )
        return rows.compactMap { row in
            if let id = row[safe: 0] as? Int64 { return Int(id) }
            return row[safe: 0] as? Int
        }
    }

    func isMember(calibreID: Int, of collectionID: String) async throws -> Bool {
        let count = try await db.scalar(
            "SELECT COUNT(*) FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
            [collectionID, calibreID]
        )
        if let value = count as? Int64 { return value > 0 }
        if let value = count as? Int { return value > 0 }
        return false
    }

    private func nextSortOrder() async throws -> Int {
        let value = try await db.scalar("SELECT COALESCE(MAX(sort_order), 0) + 1 FROM collections")
        return (value as? Int64).map(Int.init) ?? (value as? Int) ?? 0
    }

    private func effectiveMembers(collectionID: String, IDs: [Int]) async throws -> Set<Int> {
        guard !IDs.isEmpty else { return [] }
        let source = try await db.hasSeriesFlags() ? "effective_collection_members" : "collection_members"
        let clause = SQLIDList.clause(column: "calibre_id")
        let rows = try await db.prepare(
            "SELECT calibre_id FROM \(source) WHERE collection_id = ? AND \(clause)",
            [collectionID, SQLIDList.binding(IDs)]
        )
        return Set(rows.compactMap { ($0[safe: 0] as? Int64).map(Int.init) ?? ($0[safe: 0] as? Int) })
    }

    private static func removeWorkFromFlaggedCollection(db: isolated AmbrosiaMetaDB,
                                                        collectionID: String,
                                                        calibreID: Int) throws {
        try db.run("DELETE FROM collection_members WHERE collection_id = ? AND calibre_id = ?",
                   [collectionID, calibreID])
        try db.run("""
            INSERT OR IGNORE INTO series_collection_exclusions (collection_id, series_id, calibre_id)
            SELECT f.collection_id, f.series_id, ?
            FROM series_collection_members f
            JOIN series_cache m ON m.series_id = f.series_id
            WHERE f.collection_id = ? AND m.calibre_id = ?
            """, [calibreID, collectionID, calibreID])
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
