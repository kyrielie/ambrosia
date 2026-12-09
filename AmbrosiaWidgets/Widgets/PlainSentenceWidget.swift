// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WidgetKit

struct PlainSentenceEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let styleOption: WidgetStyleOption
    let cursor: Int
}

struct PlainSentenceProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> PlainSentenceEntry {
        PlainSentenceEntry(date: Date(), snapshot: .placeholder, styleOption: .appDefault, cursor: 0)
    }

    func snapshot(for configuration: SentenceWidgetIntent, in context: Context) async -> PlainSentenceEntry {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh(timeout: 0.5) ?? .placeholder
        let cursor = WidgetSnapshotStore.cursor(forKey: WidgetAppGroup.sentenceCursorKey)
        return PlainSentenceEntry(date: Date(), snapshot: snap, styleOption: configuration.style, cursor: cursor)
    }

    func timeline(for configuration: SentenceWidgetIntent, in context: Context) async -> Timeline<PlainSentenceEntry> {
        let snap = await WidgetSnapshotStore.loadWithLoopbackRefresh() ?? .placeholder
        let cursor = WidgetSnapshotStore.cursor(forKey: WidgetAppGroup.sentenceCursorKey)
        let entry = PlainSentenceEntry(date: Date(), snapshot: snap, styleOption: configuration.style, cursor: cursor)
        let nextDay = Calendar.current.startOfDay(for: Date().addingTimeInterval(86_400))
        return Timeline(entries: [entry], policy: .after(nextDay))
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
        let seed = WidgetSelectionMath.dailySeed(for: entry.date)
        guard let idx = WidgetSelectionMath.indexedPosition(count: pool.count, seed: seed, cursor: entry.cursor) else {
            return nil
        }
        return pool[idx]
    }

    var body: some View {
        let item = selectedItem
        VStack(alignment: .leading, spacing: 10) {
                if let item {
                    Spacer(minLength: 0)
                    Text(highlightedAttributedString(for: item))
                        .font(.custom(palette.readerFontFamily, size: family == .systemLarge ? 16 : 13.5))
                        .lineSpacing(3.5)
                        .multilineTextAlignment(sentenceAlignment)
                        .frame(maxWidth: .infinity, alignment: sentenceFrameAlignment)
                        .foregroundStyle(Color(widgetHex: palette.readerForegroundHex))
                        .lineLimit(family == .systemLarge ? 9 : 4)
                    Spacer(minLength: 0)

                    HStack(spacing: 8) {
                        Text("\(item.title) · \(item.author)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                            .lineLimit(1)
                        Spacer()
                        WidgetCycleButton(
                            intent: CycleSentenceIntent(),
                            palette: palette,
                            accessibilityLabel: "Next Sentence"
                        )
                    }
                } else {
                    Spacer()
                    Text("Highlight passages while reading in Ambrosia to feature them here.")
                        .font(.custom(palette.readerFontFamily, size: 13))
                        .foregroundStyle(Color(widgetHex: palette.secondaryTextHex))
                    Spacer()
                }
            }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(item?.deepLinkURL ?? URL(string: "ambrosia://search"))
        .widgetCanvas(palette, isReaderPaper: true)
    }

    private var sentenceAlignment: TextAlignment {
        switch entry.snapshot.theme.readerTextAlignment.lowercased() {
        case "center": return .center
        case "right":  return .trailing
        default:       return .leading
        }
    }

    private var sentenceFrameAlignment: Alignment {
        switch entry.snapshot.theme.readerTextAlignment.lowercased() {
        case "center": return .center
        case "right":  return .trailing
        default:       return .leading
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
