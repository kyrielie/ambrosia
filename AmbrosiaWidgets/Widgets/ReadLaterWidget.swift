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
        let schedule = WidgetSelectionMath.timelineSchedule(from: Date(), cadence: snap.theme.rotationCadence)
        let entries = schedule.entryDates.map { entryDate in
            ReadLaterEntry(
                date: entryDate,
                snapshot: snap,
                lengthBucket: configuration.lengthBucket,
                styleOption: configuration.style,
                cursor: cursor
            )
        }
        return Timeline(entries: entries, policy: .after(schedule.reloadAfter))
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

private struct AO3SpineSwatch {
    let baseHex: String
    let deepHex: String
    let labelHex: String
    let inkHex: String
    let giltHex: String
}

private struct FlatSpineSwatch {
    let bodyHex: String
    let bandHex: String
    let inkHex: String
}

private struct ReadLaterWidgetView: View {
    let entry: ReadLaterEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    private static let ao3LeatherSwatches: [AO3SpineSwatch] = [
        AO3SpineSwatch(baseHex: "#793327", deepHex: "#552119", labelHex: "#EBD3A2", inkHex: "#3B1610", giltHex: "#D8A37B"),
        AO3SpineSwatch(baseHex: "#42533E", deepHex: "#253122", labelHex: "#F0E6BE", inkHex: "#253122", giltHex: "#C5A56E"),
        AO3SpineSwatch(baseHex: "#12354E", deepHex: "#051230", labelHex: "#F0F3E7", inkHex: "#051230", giltHex: "#EBD3A2"),
        AO3SpineSwatch(baseHex: "#71502F", deepHex: "#4B3317", labelHex: "#F5ECC2", inkHex: "#4B3317", giltHex: "#EBD3A2"),
        AO3SpineSwatch(baseHex: "#704357", deepHex: "#4E1D4C", labelHex: "#FDE2DD", inkHex: "#4E1D4C", giltHex: "#D1B0A7"),
        AO3SpineSwatch(baseHex: "#547076", deepHex: "#112F2C", labelHex: "#F4DECA", inkHex: "#112F2C", giltHex: "#EBD3A2")
    ]

    private static let flatLightSwatches: [FlatSpineSwatch] = [
        FlatSpineSwatch(bodyHex: "#97ACC8", bandHex: "#5A82B3", inkHex: "#0D1C43"),
        FlatSpineSwatch(bodyHex: "#E0B3B6", bandHex: "#D46D7A", inkHex: "#542E36"),
        FlatSpineSwatch(bodyHex: "#B4CDC2", bandHex: "#709390", inkHex: "#112F2C"),
        FlatSpineSwatch(bodyHex: "#EBD3A2", bandHex: "#C5A56E", inkHex: "#4B3317"),
        FlatSpineSwatch(bodyHex: "#B5B1D8", bandHex: "#80719E", inkHex: "#40456A"),
        FlatSpineSwatch(bodyHex: "#F4DECA", bandHex: "#D8A37B", inkHex: "#762C19")
    ]

    private static let flatDarkSwatches: [FlatSpineSwatch] = [
        FlatSpineSwatch(bodyHex: "#5A82B3", bandHex: "#97ACC8", inkHex: "#F2F5FA"),
        FlatSpineSwatch(bodyHex: "#A94151", bandHex: "#E0B3B6", inkHex: "#FDF2F4"),
        FlatSpineSwatch(bodyHex: "#648F7B", bandHex: "#B4CDC2", inkHex: "#F0F7F4"),
        FlatSpineSwatch(bodyHex: "#986F2D", bandHex: "#EBD3A2", inkHex: "#FBF6EC"),
        FlatSpineSwatch(bodyHex: "#66629C", bandHex: "#B5B1D8", inkHex: "#F3F2FA"),
        FlatSpineSwatch(bodyHex: "#547076", bandHex: "#B4CDC2", inkHex: "#F0F5F6")
    ]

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
        let seed = WidgetSelectionMath.bucketedSeed(
            for: entry.date,
            cadence: entry.snapshot.theme.rotationCadence
        )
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
                        if !item.styledTags.isEmpty {
                            WidgetTagList(styledTags: item.styledTags, palette: palette, maxCount: 2)
                        } else if !item.tags.isEmpty {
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
                    Text(item.isComplete ? "Complete" : "WIP")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(widgetHex: palette.accentHex))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    private func spineShelfLayout(items: [WidgetWorkItem]) -> some View {
        let isAO3 = palette.style == .ao3
        let rawWeights = items.map { max(36.0, min(56.0, log(Double(max(1_500, $0.wordCount))) * 4.5)) }
        let totalRaw = max(1.0, rawWeights.reduce(0, +))
        let heightRatios: [CGFloat] = [0.76, 0.96, 0.90, 0.72, 0.95, 0.84]

        let colorOrder = shuffledSwatchOrder(
            count: Self.ao3LeatherSwatches.count,
            items: items,
            cursor: entry.cursor,
            date: entry.date
        )

        return VStack(spacing: 0) {
            GeometryReader { geo in
                let spacing: CGFloat = isAO3 ? 3 : 6
                let leanReserve: CGFloat = (isAO3 && items.count >= 4) ? 18 : 0
                let available = max(1.0, geo.size.width - leanReserve - spacing * CGFloat(max(0, items.count - 1)))
                let scale = min(1.0, available / totalRaw)
                let maxSpineHeight = max(140.0, geo.size.height - 6)

                HStack(alignment: .bottom, spacing: spacing) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        let spineWidth = rawWeights[idx] * scale
                        let hashVariation = CGFloat(((item.calibreID * 13) % 7) - 3) * 0.015
                        let ratio = min(0.98, max(0.68, heightRatios[idx % heightRatios.count] + hashVariation))
                        let spineHeight = maxSpineHeight * ratio
                        let shouldLean = isAO3 && items.count >= 4 && idx == items.count - 1
                        let swatchIndex = colorOrder[idx % colorOrder.count]

                        let spineContent: AnyView = isAO3
                            ? AnyView(ao3SpineView(item: item, swatchIndex: swatchIndex, width: spineWidth, height: spineHeight))
                            : AnyView(flatSquircleSpineView(item: item, swatchIndex: swatchIndex, width: spineWidth, height: spineHeight))

                        let positioned = spineContent
                            .rotationEffect(.degrees(shouldLean ? 5.0 : 0.0), anchor: .bottomLeading)
                            .padding(.trailing, shouldLean ? 12 : 0)

                        if let url = item.deepLinkURL {
                            Link(destination: url) { positioned }
                        } else {
                            positioned
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }

            shelfPlank(isAO3: isAO3)
        }
    }

    private func shuffledSwatchOrder(
        count: Int,
        items: [WidgetWorkItem],
        cursor: Int,
        date: Date
    ) -> [Int] {
        guard count > 1 else { return Array(0..<max(1, count)) }
        var indices = Array(0..<count)
        let idFingerprint = items.map { String($0.calibreID) }.joined(separator: ",")
        let baseSeed = WidgetSelectionMath.bucketedSeed(
            for: date,
            cadence: entry.snapshot.theme.rotationCadence
        )
        var state = UInt64(
            WidgetSelectionMath.saltedSeed(baseSeed: baseSeed, salt: "shelf-palette-\(cursor)-\(idFingerprint)")
        )
        for idx in stride(from: count - 1, through: 1, by: -1) {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let swapIdx = Int(state % UInt64(idx + 1))
            indices.swapAt(idx, swapIdx)
        }
        return indices
    }

    private func ao3SpineView(
        item: WidgetWorkItem,
        swatchIndex: Int,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let swatch = Self.ao3LeatherSwatches[swatchIndex % Self.ao3LeatherSwatches.count]
        let hasParchmentLabel = ((item.calibreID &+ swatchIndex) % 3) == 1
        let allowTwoLines = width >= 44
        let fullColor = palette.renderMode.isFullColor
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)

        return ZStack {
            if fullColor {
                LinearGradient(
                    colors: [
                        Color(widgetHex: swatch.deepHex),
                        Color(widgetHex: swatch.baseHex),
                        Color(widgetHex: swatch.baseHex).opacity(0.92),
                        Color(widgetHex: swatch.deepHex)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            } else {
                Color(widgetHex: swatch.baseHex).opacity(0.24)
            }

            // French-joint vertical hinge grooves
            HStack {
                Rectangle()
                    .fill(Color.black.opacity(fullColor ? 0.24 : 0.08))
                    .frame(width: 1.5)
                    .padding(.leading, 3.5)
                Spacer()
                Rectangle()
                    .fill(Color.black.opacity(fullColor ? 0.20 : 0.06))
                    .frame(width: 1.5)
                    .padding(.trailing, 3.5)
            }

            VStack(spacing: 0) {
                ao3LeatherBand(giltHex: swatch.giltHex, fullColor: fullColor)
                    .padding(.top, 10)

                ZStack {
                    if hasParchmentLabel {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(fullColor ? Color(widgetHex: swatch.labelHex) : Color.primary.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .strokeBorder(Color(widgetHex: swatch.giltHex).opacity(fullColor ? 0.7 : 0.25), lineWidth: 0.75)
                            )
                            .padding(.horizontal, 5)
                            .padding(.vertical, 8)
                    }

                    Text(item.title)
                        .font(.custom("Georgia", size: allowTwoLines ? 11.5 : 11).weight(.semibold))
                        .foregroundStyle(
                            fullColor
                                ? Color(widgetHex: hasParchmentLabel ? swatch.inkHex : swatch.labelHex)
                                : Color(widgetHex: palette.primaryTextHex)
                        )
                        .multilineTextAlignment(.center)
                        .lineLimit(allowTwoLines ? 2 : 1)
                        .truncationMode(.tail)
                        .frame(width: max(40, height - 66), height: max(18, width - (hasParchmentLabel ? 14 : 10)))
                        .rotationEffect(.degrees(-90))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                ao3LeatherBand(giltHex: swatch.giltHex, fullColor: fullColor)
                    .padding(.bottom, 10)
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(Color.white.opacity(fullColor ? 0.16 : 0.22), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(fullColor ? 0.24 : 0.0), radius: 2, x: 1, y: 1)
    }

    private func ao3LeatherBand(giltHex: String, fullColor: Bool) -> some View {
        VStack(spacing: 2) {
            Rectangle()
                .fill(Color(widgetHex: giltHex).opacity(fullColor ? 0.65 : 0.25))
                .frame(height: 1)
            Rectangle()
                .fill(Color.black.opacity(fullColor ? 0.28 : 0.10))
                .frame(height: 2.5)
            Rectangle()
                .fill(Color(widgetHex: giltHex).opacity(fullColor ? 0.55 : 0.20))
                .frame(height: 1)
        }
        .padding(.horizontal, 2)
    }

    private func flatSquircleSpineView(
        item: WidgetWorkItem,
        swatchIndex: Int,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let swatches = palette.isDark ? Self.flatDarkSwatches : Self.flatLightSwatches
        let swatch = swatches[swatchIndex % swatches.count]
        let allowTwoLines = width >= 44
        let fullColor = palette.renderMode.isFullColor
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)

        return ZStack {
            if fullColor {
                Color(widgetHex: swatch.bodyHex)
            } else {
                Color(widgetHex: swatch.bodyHex).opacity(0.24)
            }

            VStack(spacing: 0) {
                Rectangle()
                    .fill(Color(widgetHex: swatch.bandHex).opacity(fullColor ? 0.92 : 0.35))
                    .frame(height: 10)

                ZStack {
                    Text(item.title)
                        .font(.system(size: allowTwoLines ? 11.5 : 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(
                            fullColor
                                ? Color(widgetHex: swatch.inkHex)
                                : Color(widgetHex: palette.primaryTextHex)
                        )
                        .multilineTextAlignment(.center)
                        .lineLimit(allowTwoLines ? 2 : 1)
                        .truncationMode(.tail)
                        .frame(width: max(40, height - 44), height: max(18, width - 10))
                        .rotationEffect(.degrees(-90))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Rectangle()
                    .fill(Color(widgetHex: swatch.bandHex).opacity(fullColor ? 0.55 : 0.25))
                    .frame(height: 4)
                    .padding(.bottom, 8)
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                Color.white.opacity(palette.isDark ? 0.16 : 0.45),
                lineWidth: 0.75
            )
        )
    }

    private func shelfPlank(isAO3: Bool) -> some View {
        Group {
            if isAO3 {
                LinearGradient(
                    colors: [
                        Color(widgetHex: palette.isDark ? "#6E4D36" : "#C49A6C"),
                        Color(widgetHex: palette.isDark ? "#432C1D" : "#8F653E")
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 9)
                .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color(widgetHex: palette.borderHex).opacity(palette.isDark ? 0.26 : 0.18))
                    .frame(height: 5)
            }
        }
    }

    private var bucketTitle: String {
        switch entry.lengthBucket {
        case .any:     return "ANY LENGTH"
        case .quick:   return "QUICK (< 10K)"
        case .evening: return "EVENING (10K-40K)"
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
