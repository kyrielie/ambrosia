import Foundation

/// Paging-offset bookkeeping for one view's current scroll position through
/// a filtered result set. Owned per-view, not shared — List and Email can be
/// scrolled to different pages of the same filter at the same time (their
/// rawSQLOffset bookkeeping is stateful and diverges independently under
/// series-grouping overflow), so this struct is passed around by the owning
/// view rather than stored inside LibraryDisplayController itself.
struct PagingOffsetState {
    var currentPage: Int = 0

    /// The raw SQL offset that page `i`'s own drain loop started from, for
    /// every page ever visited this filter session, indexed by page number
    /// (0-based, always contiguous — Next/Previous only move one page at a
    /// time, so no index is ever skipped). Append-only: entries are never
    /// removed. Revisiting a page (Previous, or Next back to a page seen
    /// earlier after going back) re-drains from `rawSQLOffsetByPage[page]`
    /// and is fully deterministic given an unchanged filter/sort/
    /// visibilityVersion, so there is nothing to pop or restore — just
    /// look the value up.
    ///
    /// # Incident notes
    /// This replaced an earlier stack-based design
    /// (`rawSQLOffsetHistory: [Int]`, pushed on every forward load, popped
    /// by "Previous") that had two compounding bugs:
    ///
    /// 1. The push happened unconditionally on every `loadPage()` call
    ///    through the grouped drain branch, including calls triggered by
    ///    Previous itself and by unrelated reloads (filter reapply,
    ///    visibilityVersion bumps from background AO3 extraction). Each
    ///    such call re-pushed the (already-stale) current offset, silently
    ///    duplicating entries and desyncing the stack's depth from
    ///    `currentPage`. A first fix attempted to gate the push by an
    ///    explicit `NavigationIntent` (forward/backward/reload) threaded
    ///    through ~20 call sites.
    ///
    /// 2. Even with that gating in place, the stack model was wrong on its
    ///    own terms: loading page N pushed *page N's own starting offset*,
    ///    but by the time page N+1 loaded, its push captured *page N's
    ///    post-drain (ending) offset* — the value page N left behind, not
    ///    a value belonging to N+1. Popping "the last entry" when going
    ///    Previous from N+1 therefore returned page N's *end* offset, not
    ///    its *start* offset — redraining from it just replayed page N+1's
    ///    own content again, one page short of where the user actually
    ///    was. This produced exactly the observed crash: after 7 clean
    ///    forward pages, one Previous click desynced
    ///    `rawSQLOffsetHistory.count` from `currentPage` and tripped the
    ///    debug assertion that had been added to catch this class of bug.
    ///
    /// The per-page array below sidesteps both problems: there is no
    /// "direction" to get wrong, because every page's start offset is
    /// looked up by its own index rather than inferred from stack depth.
    var rawSQLOffsetByPage: [Int] = []

    /// Same indexing as `rawSQLOffsetByPage`: the overflow rows (from the
    /// previous page's drain overshooting pageSize) that must seed page
    /// `i`'s `visible` array before its own drain runs. Needed because the
    /// group-aware drain loop couples adjacent pages together — page N+1's
    /// displayed rows are `[overflow left over from page N] + [freshly
    /// drained rows]` — so redraining page N+1 in isolation on a revisit
    /// requires knowing what N's overflow was, not just N+1's own SQL
    /// offset.
    var seedOverflowByPage: [[CalibreBook]] = []

    /// The furthest raw SQL offset drained so far this filter session.
    /// Only advances when a genuinely new (never-before-visited) page is
    /// loaded; revisiting an already-recorded page never touches this.
    var rawSQLOffsetFrontier: Int = 0

    /// The overflow rows produced by the most recently *newly drained*
    /// page, waiting to seed the next never-before-seen page. Only
    /// mutated alongside `rawSQLOffsetFrontier`, for the same reason.
    var rawSQLOffsetOverflowFrontier: [CalibreBook] = []

    /// Records a never-before-visited page after its drain loop finished.
    /// Idempotent: a no-op unless `page` is exactly the next unrecorded page, so
    /// two overlapping loads of the same page (or a stale commit after
    /// `resetForNewFilter()`) cannot append twice or corrupt the frontier.
    mutating func commitNewPage(page: Int, startOffset: Int, newFrontier: Int, overflow: [CalibreBook]) {
        guard page == rawSQLOffsetByPage.count, page == currentPage else { return }
        rawSQLOffsetByPage.append(startOffset)
        seedOverflowByPage.append(rawSQLOffsetOverflowFrontier)
        rawSQLOffsetFrontier = newFrontier
        rawSQLOffsetOverflowFrontier = overflow
    }

    mutating func resetForNewFilter() {
        currentPage = 0
        rawSQLOffsetByPage = []
        seedOverflowByPage = []
        rawSQLOffsetFrontier = 0
        rawSQLOffsetOverflowFrontier = []
    }
}
