import Foundation
@preconcurrency import SQLite

/// Dedicated read-only SQLite actor over `ambrosia_meta.db` in WAL mode.
///
/// Keeping `readDB` on its own actor executor allows concurrent SQLite WAL
/// reads (facets, visibility rules, AO3 bulk cache snapshots, annotation
/// counts, and reading goals) to execute without queuing behind long write
/// transactions on `AmbrosiaMetaDB`.
actor AmbrosiaMetaDBReader {
    let readDB: Connection

    init(databasePath: String) throws {
        self.readDB = try Connection(databasePath, readonly: true)
        readDB.busyTimeout = 5.0
        SQLiteRegexRegistration.register(on: readDB)
        try? readDB.execute("PRAGMA mmap_size = 268435456")
    }

    func withConnection<T: Sendable>(_ body: @Sendable (Connection) throws -> T) throws -> T {
        try body(readDB)
    }

    func withConnection<T: Sendable>(_ body: @Sendable (Connection) -> T) -> T {
        body(readDB)
    }

    func shrinkMemory() {
        _ = try? readDB.execute("PRAGMA shrink_memory;")
    }
}
