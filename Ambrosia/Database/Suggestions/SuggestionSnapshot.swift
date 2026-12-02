import Foundation

/// Immutable, flat struct-of-arrays snapshot for high-performance, low-memory
/// autocomplete queries across tens of thousands of tags, authors, or series.
public final class SuggestionSnapshot: Sendable {

    /// Concatenated NFD-folded UTF-8 bytes separated by 0x0A ('\n').
    private let blob: [UInt8]

    /// Start byte offset of each candidate in `blob`.
    private let offsets: [UInt32]

    /// Length in bytes of each candidate in `blob`.
    private let lengths: [UInt16]

    /// Usage count (number of linked books) per candidate.
    private let frequencies: [UInt32]

    /// Compact 1-byte representation of `SuggestionTagType`.
    private let tagTypes: [UInt8]

    /// Original-case display strings packed as flat UTF-8 bytes + offsets.
    private let originalUTF8: ContiguousArray<UInt8>
    private let originalOffsets: [Int32]

    /// Returns the original string at `index` on demand (only materialized for top results).
    private func originalString(at index: Int) -> String {
        let start = Int(originalOffsets[index])
        let end = Int(originalOffsets[index + 1])
        return String(bytes: originalUTF8[start..<end], encoding: .utf8) ?? ""
    }

    /// Returns the known `SuggestionTagType` roles for `tagName` (case-insensitive) in memory.
    public func tagRoles(for tagName: String) -> Set<SuggestionTagType> {
        guard !tagTypes.isEmpty, !tagName.isEmpty else { return [] }
        let targetByteCount = tagName.utf8.count
        var roles: Set<SuggestionTagType> = []
        let total = count
        for index in 0..<total {
            let start = Int(originalOffsets[index])
            let end = Int(originalOffsets[index + 1])
            let byteLen = end - start
            // Skip obvious length mismatches without allocating a String.
            guard byteLen <= targetByteCount * 3 + 4 && targetByteCount <= byteLen * 3 + 4 else { continue }
            if originalString(at: index).caseInsensitiveCompare(tagName) == .orderedSame {
                if index < tagTypes.count, let role = SuggestionTagType(rawValue: tagTypes[index]) {
                    roles.insert(role)
                }
            }
        }
        return roles
    }

    /// Packed first-letter initials of up to 4 tokens for fast integer acronym checks.
    private let packedInitials: [UInt32]

    /// Flat CSR inverted index for vocabulary tokens (sorted lexicographically by UTF-8).
    private let tokenUTF8: ContiguousArray<UInt8>
    private let tokenByteOffsets: [Int32]
    private let postingData: [Int32]
    private let postingOffsets: [Int32]

    /// Flat CSR inverted index for entity initials and single letters.
    private let initialsKeyUTF8: ContiguousArray<UInt8>
    private let initialsKeyOffsets: [Int32]
    private let initialsPostingData: [Int32]
    private let initialsPostingOffsets: [Int32]

    public init(
        originals: [String],
        frequencies: [Int],
        types: [SuggestionTagType]? = nil
    ) {
        var blobBytes: [UInt8] = []
        var offsetArr: [UInt32] = []
        var lengthArr: [UInt16] = []
        var freqArr: [UInt32] = []
        var typeArr: [UInt8] = []
        var initialsArr: [UInt32] = []
        var origBytes: ContiguousArray<UInt8> = []
        var origOffs: [Int32] = []
        var postings: [String: [Int32]] = [:]
        var initPostings: [String: [Int32]] = [:]

        blobBytes.reserveCapacity(originals.count * 16)
        offsetArr.reserveCapacity(originals.count)
        lengthArr.reserveCapacity(originals.count)
        freqArr.reserveCapacity(originals.count)
        typeArr.reserveCapacity(originals.count)
        initialsArr.reserveCapacity(originals.count)
        origBytes.reserveCapacity(originals.count * 16)
        origOffs.reserveCapacity(originals.count + 1)

        for (index, original) in originals.enumerated() {
            origOffs.append(Int32(origBytes.count))
            origBytes.append(contentsOf: original.utf8)

            let folded = SuggestionNormalizer.fold(original)
            let foldedBytes = Array(folded.utf8)

            let startOffset = UInt32(blobBytes.count)
            offsetArr.append(startOffset)
            lengthArr.append(UInt16(min(Int(UInt16.max), foldedBytes.count)))
            blobBytes.append(contentsOf: foldedBytes)
            blobBytes.append(0x0A) // separator

            let freqVal = index < frequencies.count ? max(1, frequencies[index]) : 1
            freqArr.append(UInt32(min(Int(UInt32.max), freqVal)))

            let tagType: SuggestionTagType = (types != nil && index < types?.count ?? 0) ? (types?[index] ?? .unknown) : .unknown
            typeArr.append(tagType.rawValue)

            // Acronym initials
            let tokens = SuggestionNormalizer.tokens(of: folded)
            var packed: UInt32 = 0
            for (tokenIdx, token) in tokens.prefix(4).enumerated() {
                if let firstByte = token.utf8.first {
                    packed |= (UInt32(firstByte) << (tokenIdx * 8))
                }
            }
            initialsArr.append(packed)

            // Inverted index for complete tokens
            for token in tokens where token.count >= 2 {
                postings[token, default: []].append(Int32(index))
            }

            // Entity initials for relationship/character candidates (skip long freeform prose tags)
            let hasSeparator = folded.contains("/") || folded.contains("&") || folded.contains(" x ")
            if hasSeparator && tokens.count <= 10 && (tagType == .relationship || tagType == .character || tagType == .unknown) {
                let entities = RelationshipQuery.splitEntities(folded)
                var candidateKeys = Set<String>()

                for entity in entities {
                    let eTokens = SuggestionNormalizer.tokens(of: entity)
                    guard !eTokens.isEmpty else { continue }

                    for eToken in eTokens {
                        if let firstLetter = eToken.first {
                            candidateKeys.insert(String(firstLetter))
                        }
                    }

                    let allInit = eTokens.compactMap { $0.first.map(String.init) }.joined()
                    if allInit.count >= 2 && allInit.count <= 4 {
                        candidateKeys.insert(allInit)
                    }

                    if eTokens.count >= 2,
                       let first = eTokens.first?.first,
                       let last = eTokens.last?.first {
                        candidateKeys.insert("\(first)\(last)")
                    }

                    if eTokens.count >= 3,
                       let nick = eTokens[1].first,
                       let last = eTokens.last?.first {
                        candidateKeys.insert("\(nick)\(last)")
                    }
                }

                for key in candidateKeys {
                    initPostings[key, default: []].append(Int32(index))
                }
            }
        }
        origOffs.append(Int32(origBytes.count))

        let tokenCSR = Self.packCSR(from: postings)
        let initialsCSR = Self.packCSR(from: initPostings)

        self.blob = blobBytes
        self.offsets = offsetArr
        self.lengths = lengthArr
        self.frequencies = freqArr
        self.tagTypes = typeArr
        self.originalUTF8 = origBytes
        self.originalOffsets = origOffs
        self.packedInitials = initialsArr
        self.tokenUTF8 = tokenCSR.keyUTF8
        self.tokenByteOffsets = tokenCSR.keyOffsets
        self.postingData = tokenCSR.postingData
        self.postingOffsets = tokenCSR.postingOffsets
        self.initialsKeyUTF8 = initialsCSR.keyUTF8
        self.initialsKeyOffsets = initialsCSR.keyOffsets
        self.initialsPostingData = initialsCSR.postingData
        self.initialsPostingOffsets = initialsCSR.postingOffsets
    }

    public var count: Int {
        max(0, originalOffsets.count - 1)
    }

    /// Searches the snapshot using the multi-tier ranking pipeline.
    public func search(query rawQuery: String, limit: Int = 8) -> [SuggestionMatch] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var collector = SuggestionCollector(limit: limit)
        let foldedQuery = SuggestionNormalizer.fold(trimmed)
        let queryTokens = SuggestionNormalizer.tokens(of: foldedQuery)
        let relQuery = RelationshipQuery.parse(trimmed)

        // Tier 1: Substring, prefix, and word-prefix matches via blob search
        searchSubstrings(
            foldedQuery: foldedQuery,
            queryTokens: queryTokens,
            collector: &collector
        )

        // Tier 2: Acronym matching (e.g. "au" -> "alternate universe")
        if collector.hasCapacity(forClass: .acronym) && queryTokens.count == 1 && foldedQuery.count >= 2 && foldedQuery.count <= 4 {
            searchAcronyms(foldedQuery: foldedQuery, collector: &collector)
        }

        // Tier 3: Relationship / Token-Set permutation matching
        let isExplicitRel: Bool
        switch relQuery {
        case .explicitEntities:
            isExplicitRel = true
        case .tokenSet:
            isExplicitRel = false
        }

        if isExplicitRel || collector.hasCapacity(forClass: .relationshipPermuted) {
            searchRelationshipPermutations(relQuery: relQuery, queryTokens: queryTokens, collector: &collector)
        }

        // Tier 4: Fuzzy typo matching on token vocabulary
        if collector.hasCapacity(forClass: .fuzzyDistance1) && !queryTokens.isEmpty {
            searchFuzzyVocabulary(queryTokens: queryTokens, relQuery: relQuery, collector: &collector)
        }

        return collector.finalized()
    }

    // MARK: - Search Tiers

    private func searchSubstrings(
        foldedQuery: String,
        queryTokens: [String],
        collector: inout SuggestionCollector
    ) {
        let queryBytes = Array(foldedQuery.utf8)
        guard !queryBytes.isEmpty else { return }

        var searchIndex = 0
        let blobLen = blob.count
        let qLen = queryBytes.count

        while searchIndex + qLen <= blobLen {
            guard let matchOffset = findByteSequence(pattern: queryBytes, in: blob, from: searchIndex) else {
                break
            }

            let candidateIndex = findCandidateIndex(forOffset: matchOffset)
            if candidateIndex >= 0 && candidateIndex < count {
                let candStart = Int(offsets[candidateIndex])
                let candLen = Int(lengths[candidateIndex])
                let isExact = (matchOffset == candStart && qLen == candLen)
                let isPrefix = (matchOffset == candStart)

                let matchClass: SuggestionMatchClass
                if isExact {
                    matchClass = .exact
                } else if isPrefix {
                    matchClass = .prefix
                } else if matchOffset > candStart && (blob[matchOffset - 1] == 0x20 || blob[matchOffset - 1] == 0x2F) {
                    matchClass = .wordPrefix
                } else {
                    matchClass = .substring
                }

                let tagType = SuggestionTagType(rawValue: tagTypes[candidateIndex])
                let foldedStr = String(bytes: blob[candStart..<(candStart + candLen)], encoding: .utf8) ?? ""
                collector.insert(SuggestionMatch(
                    value: originalString(at: candidateIndex),
                    matchClass: matchClass,
                    tagType: tagType,
                    frequency: Int(frequencies[candidateIndex]),
                    foldedName: foldedStr
                ))
            }

            searchIndex = matchOffset + 1
        }
    }

    private func searchAcronyms(foldedQuery: String, collector: inout SuggestionCollector) {
        var expectedPacked: UInt32 = 0
        for (idx, byte) in foldedQuery.utf8.prefix(4).enumerated() {
            expectedPacked |= (UInt32(byte) << (idx * 8))
        }

        for idx in 0..<packedInitials.count where packedInitials[idx] == expectedPacked {
            let tagType = SuggestionTagType(rawValue: tagTypes[idx])
            collector.insert(SuggestionMatch(
                value: originalString(at: idx),
                matchClass: .acronym,
                tagType: tagType,
                frequency: Int(frequencies[idx])
            ))
        }
    }

    private func searchRelationshipPermutations(
        relQuery: RelationshipQuery,
        queryTokens: [String],
        collector: inout SuggestionCollector
    ) {
        guard !queryTokens.isEmpty else { return }

        var candidateSet: Set<Int32>?

        // Separate long tokens (>= 2 chars) from 1-char tokens
        let longTokens = queryTokens.filter { $0.count >= 2 }
        let singleCharTokens = queryTokens.filter { $0.count == 1 }

        if !longTokens.isEmpty {
            for token in longTokens {
                let posts = postings(forPrefix: token)
                if let existing = candidateSet {
                    candidateSet = existing.intersection(posts)
                } else {
                    candidateSet = Set(posts)
                }
            }
        } else if !singleCharTokens.isEmpty {
            // All tokens are 1-character initials (e.g. "h/r", "s/t")
            for token in singleCharTokens {
                let posts = initialsPostingSlice(forKey: token)
                if let existing = candidateSet {
                    candidateSet = existing.intersection(posts)
                } else {
                    candidateSet = Set(posts)
                }
            }
        }

        // Check if query tokens also match entity initials (e.g. "sr/ts", "jb/sr")
        for token in queryTokens where token.count >= 2 && token.count <= 4 {
            let initPosts = initialsPostingSlice(forKey: token)
            if !initPosts.isEmpty {
                if let existing = candidateSet {
                    candidateSet = existing.union(initPosts)
                } else {
                    candidateSet = Set(initPosts)
                }
            }
        }

        let candidatesToCheck = candidateSet ?? Set()
        for candIdx32 in candidatesToCheck {
            let candIdx = Int(candIdx32)
            let original = originalString(at: candIdx)
            let (matches, maxDist, _) = relQuery.matches(candidateName: original, allowTypos: false)
            if matches {
                let tagType = SuggestionTagType(rawValue: tagTypes[candIdx])
                let matchClass: SuggestionMatchClass = (maxDist == 0) ? .relationshipPermuted : .fuzzyDistance1
                collector.insert(SuggestionMatch(
                    value: original,
                    matchClass: matchClass,
                    tagType: tagType,
                    frequency: Int(frequencies[candIdx])
                ))
            }
        }
    }

    private func searchFuzzyVocabulary(
        queryTokens: [String],
        relQuery: RelationshipQuery,
        collector: inout SuggestionCollector
    ) {
        var expandedCandidates = Set<Int32>()
        let vocabCount = max(0, tokenByteOffsets.count - 1)

        for qToken in queryTokens where qToken.count >= 4 {
            let maxDist = TypoDistance.maxDistance(forQueryLength: qToken.count)
            guard maxDist > 0 else { continue }

            for vocabIdx in 0..<vocabCount {
                let tStart = Int(tokenByteOffsets[vocabIdx])
                let tEnd = Int(tokenByteOffsets[vocabIdx + 1])
                let vocabToken = String(bytes: tokenUTF8[tStart..<tEnd], encoding: .utf8) ?? ""
                let dist = TypoDistance.prefixDistance(query: qToken, candidate: vocabToken, maxDistance: maxDist)
                if dist <= maxDist {
                    let pStart = Int(postingOffsets[vocabIdx])
                    let pEnd = Int(postingOffsets[vocabIdx + 1])
                    expandedCandidates.formUnion(postingData[pStart..<pEnd])
                }
            }
        }

        for candIdx32 in expandedCandidates {
            let candIdx = Int(candIdx32)
            let original = originalString(at: candIdx)
            let (matches, maxDist, isPrefix) = relQuery.matches(candidateName: original, allowTypos: true)
            if matches && (maxDist > 0 || isPrefix) {
                let matchClass: SuggestionMatchClass
                if maxDist == 0 && isPrefix {
                    matchClass = .relationshipPermuted
                } else {
                    matchClass = (maxDist == 1) ? .fuzzyDistance1 : .fuzzyDistance2
                }
                let tagType = SuggestionTagType(rawValue: tagTypes[candIdx])
                collector.insert(SuggestionMatch(
                    value: original,
                    matchClass: matchClass,
                    tagType: tagType,
                    frequency: Int(frequencies[candIdx])
                ))
            }
        }
    }

    // MARK: - Helpers

    private struct CSRTable {
        let keyUTF8: ContiguousArray<UInt8>
        let keyOffsets: [Int32]
        let postingData: [Int32]
        let postingOffsets: [Int32]
    }

    private static func packCSR(from map: [String: [Int32]]) -> CSRTable {
        let sortedKeys = map.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var keyBytes: ContiguousArray<UInt8> = []
        var keyOffs: [Int32] = []
        var data: [Int32] = []
        var postOffs: [Int32] = []
        keyOffs.reserveCapacity(sortedKeys.count + 1)
        postOffs.reserveCapacity(sortedKeys.count + 1)
        for key in sortedKeys {
            keyOffs.append(Int32(keyBytes.count))
            keyBytes.append(contentsOf: key.utf8)
            postOffs.append(Int32(data.count))
            if let list = map[key] {
                data.append(contentsOf: list)
            }
        }
        keyOffs.append(Int32(keyBytes.count))
        postOffs.append(Int32(data.count))
        return CSRTable(keyUTF8: keyBytes, keyOffsets: keyOffs, postingData: data, postingOffsets: postOffs)
    }

    private static func lowerBound(
        prefixUTF8: [UInt8],
        keyUTF8: ContiguousArray<UInt8>,
        keyOffsets: [Int32]
    ) -> Int {
        let count = max(0, keyOffsets.count - 1)
        var low = 0
        var high = count - 1
        var answer = count
        while low <= high {
            let mid = (low + high) / 2
            let start = Int(keyOffsets[mid])
            let end = Int(keyOffsets[mid + 1])
            let slice = keyUTF8[start..<end]
            if slice.lexicographicallyPrecedes(prefixUTF8) {
                low = mid + 1
            } else {
                answer = mid
                high = mid - 1
            }
        }
        return answer
    }

    private func initialsPostingSlice(forKey key: String) -> ArraySlice<Int32> {
        let keyBytes = Array(key.utf8)
        let idx = Self.lowerBound(prefixUTF8: keyBytes, keyUTF8: initialsKeyUTF8, keyOffsets: initialsKeyOffsets)
        let count = max(0, initialsKeyOffsets.count - 1)
        guard idx < count else { return [] }
        let start = Int(initialsKeyOffsets[idx])
        let end = Int(initialsKeyOffsets[idx + 1])
        guard initialsKeyUTF8[start..<end].elementsEqual(keyBytes) else { return [] }
        return initialsPostingData[Int(initialsPostingOffsets[idx])..<Int(initialsPostingOffsets[idx + 1])]
    }

    /// Returns postings for all indexed tokens that begin with the given prefix.
    private func postings(forPrefix prefix: String) -> [Int32] {
        let prefixBytes = Array(prefix.utf8)
        let vocabCount = max(0, tokenByteOffsets.count - 1)
        let startIndex = Self.lowerBound(prefixUTF8: prefixBytes, keyUTF8: tokenUTF8, keyOffsets: tokenByteOffsets)

        if startIndex < vocabCount {
            let tokStart = Int(tokenByteOffsets[startIndex])
            let tokEnd = Int(tokenByteOffsets[startIndex + 1])
            if tokenUTF8[tokStart..<tokEnd].elementsEqual(prefixBytes) {
                return Array(postingData[Int(postingOffsets[startIndex])..<Int(postingOffsets[startIndex + 1])])
            }
        }
        guard prefix.count >= 2 else { return [] }

        var results: [Int32] = []
        var seen = Set<Int32>()
        var idx = startIndex
        var matchesCount = 0

        while idx < vocabCount && matchesCount < 50 {
            let tStart = Int(tokenByteOffsets[idx])
            let tEnd = Int(tokenByteOffsets[idx + 1])
            guard tEnd - tStart >= prefixBytes.count,
                  tokenUTF8[tStart..<(tStart + prefixBytes.count)].elementsEqual(prefixBytes) else {
                break
            }
            let pStart = Int(postingOffsets[idx])
            let pEnd = Int(postingOffsets[idx + 1])
            for id in postingData[pStart..<pEnd] where seen.insert(id).inserted {
                results.append(id)
            }
            idx += 1
            matchesCount += 1
        }
        return results
    }

    private func findCandidateIndex(forOffset offset: Int) -> Int {
        var low = 0
        var high = offsets.count - 1
        var answer = 0

        while low <= high {
            let mid = (low + high) / 2
            if offsets[mid] <= UInt32(offset) {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    private func findByteSequence(pattern: [UInt8], in buffer: [UInt8], from startIndex: Int) -> Int? {
        let pLen = pattern.count
        let bLen = buffer.count
        guard pLen > 0, startIndex + pLen <= bLen else { return nil }

        let first = pattern[0]
        var index = startIndex
        let lastPossible = bLen - pLen

        while index <= lastPossible {
            if buffer[index] == first {
                var match = true
                for idx in 1..<pLen where buffer[index + idx] != pattern[idx] {
                    match = false
                    break
                }
                if match { return index }
            }
            index += 1
        }
        return nil
    }
}
