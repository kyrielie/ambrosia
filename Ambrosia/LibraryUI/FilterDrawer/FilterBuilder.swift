import Foundation
import SQLite

// MARK: - FilterBuilder

struct FilterBuilder {

    let library: CalibreLibrary
    let ftsLibrary: CalibreFTSLibrary?

    /// §4.3 (Phase 3): needed for authorName rules -- `book_authors` lives in
    /// ambrosia_meta.db, a separate connection from `library`'s Calibre
    /// metadata.db (§1's Option A), so matching against it can't ride along
    /// on `library`'s own connection. Optional/nil-defaulted like this
    /// struct's other dependencies; a nil metaDB just means authorName rules
    /// fall back to Calibre-only matching (see `CalibreLibrary.authorMatchIDs`).
    let metaDB: AmbrosiaMetaDB?

    /// Pre-resolved synonym expansions for tag rule values, keyed by raw value.
    /// Populated async by the call site via `AmbrosiaMetaDB.expandedTerms(for:)`
    /// before the `Task.detached` is launched (Invariant 10).
    let tagExpansions: [String: [String]]

    /// Session-level cache of global per-rule match sets (plan PR J), and the
    /// `book_tags` revision the entries are valid for. Both optional: without a
    /// cache the builder uses only its per-call memo.
    let ruleMatchCache: RuleMatchCache?
    let bookTagsRevision: Int

    init(library: CalibreLibrary, ftsLibrary: CalibreFTSLibrary? = nil,
         metaDB: AmbrosiaMetaDB? = nil,
         tagExpansions: [String: [String]] = [:],
         ruleMatchCache: RuleMatchCache? = nil,
         bookTagsRevision: Int = 0) {
        self.library = library
        self.ftsLibrary = ftsLibrary
        self.metaDB = metaDB
        self.tagExpansions = tagExpansions
        self.ruleMatchCache = ruleMatchCache
        self.bookTagsRevision = bookTagsRevision
    }

    /// Actor isolation on `CalibreLibrary`/`CalibreFTSLibrary` provides serialization
    /// (and off-main execution, since neither is `@MainActor`-isolated) for every
    /// query this makes — no manual `Task.detached` dispatch needed anymore.
    func matchingIDs(
        expression: FilterExpression,
        collectionMap: [String: Set<Int>] = [:],
        statusMap: [AO3CompletionStatus: Set<Int>] = [:],
        fulltextMap: [String: Set<Int>] = [:],
        crossoverMap: Set<Int> = [],
        wordCountFallbackMap: [Int: Int]? = nil,
        kudosFallbackMap: [Int: Int]? = nil,
        seriesNamesMap: [Int: [String]] = [:],
        candidateIDs: Set<Int>? = nil
    ) async -> FilterResult {
        await matchingIDsSync(
            expression: expression,
            collectionMap: collectionMap,
            statusMap: statusMap,
            fulltextMap: fulltextMap,
            crossoverMap: crossoverMap,
            wordCountFallbackMap: wordCountFallbackMap,
            kudosFallbackMap: kudosFallbackMap,
            seriesNamesMap: seriesNamesMap,
            candidateIDs: candidateIDs
        )
    }

    /// Evaluate a full FilterExpression (multiple groups joined by groupConjunction).
    private func matchingIDsSync(expression: FilterExpression,
                                 collectionMap: [String: Set<Int>] = [:],
                                 statusMap: [AO3CompletionStatus: Set<Int>] = [:],
                                 fulltextMap: [String: Set<Int>] = [:],
                                 crossoverMap: Set<Int> = [],
                                 wordCountFallbackMap: [Int: Int]? = nil,
                                 kudosFallbackMap: [Int: Int]? = nil,
                                 seriesNamesMap: [Int: [String]] = [:],
                                 candidateIDs: Set<Int>? = nil) async -> FilterResult {
        let start = LibraryFilterDebug.now()
        LibraryFilterDebug.log("matchingIDs.start", [
            "mode": "explicitIDs",
            "rules": LibraryFilterDebug.summary(expression: expression)
        ])
        let completeGroups = expression.groups.filter(\.isComplete)
        guard !completeGroups.isEmpty else {
            let result = FilterResult(calibreIDs: [], totalCount: await library.bookCount())
            LibraryFilterDebug.log("matchingIDs.end", [
                "mode": "explicitIDs",
                "ids": result.calibreIDs.count,
                "count": result.totalCount,
                "elapsedMS": LibraryFilterDebug.elapsedMS(since: start)
            ])
            return result
        }

        let allCompleteRules = completeGroups.flatMap(\.completeRules)
        let resolvedWordCountMap: [Int: Int]?
        if let wordCountFallbackMap {
            resolvedWordCountMap = wordCountFallbackMap
        } else if allCompleteRules.contains(where: { $0.field == .wordCountGT || $0.field == .wordCountLT }) {
            resolvedWordCountMap = await library.ao3WordCountCache
        } else {
            resolvedWordCountMap = nil
        }

        let resolvedKudosMap: [Int: Int]?
        if let kudosFallbackMap {
            resolvedKudosMap = kudosFallbackMap
        } else if allCompleteRules.contains(where: { $0.field == .kudosGT || $0.field == .kudosLT }) {
            resolvedKudosMap = await library.ao3KudosCache
        } else {
            resolvedKudosMap = nil
        }

        let fulltextGroups: [(rules: [FilterRule], conjunction: FilterConjunction)] = completeGroups.compactMap { group in
            let rules = group.completeRules.filter { $0.field == .fulltext }
            guard !rules.isEmpty else { return nil }
            return (rules, group.conjunction)
        }
        let nonFulltextGroups = completeGroups.compactMap { group -> FilterGroup? in
            let rules = group.completeRules.filter { $0.field != .fulltext }
            guard !rules.isEmpty else { return nil }
            return FilterGroup(rules: rules, conjunction: group.conjunction)
        }

        // Per-call invariants, fetched once instead of once per group or rule.
        let needsTagCoverage = metaDB != nil && nonFulltextGroups.contains { group in
            group.completeRules.contains(where: Self.isTagFamilyRule)
        }
        // With `candidateIDs` the starting set of every group is the candidates, so
        // the whole-library id list is only needed to derive the tag coverage
        // partition.
        let needsAllIDs = (nonFulltextGroups.isEmpty && candidateIDs == nil) || needsTagCoverage
            || (candidateIDs == nil && nonFulltextGroups.contains { group in
                !group.completeRules.contains(where: Self.isSQLRule)
            })
        let allIDs: [Int]? = needsAllIDs ? await library.allCalibreIDs() : nil
        let tagCoverage: TagCoverage? = needsTagCoverage ? await loadTagCoverage(allIDs: allIDs ?? []) : nil
        var memo = RuleMatchMemo()

        var groupResults: [Set<Int>] = []
        for group in nonFulltextGroups {
            let ids = await matchingIDsForGroup(group,
                                                collectionMap: collectionMap,
                                                statusMap: statusMap,
                                                crossoverMap: crossoverMap,
                                                wordCountFallbackMap: resolvedWordCountMap,
                                                kudosFallbackMap: resolvedKudosMap,
                                                seriesNamesMap: seriesNamesMap,
                                                allIDs: allIDs,
                                                tagCoverage: tagCoverage,
                                                candidateIDs: candidateIDs,
                                                memo: &memo)
            // Every phase only filters, so the group result is already a subset
            // of the candidates; the intersection is a cheap guard for the SQL
            // and empty-group paths.
            if let candidateIDs {
                groupResults.append(Set(ids).intersection(candidateIDs))
            } else {
                groupResults.append(Set(ids))
            }
        }

        var finalIDSet: Set<Int>
        if groupResults.isEmpty {
            finalIDSet = candidateIDs ?? Set(allIDs ?? [])
        } else {
            switch expression.groupConjunction {
            case .or:
                finalIDSet = groupResults.reduce(Set<Int>()) { $0.union($1) }
            case .and:
                guard let first = groupResults.first else { finalIDSet = []; break }
                finalIDSet = groupResults.dropFirst().reduce(first) { $0.intersection($1) }
            }
        }

        if !fulltextGroups.isEmpty {
            finalIDSet = await applyFulltextGroupsAsGlobalRefinement(
                fulltextGroups,
                groupConjunction: expression.groupConjunction,
                to: finalIDSet,
                fulltextMap: fulltextMap
            )
        }

        let finalIDs = Array(finalIDSet).sorted()
        let result = FilterResult(calibreIDs: finalIDs, totalCount: finalIDs.count)
        LibraryFilterDebug.log("matchingIDs.end", [
            "mode": "explicitIDs",
            "ids": finalIDs.count,
            "count": result.totalCount,
            "elapsedMS": LibraryFilterDebug.elapsedMS(since: start)
        ])
        return result
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func matchingIDsForGroup(_ group: FilterGroup,
                                     collectionMap: [String: Set<Int>],
                                     statusMap: [AO3CompletionStatus: Set<Int>],
                                     crossoverMap: Set<Int> = [],
                                     wordCountFallbackMap: [Int: Int]? = nil,
                                     kudosFallbackMap: [Int: Int]? = nil,
                                     seriesNamesMap: [Int: [String]] = [:],
                                     allIDs: [Int]? = nil,
                                     tagCoverage: TagCoverage? = nil,
                                     candidateIDs: Set<Int>? = nil,
                                     memo: inout RuleMatchMemo) async -> [Int] {
        let complete = group.completeRules
        guard !complete.isEmpty else {
            if let candidateIDs { return Array(candidateIDs) }
            return await resolvedAllIDs(allIDs)
        }

        // Partition into SQL-evaluated vs in-memory-evaluated rules.
        // §6: .crossover is in-memory (backed by ao3_metadata fandoms).
        // §2a: .wordCountGT/.wordCountLT are SQL when custom column configured,
        //      in-memory via wordCountFallbackMap when not.
        // Phase 5: .series is in-memory (backed by AmbrosiaMetaDB's series_cache
        //      via seriesNamesMap), replacing the direct Calibre books_series_link/
        //      series SQL join — see §6 of the dependency-reduction plan.
        // §4.3 (Phase 3): .authorName is always in-memory now -- book_authors
        //      lives in ambrosia_meta.db, a separate connection metadata.db
        //      SQL can't reach (§1's Option A), unlike word count/kudos which
        //      only fall back to in-memory when unconfigured.
        // Phase 4: .tag/.rating/.warning/.category are in-memory (backed by
        //      AmbrosiaMetaDB's book_tags, unioned with a Calibre-side fallback
        //      for non-AO3 books via CalibreLibrary.tagFamilyMatchIDs) — see
        //      §5 of the dependency-reduction plan. Same dual-source-by-
        //      exclusion shape as .authorName above.
        let sqlRules        = complete.filter(Self.isSQLRule)
        let collectionRules = complete.filter { $0.field == .collection }
        let statusRules     = complete.filter { $0.field == .status }
        let crossoverRules  = complete.filter { $0.field == .crossover }  // §6
        let seriesRules     = complete.filter { $0.field == .series }     // Phase 5
        let authorRules     = complete.filter { $0.field == .authorName }  // §4.3 (Phase 3)
        let tagFamilyRules  = complete.filter(Self.isTagFamilyRule)  // Phase 4
        let listedRules     = complete.filter(Self.isListedRule)
        let numericRules    = complete.filter(Self.isNumericRule)

        if group.conjunction == .or {
            let baseIDsList = if let candidateIDs { Array(candidateIDs) } else { await resolvedAllIDs(allIDs) }
            let context = OrGroupContext(
                baseSet: Set(baseIDsList),
                collectionMap: collectionMap,
                statusMap: statusMap,
                crossoverMap: crossoverMap,
                wordCountFallbackMap: wordCountFallbackMap,
                kudosFallbackMap: kudosFallbackMap,
                seriesNamesMap: seriesNamesMap,
                tagCoverage: tagCoverage
            )
            return await matchingIDsForOrGroup(rules: complete, context: context, memo: &memo)
        }

        // SQL rules: pass word-count rules through SQL if custom column is available;
        // signal nil back (by returning nil from sqlFragment) when not — handle below.
        var ids: [Int]
        if sqlRules.isEmpty {
            if let candidateIDs {
                ids = Array(candidateIDs)
            } else {
                ids = await resolvedAllIDs(allIDs)
            }
        } else {
            ids = await library.calibreIDs(matchingRules: sqlRules,
                                           conjunction: group.conjunction,
                                           wordCountFallbackMap: wordCountFallbackMap,
                                           kudosFallbackMap: kudosFallbackMap,
                                           tagExpansions: tagExpansions)
            if let candidateIDs { ids = ids.filter { candidateIDs.contains($0) } }
        }

        if Task.isCancelled { return [] }

        // Apply collection rules in-memory
        if !collectionRules.isEmpty {
            var idSet = Set(ids)
            for rule in collectionRules {
                let memberIDs = collectionMap[rule.value] ?? []
                switch rule.op {
                case .equals:    idSet = idSet.intersection(memberIDs)
                case .notEquals: idSet = idSet.subtracting(memberIDs)
                default:         break
                }
            }
            ids = Array(idSet)
        }

        if Task.isCancelled { return [] }

        // Apply status rules in-memory (§5: uses renamed AO3CompletionStatus cases)
        if !statusRules.isEmpty {
            var idSet = Set(ids)
            for rule in statusRules {
                guard let status = AO3CompletionStatus(userValue: rule.value) else { continue }
                let memberIDs = statusMap[status] ?? []
                switch rule.op {
                case .equals:    idSet = idSet.intersection(memberIDs)
                case .notEquals: idSet = idSet.subtracting(memberIDs)
                default:         break
                }
            }
            ids = Array(idSet)
        }

        // §6: Apply crossover rules in-memory (crossoverMap = Set<Int> of IDs with fandoms.count > 1)
        if !crossoverRules.isEmpty {
            var idSet = Set(ids)
            for rule in crossoverRules {
                switch rule.op {
                case .equals:    idSet = idSet.intersection(crossoverMap)
                case .notEquals: idSet = idSet.subtracting(crossoverMap)
                default:         break
                }
            }
            ids = Array(idSet)
        }

        // Phase 5: apply series rules in-memory against series_cache (via
        // seriesNamesMap, keyed by calibre_id -> that book's series_cache
        // series_name values). series_cache already carries a row — genuine
        // AO3 or Calibre-fallback — for every book, so unlike Phases 3/4 this
        // needs no union with a Calibre-side exclusion query; the map alone
        // is a complete partition of the library.
        if !seriesRules.isEmpty {
            var idSet = Set(ids)
            for rule in seriesRules {
                idSet = idSet.filter { id in
                    seriesRuleMatches(rule, names: seriesNamesMap[id] ?? [])
                }
            }
            ids = Array(idSet)
        }

        // §4.3 (Phase 3): apply authorName rules in-memory. book_authors lives in
        // ambrosia_meta.db, a separate connection from Calibre's metadata.db, so
        // this can no longer be a single SQL query (§1's Option A) -- each rule's
        // positive match set comes from CalibreLibrary.authorMatchIDs (which
        // itself unions book_authors with a Calibre-side fallback for books
        // book_authors doesn't cover) and is combined the same way collection/
        // status membership maps are above. notContains/notEquals subtract the
        // same positive set contains/equals would intersect with -- correct only
        // because of the book_authors/Calibre-fallback partition invariant
        // documented on CalibreLibrary.authorMatchIDs.
        if !authorRules.isEmpty {
            var idSet = Set(ids)
            if group.conjunction == .and {
                for rule in authorRules {
                    let memberIDs = await library.authorMatchIDs(
                        nameFragment: rule.value.trimmingCharacters(in: .whitespaces),
                        op: rule.op, metaDB: metaDB
                    )
                    switch rule.op {
                    case .contains, .equals, .startsWith, .matchesWord, .matchesRegex: idSet = idSet.intersection(memberIDs)
                    case .notContains, .notEquals, .notMatchesWord, .notMatchesRegex:
                        idSet = idSet.subtracting(memberIDs)
                    case .ratingAtMost, .ratingAtLeast:    break
                    }
                }
            } else {
                var unionIDs = Set<Int>()
                for rule in authorRules {
                    let memberIDs = await library.authorMatchIDs(
                        nameFragment: rule.value.trimmingCharacters(in: .whitespaces),
                        op: rule.op, metaDB: metaDB
                    )
                    switch rule.op {
                    case .contains, .equals, .startsWith, .matchesWord, .matchesRegex: unionIDs.formUnion(idSet.intersection(memberIDs))
                    case .notContains, .notEquals, .notMatchesWord, .notMatchesRegex:
                        unionIDs.formUnion(idSet.subtracting(memberIDs))
                    case .ratingAtMost, .ratingAtLeast:    break
                    }
                }
                idSet = unionIDs
            }
            ids = Array(idSet)
        }

        if Task.isCancelled { return [] }

        // Phase 4 (§5.4): apply tag/rating/warning/category rules in-memory.
        // Same shape as .authorName above: each rule's positive match set
        // comes from CalibreLibrary.tagFamilyMatchIDs (book_tags unioned with
        // a Calibre-side fallback for non-AO3 books), then intersected/
        // subtracted against the running id set. ratingAtMost/ratingAtLeast
        // have no negated counterpart (absolute range checks), so they only
        // ever intersect.
        if !tagFamilyRules.isEmpty {
            var idSet = Set(ids)
            if group.conjunction == .and {
                let orderedRules = AndGroupOrdering.order(tagFamilyRules) { rule in
                    memo.sets[RuleMatchKey(rule: rule, tagExpansions: tagExpansions)]?.count
                }
                for rule in orderedRules {
                    // An empty running set cannot grow again in an AND group.
                    if idSet.isEmpty { break }
                    let memberIDs = await tagRuleMembers(rule, candidates: idSet,
                                                         coverage: tagCoverage, memo: &memo)
                    switch rule.op {
                    case .contains, .equals, .startsWith, .ratingAtMost, .ratingAtLeast, .matchesWord, .matchesRegex:
                        idSet = idSet.intersection(memberIDs)
                    case .notContains, .notEquals, .notMatchesWord, .notMatchesRegex:
                        idSet = idSet.subtracting(memberIDs)
                    }
                }
            } else {
                var unionIDs = Set<Int>()
                for rule in tagFamilyRules {
                    let memberIDs = await tagRuleMembers(rule, candidates: idSet,
                                                         coverage: tagCoverage, memo: &memo)
                    switch rule.op {
                    case .contains, .equals, .startsWith, .ratingAtMost, .ratingAtLeast, .matchesWord, .matchesRegex:
                        unionIDs.formUnion(idSet.intersection(memberIDs))
                    case .notContains, .notEquals, .notMatchesWord, .notMatchesRegex:
                        unionIDs.formUnion(idSet.subtracting(memberIDs))
                    }
                }
                idSet = unionIDs
            }
            ids = Array(idSet)
        }

        if Task.isCancelled { return [] }

        // Phase 4b: apply listed rules (firstRelationship, firstCharacter, relationshipCount)
        if !listedRules.isEmpty {
            var idSet = Set(ids)
            if group.conjunction == .and {
                for rule in listedRules {
                    if idSet.isEmpty { break }
                    let memberIDs = await listedRuleMembers(rule, memo: &memo)
                    switch rule.op {
                    case .equals:
                        idSet = idSet.intersection(memberIDs)
                    case .notEquals:
                        let coverage = await listedCoverage(rule)
                        idSet = idSet.intersection(coverage).subtracting(memberIDs)
                    default:
                        break
                    }
                }
            } else {
                var unionIDs = Set<Int>()
                for rule in listedRules {
                    let memberIDs = await listedRuleMembers(rule, memo: &memo)
                    switch rule.op {
                    case .equals:
                        unionIDs.formUnion(idSet.intersection(memberIDs))
                    case .notEquals:
                        let coverage = await listedCoverage(rule)
                        unionIDs.formUnion(idSet.intersection(coverage).subtracting(memberIDs))
                    default:
                        break
                    }
                }
                idSet = unionIDs
            }
            ids = Array(idSet)
        }

        if !numericRules.isEmpty {
            var idSet = Set(ids)
            for rule in numericRules {
                idSet = idSet.filter { Self.matchesNumericRule(rule, id: $0, wordCountMap: wordCountFallbackMap, kudosMap: kudosFallbackMap) }
            }
            ids = Array(idSet)
        }

        return ids
    }

    private struct OrGroupContext {
        let baseSet: Set<Int>
        let collectionMap: [String: Set<Int>]
        let statusMap: [AO3CompletionStatus: Set<Int>]
        let crossoverMap: Set<Int>
        let wordCountFallbackMap: [Int: Int]?
        let kudosFallbackMap: [Int: Int]?
        let seriesNamesMap: [Int: [String]]
        let tagCoverage: TagCoverage?
    }

    private func matchingIDsForOrGroup(
        rules: [FilterRule],
        context: OrGroupContext,
        memo: inout RuleMatchMemo
    ) async -> [Int] {
        let baseSet = context.baseSet
        let sqlRules        = rules.filter(Self.isSQLRule)
        let collectionRules = rules.filter { $0.field == .collection }
        let statusRules     = rules.filter { $0.field == .status }
        let crossoverRules  = rules.filter { $0.field == .crossover }
        let seriesRules     = rules.filter { $0.field == .series }
        let authorRules     = rules.filter { $0.field == .authorName }
        let tagFamilyRules  = rules.filter(Self.isTagFamilyRule)
        let listedRules     = rules.filter(Self.isListedRule)
        let numericRules    = rules.filter(Self.isNumericRule)

        var unionIDs = Set<Int>()

        if !sqlRules.isEmpty {
            let sqlIDs = await library.calibreIDs(
                matchingRules: sqlRules,
                conjunction: .or,
                wordCountFallbackMap: context.wordCountFallbackMap,
                kudosFallbackMap: context.kudosFallbackMap,
                tagExpansions: tagExpansions
            )
            unionIDs.formUnion(baseSet.intersection(sqlIDs))
        }

        for rule in collectionRules {
            let memberIDs = context.collectionMap[rule.value] ?? []
            switch rule.op {
            case .equals:    unionIDs.formUnion(baseSet.intersection(memberIDs))
            case .notEquals: unionIDs.formUnion(baseSet.subtracting(memberIDs))
            default:         break
            }
        }

        for rule in statusRules {
            guard let status = AO3CompletionStatus(userValue: rule.value) else { continue }
            let memberIDs = context.statusMap[status] ?? []
            switch rule.op {
            case .equals:    unionIDs.formUnion(baseSet.intersection(memberIDs))
            case .notEquals: unionIDs.formUnion(baseSet.subtracting(memberIDs))
            default:         break
            }
        }

        for rule in crossoverRules {
            switch rule.op {
            case .equals:    unionIDs.formUnion(baseSet.intersection(context.crossoverMap))
            case .notEquals: unionIDs.formUnion(baseSet.subtracting(context.crossoverMap))
            default:         break
            }
        }

        for rule in seriesRules {
            unionIDs.formUnion(baseSet.filter { seriesRuleMatches(rule, names: context.seriesNamesMap[$0] ?? []) })
        }

        for rule in authorRules {
            let memberIDs = await library.authorMatchIDs(
                nameFragment: rule.value.trimmingCharacters(in: .whitespaces),
                op: rule.op,
                metaDB: metaDB
            )
            switch rule.op {
            case .contains, .equals, .startsWith, .matchesWord, .matchesRegex:
                unionIDs.formUnion(baseSet.intersection(memberIDs))
            case .notContains, .notEquals, .notMatchesWord, .notMatchesRegex:
                unionIDs.formUnion(baseSet.subtracting(memberIDs))
            case .ratingAtMost, .ratingAtLeast:
                break
            }
        }

        for rule in tagFamilyRules {
            let memberIDs = await tagRuleMembers(rule, candidates: baseSet, coverage: context.tagCoverage, memo: &memo)
            switch rule.op {
            case .contains, .equals, .startsWith, .ratingAtMost, .ratingAtLeast, .matchesWord, .matchesRegex:
                unionIDs.formUnion(baseSet.intersection(memberIDs))
            case .notContains, .notEquals, .notMatchesWord, .notMatchesRegex:
                unionIDs.formUnion(baseSet.subtracting(memberIDs))
            }
        }

        for rule in listedRules {
            let memberIDs = await listedRuleMembers(rule, memo: &memo)
            switch rule.op {
            case .equals:
                unionIDs.formUnion(baseSet.intersection(memberIDs))
            case .notEquals:
                let coverage = await listedCoverage(rule)
                unionIDs.formUnion(baseSet.intersection(coverage).subtracting(memberIDs))
            default:
                break
            }
        }

        for rule in numericRules {
            unionIDs.formUnion(baseSet.filter {
                Self.matchesNumericRule(rule, id: $0, wordCountMap: context.wordCountFallbackMap, kudosMap: context.kudosFallbackMap)
            })
        }

        return Array(unionIDs)
    }

    /// `??` cannot take an `await` on its right-hand side, so the "use the
    /// pre-fetched list or fetch it" choice is spelled out here.
    private func resolvedAllIDs(_ allIDs: [Int]?) async -> [Int] {
        if let allIDs { return allIDs }
        return await library.allCalibreIDs()
    }

    /// Rules evaluated by Calibre SQL. Every other field is evaluated in
    /// memory by one of the phases in `matchingIDsForGroup`.
    private static func isSQLRule(_ rule: FilterRule) -> Bool {
        switch rule.field {
        case .collection, .status, .fulltext, .crossover, .series, .authorName,
             .tag, .rating, .warning, .category,
             .firstRelationship, .firstCharacter, .relationshipCount,
             .wordCountGT, .wordCountLT, .kudosGT, .kudosLT:
            return false
        default:
            return true
        }
    }

    private static func isTagFamilyRule(_ rule: FilterRule) -> Bool {
        rule.field == .tag || rule.field == .rating || rule.field == .warning || rule.field == .category
    }

    private static func isListedRule(_ rule: FilterRule) -> Bool {
        rule.field == .firstRelationship || rule.field == .firstCharacter || rule.field == .relationshipCount
    }

    private static func isNumericRule(_ rule: FilterRule) -> Bool {
        rule.field == .wordCountGT || rule.field == .wordCountLT || rule.field == .kudosGT || rule.field == .kudosLT
    }

    private static func matchesNumericRule(
        _ rule: FilterRule,
        id: Int,
        wordCountMap: [Int: Int]?,
        kudosMap: [Int: Int]?
    ) -> Bool {
        guard let threshold = rule.numericValue else { return false }
        switch rule.field {
        case .wordCountGT:
            guard let val = wordCountMap?[id] else { return false }
            return val > threshold
        case .wordCountLT:
            guard let val = wordCountMap?[id] else { return false }
            return val < threshold
        case .kudosGT:
            guard let val = kudosMap?[id] else { return false }
            return val > threshold
        case .kudosLT:
            guard let val = kudosMap?[id] else { return false }
            return val < threshold
        default:
            return false
        }
    }

    /// Fetches the `book_tags` coverage partition once for a whole call.
    /// Returns nil (callers then fall back to the per-rule fetch inside
    /// `tagFamilyMatchIDs`) when there is no meta DB or the fetch fails.
    private func loadTagCoverage(allIDs: [Int]) async -> TagCoverage? {
        guard let metaDB else { return nil }
        let start = LibraryFilterDebug.now()
        guard let covered = try? await metaDB.facetQueryStore.calibreIDsWithBookTags() else { return nil }
        let coverage = TagCoverage(
            covered: covered,
            uncovered: Set(allIDs).subtracting(covered),
            totalCount: allIDs.count
        )
        LibraryFilterDebug.log("tagCoverage.load", [
            "covered": coverage.covered.count,
            "uncovered": coverage.uncovered.count,
            "restrictFallback": coverage.shouldRestrictFallback,
            "elapsedMS": LibraryFilterDebug.elapsedMS(since: start)
        ])
        return coverage
    }

    /// Positive match set for one tag-family rule. A global set already in
    /// `memo` is reused. Otherwise `TagRuleStrategy` decides whether the
    /// queries are limited to `candidates`. A restricted result is only
    /// correct for ids inside `candidates`, which is all the callers use (they
    /// intersect or subtract it against `candidates`), and is never memoized.
    private func tagRuleMembers(_ rule: FilterRule,
                                candidates: Set<Int>,
                                coverage: TagCoverage?,
                                memo: inout RuleMatchMemo) async -> Set<Int> {
        let key = RuleMatchKey(rule: rule, tagExpansions: tagExpansions)
        if let hit = memo.sets[key] {
            LibraryFilterDebug.log("tagRule.eval", [
                "field": rule.field.rawValue, "op": rule.op.rawValue, "memoHit": true, "result": hit.count
            ])
            return hit
        }
        if let cache = ruleMatchCache, let hit = cache.members(for: key, revision: bookTagsRevision) {
            memo.sets[key] = hit
            LibraryFilterDebug.log("tagRule.eval", [
                "field": rule.field.rawValue, "op": rule.op.rawValue, "memoHit": false,
                "ruleCacheHit": true, "result": hit.count
            ])
            return hit
        }
        // Without coverage there is no way to bound the Calibre fallback, so
        // the rule stays unrestricted.
        let strategy: TagRuleStrategy = coverage.map {
            TagRuleStrategy.choose(op: rule.op, candidates: candidates, coveredCount: $0.covered.count)
        } ?? .unrestricted
        var restrictTo: Set<Int>?
        if case .restricted(let ids) = strategy { restrictTo = ids }

        let start = LibraryFilterDebug.now()
        let members = await library.tagFamilyMatchIDs(
            field: rule.field, op: rule.op, value: rule.value,
            tagExpansions: tagExpansions, metaDB: metaDB, coverage: coverage,
            candidates: restrictTo
        )
        if restrictTo == nil {
            memo.sets[key] = members
        }
        // Only a global set may enter the shared cache; a restricted one is a subset.
        ruleMatchCache?.store(members, for: key, revision: bookTagsRevision, isGlobal: restrictTo == nil)
        LibraryFilterDebug.log("tagRule.eval", [
            "field": rule.field.rawValue, "op": rule.op.rawValue, "memoHit": false,
            "strategy": restrictTo == nil ? "unrestricted" : "restricted",
            "candidates": candidates.count, "result": members.count,
            "elapsedMS": LibraryFilterDebug.elapsedMS(since: start)
        ])
        return members
    }

    private func listedRuleMembers(
        _ rule: FilterRule,
        memo: inout RuleMatchMemo
    ) async -> Set<Int> {
        guard let metaDB else { return [] }
        let key = RuleMatchKey(rule: rule, tagExpansions: tagExpansions)
        if let hit = memo.sets[key] {
            LibraryFilterDebug.log("listedRule.eval", [
                "field": rule.field.rawValue, "op": rule.op.rawValue, "memoHit": true, "result": hit.count
            ])
            return hit
        }
        if let cache = ruleMatchCache, let hit = cache.members(for: key, revision: bookTagsRevision) {
            memo.sets[key] = hit
            LibraryFilterDebug.log("listedRule.eval", [
                "field": rule.field.rawValue, "op": rule.op.rawValue, "memoHit": false,
                "ruleCacheHit": true, "result": hit.count
            ])
            return hit
        }

        let start = LibraryFilterDebug.now()
        let members: Set<Int>
        if rule.field == .relationshipCount {
            let value = Int(rule.value.trimmingCharacters(in: .whitespaces)) ?? 1
            members = await metaDB.facetQueryStore.relationshipCountMembers(value: value, variants: rule.usesVariants)
        } else if let role = rule.listedRole {
            let terms = tagExpansions[rule.value] ?? [rule.value]
            members = await metaDB.facetQueryStore.listedPositionMembers(
                role: role,
                terms: terms,
                limit: rule.effectiveLimit,
                variants: rule.usesVariants
            )
        } else {
            members = []
        }

        memo.sets[key] = members
        ruleMatchCache?.store(members, for: key, revision: bookTagsRevision, isGlobal: true)
        LibraryFilterDebug.log("listedRule.eval", [
            "field": rule.field.rawValue, "op": rule.op.rawValue, "memoHit": false,
            "candidates": 0, "result": members.count,
            "elapsedMS": LibraryFilterDebug.elapsedMS(since: start)
        ])
        return members
    }

    private func listedCoverage(_ rule: FilterRule) async -> Set<Int> {
        guard let metaDB else { return [] }
        if rule.field == .relationshipCount {
            return await metaDB.facetQueryStore.listedRoleCoverage(role: .relationship)
        }
        guard let role = rule.listedRole else { return [] }
        return await metaDB.facetQueryStore.listedRoleCoverage(role: role)
    }

    /// Phase 5: mirrors `MatchingSubqueryBuilder.seriesFragment`'s op/matcher
    /// semantics (case-insensitive contains/equals/startsWith), but evaluated
    /// against a book's already-fetched `series_cache` names in memory rather
    /// than as a SQL fragment. A book can belong to more than one series
    /// (`names` may have more than one entry), so a rule matches if it matches
    /// any of them — the same "any row for this book" semantics the correlated
    /// EXISTS subquery had.
    private func seriesRuleMatches(_ rule: FilterRule, names: [String]) -> Bool {
        let value = rule.value.trimmingCharacters(in: .whitespaces).lowercased()
        let lowerNames = names.map { $0.lowercased() }
        switch rule.op {
        case .contains:
            return lowerNames.contains { $0.contains(value) }
        case .notContains:
            return !lowerNames.contains { $0.contains(value) }
        case .equals:
            return lowerNames.contains { $0 == value }
        case .notEquals:
            return !lowerNames.contains { $0 == value }
        case .startsWith:
            return lowerNames.contains { $0.hasPrefix(value) }
        case .matchesWord:
            return lowerNames.contains { RegexCache.shared.matchesWord(word: value, in: $0) }
        case .notMatchesWord:
            return !lowerNames.contains { RegexCache.shared.matchesWord(word: value, in: $0) }
        case .matchesRegex:
            return lowerNames.contains { RegexCache.shared.matchesRegex(pattern: value, in: $0) }
        case .notMatchesRegex:
            return !lowerNames.contains { RegexCache.shared.matchesRegex(pattern: value, in: $0) }
        case .ratingAtMost, .ratingAtLeast:
            // Not offered for series (see FilterRule.availableOperators), matching
            // MatchingSubqueryBuilder.seriesFragment's own "no valid SQL shape" nil.
            return false
        }
    }

    private func applyFulltextGroupsAsGlobalRefinement(
        _ groups: [(rules: [FilterRule], conjunction: FilterConjunction)],
        groupConjunction: FilterConjunction,
        to candidateIDs: Set<Int>,
        fulltextMap: [String: Set<Int>]
    ) async -> Set<Int> {
        var fulltextCache: [String: Set<Int>] = [:]

        func cachedFulltextIDs(for rule: FilterRule) async -> Set<Int> {
            let key = FTSQuery.make(rule.value)?.cacheKey ?? ""
            if let cached = fulltextCache[key] { return cached }
            let result: Set<Int>
            if let mapped = fulltextMap[key] {
                result = mapped
            } else {
                result = await fulltextIDs(for: rule)
            }
            fulltextCache[key] = result
            return result
        }

        func apply(_ rule: FilterRule, to ids: Set<Int>) async -> Set<Int> {
            let memberIDs = await cachedFulltextIDs(for: rule)
            let before = ids.count
            let result: Set<Int>
            switch rule.op {
            case .contains:    result = ids.intersection(memberIDs)
            case .notContains: result = ids.subtracting(memberIDs)
            default:           result = ids
            }
            LibraryFilterDebug.log("fulltext.globalRefinement.rule", [
                "op": rule.op.rawValue,
                "value": rule.value,
                "before": before,
                "fulltextIDs": memberIDs.count,
                "after": result.count
            ])
            return result
        }

        func evaluateGroup(_ group: (rules: [FilterRule], conjunction: FilterConjunction)) async -> Set<Int> {
            switch group.conjunction {
            case .and:
                var acc = candidateIDs
                for rule in group.rules {
                    acc = await apply(rule, to: acc)
                }
                return acc
            case .or:
                var union = Set<Int>()
                for rule in group.rules {
                    union.formUnion(await apply(rule, to: candidateIDs))
                }
                return union
            }
        }

        LibraryFilterDebug.log("fulltext.globalRefinement.start", [
            "candidateIDs": candidateIDs.count,
            "rules": groups.flatMap(\.rules).map { "\($0.op.rawValue)=\($0.value)" }.joined(separator: ",")
        ])

        var groupResults: [Set<Int>] = []
        for group in groups {
            groupResults.append(await evaluateGroup(group))
        }

        switch groupConjunction {
        case .or:
            return groupResults.reduce(Set<Int>()) { $0.union($1) }
        case .and:
            guard let first = groupResults.first else { return candidateIDs }
            return groupResults.dropFirst().reduce(first) { $0.intersection($1) }
        }
    }

    private func fulltextIDs(for rule: FilterRule) async -> Set<Int> {
        guard let query = FTSQuery.make(rule.value), let ftsLibrary else { return [] }
        let token = ftsLibrary.beginSearch()
        do {
            return Set(try await ftsLibrary.searchBooks(query, token: token).bookIDs)
        } catch {
            // Not cached: the result is used once and `fulltextCache` is per call.
            #if DEBUG
            AmbrosiaLog.debug("[FilterBuilder] fulltext search failed for phrase=\"\(query.normalized)\": \(error)")
            #endif
            return []
        }
    }

    // Legacy single-group entry point — used by quick tag/author taps
    func matchingIDs(rules: [FilterRule], conjunction: FilterConjunction,
                     collectionMap: [String: Set<Int>] = [:],
                     statusMap: [AO3CompletionStatus: Set<Int>] = [:]) async -> FilterResult {
        var expr = FilterExpression()
        expr.groups = [FilterGroup(rules: rules, conjunction: conjunction)]
        return await matchingIDs(expression: expr, collectionMap: collectionMap, statusMap: statusMap)
    }
}
