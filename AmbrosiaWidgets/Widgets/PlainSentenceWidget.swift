// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import SwiftUI
import WidgetKit

struct PlainSentenceEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let styleOption: WidgetStyleOption
    let cursorKey: String
    let cursor: Int
}

struct PlainSentenceProvider: AppIntentTimelineProvider {
    private func cursorKey(for configuration: SentenceWidgetIntent, family: WidgetFamily) -> String {
        let familyTag = family == .systemLarge ? "large" : "medium"
        return WidgetAppGroup.sentenceCursorKey(family: familyTag, slot: configuration.slot.rawValue)
    }

    func placeholder(in context: Context) -> PlainSentenceEntry {
        let familyTag = context.family == .systemLarge ? "large" : "medium"
        let key = WidgetAppGroup.sentenceCursorKey(family: familyTag, slot: 1)
        return PlainSentenceEntry(date: Date(), snapshot: .placeholder, styleOption: .appDefault, cursorKey: key, cursor: 0)
    }

    func snapshot(for configuration: SentenceWidgetIntent, in context: Context) async -> PlainSentenceEntry {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh(timeout: 1.5) ?? .placeholder
        let key = cursorKey(for: configuration, family: context.family)
        let cursor = WidgetSnapshotStore.cursor(forKey: key)
        return PlainSentenceEntry(
            date: Date(),
            snapshot: snap,
            styleOption: configuration.style,
            cursorKey: key,
            cursor: cursor
        )
    }

    func timeline(for configuration: SentenceWidgetIntent, in context: Context) async -> Timeline<PlainSentenceEntry> {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh() ?? .placeholder
        let key = cursorKey(for: configuration, family: context.family)
        let cursor = WidgetSnapshotStore.cursor(forKey: key)
        let schedule = WidgetSelectionMath.timelineSchedule(from: Date(), cadence: snap.theme.rotationCadence)
        let entries = schedule.entryDates.map { entryDate in
            PlainSentenceEntry(
                date: entryDate,
                snapshot: snap,
                styleOption: configuration.style,
                cursorKey: key,
                cursor: cursor
            )
        }
        return Timeline(entries: entries, policy: .after(schedule.reloadAfter))
    }
}

struct PlainSentenceWidget: Widget {
    let kind: String = "com.kyrielie.ambrosia.widgets.plain-sentence"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: SentenceWidgetIntent.self,
            provider: PlainSentenceProvider()
        ) { entry in
            PlainSentenceWidgetView(entry: entry)
        }
        .configurationDisplayName("Plain Sentence")
        .description("A highlighted sentence or passage styled like your reader.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct PlainSentenceWidgetView: View {
    let entry: PlainSentenceEntry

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

    private var selectedItem: WidgetSentenceItem? {
        let pool = entry.snapshot.sentences
        let baseSeed = WidgetSelectionMath.bucketedSeed(
            for: entry.date,
            cadence: entry.snapshot.theme.rotationCadence
        ) &+ (entry.snapshot.theme.refreshNonce &* 7_919)
        let seed = WidgetSelectionMath.saltedSeed(baseSeed: baseSeed, salt: entry.cursorKey)
        return WidgetSelectionMath.selectStableItem(
            from: pool,
            seed: seed,
            cursor: entry.cursor,
            key: { $0.id }
        )
    }

    private var sentencePaper: WidgetSentencePaperAppearance {
        WidgetStylePalette.resolveSentencePaper(
            style: entry.snapshot.theme.sentencePaperStyle,
            palette: palette
        )
    }

    private var sentenceFont: WidgetResolvedFont {
        WidgetStylePalette.resolveSentenceFont(
            style: entry.snapshot.theme.sentenceFontStyle,
            readerFontFamily: palette.readerFontFamily
        )
    }

    private var sentenceForegroundColor: Color {
        palette.renderMode.isFullColor ? Color(widgetHex: sentencePaper.foregroundHex) : .primary
    }

    private var sentenceSecondaryColor: Color {
        palette.renderMode.isFullColor ? Color(widgetHex: sentencePaper.secondaryHex) : .secondary
    }

    private var sentenceFontSize: CGFloat {
        let base: CGFloat = family == .systemLarge ? 16 : 13.5
        return base * CGFloat(entry.snapshot.theme.sentenceTextSize.scaleFactor)
    }

    var body: some View {
        let item = selectedItem
        let paper = sentencePaper
        VStack(alignment: .leading, spacing: family == .systemLarge ? 8 : 5) {
            if let item {
                Spacer(minLength: 0)
                Text(highlightedAttributedString(for: item))
                    .font(sentenceFont.swiftUIFont(size: sentenceFontSize))
                    .lineSpacing(family == .systemLarge ? 3.0 : 2.0)
                    .multilineTextAlignment(sentenceAlignment)
                    .frame(maxWidth: .infinity, alignment: sentenceFrameAlignment)
                    .foregroundStyle(sentenceForegroundColor)
                    .lineLimit(family == .systemLarge ? 12 : 7)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)

                Divider()
                    .opacity(0.26)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(sentenceForegroundColor)
                        .lineLimit(family == .systemLarge ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Text(item.author)
                            .font(.system(size: 10, weight: .regular))
                            .foregroundStyle(sentenceSecondaryColor)
                            .lineLimit(1)
                        Spacer()
                        WidgetCycleButton(
                            intent: CycleSentenceIntent(cursorKey: entry.cursorKey),
                            palette: palette,
                            accessibilityLabel: "Next Sentence"
                        )
                    }
                }
            } else {
                Spacer()
                Text("Highlight passages while reading in Ambrosia to feature them here.")
                    .font(sentenceFont.swiftUIFont(size: 13))
                    .foregroundStyle(sentenceSecondaryColor)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(item?.deepLinkURL ?? URL(string: "ambrosia://search"))
        .widgetCanvas(
            palette,
            isReaderPaper: paper.isReaderPaper,
            paperOverrideHex: paper.backgroundOverrideHex
        )
    }

    private var sentenceAlignment: TextAlignment {
        switch entry.snapshot.theme.sentenceAlignment {
        case .leading:  return .leading
        case .center:   return .center
        case .trailing: return .trailing
        case .matchReader:
            switch entry.snapshot.theme.readerTextAlignment.lowercased() {
            case "center": return .center
            case "right":  return .trailing
            default:       return .leading
            }
        }
    }

    private var sentenceFrameAlignment: Alignment {
        switch entry.snapshot.theme.sentenceAlignment {
        case .leading:  return .leading
        case .center:   return .center
        case .trailing: return .trailing
        case .matchReader:
            switch entry.snapshot.theme.readerTextAlignment.lowercased() {
            case "center": return .center
            case "right":  return .trailing
            default:       return .leading
            }
        }
    }

    private func highlightedAttributedString(for item: WidgetSentenceItem) -> AttributedString {
        var attributed = AttributedString(item.sentence)
        guard let startUTF16 = item.highlightStartUTF16,
              let lengthUTF16 = item.highlightLengthUTF16,
              lengthUTF16 > 0 else {
            return attributed
        }

        let utf16 = item.sentence.utf16
        guard startUTF16 >= 0, startUTF16 + lengthUTF16 <= utf16.count else {
            return attributed
        }
        let sIdx = utf16.index(utf16.startIndex, offsetBy: startUTF16)
        let eIdx = utf16.index(sIdx, offsetBy: lengthUTF16)
        guard let lower = AttributedString.Index(sIdx, within: attributed),
              let upper = AttributedString.Index(eIdx, within: attributed) else {
            return attributed
        }

        let colors = colorScheme == .dark ? entry.snapshot.theme.highlightColorsDark : entry.snapshot.theme.highlightColors
        let hex = colors[item.colorKey] ?? "#FFCC00"
        attributed[lower..<upper].backgroundColor = Color(widgetHex: hex).opacity(palette.renderMode.isFullColor ? 0.34 : 0.22)
        return attributed
    }
}
