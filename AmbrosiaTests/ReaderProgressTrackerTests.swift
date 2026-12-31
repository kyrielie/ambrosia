// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Ambrosia

@Suite("ReaderProgressTracker")
struct ReaderProgressTrackerTests {

    @Test("normalizedSpineHref resolves relative segments and trims whitespace")
    func normalizedSpineHrefResolvesSegments() {
        #expect(ReaderProgressTracker.normalizedSpineHref("  OEBPS/./text/../chapters/ch1.xhtml ") == "OEBPS/chapters/ch1.xhtml")
        #expect(ReaderProgressTracker.normalizedSpineHref("") == "")
        #expect(ReaderProgressTracker.normalizedSpineHref("../ch1.xhtml") == "ch1.xhtml")
    }

    @Test("Paginated navigation bounds respect column and spine edges")
    func paginatedNavigationBounds() {
        #expect(!ReaderProgressTracker.canGoPrevious(mode: .paginated, currentColumn: 0, currentSpineIndex: 0))
        #expect(ReaderProgressTracker.canGoPrevious(mode: .paginated, currentColumn: 1, currentSpineIndex: 0))
        #expect(ReaderProgressTracker.canGoPrevious(mode: .paginated, currentColumn: 0, currentSpineIndex: 2))
        #expect(!ReaderProgressTracker.canGoNext(mode: .paginated, currentColumn: 3, totalColumns: 4, currentSpineIndex: 2, totalSpineCount: 3))
        #expect(ReaderProgressTracker.canGoNext(mode: .paginated, currentColumn: 2, totalColumns: 4, currentSpineIndex: 2, totalSpineCount: 3))
        #expect(ReaderProgressTracker.canGoNext(mode: .scroll, currentColumn: 0, totalColumns: 1, currentSpineIndex: 0, totalSpineCount: 1))
    }
}
