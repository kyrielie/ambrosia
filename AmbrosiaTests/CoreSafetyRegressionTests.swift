import Foundation
import XCTest
@testable import Ambrosia

final class CoreSafetyRegressionTests: XCTestCase {
    func testTagVariantKeyNormalizationWithoutForceTry() {
        XCTAssertEqual(TagVariantKey.key(for: "Implied A (Marvel)/Y/N"), "/a/reader")
        XCTAssertEqual(TagVariantKey.key(for: "  B & A (Show) - Relationship "), "&a&b")
        XCTAssertEqual(TagVariantKey.key(for: "   "), "")
    }

    func testSuggestionNormalizerWithoutForceTry() {
        XCTAssertEqual(SuggestionNormalizer.normalizeReaderTokens("Steve/Y/N"), "Steve/reader")
        XCTAssertEqual(SuggestionNormalizer.stripParentheticals("Good Omens (TV)"), "Good Omens")
        XCTAssertEqual(SuggestionNormalizer.tokens(of: "Padmé / Y/N"), ["padme", "reader"])
    }
}
