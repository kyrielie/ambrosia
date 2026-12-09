// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WidgetKit

struct ReadingInsightsEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let insightStyle: ReadingInsightStyle
    let styleOption: WidgetStyleOption
}

struct ReadingInsightsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ReadingInsightsEntry {
        ReadingInsightsEntry(date: Date(), snapshot: .placeholder, insightStyle: .goalAndHeatmap, styleOption: .appDefault)
    }

    func snapshot(for configuration: ReadingInsightsIntent, in context: Context) async -> ReadingInsightsEntry {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh(timeout: 1.5) ?? .placeholder
        return ReadingInsightsEntry(
            date: Date(),
            snapshot: snap,
            insightStyle: configuration.insightStyle,
            styleOption: configuration.style
        )
    }

    func timeline(for configuration: ReadingInsightsIntent, in context: Context) async -> Timeline<ReadingInsightsEntry> {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh() ?? .placeholder
        let entry = ReadingInsightsEntry(
            date: Date(),
            snapshot: snap,
            insightStyle: configuration.insightStyle,
            styleOption: configuration.style
        )
        let nextRefresh = Calendar.current.date(byAdding: .hour, value: 4, to: Date()) ?? Date().addingTimeInterval(14_400)
        return Timeline(entries: [entry], policy: .after(nextRefresh))
    }
}

struct ReadingInsightsWidget: Widget {
    let kind: String = "com.kyrielie.ambrosia.widgets.reading-insights"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: ReadingInsightsIntent.self,
            provider: ReadingInsightsProvider()
        ) { entry in
            ReadingInsightsWidgetView(entry: entry)
        }
        .configurationDisplayName("Reading Insights")
        .description("Goal progress, 12-week heatmap, top fandoms, ships, and monthly volume.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct ReadingInsightsWidgetView: View {
    let entry: ReadingInsightsEntry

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

    var body: some View {
        Group {
            if family == .systemLarge && entry.insightStyle == .fullDashboard {
                VStack(spacing: 12) {
                    goalAndHeatmapSection
                    Divider().opacity(0.35)
                    topFandomsSection
                }
            } else {
                switch entry.insightStyle {
                case .goalAndHeatmap, .fullDashboard:
                    goalAndHeatmapSection
                case .topFandoms:
                    topFandomsSection
                case .topShips:
                    topShipsSection
                case .monthlyVolume:
                    monthlyVolumeSection
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(URL(string: "ambrosia://stats"))
        .widgetCanvas(palette)
    }

    private var goalAndHeatmapSection: some View {
        let today = entry.snapshot.today
        let progress = today.goalTarget > 0 ? min(1.0, Double(today.goalCompleted) / Double(today.goalTarget)) : 0
        return HStack(spacing: 14) {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .stroke(Color(widgetHex: palette.progressTrackHex).opacity(palette.progressTrackOpacity), lineWidth: 7)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(Color(widgetHex: palette.accentHex), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .widgetAccentable()
                    VStack(spacing: 0) {
                        Text("\(today.goalCompleted)")
                            .font(.system(size: 17, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(Color(widgetHex: palette.primaryTextHex))
                        if today.goalTarget > 0 {
                            Text("of \(today.goalTarget)")
                                .font(.system(size: 9.5, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                        }
                    }
                }
                .frame(width: 66, height: 66)

                Text("Reading Goal")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("12-WEEK ACTIVITY")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))

                heatmapGrid
            }
        }
    }

    private var heatmapGrid: some View {
        let days = entry.snapshot.insights.heatmapDays
        return HStack(spacing: 2.5) {
            ForEach(0..<12, id: \.self) { week in
                VStack(spacing: 2.5) {
                    ForEach(0..<7, id: \.self) { day in
                        let idx = week * 7 + day
                        let level = idx < days.count ? days[idx].level : 0
                        let cellOpacity: Double = {
                            switch level {
                            case 1: return 0.30
                            case 2: return 0.55
                            case 3: return 0.78
                            case 4: return 1.0
                            default: return 0.12
                            }
                        }()
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(
                                level > 0
                                    ? Color(widgetHex: palette.accentHex).opacity(cellOpacity)
                                    : Color(widgetHex: palette.progressTrackHex).opacity(0.14)
                            )
                            .aspectRatio(1, contentMode: .fit)
                            .widgetAccentable(level > 0)
                    }
                }
            }
        }
    }

    private var topFandomsSection: some View {
        let fandoms = Array(entry.snapshot.insights.topFandoms.prefix(4))
        let total = max(1, fandoms.reduce(0) { $0 + $1.words })
        let sliceHexes = [
            palette.accentHex,
            palette.secondaryAccentHex,
            "#6FA971",
            "#D9A941"
        ]

        return VStack(alignment: .leading, spacing: 8) {
            Text("TOP FANDOMS")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))

            if fandoms.isEmpty {
                Text("Read works with fandom tags to see your breakdown.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
            } else {
                ForEach(Array(fandoms.enumerated()), id: \.element.id) { idx, fandom in
                    let pct = Int((Double(fandom.words) / Double(total) * 100.0).rounded())
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color(widgetHex: sliceHexes[idx % sliceHexes.count]))
                            .frame(width: 7, height: 7)
                            .widgetAccentable()
                        Text(fandom.name)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color(widgetHex: palette.primaryTextHex))
                            .lineLimit(1)
                        Spacer()
                        Text("\(pct)%")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                    }
                }
            }
        }
    }

    private var topShipsSection: some View {
        let rels = Array(entry.snapshot.insights.topRelationships.prefix(4))
        let maxWords = max(1, rels.map(\.words).max() ?? 1)
        return VStack(alignment: .leading, spacing: 8) {
            Text("TOP SHIPS & RELATIONSHIPS")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))

            if rels.isEmpty {
                Text("No relationship stats recorded yet.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
            } else {
                ForEach(rels) { rel in
                    let fraction = min(1.0, Double(rel.words) / Double(maxWords))
                    let barColor: Color = {
                        if palette.style == .vibrant && palette.renderMode.isFullColor {
                            return rel.isRomantic ? Color.white : Color.white.opacity(0.72)
                        }
                        return Color(widgetHex: rel.isRomantic ? entry.snapshot.theme.romanticBarHex : entry.snapshot.theme.platonicBarHex)
                    }()
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(rel.name)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color(widgetHex: palette.primaryTextHex))
                                .lineLimit(1)
                            Spacer()
                            Text(rel.isRomantic ? "/" : "&")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(barColor)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color(widgetHex: palette.progressTrackHex).opacity(palette.progressTrackOpacity))
                                Capsule()
                                    .fill(barColor)
                                    .frame(width: max(4, geo.size.width * fraction))
                                    .widgetAccentable()
                            }
                        }
                        .frame(height: 5)
                    }
                }
            }
        }
    }

    private var monthlyVolumeSection: some View {
        let months = entry.snapshot.insights.monthlyWords
        let maxWords = max(1, months.map(\.words).max() ?? 1)
        return VStack(alignment: .leading, spacing: 8) {
            Text("MONTHLY VOLUME")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))

            if months.isEmpty {
                Text("No monthly volume yet.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                GeometryReader { geo in
                    let maxBarHeight = max(24, geo.size.height - 18)
                    HStack(alignment: .bottom, spacing: 5) {
                        ForEach(months) { month in
                            let ratio = Double(month.words) / Double(maxWords)
                            VStack(spacing: 4) {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(Color(widgetHex: palette.accentHex).opacity(month.words > 0 ? 0.9 : 0.16))
                                    .frame(height: max(4, maxBarHeight * ratio))
                                    .widgetAccentable(month.words > 0)
                                Text(month.label)
                                    .font(.system(size: 8.5, weight: .medium))
                                    .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }
}
