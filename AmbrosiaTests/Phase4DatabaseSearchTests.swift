// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SQLite
import XCTest
@testable import Ambrosia

final class Phase4DatabaseSearchTests: XCTestCase {

    // MARK: - P1-11: CalibreTrashManager path traversal containment

    func testResolveTrashTargetsRejectsPathTraversalAndRoot() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("AmbrosiaTrashTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dbURL = tempRoot.appendingPathComponent("metadata.db")
        let conn = try Connection(dbURL.path)
        try conn.execute("CREATE TABLE books (id INTEGER PRIMARY KEY, path TEXT NOT NULL);")
        try conn.run("INSERT INTO books (id, path) VALUES (1, '../outside_secret')")
        try conn.run("INSERT INTO books (id, path) VALUES (2, '.')")
        try conn.run("INSERT INTO books (id, path) VALUES (3, 'Author/Book (3)')")

        let targets = CalibreTrashManager.resolveTrashTargets(
            rootURL: tempRoot,
            dbURL: dbURL,
            bookIDs: [1, 2, 3],
            mode: .calibreManaged
        )

        XCTAssertEqual(targets.count, 1)
        XCTAssertEqual(
            targets.first?.standardizedFileURL.path,
            tempRoot.appendingPathComponent("Author/Book (3)").standardizedFileURL.path
        )
    }

    // MARK: - P1-12: CalibreImportManager.relativePath boundary check

    func testRelativePathRequiresDirectoryBoundary() {
        let root = URL(fileURLWithPath: "/tmp/Books", isDirectory: true)
        let sibling = URL(fileURLWithPath: "/tmp/Books2/story.epub")
        let inside = URL(fileURLWithPath: "/tmp/Books/Sub/story.epub")

        XCTAssertEqual(CalibreImportManager.relativePath(of: sibling, from: root), "story.epub")
        XCTAssertEqual(CalibreImportManager.relativePath(of: inside, from: root), "Sub/story.epub")
    }

    // MARK: - P1-17: VectorStore & RegexCache edge-case hardening

    func testVectorStoreWriteRejectsNegativeDimensions() {
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("bad-matrix-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let badMatrix = EmbeddingMatrix(rows: -1, dimension: 4, values: [])
        XCTAssertThrowsError(try VectorStore.write(badMatrix, to: tmpFile))
    }

    func testRegexCacheRejectsOversizedPattern() {
        let cache = RegexCache(capacity: 8)
        let oversized = String(repeating: "a", count: RegexCache.maxPatternLength + 1)
        XCTAssertNil(cache.regex(for: oversized))
        XCTAssertNotNil(cache.regex(for: "valid"))
    }

    // MARK: - P2-04 & P2-11: SearchQueryParser single-rule guard & negated precision modes

    func testAsSingleFilterRuleReturnsNilWhenExclusionsOrWordBoundsOrFulltextPresent() {
        let withExclusion = SearchQueryParser.parseMultiToken("tag:Fluff -tag:Angst")
        XCTAssertNil(withExclusion.asSingleFilterRule())

        let withWords = SearchQueryParser.parseMultiToken("tag:Fluff words:>50k")
        XCTAssertNil(withWords.asSingleFilterRule())

        let withFulltext = SearchQueryParser.parseMultiToken("tag:Fluff fulltext:\"stormy night\"")
        XCTAssertNil(withFulltext.asSingleFilterRule())

        let pureSingle = SearchQueryParser.parseMultiToken("tag:Fluff")
        XCTAssertNotNil(pureSingle.asSingleFilterRule())
    }

    func testParseMultiTokenPreservesPrecisionModesOnNegatedTokens() {
        let query = SearchQueryParser.parseMultiToken("-tag:=Angst -title:~^The -author:=Alice -series:~Book")
        XCTAssertEqual(query.scopedExcludedTagTerms.first?.mode, .exact)
        XCTAssertEqual(query.scopedExcludedTagTerms.first?.value, "Angst")
        XCTAssertEqual(query.scopedExcludedTitleTerms.first?.mode, .regex)
        XCTAssertEqual(query.scopedExcludedTitleTerms.first?.value, "^The")
        XCTAssertEqual(query.scopedExcludedAuthorTerms.first?.mode, .exact)
        XCTAssertEqual(query.scopedExcludedSeriesTerms.first?.mode, .regex)
    }

    // MARK: - P2-05: QueryDigestBuilder hashes multi-token fields

    func testQueryDigestBuilderDistinguishesMultiTokenFields() {
        let base = SearchQueryParser.parseMultiToken("tag:Fluff")
        let withExcluded = SearchQueryParser.parseMultiToken("tag:Fluff -tag:Angst")
        let withWords = SearchQueryParser.parseMultiToken("tag:Fluff words:>20k")
        let withStatus = SearchQueryParser.parseMultiToken("tag:Fluff status:complete")
        let withSemantic = SearchQueryParser.parseMultiToken("tag:Fluff semantic:\"found family\"")

        let baseDigest = QueryDigestBuilder.digest(query: base)
        XCTAssertNotEqual(baseDigest, QueryDigestBuilder.digest(query: withExcluded))
        XCTAssertNotEqual(baseDigest, QueryDigestBuilder.digest(query: withWords))
        XCTAssertNotEqual(baseDigest, QueryDigestBuilder.digest(query: withStatus))
        XCTAssertNotEqual(baseDigest, QueryDigestBuilder.digest(query: withSemantic))
    }

    // MARK: - P2-10: HybridSearchCoordinator.fuse deduplicates duplicate IDs

    func testHybridSearchFuseDeduplicatesBookIDs() {
        let fused = HybridSearchCoordinator.fuse(
            lexicalIDs: [10, 10, 20],
            semanticHits: [(id: 10, score: 0.95), (id: 10, score: 0.40), (id: 30, score: 0.80)],
            kConstant: 60.0,
            lexicalIsRanked: true
        )

        XCTAssertEqual(fused.count, 3)
        let book10 = fused.first { $0.bookID == 10 }
        let book20 = fused.first { $0.bookID == 20 }
        let book30 = fused.first { $0.bookID == 30 }

        XCTAssertEqual(book10?.lexicalRank, 1)
        XCTAssertEqual(book10?.semanticRank, 1)
        XCTAssertEqual(book10?.semanticScore, 0.95)
        XCTAssertEqual(book10?.rrfScore ?? 0, (1.0 / 61.0) + (1.0 / 61.0), accuracy: 1e-12)
        XCTAssertEqual(book20?.lexicalRank, 2)
        XCTAssertEqual(book30?.semanticRank, 2)
    }
}
