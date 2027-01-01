// SPDX-License-Identifier: GPL-3.0-only
import Foundation
@preconcurrency import SQLite

extension Connection {

    /// Prepares, steps, and resets a SQLite statement, returning all rows as
    /// `[Binding?]` arrays. Shared by `AmbrosiaMetaDB`, `AmbrosiaMetaDBReader`,
    /// and the domain stores in `Ambrosia/Database/Stores/`.
    func prepareRows(_ sql: String, _ bindings: [Binding?] = []) throws -> [[Binding?]] {
        let stmt = try prepare(sql, bindings)
        defer { stmt.reset() }
        var rows: [[Binding?]] = []
        while let row = try stmt.failableNext() {
            rows.append(row)
        }
        return rows
    }
}

extension AmbrosiaMetaDB {

    /// Runs a synchronous write closure on the actor-isolated write `Connection`.
    func withWriteConnection<T: Sendable>(
        _ body: @Sendable (Connection) throws -> T
    ) throws -> T {
        try body(db)
    }

    /// Runs a synchronous write closure inside a SQLite transaction on the
    /// actor-isolated write `Connection`.
    func inWriteTransaction<T: Sendable>(
        _ mode: Connection.TransactionMode = .immediate,
        _ body: @Sendable (Connection) throws -> T
    ) throws -> T {
        var resultBox: Swift.Result<T, Error>?
        try db.transaction(mode) {
            do {
                resultBox = .success(try body(db))
            } catch {
                resultBox = .failure(error)
                throw error
            }
        }
        guard let resultBox else {
            preconditionFailure("SQLite write transaction completed without executing body")
        }
        return try resultBox.get()
    }
}
