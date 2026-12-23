import XCTest
@testable import Ambrosia

final class ActivityFeedModelTests: XCTestCase {

    func testFilterTabsHaveUniqueIDsAndNonEmptyMessages() {
        let ids = ActivityFeedFilter.allCases.map(\.id)
        XCTAssertEqual(Set(ids).count, ActivityFeedFilter.allCases.count)
        for filter in ActivityFeedFilter.allCases {
            XCTAssertFalse(filter.sfSymbol.isEmpty)
            XCTAssertFalse(filter.emptyStateSymbol.isEmpty)
            XCTAssertFalse(filter.emptyStateMessage.isEmpty)
        }
    }

    func testSearchActivityEntrySummaryWithTextOnly() {
        let entry = SearchActivityEntry(
            id: UUID(),
            date: Date(),
            searchText: "coffee shop",
            filterExpression: nil,
            resultCount: 12
        )
        XCTAssertFalse(entry.hasFilterRules)
        XCTAssertEqual(entry.displaySummary, "\u{201C}coffee shop\u{201D}")
    }

    func testSearchActivityEntrySummaryWithTextAndFilter() {
        var expr = FilterExpression()
        expr.groups = [FilterGroup(rules: [FilterRule(field: .tag, op: .equals, value: "Fluff")])]
        let entry = SearchActivityEntry(
            id: UUID(),
            date: Date(),
            searchText: "au",
            filterExpression: expr,
            resultCount: 3
        )
        XCTAssertTrue(entry.hasFilterRules)
        XCTAssertTrue(entry.displaySummary.contains("\u{201C}au\u{201D}"))
        XCTAssertTrue(entry.displaySummary.contains("·"))
        XCTAssertTrue(entry.displaySummary.contains("Fluff"))
    }

    func testActivityFeedEntrySearchCaseIDAndDate() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let uuid = UUID()
        let searchEntry = SearchActivityEntry(
            id: uuid,
            date: date,
            searchText: "test",
            filterExpression: nil,
            resultCount: 1
        )
        let feedEntry = ActivityFeedEntry.search(searchEntry)
        XCTAssertEqual(feedEntry.id, "q-\(uuid.uuidString)")
        XCTAssertEqual(feedEntry.date, date)
    }

    func testActivityDateBucketGroupingOrdersSectionsByRecency() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let now = Date(timeIntervalSince1970: 1_766_419_200) // 2025-12-22 16:00:00 UTC
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        let threeDaysAgo = calendar.date(byAdding: .day, value: -3, to: now) ?? now
        let twoMonthsAgo = calendar.date(byAdding: .month, value: -2, to: now) ?? now

        func makeSearchItem(id: Int64, date: Date, text: String) -> ActivityFeedItem {
            ActivityFeedItem(
                eventID: id,
                eventKind: .search,
                entry: .search(SearchActivityEntry(
                    id: UUID(),
                    date: date,
                    searchText: text,
                    filterExpression: nil,
                    resultCount: 4
                ))
            )
        }

        let items = [
            makeSearchItem(id: 1, date: now, text: "today"),
            makeSearchItem(id: 2, date: yesterday, text: "yesterday"),
            makeSearchItem(id: 3, date: threeDaysAgo, text: "week"),
            makeSearchItem(id: 4, date: twoMonthsAgo, text: "older")
        ]

        let sections = ActivityDateBucket.group(items, relativeTo: now, calendar: calendar)
        XCTAssertEqual(sections.map(\.bucket), [
            .today,
            .yesterday,
            .earlierThisWeek,
            .olderMonth(year: 2025, month: 10)
        ])
        XCTAssertEqual(sections[0].items.map(\.id), [1])
        XCTAssertEqual(sections[1].items.map(\.id), [2])
        XCTAssertEqual(sections[2].items.map(\.id), [3])
        XCTAssertEqual(sections[3].items.map(\.id), [4])
    }

    func testActivityFeedItemMatchesSearchQueryAcrossRulesAndText() {
        var expr = FilterExpression()
        expr.groups = [FilterGroup(rules: [FilterRule(field: .tag, op: .equals, value: "Epistolary")])]
        let item = ActivityFeedItem(
            eventID: 42,
            eventKind: .search,
            entry: .search(SearchActivityEntry(
                id: UUID(),
                date: Date(),
                searchText: "harbor",
                filterExpression: expr,
                resultCount: 9
            ))
        )

        XCTAssertTrue(item.matches(query: ""))
        XCTAssertTrue(item.matches(query: "HARBOR"))
        XCTAssertTrue(item.matches(query: "epistolary"))
        XCTAssertFalse(item.matches(query: "space opera"))
    }
}
