// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import WebKit
import XCTest
@testable import Ambrosia

final class Phase1P0SafetyRegressionTests: XCTestCase {

    // MARK: - P2-01: SearchQueryParser word-count overflow & non-finite guards

    func test_parseMultiToken_wordCountOverflowAndNonFiniteDoNotTrap() {
        let overflow = SearchQueryParser.parseMultiToken("words:>9999999999999999999k")
        XCTAssertNil(overflow.wordCountGT)

        let infQuery = SearchQueryParser.parseMultiToken("words:>infk")
        XCTAssertNil(infQuery.wordCountGT)

        let nanQuery = SearchQueryParser.parseMultiToken("words:<nank")
        XCTAssertNil(nanQuery.wordCountLT)

        let negative = SearchQueryParser.parseMultiToken("words:>-5k")
        XCTAssertNil(negative.wordCountGT)

        let valid = SearchQueryParser.parseMultiToken("words:>50k")
        XCTAssertEqual(valid.wordCountGT, 50_000)
    }

    // MARK: - P3-01: EPUB HTML sanitizer hardening

    func test_sanitise_stripsControlCharJavascriptAndActiveElements() {
        let malicious = """
        <html><head>
            <meta http-equiv="refresh" content="0;url=https://evil.example">
        </head><body>
            <a href="java\tscript:alert(1)">tab-js</a>
            <a href="data:text/html,<script>alert(1)</script>">data-html</a>
            <a href="https://archiveofourown.org/works/1">safe-link</a>
            <img src="data:image/png;base64,AAAA" />
            <img src="data:image/svg+xml,<svg onload=alert(1)>" />
            <form action="https://evil.example"><button formaction="javascript:alert(1)">Go</button></form>
            <SCRIPT>alert(1)</SCRIPT>
        </body></html>
        """

        let cleaned = EPUBParser.sanitise(malicious, userCSS: "", spineIndex: 0)
        XCTAssertFalse(cleaned.lowercased().contains("javascript:"))
        XCTAssertFalse(cleaned.lowercased().contains("data:text/html"))
        XCTAssertFalse(cleaned.lowercased().contains("data:image/svg+xml"))
        XCTAssertFalse(cleaned.lowercased().contains("http-equiv"))
        XCTAssertFalse(cleaned.lowercased().contains("<form"))
        XCTAssertFalse(cleaned.lowercased().contains("alert(1)"))
        XCTAssertTrue(cleaned.contains("https://archiveofourown.org/works/1"))
        XCTAssertTrue(cleaned.contains("data:image/png;base64,AAAA"))
    }

    // MARK: - P3-02: WKNavigationDelegate non-link policy

    @MainActor
    func test_isAllowedNonLinkNavigation_blocksRedirectsAndForms() {
        let baseURL = URL(fileURLWithPath: "/tmp/ambrosia/42-abcdef01")
        let allowed = [baseURL]

        XCTAssertTrue(ReaderViewController.isAllowedNonLinkNavigation(
            type: .other,
            url: URL(string: "about:blank"),
            allowedBaseURLs: allowed
        ))
        XCTAssertTrue(ReaderViewController.isAllowedNonLinkNavigation(
            type: .other,
            url: baseURL,
            allowedBaseURLs: allowed
        ))
        XCTAssertFalse(ReaderViewController.isAllowedNonLinkNavigation(
            type: .formSubmitted,
            url: URL(string: "https://evil.example"),
            allowedBaseURLs: allowed
        ))
        XCTAssertFalse(ReaderViewController.isAllowedNonLinkNavigation(
            type: .other,
            url: URL(string: "https://evil.example"),
            allowedBaseURLs: allowed
        ))
        XCTAssertFalse(ReaderViewController.isAllowedNonLinkNavigation(
            type: .other,
            url: URL(fileURLWithPath: "/etc/passwd"),
            allowedBaseURLs: allowed
        ))
    }

    // MARK: - P5-01: LocalFeedServer overflow-safe pagination

    func test_safePageRange_handlesIntMaxWithoutOverflow() {
        let extreme = LocalFeedServer.safePageRange(totalCount: 500, page: Int.max, maxPerPage: 150)
        XCTAssertTrue(extreme.range.isEmpty)
        XCTAssertFalse(extreme.hasMore)

        let boundary = LocalFeedServer.safePageRange(totalCount: 500, page: (Int.max / 150) + 2, maxPerPage: 150)
        XCTAssertTrue(boundary.range.isEmpty)
        XCTAssertFalse(boundary.hasMore)

        let first = LocalFeedServer.safePageRange(totalCount: 500, page: 1, maxPerPage: 150)
        XCTAssertEqual(first.range, 0..<150)
        XCTAssertTrue(first.hasMore)
    }

    // MARK: - P5-02: ExportManager path-traversal safe filename sanitization

    func test_sanitizedForFilename_rejectsTraversalAndEmptyNames() {
        XCTAssertEqual(CalibreBook.sanitizedForFilename(".."), "Untitled")
        XCTAssertEqual(CalibreBook.sanitizedForFilename("."), "Untitled")
        XCTAssertEqual(CalibreBook.sanitizedForFilename("..."), "Untitled")
        XCTAssertEqual(CalibreBook.sanitizedForFilename("///"), "Untitled")
        XCTAssertEqual(CalibreBook.sanitizedForFilename("   "), "Untitled")
        XCTAssertEqual(CalibreBook.sanitizedForFilename("Safe: Title / Part 1"), "Safe Title Part 1")
    }

    // MARK: - P6-01: Atomic passage DB install & WAL sidecar cleanup

    func test_installPassageDatabase_samePathIsNoOpAndRemovesStaleSidecars() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("ambrosia-p6-01-\(UUID().uuidString)")
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let destDB = tmpDir.appendingPathComponent("ambrosia_semantic_passages.db")
        let walFile = tmpDir.appendingPathComponent("ambrosia_semantic_passages.db-wal")
        let shmFile = tmpDir.appendingPathComponent("ambrosia_semantic_passages.db-shm")
        try Data("old-db".utf8).write(to: destDB)
        try Data("stale-wal".utf8).write(to: walFile)
        try Data("stale-shm".utf8).write(to: shmFile)

        // Same-path import must be a safe no-op (must not self-delete).
        try DataTab.installPassageDatabase(from: destDB, into: tmpDir)
        XCTAssertEqual(try Data(contentsOf: destDB), Data("old-db".utf8))

        // Importing a new source DB replaces dest atomically and clears stale WAL/SHM.
        let incomingDB = tmpDir.appendingPathComponent("incoming.db")
        try Data("new-db".utf8).write(to: incomingDB)
        try DataTab.installPassageDatabase(from: incomingDB, into: tmpDir)

        XCTAssertEqual(try Data(contentsOf: destDB), Data("new-db".utf8))
        XCTAssertFalse(fm.fileExists(atPath: walFile.path))
        XCTAssertFalse(fm.fileExists(atPath: shmFile.path))
    }
}
