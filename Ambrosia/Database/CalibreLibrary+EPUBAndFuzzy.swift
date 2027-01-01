import AmbrosiaQuery
@preconcurrency import SQLite
import Foundation

// MARK: - EPUB path lookup

extension CalibreLibrary {
    /// Finds book IDs whose title (case-insensitive trimmed) and at least one author match.
    func findBookIDs(matchingNormalizedTitle title: String, authors: [String]) -> [Int] {
        let candidateIDs = CalibreEPUBStore.findCandidateBookIDs(
            matchingNormalizedTitle: title,
            db: db
        )
        guard !candidateIDs.isEmpty else { return [] }
        let normalizedAuthors = authors
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !normalizedAuthors.isEmpty else { return candidateIDs }
        let books = booksForIDs(candidateIDs)
        return CalibreEPUBStore.filterBooksByAuthors(books, authors: authors)
    }

    /// Returns the absolute URL of the EPUB file for the given Calibre book ID,
    /// or nil if the book is not found or has no .epub file.
    func epubURL(calibreID: Int) -> URL? {
        CalibreEPUBStore.epubURL(calibreID: calibreID, root: root, db: db)
    }
}

// MARK: - Fuzzy search helper

extension CalibreLibrary {
    static func fuzzyTitleCondition(for query: String) -> (String, [Binding?]) {
        let frag = CalibreSearchSQLBuilder.fuzzyTitleCondition(for: query)
        return (frag.sql, frag.args.sqliteBindings)
    }

    struct VisibilityBookInput: Sendable {
        let id: Int
        let title: String
        let authors: [String]
        let tags: [String]
        let series: [String]
    }

    /// Cache-free, bulk projection for `LibrarySession.recomputeBlockedIDs()`.
    func allVisibilityBookInputs() -> [VisibilityBookInput] {
        CalibreEPUBStore.allVisibilityBookInputs(db: db)
    }

    /// Count books within a given ID set (for the footer when a filter is active).
    func bookCount(ids: [Int]) -> Int {
        CalibreEPUBStore.bookCount(ids: ids, db: db)
    }
}

/// `(st_dev, st_ino)` of a file. Equal identities mean the same file, so a
/// changed identity means it was replaced rather than written in place.
struct CalibreFileIdentity: Equatable {
    let device: UInt64
    let inode: UInt64

    static func of(path: String) -> CalibreFileIdentity? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved),
              let device = attrs[.systemNumber] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber else { return nil }
        return CalibreFileIdentity(device: device.uint64Value, inode: inode.uint64Value)
    }
}
