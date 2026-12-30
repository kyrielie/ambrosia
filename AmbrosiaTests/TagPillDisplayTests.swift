import XCTest
@testable import Ambrosia

@MainActor
final class TagPillDisplayTests: XCTestCase {

    func testTagPillDisplayFirstListedRelationshipAndCharacter() {
        let record = AO3MetadataRecord(
            storyURL: nil,
            workID: nil,
            authors: [],
            kudosCount: nil,
            wordCount: nil,
            chapterCurrent: 1,
            chapterTotal: 1,
            isComplete: true,
            language: "English",
            publishedDate: nil,
            updatedDate: nil,
            fandoms: ["Harry Potter - J. K. Rowling"],
            relationships: ["Harry Potter/Draco Malfoy", "Ron Weasley/Hermione Granger"],
            characters: ["Harry Potter", "Draco Malfoy", "Hermione Granger"],
            additionalTags: ["Slow Burn", "Fluff"],
            categories: ["M/M"],
            ao3Collections: [],
            series: [],
            rating: "Mature",
            warnings: [],
            extractedAt: "2024-01-01T00:00:00Z"
        )

        let pills = TagPillDisplay.make(
            calibreTags: [],
            ao3Metadata: record,
            hideFanworks: false
        )

        let rel1 = pills.first { $0.role == .relationship && $0.label == "Harry Potter/Draco Malfoy" }
        let rel2 = pills.first { $0.role == .relationship && $0.label == "Ron Weasley/Hermione Granger" }
        let char1 = pills.first { $0.role == .character && $0.label == "Harry Potter" }
        let char2 = pills.first { $0.role == .character && $0.label == "Draco Malfoy" }
        let fandom = pills.first { $0.role == .fandom }

        XCTAssertEqual(rel1?.isFirstListed, true)
        XCTAssertEqual(rel2?.isFirstListed, false)
        XCTAssertEqual(char1?.isFirstListed, true)
        XCTAssertEqual(char2?.isFirstListed, false)
        XCTAssertEqual(fandom?.isFirstListed, false)
    }

    func testTagPillDisplayFirstCharacterDedupedByEarlierRoleDoesNotMisattribute() {
        let record = AO3MetadataRecord(
            storyURL: nil,
            workID: nil,
            authors: [],
            kudosCount: nil,
            wordCount: nil,
            chapterCurrent: 1,
            chapterTotal: 1,
            isComplete: true,
            language: "English",
            publishedDate: nil,
            updatedDate: nil,
            fandoms: ["Harry Potter"],
            relationships: ["Harry Potter/Draco Malfoy"],
            characters: ["Harry Potter", "Draco Malfoy"],
            additionalTags: [],
            categories: [],
            ao3Collections: [],
            series: [],
            rating: "General",
            warnings: [],
            extractedAt: "2024-01-01T00:00:00Z"
        )

        let pills = TagPillDisplay.make(
            calibreTags: [],
            ao3Metadata: record,
            hideFanworks: false
        )

        // "Harry Potter" was captured by fandom, so "Draco Malfoy" is the first character pill rendered.
        // It must NOT be marked as isFirstListed because it is not the record's first character.
        let draco = pills.first { $0.role == .character && $0.label == "Draco Malfoy" }
        XCTAssertEqual(draco?.isFirstListed, false)
    }

    func testTagPillDisplaySeriesRowsHaveNoFirstListedMarkers() {
        let facets = TagPillDisplay.SeriesTagFacets(
            fandoms: ["Harry Potter"],
            relationships: ["Harry Potter/Draco Malfoy", "Ron Weasley/Hermione Granger"],
            characters: ["Harry Potter", "Draco Malfoy"],
            categories: ["M/M"],
            warnings: [],
            ratings: ["Explicit"],
            additionalTags: ["Slow Burn"],
            tags: []
        )

        let pills = TagPillDisplay.makeForSeries(facets, hideFanworks: false)
        for pill in pills {
            XCTAssertFalse(pill.isFirstListed, "Series pill \(pill.label) should not be marked as first-listed")
        }
    }

    func testAO3TagPillAccessibilityLabelsAndPadding() {
        let firstRel = AO3TagPill(label: "A/B", role: .relationship, isFirstListed: true)
        XCTAssertEqual(firstRel.resolvedAccessibilityLabel, "First-listed relationship: A/B")

        let firstChar = AO3TagPill(label: "Alice", role: .character, isFirstListed: true)
        XCTAssertEqual(firstChar.resolvedAccessibilityLabel, "First-listed character: Alice")

        let statPill = AO3TagPill(label: "Slow Burn", role: .freeform, trailingBadge: "120k")
        XCTAssertEqual(statPill.resolvedAccessibilityLabel, "Slow Burn, 120k")
        XCTAssertEqual(AO3TagPill.horizontalPadding, 6)
        XCTAssertEqual(AO3TagPill.verticalPadding, 2)
    }

    func testPlatonicVsRomanticRelationshipClassification() {
        XCTAssertEqual(TagPillDisplay.relationshipRole(for: "Character A & Character B"), .platonicRelationship)
        XCTAssertEqual(TagPillDisplay.relationshipRole(for: "Character A/Character B"), .relationship)
        XCTAssertEqual(TagPillDisplay.relationshipRole(for: "Character A / Character B"), .relationship)
        XCTAssertEqual(TagPillDisplay.relationshipRole(for: "Character A/Character B & Character C"), .relationship)

        let record = AO3MetadataRecord(
            storyURL: nil,
            workID: nil,
            authors: [],
            kudosCount: nil,
            wordCount: nil,
            chapterCurrent: 1,
            chapterTotal: 1,
            isComplete: true,
            language: "English",
            publishedDate: nil,
            updatedDate: nil,
            fandoms: ["Test Fandom"],
            relationships: ["Alice & Bob", "Carol/Dave", "Eve/Frank & Grace"],
            characters: [],
            additionalTags: [],
            categories: [],
            ao3Collections: [],
            series: [],
            rating: "Teen And Up Audiences",
            warnings: [],
            extractedAt: "2024-01-01T00:00:00Z"
        )

        let pills = TagPillDisplay.make(calibreTags: [], ao3Metadata: record, hideFanworks: false)
        let platonic = pills.first { $0.label == "Alice & Bob" }
        let romantic = pills.first { $0.label == "Carol/Dave" }
        let mixed = pills.first { $0.label == "Eve/Frank & Grace" }

        XCTAssertEqual(platonic?.role, .platonicRelationship)
        XCTAssertEqual(platonic?.isFirstListed, true)
        XCTAssertEqual(romantic?.role, .relationship)
        XCTAssertEqual(romantic?.isFirstListed, false)
        XCTAssertEqual(mixed?.role, .relationship)

        let firstPlatonicPill = AO3TagPill(label: "Alice & Bob", role: .platonicRelationship, isFirstListed: true)
        XCTAssertEqual(firstPlatonicPill.resolvedAccessibilityLabel, "First-listed platonic relationship: Alice & Bob")
    }
}
