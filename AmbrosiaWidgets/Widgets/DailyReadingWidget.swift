// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WidgetKit

struct DailyReadingEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let styleOption: WidgetStyleOption
}

struct DailyReadingProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> DailyReadingEntry {
        DailyReadingEntry(date: Date(), snapshot: .placeholder, styleOption: .appDefault)
    }

    func snapshot(for configuration: DailyReadingIntent, in context: Context) async -> DailyReadingEntry {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh(timeout: 1.5) ?? .placeholder
        return DailyReadingEntry(date: Date(), snapshot: snap, styleOption: configuration.style)
    }

    static func nextRefreshDate(from now: Date, calendar: Calendar = .current) -> Date {
        let twoHoursLater = calendar.date(byAdding: .hour, value: 2, to: now) ?? now.addingTimeInterval(7_200)
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) {
            let nextMidnight = calendar.startOfDay(for: tomorrow)
            if nextMidnight > now {
                return min(twoHoursLater, nextMidnight)
            }
        }
        return twoHoursLater
    }

    func timeline(for configuration: DailyReadingIntent, in context: Context) async -> Timeline<DailyReadingEntry> {
        let now = Date()
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh() ?? .placeholder
        let entry = DailyReadingEntry(date: now, snapshot: snap, styleOption: configuration.style)
        let nextRefresh = Self.nextRefreshDate(from: now)
        return Timeline(entries: [entry], policy: .after(nextRefresh))
    }
}

struct DailyReadingWidget: Widget {
    let kind: String = "com.kyrielie.ambrosia.widgets.daily-reading"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: DailyReadingIntent.self,
            provider: DailyReadingProvider()
        ) { entry in
            DailyReadingWidgetView(entry: entry)
        }
        .configurationDisplayName("Daily Reading Pulse")
        .description("Track your reading time, words read today, streak, and active goal.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct DailyReadingWidgetView: View {
    let entry: DailyReadingEntry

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

    private var today: WidgetTodayStats { entry.snapshot.today }

    var body: some View {
        Group {
            if family == .systemSmall {
                smallView
            } else {
                mediumView
            }
        }
        .widgetURL(URL(string: "ambrosia://stats"))
        .widgetCanvas(palette)
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(palette.style == .ao3 ? "READING LOG" : "TODAY")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Color(widgetHex: palette.style == .ao3 ? palette.accentHex : palette.secondaryTextHex))
                Spacer()
                Label("\(today.currentStreakDays)d", systemImage: "flame.fill")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Color(widgetHex: palette.accentHex))
                    .widgetAccentable()
            }

            Spacer(minLength: 0)

            Text(formattedMinutes(today.activeMinutes))
                .font(.system(size: 28, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(Color(widgetHex: palette.primaryTextHex))

            Text("\(formattedWords(today.wordsRead)) words today")
                .font(.system(size: 11.5, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var mediumView: some View {
        VStack(spacing: 6) {
            HStack {
                Text(palette.style == .ao3 ? "LIBRARY CIRCULATION CARD" : "DAILY PULSE")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Color(widgetHex: palette.style == .ao3 ? palette.accentHex : palette.secondaryTextHex))
                Spacer()
                Text(entry.snapshot.libraryName)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                WidgetWellView(palette: palette, cornerRadius: 8) {
                    WidgetOdometerStat(label: "Today", value: formattedMinutes(today.activeMinutes), palette: palette)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                }
                WidgetWellView(palette: palette, cornerRadius: 8) {
                    WidgetOdometerStat(label: "Words", value: formattedWords(today.wordsRead), palette: palette)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                }
                WidgetWellView(palette: palette, cornerRadius: 8) {
                    WidgetOdometerStat(label: "Streak", value: "\(today.currentStreakDays) days", palette: palette)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                }
                WidgetWellView(palette: palette, cornerRadius: 8) {
                    goalTile
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var goalTile: some View {
        let progress = today.goalTarget > 0 ? min(1.0, Double(today.goalCompleted) / Double(today.goalTarget)) : 0
        return HStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(Color(widgetHex: palette.progressTrackHex).opacity(palette.progressTrackOpacity), lineWidth: 3.5)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Color(widgetHex: palette.accentHex), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .widgetAccentable()
            }
            .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 1) {
                Text("Goal")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                Text(today.goalTarget > 0 ? "\(today.goalCompleted)/\(today.goalTarget)" : "None")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Color(widgetHex: palette.primaryTextHex))
            }
        }
    }

    private func formattedMinutes(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let mins = minutes % 60
        return mins == 0 ? "\(hours)h" : "\(hours)h \(mins)m"
    }

    private func formattedWords(_ words: Int) -> String {
        if words >= 1_000 {
            return String(format: "%.1fk", Double(words) / 1_000.0)
        }
        return "\(words)"
    }
}
