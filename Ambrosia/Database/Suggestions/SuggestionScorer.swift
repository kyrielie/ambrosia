import Foundation

/// Strict match class hierarchy where match quality strictly dominates frequency.
public enum SuggestionMatchClass: Int, Comparable, Sendable {
    case exact = 1
    case prefix = 2
    case wordPrefix = 3
    case substring = 4
    case relationshipPermuted = 5
    case acronym = 6
    case fuzzyDistance1 = 7
    case fuzzyDistance2 = 8

    public static func < (lhs: SuggestionMatchClass, rhs: SuggestionMatchClass) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A matched suggestion with value, match class, tag type, and link frequency.
public struct SuggestionMatch: Sendable, Equatable {
    public let value: String
    public let matchClass: SuggestionMatchClass
    public let tagType: AO3TagRole?
    public let frequency: Int
    public let foldedName: String

    public init(
        value: String,
        matchClass: SuggestionMatchClass,
        tagType: AO3TagRole? = nil,
        frequency: Int = 1,
        foldedName: String? = nil
    ) {
        self.value = value
        self.matchClass = matchClass
        self.tagType = tagType
        self.frequency = frequency
        self.foldedName = foldedName ?? SuggestionNormalizer.fold(value)
    }

    /// Primary comparator: matchClass ascending (lower value = better),
    /// frequency descending (higher = better), foldedName ascending (alphabetical tiebreak).
    public static func isBetter(_ first: SuggestionMatch, than second: SuggestionMatch) -> Bool {
        if first.matchClass != second.matchClass {
            return first.matchClass < second.matchClass
        }
        if first.frequency != second.frequency {
            return first.frequency > second.frequency
        }
        return first.foldedName < second.foldedName
    }
}

/// Bounded top-k collector for suggestion matches.
public struct SuggestionCollector {
    private let limit: Int
    private var matches: [SuggestionMatch] = []
    private var seenValues: Set<String> = []

    public init(limit: Int) {
        self.limit = max(1, limit)
    }

    public var count: Int {
        matches.count
    }

    public var isFull: Bool {
        matches.count >= limit && (matches.last?.matchClass == .exact || matches.last?.matchClass == .prefix)
    }

    /// Checks whether the collector has capacity to be improved by a match of this class.
    public func hasCapacity(forClass matchClass: SuggestionMatchClass) -> Bool {
        if matches.count < limit { return true }
        guard let worst = matches.last else { return true }
        return matchClass < worst.matchClass
    }

    /// Inserts a match and ranks it into the bounded top-k list.
    /// If `match.value` is already present, replaces it if the new match is better (Bug B fix).
    public mutating func insert(_ match: SuggestionMatch) {
        if seenValues.contains(match.value) {
            if let existingIdx = matches.firstIndex(where: { $0.value == match.value }),
               SuggestionMatch.isBetter(match, than: matches[existingIdx]) {
                matches[existingIdx] = match
                matches.sort(by: SuggestionMatch.isBetter)
            }
            return
        }

        if matches.count < limit {
            seenValues.insert(match.value)
            matches.append(match)
            matches.sort(by: SuggestionMatch.isBetter)
        } else if let worst = matches.last, SuggestionMatch.isBetter(match, than: worst) {
            seenValues.remove(worst.value)
            seenValues.insert(match.value)
            matches[matches.count - 1] = match
            matches.sort(by: SuggestionMatch.isBetter)
        }
    }

    /// Returns the final sorted top-k results.
    public func finalized() -> [SuggestionMatch] {
        matches
    }
}
