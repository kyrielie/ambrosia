// SPDX-License-Identifier: GPL-3.0-only
import AppIntents
import WidgetKit

struct CurrentlyReadingIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Currently Reading"
    static var description = IntentDescription("Configure the style of your Currently Reading widget.")

    @Parameter(title: "Style", default: .appDefault)
    var style: WidgetStyleOption
}

struct DailyReadingIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Daily Reading Pulse"
    static var description = IntentDescription("Configure the style of your Daily Reading widget.")

    @Parameter(title: "Style", default: .appDefault)
    var style: WidgetStyleOption
}

struct ReadingInsightsIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Reading Insights"
    static var description = IntentDescription("Choose which reading chart and visual style to display.")

    @Parameter(title: "Chart", default: .goalAndHeatmap)
    var insightStyle: ReadingInsightStyle

    @Parameter(title: "Style", default: .appDefault)
    var style: WidgetStyleOption
}

struct SentenceWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Plain Sentence"
    static var description = IntentDescription("Configure the style of your Plain Sentence widget.")

    @Parameter(title: "Style", default: .appDefault)
    var style: WidgetStyleOption
}

struct ReadLaterIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Read Later"
    static var description = IntentDescription("Filter your Read Later picks by word count and choose a style.")

    @Parameter(title: "Length", default: .any)
    var lengthBucket: ReadLaterLengthBucket

    @Parameter(title: "Style", default: .appDefault)
    var style: WidgetStyleOption
}

struct CycleSentenceIntent: AppIntent {
    static var title: LocalizedStringResource = "Next Sentence"
    static var description = IntentDescription("Cycles to the next highlighted or book sentence.")

    func perform() async throws -> some IntentResult {
        WidgetSnapshotStore.incrementCursor(forKey: WidgetAppGroup.sentenceCursorKey)
        WidgetCenter.shared.reloadTimelines(ofKind: "com.kyrielie.ambrosia.widgets.plain-sentence")
        return .result()
    }
}

struct ShuffleReadLaterIntent: AppIntent {
    static var title: LocalizedStringResource = "Shuffle Read Later"
    static var description = IntentDescription("Cycles to the next Read Later recommendations.")

    func perform() async throws -> some IntentResult {
        WidgetSnapshotStore.incrementCursor(forKey: WidgetAppGroup.readLaterCursorKey)
        WidgetCenter.shared.reloadTimelines(ofKind: "com.kyrielie.ambrosia.widgets.read-later")
        return .result()
    }
}
