// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WidgetKit

@main
struct AmbrosiaWidgetsBundle: WidgetBundle {
    var body: some Widget {
        CurrentlyReadingWidget()
        RandomBookWidget()
        DailyReadingWidget()
        ReadingInsightsWidget()
        PlainSentenceWidget()
        ReadLaterWidget()
        RandomTagWidget()
    }
}
