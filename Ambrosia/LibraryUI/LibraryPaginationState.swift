import Foundation
import Observation

/// Owns page-number, SQL offset frontier, and next/previous page state for
/// `LibraryDisplayController`.
@Observable
@MainActor
final class LibraryPaginationState {
    var offsetState = PagingOffsetState()
    var hasNextPage = false
    let pageSize: Int

    init(pageSize: Int = 25) {
        self.pageSize = pageSize
    }

    var hasPreviousPage: Bool { offsetState.currentPage > 0 }
    var pageFetchLimit: Int { (pageSize * 3) + 1 }

    func resetForNewFilter() {
        offsetState.resetForNewFilter()
    }

    @discardableResult
    func advancePageIfPossible() -> Bool {
        guard hasNextPage else { return false }
        offsetState.currentPage += 1
        return true
    }

    @discardableResult
    func retreatPageIfPossible() -> Bool {
        guard offsetState.currentPage > 0 else { return false }
        offsetState.currentPage -= 1
        return true
    }
}
