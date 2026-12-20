import XCTest
@testable import Ambrosia

final class Pass6UnifiedAutocompleteTests: XCTestCase {

    func testUnifiedProviderMatchesIdenticallyAcrossScopesAndTypoTolerance() {
        let store = SuggestionStore()
        let tagSnapshot = SuggestionSnapshot(
            originals: ["Slow Burn", "Slow Build", "Alice/Bob", "Character Alice"],
            frequencies: [120, 40, 85, 50],
            primaryRoles: [.freeform, .freeform, .relationship, .character],
            roleMasks: [
                AO3TagRole.freeform.bitMask,
                AO3TagRole.freeform.bitMask,
                AO3TagRole.relationship.bitMask,
                AO3TagRole.character.bitMask
            ]
        )
        let authorSnapshot = SuggestionSnapshot(
            originals: ["Jane Austen", "Jane Doe"],
            frequencies: [15, 3],
            primaryRoles: [.freeform, .freeform],
            roleMasks: [0, 0]
        )
        let gen = store.invalidate()
        XCTAssertTrue(store.publish(tags: tagSnapshot, authors: authorSnapshot, series: nil, generation: gen))

        // Search bar tag scope and Filter Drawer .tag scope map to the exact same scope
        let filterTagScope = LibrarySuggestionProvider.scope(for: .tag)
        XCTAssertEqual(filterTagScope, .tags(roleMask: nil))

        let searchBarResults = LibrarySuggestionProvider.matchesFromStore(
            query: "Sloow Burn",
            scope: .tags(roleMask: nil),
            store: store,
            limit: 5
        )
        let filterDrawerResults = LibrarySuggestionProvider.matchesFromStore(
            query: "Sloow Burn",
            scope: filterTagScope ?? .tags(roleMask: nil),
            store: store,
            limit: 5
        )
        XCTAssertEqual(searchBarResults.map(\.value), filterDrawerResults.map(\.value))
        XCTAssertEqual(searchBarResults.first?.value, "Slow Burn")

        // Role-masked scope for firstRelationship restricts to relationship tags
        let relScope = LibrarySuggestionProvider.scope(for: .firstRelationship)
        XCTAssertEqual(relScope, .tags(roleMask: AO3TagRole.relationship.bitMask))
        let relResults = LibrarySuggestionProvider.matchesFromStore(
            query: "Alice",
            scope: relScope ?? .tags(roleMask: nil),
            store: store,
            limit: 5
        )
        XCTAssertEqual(relResults.map(\.value), ["Alice/Bob"])

        // Author scope parity
        let authorResults = LibrarySuggestionProvider.matchesFromStore(
            query: "Jane",
            scope: .authors,
            store: store,
            limit: 5
        )
        XCTAssertEqual(authorResults.map(\.value), ["Jane Austen", "Jane Doe"])
    }

    func testCanonicalDebounceWindowIs100ms() {
        XCTAssertEqual(LibrarySuggestionProvider.debounceDuration, .milliseconds(100))
        XCTAssertEqual(LibrarySuggestionProvider.debounceNanoseconds, 100_000_000)
    }

    func testNonAutocompletedFilterFieldsReturnNilScope() {
        XCTAssertNil(LibrarySuggestionProvider.scope(for: .wordCountGT))
        XCTAssertNil(LibrarySuggestionProvider.scope(for: .status))
        XCTAssertNil(LibrarySuggestionProvider.scope(for: .collection))
    }
}
