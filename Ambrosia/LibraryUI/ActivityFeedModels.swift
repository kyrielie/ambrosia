// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SwiftUI

// MARK: - Feed item & date grouping

struct ActivityFeedItem: Identifiable, Hashable {
    let eventID: Int64
    let eventKind: ActivityEventKind
    let entry: ActivityFeedEntry

    var id: Int64 { eventID }
    var date: Date { entry.date }

    static func == (lhs: ActivityFeedItem, rhs: ActivityFeedItem) -> Bool {
        lhs.eventID == rhs.eventID && lhs.eventKind == rhs.eventKind
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(eventID)
        hasher.combine(eventKind)
    }

    var book: CalibreBook? {
        switch entry {
        case .session(_, let book),
             .annotation(_, _, let book),
             .collectionChange(_, let book):
            return book
        case .search:
            return nil
        }
    }

    func matches(query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let needle = trimmed.localizedLowercase

        switch entry {
        case .session(_, let book):
            return book.title.localizedLowercase.contains(needle)
                || book.authors.contains { $0.localizedLowercase.contains(needle) }

        case .annotation(let annotation, _, let book):
            return book.title.localizedLowercase.contains(needle)
                || book.authors.contains { $0.localizedLowercase.contains(needle) }
                || annotation.selectedText.localizedLowercase.contains(needle)
                || (annotation.note?.localizedLowercase.contains(needle) ?? false)

        case .collectionChange(let change, let book):
            return book.title.localizedLowercase.contains(needle)
                || book.authors.contains { $0.localizedLowercase.contains(needle) }
                || change.collectionName.localizedLowercase.contains(needle)

        case .search(let searchEntry):
            if searchEntry.searchText.localizedLowercase.contains(needle) {
                return true
            }
            if searchEntry.displaySummary.localizedLowercase.contains(needle) {
                return true
            }
            if let expr = searchEntry.filterExpression {
                for rule in expr.groups.flatMap(\.completeRules) {
                    if rule.field.label.localizedLowercase.contains(needle)
                        || rule.value.localizedLowercase.contains(needle) {
                        return true
                    }
                }
            }
            return false
        }
    }
}

enum ActivityDateBucket: Hashable {
    case today
    case yesterday
    case earlierThisWeek
    case earlierThisMonth
    case olderMonth(year: Int, month: Int)

    var title: String {
        switch self {
        case .today:
            return "Today"
        case .yesterday:
            return "Yesterday"
        case .earlierThisWeek:
            return "Earlier This Week"
        case .earlierThisMonth:
            return "Earlier This Month"
        case .olderMonth(let year, let month):
            var comps = DateComponents()
            comps.year = year
            comps.month = month
            comps.day = 1
            if let date = Calendar.current.date(from: comps) {
                return date.formatted(.dateTime.month(.wide).year())
            }
            return "\(year)-\(String(format: "%02d", month))"
        }
    }

    static func bucket(
        for date: Date,
        relativeTo now: Date = Date(),
        calendar: Calendar = .current
    ) -> ActivityDateBucket {
        if calendar.isDate(date, inSameDayAs: now) {
            return .today
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return .yesterday
        }
        let nowStart = calendar.startOfDay(for: now)
        if let weekStart = calendar.date(byAdding: .day, value: -7, to: nowStart),
           date >= weekStart {
            return .earlierThisWeek
        }
        let nowComps = calendar.dateComponents([.year, .month], from: now)
        let dateComps = calendar.dateComponents([.year, .month], from: date)
        if nowComps.year == dateComps.year && nowComps.month == dateComps.month {
            return .earlierThisMonth
        }
        return .olderMonth(year: dateComps.year ?? 0, month: dateComps.month ?? 1)
    }

    static func group(
        _ items: [ActivityFeedItem],
        relativeTo now: Date = Date(),
        calendar: Calendar = .current
    ) -> [ActivityDateSection] {
        var order: [ActivityDateBucket] = []
        var grouped: [ActivityDateBucket: [ActivityFeedItem]] = [:]
        for item in items {
            let dateBucket = bucket(for: item.date, relativeTo: now, calendar: calendar)
            if grouped[dateBucket] == nil {
                order.append(dateBucket)
                grouped[dateBucket] = []
            }
            grouped[dateBucket]?.append(item)
        }
        return order.compactMap { dateBucket in
            guard let list = grouped[dateBucket], !list.isEmpty else { return nil }
            return ActivityDateSection(bucket: dateBucket, items: list)
        }
    }
}

struct ActivityDateSection: Identifiable {
    let bucket: ActivityDateBucket
    let items: [ActivityFeedItem]
    var id: ActivityDateBucket { bucket }
}
