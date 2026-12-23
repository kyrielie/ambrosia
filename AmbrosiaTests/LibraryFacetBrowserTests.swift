// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

final class LibraryFacetBrowserTests: XCTestCase {

    private var metaDB: AmbrosiaMetaDB?
    private var tempDir: URL?

    override func setUpWithError() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryFacetBrowserTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDir = dir
        metaDB = try AmbrosiaMetaDB(libraryURL: dir)
    }

    override func tearDownWithError() throws {
        metaDB = nil
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
    }

    private func insertRecord(
        id: Int,
        additionalTags: [String] = [],
        rating: String? = "Mature",
        seriesName: String? = nil
    ) async throws {
        guard let db = metaDB else {
            XCTFail("metaDB not initialized")
            return
        }
        let seriesEntries: [AO3MetadataRecord.SeriesEntry] = seriesName.map {
            [AO3MetadataRecord.SeriesEntry(name: $0, index: 1, ao3ID: "\(id)")]
        } ?? []
        let record = AO3MetadataRecord(
            storyURL: nil,
            workID: "\(id)",
            authors: [],
            kudosCount: 10,
            wordCount: 1000,
            chapterCurrent: 1,
            chapterTotal: 1,
            isComplete: true,
            language: "English",
            publishedDate: nil,
            updatedDate: nil,
            fandoms: ["Original Work"],
            relationships: [],
            characters: [],
            additionalTags: additionalTags,
            categories: ["Gen"],
            ao3Collections: [],
            series: seriesEntries,
            rating: rating,
            warnings: [],
            extractedAt: "2024-01-01T00:00:00Z"
        )
        try await db.insertBatch([(record, id)], diagnostics: [])
    }

    func testBrowseFacetsPaginationAndSorting() async throws {
        guard let db = metaDB else {
            XCTFail("metaDB not initialized")
            return
        }
        try await insertRecord(id: 1, additionalTags: ["Slow Burn", "Fluff", "Angst"])
        try await insertRecord(id: 2, additionalTags: ["Slow Burn", "Hurt/Comfort"])
        try await insertRecord(id: 3, additionalTags: ["Slow Burn", "Fluff"])

        let page1 = await db.browseFacets(for: .freeform, query: "", sortOrder: .mostCommon, limit: 2)
        XCTAssertTrue(page1.hasMore)
        XCTAssertEqual(page1.items.map(\.name), ["Slow Burn", "Fluff"])
        XCTAssertEqual(page1.items.map(\.count), [3, 2])

        let page2 = await db.browseFacets(for: .freeform, query: "", sortOrder: .mostCommon, limit: 4)
        XCTAssertFalse(page2.hasMore)
        XCTAssertEqual(page2.items.count, 4)

        let alpha = await db.browseFacets(for: .freeform, query: "", sortOrder: .alphabetical, limit: 2)
        XCTAssertTrue(alpha.hasMore)
        XCTAssertEqual(alpha.items.map(\.name), ["Angst", "Fluff"])

        let filtered = await db.browseFacets(for: .freeform, query: "hurt", sortOrder: .mostCommon, limit: 10)
        XCTAssertFalse(filtered.hasMore)
        XCTAssertEqual(filtered.items.map(\.name), ["Hurt/Comfort"])
    }

    func testBrowseSeriesAndRatingFacets() async throws {
        guard let db = metaDB else {
            XCTFail("metaDB not initialized")
            return
        }
        try await insertRecord(id: 1, rating: "Teen And Up Audiences", seriesName: "Beta Arc")
        try await insertRecord(id: 2, rating: "Teen And Up Audiences", seriesName: "Alpha Arc")
        try await insertRecord(id: 3, rating: "Explicit", seriesName: "Alpha Arc")

        let seriesPage = await db.browseSeriesFacets(query: "", sortOrder: .mostCommon, limit: 1)
        XCTAssertTrue(seriesPage.hasMore)
        XCTAssertEqual(seriesPage.items.first?.name, "Alpha Arc")
        XCTAssertEqual(seriesPage.items.first?.count, 2)

        let ratingPage = await db.browseRatingFacets(query: "", sortOrder: .mostCommon)
        XCTAssertFalse(ratingPage.hasMore)
        XCTAssertEqual(ratingPage.items.first?.name, "Teen And Up Audiences")
        XCTAssertEqual(ratingPage.items.first?.count, 2)
        let notRated = ratingPage.items.first { $0.name == "Not Rated" }
        XCTAssertEqual(notRated?.count, 0)
    }

    func testTitleRuleMatchingImpactPreviewAndFirstMatchingBlockRule() {
        let works = [
            VisibilityRuleEngine.WorkInput(
                calibreID: 1,
                tags: ["Angst"],
                authors: ["A"],
                seriesNames: [],
                workID: "10",
                rating: "Mature",
                warnings: [],
                title: "[Podfic] Rainy Day"
            ),
            VisibilityRuleEngine.WorkInput(
                calibreID: 2,
                tags: ["Fluff"],
                authors: ["B"],
                seriesNames: [],
                workID: "20",
                rating: "General Audiences",
                warnings: [],
                title: "Sunny Podfic Edition"
            ),
            VisibilityRuleEngine.WorkInput(
                calibreID: 3,
                tags: ["Fluff"],
                authors: ["C"],
                seriesNames: [],
                workID: "30",
                rating: "General Audiences",
                warnings: [],
                title: "Normal Story"
            )
        ]

        let podficRule = VisibilityRule(
            id: 100,
            ruleType: .block,
            field: .title,
            value: "podfic",
            matchMode: .contains,
            createdAt: Date(),
            enabled: true
        )

        let impact = VisibilityRuleEngine.previewImpact(
            adding: podficRule,
            works: works,
            existingRules: [],
            protectedIDs: [1],
            keepInteractedWorksVisible: true
        )
        XCTAssertEqual(impact.matchingCount, 2)
        XCTAssertEqual(impact.newlyHiddenCount, 1)
        XCTAssertEqual(impact.protectedByInteractionCount, 1)

        let matched = VisibilityRuleEngine.firstMatchingBlockRule(for: works[1], rules: [podficRule])
        XCTAssertEqual(matched?.id, 100)
        XCTAssertNil(VisibilityRuleEngine.firstMatchingBlockRule(for: works[2], rules: [podficRule]))
    }

    func testFilterFieldToBrowseCategoriesMapping() {
        XCTAssertEqual(
            FacetBrowseCategory.categories(for: .tag),
            [.fandoms, .relationships, .characters, .additionalTags, .categories]
        )
        XCTAssertEqual(FacetBrowseCategory.categories(for: .firstRelationship), [.relationships])
        XCTAssertEqual(FacetBrowseCategory.categories(for: .firstCharacter), [.characters])
        XCTAssertEqual(FacetBrowseCategory.categories(for: .authorName), [.authors])
        XCTAssertEqual(FacetBrowseCategory.categories(for: .series), [.series])
        XCTAssertTrue(FacetBrowseCategory.categories(for: .title).isEmpty)
        XCTAssertTrue(FacetBrowseCategory.categories(for: .wordCountGT).isEmpty)
    }

    func testFacetSortOrderToggledForColumn() {
        // Clicking the active column flips direction
        XCTAssertEqual(FacetSortOrder.mostCommon.toggled(for: .count), .leastCommon)
        XCTAssertEqual(FacetSortOrder.leastCommon.toggled(for: .count), .mostCommon)
        XCTAssertEqual(FacetSortOrder.alphabetical.toggled(for: .name), .reverseAlphabetical)
        XCTAssertEqual(FacetSortOrder.reverseAlphabetical.toggled(for: .name), .alphabetical)

        // Clicking an inactive column switches to that column's default order
        XCTAssertEqual(FacetSortOrder.mostCommon.toggled(for: .name), .alphabetical)
        XCTAssertEqual(FacetSortOrder.leastCommon.toggled(for: .name), .alphabetical)
        XCTAssertEqual(FacetSortOrder.alphabetical.toggled(for: .count), .mostCommon)
        XCTAssertEqual(FacetSortOrder.reverseAlphabetical.toggled(for: .count), .mostCommon)
    }
}
