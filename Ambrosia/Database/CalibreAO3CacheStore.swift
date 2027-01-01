// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Owns the in-memory AO3 metadata lookup maps pushed from `AmbrosiaMetaDB`
/// into `CalibreLibrary` on library open and after AO3 extraction batches.
///
/// Extracted from `CalibreLibrary` so connection lifecycle, query caching,
/// and bulk AO3 cache eviction/rehydration have clear, testable boundaries.
struct CalibreAO3CacheStore: Sendable {

    /// Compact 8-byte representation of `(published, updated)` YYYY-MM-DD strings.
    /// Zero indicates nil. Non-YMD timestamps fall back to `dateOverflowCache`.
    struct CompactAO3DatePair: Sendable, Equatable {
        let publishedYMD: Int32
        let updatedYMD: Int32

        static func pack(_ raw: String?) -> Int32? {
            guard let raw else { return 0 }
            let utf8 = Array(raw.utf8)
            guard utf8.count == 10, utf8[4] == 45, utf8[7] == 45 else { return nil }
            func digit(_ byte: UInt8) -> Int32? {
                guard byte >= 48 && byte <= 57 else { return nil }
                return Int32(byte - 48)
            }
            guard let y1 = digit(utf8[0]), let y2 = digit(utf8[1]),
                  let y3 = digit(utf8[2]), let y4 = digit(utf8[3]),
                  let m1 = digit(utf8[5]), let m2 = digit(utf8[6]),
                  let d1 = digit(utf8[8]), let d2 = digit(utf8[9]) else {
                return nil
            }
            let year = y1 * 1000 + y2 * 100 + y3 * 10 + y4
            let month = m1 * 10 + m2
            let day = d1 * 10 + d2
            guard year > 0, (1...12).contains(month), (1...31).contains(day) else { return nil }
            return year * 10_000 + month * 100 + day
        }

        static func unpack(_ packed: Int32) -> String? {
            guard packed > 0 else { return nil }
            let year = packed / 10_000
            let month = (packed / 100) % 100
            let day = packed % 100
            return String(format: "%04d-%02d-%02d", year, month, day)
        }
    }

    var wordCountCache: [Int: Int] = [:]
    var kudosCache: [Int: Int] = [:]
    var compactDateCache: [Int: CompactAO3DatePair] = [:]
    var dateOverflowCache: [Int: (published: String?, updated: String?)] = [:]
    var crossoverIDCache: Set<Int> = []
    var numericWorkIDCache: [Int: Int64] = [:]
    var workIDOverflowCache: [Int: String] = [:]
    var duplicateLoserIDCache: Set<Int> = []
    private(set) var isEvicted: Bool = false

    // swiftlint:disable:next function_parameter_count
    mutating func update(
        wordCounts: [Int: Int],
        kudos: [Int: Int],
        dates: [Int: (published: String?, updated: String?)],
        crossoverIDs: Set<Int>,
        workIDs: [Int: String],
        anthologyIDs: Set<Int>
    ) {
        isEvicted = false
        wordCountCache = wordCounts
        kudosCache = kudos

        var compactDates: [Int: CompactAO3DatePair] = [:]
        compactDates.reserveCapacity(dates.count)
        var overflowDates: [Int: (published: String?, updated: String?)] = [:]
        for (id, pair) in dates {
            if let pub = CompactAO3DatePair.pack(pair.published),
               let upd = CompactAO3DatePair.pack(pair.updated) {
                compactDates[id] = CompactAO3DatePair(publishedYMD: pub, updatedYMD: upd)
            } else {
                overflowDates[id] = pair
            }
        }
        compactDateCache = compactDates
        dateOverflowCache = overflowDates
        crossoverIDCache = crossoverIDs

        var numericWorkIDs: [Int: Int64] = [:]
        numericWorkIDs.reserveCapacity(workIDs.count)
        var overflowWorkIDs: [Int: String] = [:]
        for (id, workID) in workIDs {
            if let num = Int64(workID), String(num) == workID {
                numericWorkIDs[id] = num
            } else {
                overflowWorkIDs[id] = workID
            }
        }
        numericWorkIDCache = numericWorkIDs
        workIDOverflowCache = overflowWorkIDs
        duplicateLoserIDCache = DuplicateBookDetector.loserIDs(
            workIDs: workIDs,
            dates: dates,
            anthologyIDs: anthologyIDs,
            wordCounts: wordCounts
        )
    }

    mutating func evictForIdle() {
        wordCountCache.removeAll(keepingCapacity: false)
        kudosCache.removeAll(keepingCapacity: false)
        compactDateCache.removeAll(keepingCapacity: false)
        dateOverflowCache.removeAll(keepingCapacity: false)
        crossoverIDCache.removeAll(keepingCapacity: false)
        numericWorkIDCache.removeAll(keepingCapacity: false)
        workIDOverflowCache.removeAll(keepingCapacity: false)
        duplicateLoserIDCache.removeAll(keepingCapacity: false)
        isEvicted = true
    }

    var hasKudosData: Bool {
        !kudosCache.isEmpty
    }

    func ao3WorkIDEntries(matching workID: String) -> [Int: String] {
        var result: [Int: String] = [:]
        if let num = Int64(workID), String(num) == workID {
            for (calibreID, cachedNum) in numericWorkIDCache where cachedNum == num {
                result[calibreID] = workID
            }
        }
        for (calibreID, cachedWorkID) in workIDOverflowCache where cachedWorkID == workID {
            result[calibreID] = cachedWorkID
        }
        return result
    }

    func wordCounts(ids: [Int]) -> [Int: Int] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int: Int] = [:]
        result.reserveCapacity(ids.count)
        for id in ids {
            if let val = wordCountCache[id] { result[id] = val }
        }
        return result
    }
}
