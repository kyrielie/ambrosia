import XCTest
@testable import Ambrosia

final class SuggestionScorerTests: XCTestCase {

    func testClassBeatsFrequency() {
        // Rare exact prefix vs very frequent fuzzy match
        let exactMatch = SuggestionMatch(value: "RareTag", matchClass: .exact, frequency: 1)
        let fuzzyMatch = SuggestionMatch(value: "PopularTag", matchClass: .fuzzyDistance1, frequency: 50_000)

        XCTAssertTrue(SuggestionMatch.isBetter(exactMatch, than: fuzzyMatch))
        XCTAssertFalse(SuggestionMatch.isBetter(fuzzyMatch, than: exactMatch))
    }

    func testFrequencyTieBreakWithinSameClass() {
        let popular = SuggestionMatch(value: "PopularTag", matchClass: .substring, frequency: 1_200)
        let rare = SuggestionMatch(value: "RareTag", matchClass: .substring, frequency: 5)

        XCTAssertTrue(SuggestionMatch.isBetter(popular, than: rare))
    }

    func testAlphabeticalTieBreakWhenClassAndFrequencyEqual() {
        let tagA = SuggestionMatch(value: "Alpha", matchClass: .prefix, frequency: 10)
        let tagB = SuggestionMatch(value: "Beta", matchClass: .prefix, frequency: 10)

        XCTAssertTrue(SuggestionMatch.isBetter(tagA, than: tagB))
    }

    func testCollectorLimitsAndDeduplicatesWithUpgrade() {
        var collector = SuggestionCollector(limit: 2)
        collector.insert(SuggestionMatch(value: "Tag1", matchClass: .fuzzyDistance1, frequency: 10))
        // Bug B fix: better matchClass upgrades the existing entry in place.
        collector.insert(SuggestionMatch(value: "Tag1", matchClass: .exact, frequency: 100))
        collector.insert(SuggestionMatch(value: "Tag2", matchClass: .prefix, frequency: 5))
        collector.insert(SuggestionMatch(value: "Tag3", matchClass: .exact, frequency: 2))

        let results = collector.finalized()
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results.map(\.value), ["Tag1", "Tag3"])
        XCTAssertEqual(results.first?.matchClass, .exact)
    }

    func testMultiRoleSnapshotFilteringAndIndexedLookup() {
        let originals = ["Harry Potter", "Harry Potter/Draco Malfoy", "Ton", "Steve Rogers/Tony Stark"]
        let freqs = [100, 80, 10, 90]
        let primaryRoles: [AO3TagRole] = [.character, .relationship, .freeform, .relationship]
        let roleMasks: [UInt8] = [
            AO3TagRole.character.bitMask | AO3TagRole.fandom.bitMask,
            AO3TagRole.relationship.bitMask,
            AO3TagRole.freeform.bitMask,
            AO3TagRole.relationship.bitMask
        ]
        let snapshot = SuggestionSnapshot(
            originals: originals,
            frequencies: freqs,
            primaryRoles: primaryRoles,
            roleMasks: roleMasks
        )

        // O(1) multi-role lookup
        XCTAssertEqual(snapshot.tagRoles(for: "harry potter"), [.character, .fandom])

        // Role-masked search
        let fandomMatches = snapshot.search(query: "harry", limit: 10, roleMask: AO3TagRole.fandom.bitMask)
        XCTAssertEqual(fandomMatches.map(\.value), ["Harry Potter"])

        // Bug A: "ton" is an exact token in vocab ("Ton"), but "steve/ton" must still find "Steve Rogers/Tony Stark"
        let shipMatches = snapshot.search(query: "steve/ton", limit: 10, roleMask: AO3TagRole.relationship.bitMask)
        XCTAssertEqual(shipMatches.first?.value, "Steve Rogers/Tony Stark")
    }
}
