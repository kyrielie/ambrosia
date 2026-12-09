// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WidgetKit

struct ReadLaterEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let lengthBucket: ReadLaterLengthBucket
    let styleOption: WidgetStyleOption
    let cursor: Int
}

struct ReadLaterProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ReadLaterEntry {
        ReadLaterEntry(date: Date(), snapshot: .placeholder, lengthBucket: .any, styleOption: .appDefault, cursor: 0)
    }

    func snapshot(for configuration: ReadLaterIntent, in context: Context) async -> ReadLaterEntry {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh(timeout: 1.5) ?? .placeholder
        let cursor = WidgetSnapshotStore.cursor(forKey: WidgetAppGroup.readLaterCursorKey)
        return ReadLaterEntry(
            date: Date(),
            snapshot: snap,
            lengthBucket: configuration.lengthBucket,
            styleOption: configuration.style,
            cursor: cursor
        )
    }

    func timeline(for configuration: ReadLaterIntent, in context: Context) async -> Timeline<ReadLaterEntry> {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh() ?? .placeholder
        let cursor = WidgetSnapshotStore.cursor(forKey: WidgetAppGroup.readLaterCursorKey)
        let entry = ReadLaterEntry(
            date: Date(),
            snapshot: snap,
            lengthBucket: configuration.lengthBucket,
            styleOption: configuration.style,
            cursor: cursor
        )
        let nextDay = Calendar.current.startOfDay(for: Date().addingTimeInterval(86_400))
        return Timeline(entries: [entry], policy: .after(nextDay))
    }
}

struct ReadLaterWidget: Widget {
    let kind: String = "com.kyrielie.ambrosia.widgets.read-later"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: ReadLaterIntent.self,
            provider: ReadLaterProvider()
        ) { entry in
            ReadLaterWidgetView(entry: entry)
        }
        .configurationDisplayName("Read Later")
        .description("Surface works from your Read Later queue filtered by length.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct ReadLaterWidgetView: View {
    let entry: ReadLaterEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var palette: WidgetStylePalette {
        let resolved = entry.styleOption.resolved(defaultStyle: entry.snapshot.theme.defaultWidgetStyle)
        return WidgetStylePalette.resolve(
            style: resolved,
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

    private var picks: [WidgetWorkItem] {
        let stablePool = activePool.sorted {
            if $0.libraryHash == $1.libraryHash { return $0.calibreID < $1.calibreID }
            return $0.libraryHash < $1.libraryHash
        }
        let filtered = stablePool.filter {
            entry.lengthBucket.matches(wordCount: $0.wordCount)
        }
        guard !filtered.isEmpty else { return [] }
        let seed = WidgetSelectionMath.dailySeed(for: entry.date)
        let count = family == .systemLarge ? min(6, filtered.count) : min(2, filtered.count)
        var result: [WidgetWorkItem] = []
        for offset in 0..<count {
            if let idx = WidgetSelectionMath.indexedPosition(count: filtered.count, seed: seed, cursor: entry.cursor + offset) {
                result.append(filtered[idx])
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("READ LATER · \(bucketTitle)")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                Spacer()
                WidgetCycleButton(
                    intent: ShuffleReadLaterIntent(step: family == .systemLarge ? 6 : 2),
                    palette: palette,
                    accessibilityLabel: "Shuffle Read Later"
                )
            }

            if picks.isEmpty {
                Spacer()
                Text("No Read Later works match this length filter.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                Spacer()
            } else if family == .systemLarge {
                spineShelfLayout(items: picks)
            } else {
                ForEach(picks) { item in
                    if let url = item.deepLinkURL {
                        Link(destination: url) {
                            tbrRow(item: item)
                        }
                    } else {
                        tbrRow(item: item)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(URL(string: "ambrosia://random-tbr"))
        .widgetCanvas(palette)
    }

    private func tbrRow(item: WidgetWorkItem) -> some View {
        WidgetWellView(palette: palette, cornerRadius: 8) {
            HStack(spacing: 8) {
                if palette.style == .ao3 {
                    AO3IconGridView(
                        rating: item.rating,
                        category: item.category,
                        hasArchiveWarning: item.hasArchiveWarning,
                        isComplete: item.isComplete,
                        palette: palette,
                        size: 22
                    )
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(palette.style == .ao3 ? .custom("Georgia", size: 12).weight(.semibold) : .system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(widgetHex: palette.style == .ao3 ? palette.accentHex : palette.primaryTextHex))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(item.author)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                            .lineLimit(1)
                        if !item.tags.isEmpty {
                            WidgetTagList(tags: item.tags, palette: palette, maxCount: 2)
                        }
                    }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(formatWordCount(item.wordCount))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(Color(widgetHex: palette.primaryTextHex))
                    Text(item.isComplete ? "✓" : "WIP")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Color(widgetHex: palette.accentHex))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    private func spineShelfLayout(items: [WidgetWorkItem]) -> some View {
        let spineHexes = ["#8A5A2B", "#2F6690", "#5A8A6B", "#990000", "#7C6BAB", "#C2821A"]
        let rawWeights = items.map { max(28.0, min(52.0, log(Double(max(1_000, $0.wordCount))) * 4.2)) }
        let totalRaw = max(1.0, rawWeights.reduce(0, +))
        return VStack(spacing: 0) {
            GeometryReader { geo in
                let spacing: CGFloat = 6
                let available = max(1.0, geo.size.width - spacing * CGFloat(max(0, items.count - 1)))
                let scale = min(1.0, available / totalRaw)
                HStack(alignment: .bottom, spacing: spacing) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        let spineWidth = rawWeights[idx] * scale
                        let spineHeight = CGFloat(148 + ((idx * 7) % 25))
                        let spineView = ZStack {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color(widgetHex: spineHexes[idx % spineHexes.count]).opacity(palette.renderMode.isFullColor ? 0.92 : 0.25))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                                )
                            Text(item.title)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.renderMode.isFullColor ? Color.white : Color(widgetHex: palette.primaryTextHex))
                                .lineLimit(1)
                                .rotationEffect(.degrees(-90))
                                .frame(width: spineHeight - 16)
                        }
                        .frame(width: spineWidth, height: spineHeight)
                        .clipped()

                        if let url = item.deepLinkURL {
                            Link(destination: url) { spineView }
                        } else {
                            spineView
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }

            RoundedRectangle(cornerRadius: 2)
                .fill(Color(widgetHex: palette.isDark ? "#5C4033" : "#C49A6C"))
                .frame(height: 8)
        }
    }

    private var bucketTitle: String {
        switch entry.lengthBucket {
        case .any:     return "ANY LENGTH"
        case .quick:   return "QUICK (< 10K)"
        case .evening: return "EVENING (10K–40K)"
        case .longfic: return "LONGFIC (40K+)"
        }
    }

    private func formatWordCount(_ words: Int) -> String {
        if words >= 1_000 {
            return String(format: "%.1fk", Double(words) / 1_000.0)
        }
        return "\(words)"
    }
}
