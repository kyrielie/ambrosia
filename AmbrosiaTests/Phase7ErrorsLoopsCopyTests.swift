// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SQLite
import SwiftUI
import XCTest
@testable import Ambrosia

final class Phase7ErrorsLoopsCopyTests: XCTestCase {

    // MARK: - U5-02: AO3TagSeedDatabaseConfig plain-English validation errors

    func testValidateMissingFileThrowsFileNotFound() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-seed-\(UUID().uuidString).db")

        XCTAssertThrowsError(try AO3TagSeedDatabaseConfig.validate(url: missing)) { error in
            guard let seedError = error as? AO3TagSeedDatabaseConfig.SeedError else {
                XCTFail("Expected SeedError, got \(error)")
                return
            }
            XCTAssertEqual(seedError, .fileNotFound(missing.lastPathComponent))
            let desc = seedError.localizedDescription
            XCTAssertFalse(desc.contains("SQLite.Result"))
            XCTAssertTrue(desc.contains("could not be found"))
        }
    }

    func testValidateNonSQLiteFileThrowsNotADatabase() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("not-a-db-\(UUID().uuidString).db")
        try "hello world, not sqlite".write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }

        XCTAssertThrowsError(try AO3TagSeedDatabaseConfig.validate(url: tmp)) { error in
            guard let seedError = error as? AO3TagSeedDatabaseConfig.SeedError else {
                XCTFail("Expected SeedError, got \(error)")
                return
            }
            XCTAssertEqual(seedError, .notADatabase(tmp.lastPathComponent))
            XCTAssertFalse(seedError.localizedDescription.contains("SQLite.Result"))
        }
    }

    func testMapErrorTranslatesSQLiteAndCocoaErrors() {
        let notADB = AO3TagSeedDatabaseConfig.mapError(
            SQLite.Result.error(message: "file is not a database", code: 26, statement: nil),
            fileName: "seeds.db"
        )
        XCTAssertEqual(notADB, .notADatabase("seeds.db"))

        let cantOpen = AO3TagSeedDatabaseConfig.mapError(
            SQLite.Result.error(message: "unable to open database file", code: 14, statement: nil),
            fileName: "seeds.db"
        )
        XCTAssertEqual(cantOpen, .fileNotFound("seeds.db"))

        let denied = AO3TagSeedDatabaseConfig.mapError(
            SQLite.Result.error(message: "access permission denied", code: 13, statement: nil),
            fileName: "seeds.db"
        )
        XCTAssertEqual(denied, .unreadableFile("seeds.db"))

        let cocoaMissing = AO3TagSeedDatabaseConfig.mapError(
            CocoaError(.fileReadNoSuchFile),
            fileName: "seeds.db"
        )
        XCTAssertEqual(cocoaMissing, .fileNotFound("seeds.db"))
    }

    // MARK: - U3-04: NoticeStripView success tone

    func testNoticeStripSuccessTone() {
        XCTAssertEqual(NoticeStripView.Tone.success.icon, "checkmark.circle.fill")
        XCTAssertEqual(NoticeStripView.Tone.success.tint, .green)
    }
}
