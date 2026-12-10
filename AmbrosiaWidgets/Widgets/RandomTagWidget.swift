// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WidgetKit

struct RandomTagEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let styleOption: WidgetStyleOption
    let cursor: Int
}

struct RandomTagProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> RandomTagEntry {
        RandomTagEntry(date: Date(), snapshot: .placeholder, styleOption: .appDefault, cursor: 0)
    }

    func snapshot(for configuration: RandomTagIntent, in context: Context) async -> RandomTagEntry {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh(timeout: 1.5) ?? .placeholder
        let cursor = WidgetSnapshotStore.cursor(forKey: WidgetAppGroup.tagCursorKey)
        return RandomTagEntry(date: Date(), snapshot: snap, styleOption: configuration.style, cursor: cursor)
    }

    func timeline(for configuration: RandomTagIntent, in context: Context) async -> Timeline<RandomTagEntry> {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh() ?? .placeholder
        let cursor = WidgetSnapshotStore.cursor(forKey: WidgetAppGroup.tagCursorKey)
        let schedule = WidgetSelectionMath.timelineSchedule(from: Date(), cadence: snap.theme.rotationCadence)
        let entries = schedule.entryDates.map { entryDate in
            RandomTagEntry(date: entryDate, snapshot: snap, styleOption: configuration.style, cursor: cursor)
        }
        return Timeline(entries: entries, policy: .after(schedule.reloadAfter))
    }
}

struct RandomTagWidget: Widget {
    let kind: String = "com.kyrielie.ambrosia.widgets.random-tag"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: RandomTagIntent.self,
            provider: RandomTagProvider()
        ) { entry in
            RandomTagWidgetView(entry: entry)
        }
        .configurationDisplayName("Random Freeform Tag")
        .description("Discover a random AO3 freeform tag from your library.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct RandomTagWidgetView: View {
    let entry: RandomTagEntry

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

    private var selectedTag: WidgetTagItem? {
        let pool = entry.snapshot.freeformTags.sorted {
            if $0.libraryHash == $1.libraryHash { return $0.tag < $1.tag }
            return $0.libraryHash < $1.libraryHash
        }
        let seed = WidgetSelectionMath.bucketedSeed(
            for: entry.date,
            cadence: entry.snapshot.theme.rotationCadence
        )
        guard let idx = WidgetSelectionMath.indexedPosition(count: pool.count, seed: seed, cursor: entry.cursor) else {
            return nil
        }
        return pool[idx]
    }

    var body: some View {
        let item = selectedTag
        VStack(alignment: .leading, spacing: 6) {
            if let item {
                Text(item.tag)
                    .font(
                        palette.style == .ao3
                            ? .custom("Georgia", size: family == .systemMedium ? 19 : 16).weight(.semibold)
                            : .system(size: family == .systemMedium ? 18.5 : 15.5, weight: .semibold)
                    )
                    .foregroundStyle(palette.readerForegroundColor)
                    .multilineTextAlignment(.leading)
                    .lineLimit(nil)
                    .minimumScaleFactor(0.55)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    Text(item.workCount == 1 ? "1 work" : "\(item.workCount) works")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.secondaryTextColor)
                        .monospacedDigit()
                    Spacer()
                    WidgetCycleButton(
                        intent: CycleTagIntent(),
                        palette: palette,
                        accessibilityLabel: "Next Tag"
                    )
                }
            } else {
                Spacer()
                Text("No freeform tags available yet. Refresh widgets from Settings.")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryTextColor)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(item?.deepLinkURL ?? URL(string: "ambrosia://search"))
        .widgetCanvas(palette)
    }
}
