// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure sorting comparators and AO3 cache lookup helpers extracted from
/// `CalibreLibrary+SortedPages.swift` so D4 tie-breaking and nil-last ordering
/// can be verified independently of SQLite connections.
enum CalibreSortedPageStore {

    static func ao3Kudos(ids: [Int], cache: [Int: Int]) -> [Int: Int] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: Int] = [:]
        result.reserveCapacity(ids.count)
        for id in ids {
            if let val = cache[id] { result[id] = val }
        }
        return result
    }

    static func ao3Dates(
        ids: [Int],
        compactCache: [Int: CalibreAO3CacheStore.CompactAO3DatePair],
        overflowCache: [Int: (published: String?, updated: String?)]
    ) -> [Int: (published: String?, updated: String?)] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: (published: String?, updated: String?)] = [:]
        result.reserveCapacity(ids.count)
        for id in ids {
            if let compact = compactCache[id] {
                result[id] = (
                    published: CalibreAO3CacheStore.CompactAO3DatePair.unpack(compact.publishedYMD),
                    updated: CalibreAO3CacheStore.CompactAO3DatePair.unpack(compact.updatedYMD)
                )
            } else if let overflow = overflowCache[id] {
                result[id] = overflow
            }
        }
        return result
    }

    static func sortedByDate(
        books: [CalibreBook],
        field: SortField,
        ascending: Bool,
        ao3Dates: [Int: (published: String?, updated: String?)]
    ) -> [CalibreBook] {
        let isoStyle = Date.ISO8601FormatStyle()
        let keysByID: [Int: (date: String?, title: String)] = Dictionary(
            uniqueKeysWithValues: books.map { book in
                let fallback = book.publishedDate.map { isoStyle.format($0) }
                let dateStr: String?
                if field == .updated {
                    dateStr = ao3Dates[book.id]?.updated ?? ao3Dates[book.id]?.published ?? fallback
                } else {
                    dateStr = ao3Dates[book.id]?.published ?? fallback
                }
                return (book.id, (dateStr, book.title.lowercased()))
            }
        )
        return books.sorted { bookA, bookB in
            let keyA = keysByID[bookA.id]
            let keyB = keysByID[bookB.id]
            switch (keyA?.date, keyB?.date) {
            case let (x?, y?) where x != y:
                return ascending ? x < y : x > y
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            default:
                let titleA = keyA?.title ?? ""
                let titleB = keyB?.title ?? ""
                if titleA != titleB { return titleA < titleB }
                return bookA.id < bookB.id
            }
        }
    }

    static func sortedByAO3Date(
        books: [CalibreBook],
        keyPath: KeyPath<(published: String?, updated: String?), String?>,
        ascending: Bool,
        ao3Dates: [Int: (published: String?, updated: String?)]
    ) -> [CalibreBook] {
        let keysByID: [Int: (date: String?, title: String)] = Dictionary(
            uniqueKeysWithValues: books.map { book in
                (book.id, (ao3Dates[book.id].flatMap { $0[keyPath: keyPath] }, book.title.lowercased()))
            }
        )
        return books.sorted { bookA, bookB in
            let keyA = keysByID[bookA.id]
            let keyB = keysByID[bookB.id]
            switch (keyA?.date, keyB?.date) {
            case let (x?, y?) where x != y:
                return ascending ? x < y : x > y
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            default:
                let titleA = keyA?.title ?? ""
                let titleB = keyB?.title ?? ""
                if titleA != titleB { return titleA < titleB }
                return bookA.id < bookB.id
            }
        }
    }

    static func sortedByWordCount(
        books: [CalibreBook],
        ascending: Bool,
        ao3WordCounts: [Int: Int]
    ) -> [CalibreBook] {
        books.sorted { bookA, bookB in
            let valA = ao3WordCounts[bookA.id]
            let valB = ao3WordCounts[bookB.id]
            switch (valA, valB) {
            case let (vA?, vB?):
                if vA != vB {
                    return ascending ? vA < vB : vA > vB
                }
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            case (nil, nil):
                break
            }
            let cmp = bookA.title.caseInsensitiveCompare(bookB.title)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return bookA.id < bookB.id
        }
    }

    /// Total-order comparator for numeric values with nil-last semantics and
    /// D4 tie-breaking (title ASC, then calibre_id ASC).
    static func compareNumericD4(
        first: (id: Int, val: Int?),
        second: (id: Int, val: Int?),
        titles: [Int: String],
        ascending: Bool
    ) -> Bool {
        switch (first.val, second.val) {
        case let (vA?, vB?):
            if vA != vB {
                return ascending ? vA < vB : vA > vB
            }
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        case (nil, nil):
            break
        }
        let titleA = titles[first.id] ?? ""
        let titleB = titles[second.id] ?? ""
        let cmp = titleA.caseInsensitiveCompare(titleB)
        if cmp != .orderedSame {
            return cmp == .orderedAscending
        }
        return first.id < second.id
    }
}
