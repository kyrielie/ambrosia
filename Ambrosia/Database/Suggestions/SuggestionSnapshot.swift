import AmbrosiaShared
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

    /// Compact 1-byte representation of primary `AO3TagRole`.
    private let primaryRoles: [UInt8]

    /// Bitmask of all `AO3TagRole`s held by each tag.
    private let roleMasks: [UInt8]

    /// Flat sorted FNV-1a hashes of folded tag names with known `AO3TagRole`s
    /// and their parallel candidate indices, avoiding per-tag `[Int32]` heap arrays.
    private let sortedFoldedHashes: [UInt64]
    private let sortedFoldedHashIndices: [Int32]

    /// Number of indexed folded-hash entries (0 for snapshots without known tag roles).
    var foldedHashEntryCount: Int {
        sortedFoldedHashes.count
    }

    /// Original-case display strings packed as flat UTF-8 bytes + offsets.
    private let originalUTF8: ContiguousArray<UInt8>
    private let originalOffsets: [Int32]

    /// Returns the original string at `index` on demand (only materialized for top results).
    private func originalString(at index: Int) -> String {
        let start = Int(originalOffsets[index])
        let end = Int(originalOffsets[index + 1])
        return String(bytes: originalUTF8[start..<end], encoding: .utf8) ?? ""
    }

    private static func fnv1a64(_ bytes: some Sequence<UInt8>) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in bytes {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return hash
    }

    /// Returns the known `AO3TagRole` roles for `tagName` (case-insensitive) via binary search.
    public func tagRoles(for tagName: String) -> Set<AO3TagRole> {
        guard !sortedFoldedHashes.isEmpty, !tagName.isEmpty else { return [] }
        let folded = SuggestionNormalizer.fold(tagName)
        let hash = Self.fnv1a64(folded.utf8)

        // Lower-bound binary search for the first matching hash.
        var lo = 0
        var hi = sortedFoldedHashes.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if sortedFoldedHashes[mid] < hash {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        guard lo < sortedFoldedHashes.count, sortedFoldedHashes[lo] == hash else { return [] }

        var roles: Set<AO3TagRole> = []
        var pos = lo
        while pos < sortedFoldedHashes.count, sortedFoldedHashes[pos] == hash {
            let index = Int(sortedFoldedHashIndices[pos])
            let start = Int(offsets[index])
            let len = Int(lengths[index])
            if blob[start..<(start + len)].elementsEqual(folded.utf8) {
                let mask = roleMasks[index]
                if mask != 0 {
                    for role in AO3TagRole.allCases where role != .unknown && (mask & role.bitMask) != 0 {
                        roles.insert(role)
                    }
                } else if let role = AO3TagRole(rawValue: primaryRoles[index]), role != .unknown {
                    roles.insert(role)
                }
            }
            pos += 1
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

    public convenience init(
        originals: [String],
        frequencies: [Int],
        types: [AO3TagRole]? = nil
    ) {
        let primary = types ?? Array(repeating: .unknown, count: originals.count)
        let masks = primary.map(\.bitMask)
        self.init(originals: originals, frequencies: frequencies, primaryRoles: primary, roleMasks: masks)
    }

    public init(
        originals: [String],
        frequencies: [Int],
        primaryRoles: [AO3TagRole],
        roleMasks: [UInt8]
    ) {
        var blobBytes: [UInt8] = []
        var offsetArr: [UInt32] = []
        var lengthArr: [UInt16] = []
        var freqArr: [UInt32] = []
        var primaryArr: [UInt8] = []
        var maskArr: [UInt8] = []
        var foldedHashPairs: [(hash: UInt64, index: Int32)] = []
        var initialsArr: [UInt32] = []
        var origBytes: ContiguousArray<UInt8> = []
        var origOffs: [Int32] = []
        var postings: [String: [Int32]] = [:]
        var initPostings: [String: [Int32]] = [:]

        blobBytes.reserveCapacity(originals.count * 16)
        offsetArr.reserveCapacity(originals.count)
        lengthArr.reserveCapacity(originals.count)
        freqArr.reserveCapacity(originals.count)
        primaryArr.reserveCapacity(originals.count)
        maskArr.reserveCapacity(originals.count)
        let hasAnyKnownRole = primaryRoles.contains { $0 != .unknown } || roleMasks.contains { $0 != 0 }
        if hasAnyKnownRole {
            foldedHashPairs.reserveCapacity(originals.count)
        }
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

            let tagType: AO3TagRole = index < primaryRoles.count ? primaryRoles[index] : .unknown
            let mask: UInt8 = index < roleMasks.count ? roleMasks[index] : tagType.bitMask
            primaryArr.append(tagType.rawValue)
            maskArr.append(mask)
            if hasAnyKnownRole && (tagType != .unknown || mask != 0) {
                foldedHashPairs.append((hash: Self.fnv1a64(foldedBytes), index: Int32(index)))
            }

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
        postings.removeAll(keepingCapacity: false)
        let initialsCSR = Self.packCSR(from: initPostings)
        initPostings.removeAll(keepingCapacity: false)

        if foldedHashPairs.count > 1 {
            foldedHashPairs.sort { lhs, rhs in
                if lhs.hash != rhs.hash { return lhs.hash < rhs.hash }
                return lhs.index < rhs.index
            }
        }
        var hashesArr: [UInt64] = []
        var hashIndicesArr: [Int32] = []
        hashesArr.reserveCapacity(foldedHashPairs.count)
        hashIndicesArr.reserveCapacity(foldedHashPairs.count)
        for pair in foldedHashPairs {
            hashesArr.append(pair.hash)
            hashIndicesArr.append(pair.index)
        }
        foldedHashPairs.removeAll(keepingCapacity: false)

        self.blob = blobBytes
        self.offsets = offsetArr
        self.lengths = lengthArr
        self.frequencies = freqArr
        self.primaryRoles = primaryArr
        self.roleMasks = maskArr
        self.sortedFoldedHashes = hashesArr
        self.sortedFoldedHashIndices = hashIndicesArr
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
    public func search(query rawQuery: String, limit: Int = 8, roleMask: UInt8? = nil) -> [SuggestionMatch] {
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
            roleMask: roleMask,
            collector: &collector
        )

        // Tier 2: Acronym matching (e.g. "au" -> "alternate universe")
        if collector.hasCapacity(forClass: .acronym) && queryTokens.count == 1 && foldedQuery.count >= 2 && foldedQuery.count <= 4 {
            searchAcronyms(foldedQuery: foldedQuery, roleMask: roleMask, collector: &collector)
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
            searchRelationshipPermutations(relQuery: relQuery, queryTokens: queryTokens, roleMask: roleMask, collector: &collector)
        }

        // Tier 4: Fuzzy typo matching on token vocabulary
        if collector.hasCapacity(forClass: .fuzzyDistance1) && !queryTokens.isEmpty {
            searchFuzzyVocabulary(queryTokens: queryTokens, relQuery: relQuery, roleMask: roleMask, collector: &collector)
        }

        return collector.finalized()
    }

    private func matchesRoleMask(_ candidateIndex: Int, roleMask: UInt8?) -> Bool {
        guard let roleMask else { return true }
        return (roleMasks[candidateIndex] & roleMask) != 0
    }

    // MARK: - Search Tiers

    private func searchSubstrings(
        foldedQuery: String,
        queryTokens: [String],
        roleMask: UInt8?,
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
            if candidateIndex >= 0 && candidateIndex < count && matchesRoleMask(candidateIndex, roleMask: roleMask) {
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

                let tagType = AO3TagRole(rawValue: primaryRoles[candidateIndex])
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

    private func searchAcronyms(foldedQuery: String, roleMask: UInt8?, collector: inout SuggestionCollector) {
        var expectedPacked: UInt32 = 0
        for (idx, byte) in foldedQuery.utf8.prefix(4).enumerated() {
            expectedPacked |= (UInt32(byte) << (idx * 8))
        }

        for idx in 0..<packedInitials.count where packedInitials[idx] == expectedPacked && matchesRoleMask(idx, roleMask: roleMask) {
            let tagType = AO3TagRole(rawValue: primaryRoles[idx])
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
        roleMask: UInt8?,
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
            guard matchesRoleMask(candIdx, roleMask: roleMask) else { continue }
            let original = originalString(at: candIdx)
            let (matches, maxDist, _) = relQuery.matches(candidateName: original, allowTypos: false)
            if matches {
                let tagType = AO3TagRole(rawValue: primaryRoles[candIdx])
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
        roleMask: UInt8?,
        collector: inout SuggestionCollector
    ) {
        var expandedCandidates = Set<Int32>()
        let vocabCount = max(0, tokenByteOffsets.count - 1)
        var scratch = TypoDistance.ScratchBuffers()

        for qToken in queryTokens where qToken.count >= 4 {
            let qBytes = Array(qToken.utf8)
            let qLen = qBytes.count
            let maxDist = TypoDistance.maxDistance(forQueryLength: qToken.count)
            guard maxDist > 0 else { continue }

            for vocabIdx in 0..<vocabCount {
                let tStart = Int(tokenByteOffsets[vocabIdx])
                let tEnd = Int(tokenByteOffsets[vocabIdx + 1])
                let cLen = tEnd - tStart
                guard cLen >= qLen - maxDist else { continue }
                let dist = TypoDistance.prefixDistance(
                    queryBytes: qBytes,
                    candidateSlice: tokenUTF8[tStart..<tEnd],
                    maxDistance: maxDist,
                    scratch: &scratch
                )
                if dist <= maxDist {
                    let pStart = Int(postingOffsets[vocabIdx])
                    let pEnd = Int(postingOffsets[vocabIdx + 1])
                    expandedCandidates.formUnion(postingData[pStart..<pEnd])
                }
            }
        }

        for candIdx32 in expandedCandidates {
            let candIdx = Int(candIdx32)
            guard matchesRoleMask(candIdx, roleMask: roleMask) else { continue }
            let original = originalString(at: candIdx)
            let (matches, maxDist, isPrefix) = relQuery.matches(candidateName: original, allowTypos: true)
            if matches && (maxDist > 0 || isPrefix) {
                let matchClass: SuggestionMatchClass
                if maxDist == 0 && isPrefix {
                    matchClass = .relationshipPermuted
                } else {
                    matchClass = (maxDist == 1) ? .fuzzyDistance1 : .fuzzyDistance2
                }
                let tagType = AO3TagRole(rawValue: primaryRoles[candIdx])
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
        guard prefix.count >= 2 else {
            if startIndex < vocabCount {
                let tokStart = Int(tokenByteOffsets[startIndex])
                let tokEnd = Int(tokenByteOffsets[startIndex + 1])
                if tokenUTF8[tokStart..<tokEnd].elementsEqual(prefixBytes) {
                    return Array(postingData[Int(postingOffsets[startIndex])..<Int(postingOffsets[startIndex + 1])])
                }
            }
            return []
        }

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
