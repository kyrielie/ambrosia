import AppKit
import SwiftUI

// MARK: - Date section header

struct ActivityDateSectionHeader: View {
    let title: String
    let count: Int
    let isCollapsed: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 10)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("(\(count))")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .bottom) {
                Divider()
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Compact 29pt row

struct ActivityCompactRow: View {
    let item: ActivityFeedItem
    let isSelected: Bool
    let isAlternate: Bool
    let accent: Color

    @State private var isHovered = false

    private var rowBackground: Color {
        if isSelected {
            return accent
        }
        if isHovered {
            return Color.primary.opacity(0.045)
        }
        return isAlternate ? Color.primary.opacity(0.025) : Color.clear
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: ActivityFeedFormatting.monochromeSymbol(for: item.entry))
                .font(.system(size: 12))
                .foregroundStyle(isSelected ? Color.white.opacity(0.92) : .secondary)
                .frame(width: 15, alignment: .center)

            Text(ActivityFeedFormatting.primaryTitle(for: item.entry))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isSelected ? Color.white : .primary)
                .lineLimit(1)
                .layoutPriority(1)

            Text(ActivityFeedFormatting.inlineSummary(for: item.entry))
                .font(.system(size: 11.5))
                .foregroundStyle(isSelected ? Color.white.opacity(0.82) : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            Text(ActivityFeedFormatting.compactTimestamp(for: item.date))
                .font(.system(size: 11))
                .foregroundStyle(isSelected ? Color.white.opacity(0.80) : .secondary)
                .monospacedDigit()
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 29)
        .background(rowBackground)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Lean right inspector

struct ActivityInspectorPane: View {
    let item: ActivityFeedItem?
    let accent: Color
    let onPrimaryAction: (ActivityFeedItem) -> Void
    let onBookInfo: (CalibreBook) -> Void
    let onRemove: (ActivityFeedItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let item {
                inspectorHeader(for: item)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        inspectorBody(for: item)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                inspectorFooter(for: item)
            } else {
                ContentUnavailableView(
                    "No Selection",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Select an activity item to inspect details.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func inspectorHeader(for item: ActivityFeedItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(ActivityFeedFormatting.kindTitle(for: item.entry).uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .tracking(0.4)

                Text(ActivityFeedFormatting.primaryTitle(for: item.entry))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let book = item.book, !book.authors.isEmpty {
                    Text(book.authors.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 4)

            if let book = item.book {
                Button {
                    onBookInfo(book)
                } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.borderless)
                .help("Book Info (⌘I)")
                .accessibilityLabel("Book Info")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func inspectorBody(for item: ActivityFeedItem) -> some View {
        switch item.entry {
        case .session(let session, _):
            let pctEnd = min(max(session.percentEnd ?? 0, 0), 1)
            let rangeText = ActivityFeedFormatting.progressRange(
                start: session.percentStart,
                end: session.percentEnd
            )
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Progress")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(rangeText)
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                }
                ProgressView(value: pctEnd)
                    .tint(accent)
            }

            VStack(alignment: .leading, spacing: 7) {
                InspectorKVRow(
                    key: "Time",
                    value: ActivityFeedFormatting.sessionTimeRange(
                        start: session.sessionStart,
                        end: session.sessionEnd
                    )
                )
                let duration = session.sessionEnd.timeIntervalSince(session.sessionStart)
                if duration > 60 {
                    InspectorKVRow(
                        key: "Duration",
                        value: ActivityFeedFormatting.formattedDuration(duration)
                    )
                }
                if let words = session.wordsRead, words > 0 {
                    InspectorKVRow(
                        key: "Words Read",
                        value: words.formatted()
                    )
                }
            }

        case .annotation(let annotation, _, _):
            if !annotation.isPointAnnotation, !annotation.selectedText.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("PASSAGE")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .tracking(0.4)
                    HStack(alignment: .top, spacing: 8) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.22))
                            .frame(width: 2)
                        Text("\u{201C}\(annotation.selectedText)\u{201D}")
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let note = annotation.note, !note.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("NOTE")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .tracking(0.4)
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                InspectorKVRow(
                    key: "Location",
                    value: "Section \(annotation.spineIndex + 1)"
                )
                InspectorKVRow(
                    key: "Recorded",
                    value: ActivityFeedFormatting.fullTimestamp(for: item.date)
                )
            }

        case .collectionChange(let change, _):
            VStack(alignment: .leading, spacing: 7) {
                InspectorKVRow(
                    key: "Action",
                    value: change.kind == "removed" ? "Removed from" : "Added to"
                )
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Collection")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 74, alignment: .leading)
                    HStack(spacing: 5) {
                        Text(change.collectionName)
                            .font(.caption)
                            .foregroundStyle(.primary)
                        if change.isSystem {
                            Text("System")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.primary.opacity(0.06))
                                .clipShape(RoundedRectangle(cornerRadius: 3.5))
                        }
                    }
                }
                InspectorKVRow(
                    key: "Recorded",
                    value: ActivityFeedFormatting.fullTimestamp(for: item.date)
                )
            }

        case .search(let searchEntry):
            if !searchEntry.searchText.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("SEARCH QUERY")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .tracking(0.4)
                    Text("\u{201C}\(searchEntry.searchText)\u{201D}")
                        .font(.callout)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
            }

            if let expr = searchEntry.filterExpression {
                let rules = expr.groups.flatMap(\.completeRules)
                if !rules.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("FILTER RULES")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .tracking(0.4)
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(rules) { rule in
                                let label = rule.op.isNegated
                                    ? "Not \(rule.field.label): \(rule.value)"
                                    : "\(rule.field.label): \(rule.value)"
                                Text(label)
                                    .font(.caption)
                                    .foregroundStyle(rule.op.isNegated ? .secondary : .primary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.primary.opacity(0.055))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4)
                                            .strokeBorder(
                                                Color.primary.opacity(0.12),
                                                style: StrokeStyle(
                                                    lineWidth: 0.75,
                                                    dash: rule.op.isNegated ? [3, 2] : []
                                                )
                                            )
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                InspectorKVRow(
                    key: "Matches",
                    value: "\(searchEntry.resultCount) \(searchEntry.resultCount == 1 ? "work" : "works")"
                )
                InspectorKVRow(
                    key: "Recorded",
                    value: ActivityFeedFormatting.fullTimestamp(for: item.date)
                )
            }
        }
    }

    private func inspectorFooter(for item: ActivityFeedItem) -> some View {
        VStack(spacing: 6) {
            Button {
                onPrimaryAction(item)
            } label: {
                Text(ActivityFeedFormatting.primaryActionLabel(for: item.entry))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)

            if let book = item.book {
                Button {
                    onBookInfo(book)
                } label: {
                    Text("Book Info…")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }

            Button(role: .destructive) {
                onRemove(item)
            } label: {
                Text("Remove from History")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct InspectorKVRow: View {
    let key: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(key)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 74, alignment: .leading)
            Text(value)
                .font(.caption)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Formatting helpers

enum ActivityFeedFormatting {
    static func monochromeSymbol(for entry: ActivityFeedEntry) -> String {
        switch entry {
        case .session:
            return "book"
        case .annotation(let annotation, _, _):
            return annotation.isPointAnnotation ? "bookmark" : "text.alignleft"
        case .collectionChange:
            return "folder"
        case .search(let searchEntry):
            return searchEntry.hasFilterRules ? "line.3.horizontal.decrease" : "magnifyingglass"
        }
    }

    static func kindTitle(for entry: ActivityFeedEntry) -> String {
        switch entry {
        case .session:
            return "Reading Session"
        case .annotation(let annotation, _, _):
            return annotation.isPointAnnotation ? "Bookmark" : "Highlight"
        case .collectionChange:
            return "Collection Change"
        case .search(let searchEntry):
            return searchEntry.hasFilterRules ? "Saved Filter" : "Saved Search"
        }
    }

    static func primaryActionLabel(for entry: ActivityFeedEntry) -> String {
        switch entry {
        case .session:          return "Resume Reading"
        case .annotation:       return "Jump to Passage"
        case .collectionChange: return "Open Book"
        case .search:           return "Re-apply Filter"
        }
    }

    static func primaryTitle(for entry: ActivityFeedEntry) -> String {
        switch entry {
        case .session(_, let book),
             .annotation(_, _, let book),
             .collectionChange(_, let book):
            return book.title
        case .search(let searchEntry):
            if !searchEntry.searchText.isEmpty {
                return "\u{201C}\(searchEntry.searchText)\u{201D}"
            }
            let ruleCount = searchEntry.filterExpression?.groups.flatMap(\.completeRules).count ?? 0
            if ruleCount > 0 {
                return "\(ruleCount) filter \(ruleCount == 1 ? "rule" : "rules")"
            }
            return "Saved Search"
        }
    }

    static func inlineSummary(for entry: ActivityFeedEntry) -> String {
        switch entry {
        case .session(let session, _):
            var parts: [String] = []
            if let pctEnd = session.percentEnd {
                let pct = Int((min(max(pctEnd, 0), 1) * 100).rounded())
                parts.append("\(pct)%")
            }
            let duration = session.sessionEnd.timeIntervalSince(session.sessionStart)
            if duration > 60 {
                parts.append(formattedDuration(duration))
            }
            if let words = session.wordsRead, words > 0 {
                parts.append("\(words.formatted()) words")
            }
            return parts.joined(separator: " · ")

        case .annotation(let annotation, _, _):
            let loc = "Sec. \(annotation.spineIndex + 1)"
            if !annotation.isPointAnnotation, !annotation.selectedText.isEmpty {
                let snippet = annotation.selectedText
                    .replacingOccurrences(of: "\n", with: " ")
                    .prefix(90)
                return "\(loc) · \u{201C}\(snippet)\u{201D}"
            }
            if let note = annotation.note, !note.isEmpty {
                return "\(loc) · Bookmark: \(note.prefix(80))"
            }
            return "\(loc) · Bookmark"

        case .collectionChange(let change, _):
            let verb = change.kind == "removed" ? "Removed from" : "Added to"
            return "\(verb) \(change.collectionName)"

        case .search(let searchEntry):
            var parts: [String] = []
            parts.append("\(searchEntry.resultCount) \(searchEntry.resultCount == 1 ? "work" : "works")")
            if let expr = searchEntry.filterExpression {
                let rules = expr.groups.flatMap(\.completeRules)
                if !rules.isEmpty {
                    let preview = rules.prefix(3).map { rule in
                        rule.op.isNegated
                            ? "Not \(rule.field.label): \(rule.value)"
                            : "\(rule.field.label): \(rule.value)"
                    }.joined(separator: ", ")
                    parts.append(preview)
                }
            }
            return parts.joined(separator: " · ")
        }
    }

    static func progressRange(start: Double?, end: Double?) -> String {
        let endPct = Int((min(max(end ?? 0, 0), 1) * 100).rounded())
        if let start {
            let startPct = Int((min(max(start, 0), 1) * 100).rounded())
            if startPct != endPct {
                return "\(startPct)% to \(endPct)%"
            }
        }
        return "\(endPct)%"
    }

    static func sessionTimeRange(start: Date, end: Date) -> String {
        let startStr = start.formatted(date: .omitted, time: .shortened)
        let endStr = end.formatted(date: .omitted, time: .shortened)
        if startStr == endStr {
            return endStr
        }
        return "\(startStr) to \(endStr)"
    }

    static func formattedDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }

    static func compactTimestamp(for date: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func fullTimestamp(for date: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        let timeStr = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) {
            return "Today, \(timeStr)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday, \(timeStr)"
        }
        let dateStr = date.formatted(.dateTime.month(.abbreviated).day())
        return "\(dateStr), \(timeStr)"
    }
}
