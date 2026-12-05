// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class VisibilityRulesTests: XCTestCase {

    func testBlockAndAllowRulesAndD5ExplicitProtection() {
        let rules = [
            VisibilityRule(
                id: 1,
                ruleType: .block,
                field: .tag,
                value: "Major Character Death",
                matchMode: .exact,
                createdAt: Date(),
                enabled: true
            ),
            VisibilityRule(
                id: 2,
                ruleType: .block,
                field: .author,
                value: "Spammer",
                matchMode: .contains,
                createdAt: Date(),
                enabled: true
            ),
            VisibilityRule(
                id: 3,
                ruleType: .allow,
                field: .workID,
                value: "999",
                matchMode: .exact,
                createdAt: Date(),
                enabled: true
            )
        ]

        let works = [
            VisibilityRuleEngine.WorkInput(
                calibreID: 1,
                tags: ["Major Character Death", "Angst"],
                authors: ["Author A"],
                seriesNames: ["Series X"],
                workID: "100",
                rating: "Mature",
                warnings: ["Major Character Death"]
            ),
            VisibilityRuleEngine.WorkInput(
                calibreID: 2,
                tags: ["Major Character Death"],
                authors: ["Author B"],
                seriesNames: ["Series X"],
                workID: "200",
                rating: "Teen",
                warnings: []
            ),
            VisibilityRuleEngine.WorkInput(
                calibreID: 3,
                tags: ["Fluff"],
                authors: ["The Spammer Bot"],
                seriesNames: [],
                workID: "999",
                rating: "General",
                warnings: []
            )
        ]

        // Work 1 is explicitly protected; Work 2 is NOT explicitly protected; Work 3 is allowed by workID.
        let result = VisibilityRuleEngine.evaluateBlockedIDs(
            works: works,
            rules: rules,
            protectedIDs: [1],
            keepInteractedWorksVisible: true
        )

        XCTAssertEqual(result.blockedIDs, [2])
        XCTAssertEqual(result.protectedCount, 1)

        // With keepInteractedWorksVisible = false, Work 1 is also hidden.
        let unprotected = VisibilityRuleEngine.evaluateBlockedIDs(
            works: works,
            rules: rules,
            protectedIDs: [1],
            keepInteractedWorksVisible: false
        )
        XCTAssertEqual(unprotected.blockedIDs, [1, 2])
        XCTAssertEqual(unprotected.protectedCount, 0)
    }

    func testMetaDBVisibilityRuleCRUD() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambrosia-vis-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let metaDB = try AmbrosiaMetaDB(libraryURL: tempDir)

        let added = try await metaDB.addVisibilityRule(
            ruleType: VisibilityRuleType.block,
            field: VisibilityRuleField.tag,
            value: "Angst",
            matchMode: VisibilityMatchMode.exact
        )
        let all = await metaDB.allVisibilityRules()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.value, "Angst")
        XCTAssertEqual(all.first?.enabled, true)

        try await metaDB.setVisibilityRuleEnabled(id: added.id, enabled: false)
        let enabledOnly = await metaDB.allEnabledVisibilityRules()
        XCTAssertTrue(enabledOnly.isEmpty)

        try await metaDB.deleteVisibilityRule(id: added.id)
        let afterDelete = await metaDB.allVisibilityRules()
        XCTAssertTrue(afterDelete.isEmpty)
    }

    func testSeriesGapAnalyzerMarksHiddenPartsNotMissing() {
        let book1 = CalibreBook(
            id: 1, title: "Part 1", series: "My Series", seriesIndex: 1.0,
            relativePath: "Author/Part 1 (1)", authors: ["Author"]
        )
        let book3 = CalibreBook(
            id: 3, title: "Part 3", series: "My Series", seriesIndex: 3.0,
            relativePath: "Author/Part 3 (3)", authors: ["Author"]
        )
        let group = SeriesGroup(
            id: "s1",
            seriesKey: "s1",
            seriesName: "My Series",
            works: [book1, book3],
            allFandoms: [],
            allRelationships: [],
            allCharacters: [],
            allCategories: [],
            allWarnings: [],
            allRatings: [],
            allAdditionalTags: [],
            allTags: [],
            allAuthors: ["Author"],
            allDescriptions: [],
            totalWordCount: 0,
            chapterCurrentTotal: nil,
            chapterTotalTotal: nil,
            hasUnknownChapterTotal: false,
            earliestPublished: nil,
            latestUpdated: nil,
            workIndices: [1, 3],
            missingIndices: [],
            hiddenIndices: [2],
            isComplete: true
        )

        let report = SeriesGapAnalyzer.analyze(series: group)
        XCTAssertEqual(report.hiddenIndices, [2])
        XCTAssertEqual(report.missingIndices, [])
        XCTAssertEqual(report.items.first { $0.partIndex == 2 }?.isHidden, true)
        XCTAssertEqual(report.items.first { $0.partIndex == 2 }?.title, "Part 2 (Hidden)")
    }
}
