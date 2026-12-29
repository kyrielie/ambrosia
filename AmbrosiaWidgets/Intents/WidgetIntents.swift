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
    static var description = IntentDescription("Configure the style and independent quote slot of your Plain Sentence widget.")

    @Parameter(title: "Slot", default: .slot1)
    var slot: WidgetSentenceSlot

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

struct RandomBookIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Random Book"
    static var description = IntentDescription("Surface a single random work from your configured widget pool.")

    @Parameter(title: "Slot", default: .slot1)
    var slot: WidgetSentenceSlot

    @Parameter(title: "Length", default: .any)
    var lengthBucket: ReadLaterLengthBucket

    @Parameter(title: "Style", default: .appDefault)
    var style: WidgetStyleOption
}

struct CycleSentenceIntent: AppIntent {
    static var title: LocalizedStringResource = "Next Sentence"
    static var description = IntentDescription("Cycles to the next highlighted or book sentence.")

    @Parameter(title: "Cursor Key", default: "widget.sentenceCursor")
    var cursorKey: String

    init() {
        self.cursorKey = WidgetAppGroup.sentenceCursorKey
    }

    init(cursorKey: String) {
        self.cursorKey = cursorKey
    }

    func perform() async throws -> some IntentResult {
        WidgetSnapshotStore.incrementCursor(forKey: cursorKey)
        return .result()
    }
}

struct ShuffleReadLaterIntent: AppIntent {
    static var title: LocalizedStringResource = "Shuffle Read Later"
    static var description = IntentDescription("Cycles to the next Read Later recommendations.")

    @Parameter(title: "Step", default: 1)
    var step: Int

    init() { self.step = 1 }

    init(step: Int) { self.step = step }

    func perform() async throws -> some IntentResult {
        WidgetSnapshotStore.incrementCursor(forKey: WidgetAppGroup.readLaterCursorKey, by: max(1, step))
        return .result()
    }
}

struct CycleRandomBookIntent: AppIntent {
    static var title: LocalizedStringResource = "Next Random Book"
    static var description = IntentDescription("Cycles to the next random book from your discovery pool.")

    @Parameter(title: "Cursor Key", default: "widget.randomBookCursor")
    var cursorKey: String

    init() {
        self.cursorKey = WidgetAppGroup.randomBookCursorKey
    }

    init(cursorKey: String) {
        self.cursorKey = cursorKey
    }

    func perform() async throws -> some IntentResult {
        WidgetSnapshotStore.incrementCursor(forKey: cursorKey)
        return .result()
    }
}

struct RandomTagIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Random Freeform Tag"
    static var description = IntentDescription("Configure the style and independent slot of your Random Freeform Tag widget.")

    @Parameter(title: "Slot", default: .slot1)
    var slot: WidgetSentenceSlot

    @Parameter(title: "Style", default: .appDefault)
    var style: WidgetStyleOption
}

struct CycleTagIntent: AppIntent {
    static var title: LocalizedStringResource = "Next Tag"
    static var description = IntentDescription("Cycles to the next freeform tag from your library.")

    @Parameter(title: "Cursor Key", default: "widget.tagCursor")
    var cursorKey: String

    init() {
        self.cursorKey = WidgetAppGroup.tagCursorKey
    }

    init(cursorKey: String) {
        self.cursorKey = cursorKey
    }

    func perform() async throws -> some IntentResult {
        WidgetSnapshotStore.incrementCursor(forKey: cursorKey)
        return .result()
    }
}

struct ToggleWorkLikeIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Like"
    static var description = IntentDescription("Toggles Liked status for a work via Ambrosia loopback.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Library Hash", default: "")
    var libraryHash: String

    @Parameter(title: "Calibre ID", default: 0)
    var calibreID: Int

    @Parameter(title: "Desired State")
    var desiredState: Bool?

    init() {
        self.libraryHash = ""
        self.calibreID = 0
        self.desiredState = nil
    }

    init(libraryHash: String, calibreID: Int, desiredState: Bool? = nil) {
        self.libraryHash = libraryHash
        self.calibreID = calibreID
        self.desiredState = desiredState
    }

    func perform() async throws -> some IntentResult {
        guard !libraryHash.isEmpty, calibreID > 0 else { return .result() }
        _ = await WidgetSnapshotStore.performWidgetAction(
            WidgetLoopbackActionRequest(
                action: .toggleLike,
                libraryHash: libraryHash,
                calibreID: calibreID,
                desiredState: desiredState
            )
        )
        return .result()
    }
}

struct ToggleWorkReadLaterIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Read Later"
    static var description = IntentDescription("Toggles Read Later status for a work via Ambrosia loopback.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Library Hash", default: "")
    var libraryHash: String

    @Parameter(title: "Calibre ID", default: 0)
    var calibreID: Int

    @Parameter(title: "Desired State")
    var desiredState: Bool?

    init() {
        self.libraryHash = ""
        self.calibreID = 0
        self.desiredState = nil
    }

    init(libraryHash: String, calibreID: Int, desiredState: Bool? = nil) {
        self.libraryHash = libraryHash
        self.calibreID = calibreID
        self.desiredState = desiredState
    }

    func perform() async throws -> some IntentResult {
        guard !libraryHash.isEmpty, calibreID > 0 else { return .result() }
        _ = await WidgetSnapshotStore.performWidgetAction(
            WidgetLoopbackActionRequest(
                action: .toggleReadLater,
                libraryHash: libraryHash,
                calibreID: calibreID,
                desiredState: desiredState
            )
        )
        return .result()
    }
}
