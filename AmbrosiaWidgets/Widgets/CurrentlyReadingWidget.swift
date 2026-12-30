// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import SwiftUI
import WidgetKit

struct CurrentlyReadingEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let styleOption: WidgetStyleOption
}

struct CurrentlyReadingProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> CurrentlyReadingEntry {
        CurrentlyReadingEntry(date: Date(), snapshot: .placeholder, styleOption: .appDefault)
    }

    func snapshot(for configuration: CurrentlyReadingIntent, in context: Context) async -> CurrentlyReadingEntry {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh(timeout: 1.5) ?? .placeholder
        return CurrentlyReadingEntry(date: Date(), snapshot: snap, styleOption: configuration.style)
    }

    func timeline(for configuration: CurrentlyReadingIntent, in context: Context) async -> Timeline<CurrentlyReadingEntry> {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh() ?? .placeholder
        let entry = CurrentlyReadingEntry(date: Date(), snapshot: snap, styleOption: configuration.style)
        let nextRefresh = Calendar.current.date(byAdding: .hour, value: 4, to: Date()) ?? Date().addingTimeInterval(14_400)
        return Timeline(entries: [entry], policy: .after(nextRefresh))
    }
}

struct CurrentlyReadingWidget: Widget {
    let kind: String = "com.kyrielie.ambrosia.widgets.currently-reading"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: CurrentlyReadingIntent.self,
            provider: CurrentlyReadingProvider()
        ) { entry in
            CurrentlyReadingWidgetView(entry: entry)
        }
        .configurationDisplayName("Currently Reading")
        .description("Quickly resume your active works in Ambrosia.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct CurrentlyReadingWidgetView: View {
    let entry: CurrentlyReadingEntry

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

    var body: some View {
        let items = entry.snapshot.currentlyReading
        Group {
            if items.isEmpty {
                emptyState
            } else {
                switch family {
                case .systemSmall:
                    smallLayout(item: items[0])
                case .systemMedium:
                    listLayout(items: Array(items.prefix(2)), showTags: false)
                default:
                    listLayout(items: Array(items.prefix(4)), showTags: true)
                }
            }
        }
        .widgetCanvas(palette)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "book.closed")
                .font(.title3)
                .foregroundStyle(Color(widgetHex: palette.accentHex))
                .widgetAccentable()
            Text("No Works In Progress")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(widgetHex: palette.primaryTextHex))
            Text("Open a work in Ambrosia to track it here.")
                .font(.system(size: 11))
                .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(URL(string: "ambrosia://search"))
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

            let pillTags = smallCardTags(for: item)
            if !pillTags.isEmpty {
                WidgetTagList(styledTags: pillTags, palette: palette, maxCount: 3, verticalStack: true)
            }

            Spacer(minLength: 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("\(item.readPercent)%")
                        .font(.system(size: palette.style == .vibrant ? 15 : 11, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(Color(widgetHex: palette.primaryTextHex))
                    Spacer()
                    if let minutes = estimatedMinutesLeft(for: item) {
                        Text("~\(WidgetFormatting.duration(minutes: minutes)) left")
                            .font(.system(size: 10, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                    }
                }
                WidgetProgressBar(progress: Double(item.readPercent) / 100.0, palette: palette)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(item.deepLinkURL)
    }

    private func listLayout(items: [WidgetWorkItem], showTags: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("CURRENTLY READING")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                Spacer()
                Text(entry.snapshot.libraryName)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                    .lineLimit(1)
            }

            ForEach(items) { item in
                if let url = item.deepLinkURL {
                    Link(destination: url) {
                        workRow(item: item, showTags: showTags)
                    }
                } else {
                    workRow(item: item, showTags: showTags)
                }
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func workRow(item: WidgetWorkItem, showTags: Bool) -> some View {
        WidgetWellView(palette: palette, cornerRadius: 8) {
            VStack(alignment: .leading, spacing: 4) {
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
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(palette.style == .ao3 ? .custom("Georgia", size: 12).weight(.semibold) : .system(size: 12, weight: .semibold))
                            .foregroundStyle(Color(widgetHex: palette.style == .ao3 ? palette.accentHex : palette.primaryTextHex))
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Text(item.author)
                                .lineLimit(1)
                            if !item.primaryFandom.isEmpty {
                                Text("·")
                                Text(item.primaryFandom)
                                    .lineLimit(1)
                            }
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(item.readPercent)%")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(Color(widgetHex: palette.primaryTextHex))
                        if let minutes = estimatedMinutesLeft(for: item) {
                            Text("~\(WidgetFormatting.duration(minutes: minutes))")
                                .font(.system(size: 9.5, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                        }
                    }
                }
                WidgetProgressBar(progress: Double(item.readPercent) / 100.0, palette: palette)
                if showTags {
                    let rowTags = smallCardTags(for: item)
                    if !rowTags.isEmpty {
                        WidgetTagList(styledTags: rowTags, palette: palette, maxCount: 3)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    private func smallCardTags(for item: WidgetWorkItem) -> [WidgetStyledTag] {
        if !item.styledTags.isEmpty {
            return Array(item.styledTags.prefix(3))
        }
        var fallback: [WidgetStyledTag] = []
        if !item.primaryFandom.isEmpty {
            fallback.append(WidgetStyledTag(label: item.primaryFandom, role: .fandom))
        }
        for tag in item.tags where fallback.count < 3 {
            fallback.append(WidgetStyledTag(label: tag, role: .freeform))
        }
        return fallback
    }

    private func estimatedMinutesLeft(for item: WidgetWorkItem) -> Int? {
        guard item.wordCount > 0, item.readPercent < 100 else { return nil }
        let wph = max(3_000, entry.snapshot.insights.wordsPerHour)
        let remainingWords = Double(item.wordCount) * (1.0 - Double(item.readPercent) / 100.0)
        return max(1, Int((remainingWords / wph * 60.0).rounded()))
    }
}
