// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WidgetKit

struct RandomBookEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let lengthBucket: ReadLaterLengthBucket
    let styleOption: WidgetStyleOption
    let cursorKey: String
    let cursor: Int
}

struct RandomBookProvider: AppIntentTimelineProvider {
    private func cursorKey(for family: WidgetFamily) -> String {
        let familyTag = family == .systemMedium ? "medium" : "small"
        return WidgetAppGroup.randomBookCursorKey(family: familyTag)
    }

    func placeholder(in context: Context) -> RandomBookEntry {
        let key = cursorKey(for: context.family)
        return RandomBookEntry(
            date: Date(),
            snapshot: .placeholder,
            lengthBucket: .any,
            styleOption: .appDefault,
            cursorKey: key,
            cursor: 0
        )
    }

    func snapshot(for configuration: RandomBookIntent, in context: Context) async -> RandomBookEntry {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh(timeout: 1.5) ?? .placeholder
        let key = cursorKey(for: context.family)
        let cursor = WidgetSnapshotStore.cursor(forKey: key)
        return RandomBookEntry(
            date: Date(),
            snapshot: snap,
            lengthBucket: configuration.lengthBucket,
            styleOption: configuration.style,
            cursorKey: key,
            cursor: cursor
        )
    }

    func timeline(for configuration: RandomBookIntent, in context: Context) async -> Timeline<RandomBookEntry> {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh() ?? .placeholder
        let key = cursorKey(for: context.family)
        let cursor = WidgetSnapshotStore.cursor(forKey: key)
        let schedule = WidgetSelectionMath.timelineSchedule(from: Date(), cadence: snap.theme.rotationCadence)
        let entries = schedule.entryDates.map { entryDate in
            RandomBookEntry(
                date: entryDate,
                snapshot: snap,
                lengthBucket: configuration.lengthBucket,
                styleOption: configuration.style,
                cursorKey: key,
                cursor: cursor
            )
        }
        return Timeline(entries: entries, policy: .after(schedule.reloadAfter))
    }
}

struct RandomBookWidget: Widget {
    let kind: String = "com.kyrielie.ambrosia.widgets.random-book"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: RandomBookIntent.self,
            provider: RandomBookProvider()
        ) { entry in
            RandomBookWidgetView(entry: entry)
        }
        .configurationDisplayName("Random Book")
        .description("Surface a single random work from your discovery pool.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct RandomBookWidgetView: View {
    let entry: RandomBookEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var palette: WidgetStylePalette {
        let resolvedStyle = entry.styleOption.resolved(defaultStyle: entry.snapshot.theme.defaultWidgetStyle)
        return WidgetStylePalette.resolve(
            style: resolvedStyle,
            colorScheme: colorScheme,
            renderMode: renderingMode.paletteRenderMode,
            theme: entry.snapshot.theme
        )
    }

    private var activePool: [WidgetWorkItem] {
        if !entry.snapshot.anniversaryWorksByMonthDay.isEmpty {
            let cal = Calendar.current
            let today = cal.startOfDay(for: entry.date)
            let exactKey = String(
                format: "%02d-%02d",
                cal.component(.month, from: today),
                cal.component(.day, from: today)
            )
            if let exact = entry.snapshot.anniversaryWorksByMonthDay[exactKey], !exact.isEmpty {
                return exact
            }
            for delta in [-1, 1, -2, 2, -3, 3] {
                if let day = cal.date(byAdding: .day, value: delta, to: today) {
                    let key = String(
                        format: "%02d-%02d",
                        cal.component(.month, from: day),
                        cal.component(.day, from: day)
                    )
                    if let nearby = entry.snapshot.anniversaryWorksByMonthDay[key], !nearby.isEmpty {
                        return nearby
                    }
                }
            }
        }
        return entry.snapshot.readLaterPool
    }

    private var selectedItem: WidgetWorkItem? {
        let stablePool = activePool.sorted {
            if $0.libraryHash == $1.libraryHash { return $0.calibreID < $1.calibreID }
            return $0.libraryHash < $1.libraryHash
        }
        let filtered = stablePool.filter {
            entry.lengthBucket.matches(wordCount: $0.wordCount)
        }
        let baseSeed = WidgetSelectionMath.bucketedSeed(
            for: entry.date,
            cadence: entry.snapshot.theme.rotationCadence
        )
        let seed = WidgetSelectionMath.saltedSeed(baseSeed: baseSeed, salt: entry.cursorKey)
        guard let idx = WidgetSelectionMath.indexedPosition(count: filtered.count, seed: seed, cursor: entry.cursor) else {
            return nil
        }
        return filtered[idx]
    }

    var body: some View {
        Group {
            if let item = selectedItem {
                if family == .systemMedium {
                    mediumLayout(item: item)
                } else {
                    smallLayout(item: item)
                }
            } else {
                emptyState
            }
        }
        .widgetCanvas(palette)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.title3)
                .foregroundStyle(Color(widgetHex: palette.accentHex))
                .widgetAccentable()
            Text("No Matching Works")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(widgetHex: palette.primaryTextHex))
            Text("Adjust your widget filter or length setting.")
                .font(.system(size: 11))
                .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(URL(string: "ambrosia://random-tbr"))
    }

    private func smallLayout(item: WidgetWorkItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                if palette.style == .ao3 {
                    AO3IconGridView(
                        rating: item.rating,
                        category: item.category,
                        hasArchiveWarning: item.hasArchiveWarning,
                        isComplete: item.isComplete,
                        palette: palette,
                        size: 26
                    )
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(palette.style == .ao3 ? .custom("Georgia", size: 13).weight(.semibold) : .system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(widgetHex: palette.style == .ao3 ? palette.accentHex : palette.primaryTextHex))
                        .lineLimit(2)
                    Text(item.author)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                        .lineLimit(1)
                }
            }

            let pillTags = cardTags(for: item, limit: 3)
            if !pillTags.isEmpty {
                WidgetTagList(styledTags: pillTags, palette: palette, maxCount: 3, verticalStack: true)
            }

            Spacer(minLength: 2)

            footerRow(item: item)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(item.deepLinkURL ?? URL(string: "ambrosia://random-tbr"))
    }

    private func mediumLayout(item: WidgetWorkItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                if palette.style == .ao3 {
                    AO3IconGridView(
                        rating: item.rating,
                        category: item.category,
                        hasArchiveWarning: item.hasArchiveWarning,
                        isComplete: item.isComplete,
                        palette: palette,
                        size: 32
                    )
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(palette.style == .ao3 ? .custom("Georgia", size: 15).weight(.semibold) : .system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(widgetHex: palette.style == .ao3 ? palette.accentHex : palette.primaryTextHex))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(item.author)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            let pillTags = cardTags(for: item, limit: 4)
            if !pillTags.isEmpty {
                WidgetTagList(styledTags: pillTags, palette: palette, maxCount: 4, verticalStack: false)
            }

            Spacer(minLength: 2)

            Divider()
                .opacity(0.24)

            footerRow(item: item)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(item.deepLinkURL ?? URL(string: "ambrosia://random-tbr"))
    }

    private func footerRow(item: WidgetWorkItem) -> some View {
        HStack(spacing: 6) {
            Text(formatWordCount(item.wordCount))
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(Color(widgetHex: palette.primaryTextHex))
            Text("·")
                .font(.system(size: 10))
                .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
            if family == .systemSmall && (item.yearsAgo ?? 0) <= 0 {
                Image(systemName: item.isComplete ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(widgetHex: palette.accentHex))
                    .accessibilityLabel(item.isComplete ? "Complete" : "Work in Progress")
            } else {
                Text(statusText(for: item))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(widgetHex: palette.accentHex))
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            WidgetCycleButton(
                intent: CycleRandomBookIntent(cursorKey: entry.cursorKey),
                palette: palette,
                accessibilityLabel: "Next Random Book"
            )
        }
    }

    private func cardTags(for item: WidgetWorkItem, limit: Int) -> [WidgetStyledTag] {
        if !item.styledTags.isEmpty {
            return Array(item.styledTags.prefix(limit))
        }
        var fallback: [WidgetStyledTag] = []
        if !item.primaryFandom.isEmpty {
            fallback.append(WidgetStyledTag(label: item.primaryFandom, role: .fandom))
        }
        for tag in item.tags where fallback.count < limit {
            fallback.append(WidgetStyledTag(label: tag, role: .freeform))
        }
        return fallback
    }

    private func statusText(for item: WidgetWorkItem) -> String {
        if let years = item.yearsAgo, years > 0 {
            return years == 1 ? "1 yr ago" : "\(years) yrs ago"
        }
        return item.isComplete ? "Complete" : "WIP"
    }

    private func formatWordCount(_ words: Int) -> String {
        if words >= 1_000 {
            return String(format: "%.1fk", Double(words) / 1_000.0)
        }
        return "\(words)"
    }
}
