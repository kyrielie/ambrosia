import Foundation
import Observation

/// Owns list/split-view selection state and single-book resolution so
/// `LibraryDisplayController` does not mix selection bookkeeping with query
/// orchestration and hydration.
@Observable
@MainActor
final class LibrarySelectionState {
    var selectedItemID: String?
    var selectedItemIDs: Set<String> = []
    var selectedBook: CalibreBook? {
        didSet {
            onSelectedBookChanged?()
        }
    }

    @ObservationIgnored var onSelectedBookChanged: (() -> Void)?

    func selectedItems(in items: [LibraryItem]) -> [LibraryItem] {
        guard !selectedItemIDs.isEmpty else { return [] }
        return items.filter { selectedItemIDs.contains($0.id) }
    }

    func setSelectedItemID(_ id: String?, items: [LibraryItem]) {
        selectedItemID = id
        resolveSelectedBook(in: items)
    }

    func setSelectedItemIDs(_ ids: Set<String>, items: [LibraryItem]) {
        selectedItemIDs = ids
        let singleID = ids.count == 1 ? ids.first : nil
        if selectedItemID != singleID {
            selectedItemID = singleID
        }
        resolveSelectedBook(in: items)
    }

    func resolveSelectedBook(in items: [LibraryItem]) {
        guard let id = selectedItemID ?? selectedItemIDs.first(where: { _ in selectedItemIDs.count == 1 }) else {
            selectedBook = nil
            return
        }
        for item in items {
            switch item {
            case .book(let book) where item.id == id:
                selectedBook = book
                return
            case .series(let series) where item.id == id:
                selectedBook = series.works.first
                return
            case .orphanedSeriesEntry(let book, _) where item.id == id:
                selectedBook = book
                return
            default:
                continue
            }
        }
        selectedBook = nil
    }

    func clear() {
        selectedItemID = nil
        selectedItemIDs = []
        selectedBook = nil
    }
}
