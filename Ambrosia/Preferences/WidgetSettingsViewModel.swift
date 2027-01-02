// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import Foundation
import Observation

enum WidgetQuoteFormatMode: String, CaseIterable, Identifiable {
    case matchWidget = "Match Widget"
    case matchReader = "Match Reader"
    case custom = "Custom"

    var id: String { rawValue }

    static func infer(
        paper: WidgetSentencePaperStyle,
        font: WidgetSentenceFontStyle,
        alignment: WidgetSentenceAlignment
    ) -> WidgetQuoteFormatMode {
        if paper == .widgetStyle && font == .sansSerif && alignment == .leading {
            return .matchWidget
        }
        if paper == .matchReader && font == .matchReader && alignment == .matchReader {
            return .matchReader
        }
        return .custom
    }
}

enum WidgetBookPoolPreset: String, CaseIterable, Identifiable {
    case readLater = "Read Later"
    case entireLibrary = "Entire Library"
    case liked = "Liked"
    case completeOnly = "Complete Only"
    case custom = "Custom"

    var id: String { rawValue }

    static func match(_ expr: FilterExpression) -> WidgetBookPoolPreset {
        if expressionsMatch(expr, WidgetPreferences.readLaterPreset()) { return .readLater }
        if expressionsMatch(expr, WidgetPreferences.entireLibraryPreset()) || !expr.hasCompleteRules { return .entireLibrary }
        if expressionsMatch(expr, WidgetPreferences.likedPreset()) { return .liked }
        if expressionsMatch(expr, WidgetPreferences.completeOnlyPreset()) { return .completeOnly }
        return .custom
    }

    private static func expressionsMatch(_ lhs: FilterExpression, _ rhs: FilterExpression) -> Bool {
        guard lhs.groupConjunction == rhs.groupConjunction,
              lhs.groups.count == rhs.groups.count else {
            return false
        }
        return zip(lhs.groups, rhs.groups).allSatisfy { leftGroup, rightGroup in
            leftGroup.conjunction == rightGroup.conjunction
                && leftGroup.rules.map(\.cacheToken) == rightGroup.rules.map(\.cacheToken)
        }
    }
}

@MainActor
@Observable
final class WidgetSettingsViewModel {
    var defaultStyle: WidgetStyle {
        didSet {
            guard !isBatchUpdating, defaultStyle != oldValue else { return }
            WidgetDefaultStylePreference.set(defaultStyle)
            triggerStyleRefresh()
        }
    }

    var ratingCeiling: WidgetRatingCeiling {
        didSet {
            guard !isBatchUpdating, ratingCeiling != oldValue else { return }
            WidgetRatingCeilingPreference.set(ratingCeiling)
            triggerForceRefresh()
        }
    }

    var libraryScopeValue: String {
        didSet {
            guard !isBatchUpdating, libraryScopeValue != oldValue else { return }
            WidgetPreferences.libraryScope = WidgetLibraryScope(storageValue: libraryScopeValue)
            triggerForceRefresh()
        }
    }

    var bookFilter: FilterExpression

    var selectedPreset: WidgetBookPoolPreset {
        didSet {
            guard !isBatchUpdating, selectedPreset != oldValue else { return }
            let nextFilter: FilterExpression
            switch selectedPreset {
            case .readLater:
                nextFilter = WidgetPreferences.readLaterPreset()
            case .entireLibrary:
                nextFilter = WidgetPreferences.entireLibraryPreset()
            case .liked:
                nextFilter = WidgetPreferences.likedPreset()
            case .completeOnly:
                nextFilter = WidgetPreferences.completeOnlyPreset()
            case .custom:
                return
            }
            bookFilter = nextFilter
            WidgetPreferences.bookFilter = nextFilter
            triggerForceRefresh()
        }
    }

    var onThisDayOnly: Bool {
        didSet {
            guard !isBatchUpdating, onThisDayOnly != oldValue else { return }
            WidgetPreferences.onThisDayOnly = onThisDayOnly
            triggerForceRefresh()
        }
    }

    var quoteField: WidgetQuoteField {
        didSet {
            guard !isBatchUpdating, quoteField != oldValue else { return }
            WidgetPreferences.quoteField = quoteField
            triggerForceRefresh()
        }
    }

    var quoteBookFilter: FilterExpression

    var tagMode: WidgetTagMode {
        didSet {
            guard !isBatchUpdating, tagMode != oldValue else { return }
            WidgetPreferences.tagMode = tagMode
            triggerForceRefresh()
        }
    }

    var tagMaxWorkCount: Int {
        didSet {
            guard !isBatchUpdating, tagMaxWorkCount != oldValue else { return }
            let clamped = max(2, min(9_999, tagMaxWorkCount))
            if clamped != tagMaxWorkCount {
                withBatchUpdate { tagMaxWorkCount = clamped }
            }
            WidgetPreferences.tagMaxWorkCount = clamped
            triggerForceRefresh()
        }
    }

    var rotationCadence: WidgetRotationCadence {
        didSet {
            guard !isBatchUpdating, rotationCadence != oldValue else { return }
            WidgetPreferences.rotationCadence = rotationCadence
            triggerStyleRefresh(affectedKinds: WidgetKindID.rotatingKinds)
        }
    }

    var sentencePaperStyle: WidgetSentencePaperStyle {
        didSet {
            guard !isBatchUpdating, sentencePaperStyle != oldValue else { return }
            WidgetPreferences.sentencePaperStyle = sentencePaperStyle
            triggerStyleRefresh(affectedKinds: [WidgetKindID.plainSentence])
        }
    }

    var sentenceFontStyle: WidgetSentenceFontStyle {
        didSet {
            guard !isBatchUpdating, sentenceFontStyle != oldValue else { return }
            WidgetPreferences.sentenceFontStyle = sentenceFontStyle
            triggerStyleRefresh(affectedKinds: [WidgetKindID.plainSentence])
        }
    }

    var sentenceAlignment: WidgetSentenceAlignment {
        didSet {
            guard !isBatchUpdating, sentenceAlignment != oldValue else { return }
            WidgetPreferences.sentenceAlignment = sentenceAlignment
            triggerStyleRefresh(affectedKinds: [WidgetKindID.plainSentence])
        }
    }

    var quoteFormatMode: WidgetQuoteFormatMode {
        didSet {
            guard !isBatchUpdating, quoteFormatMode != oldValue else { return }
            withBatchUpdate {
                switch quoteFormatMode {
                case .matchWidget:
                    sentencePaperStyle = .widgetStyle
                    sentenceFontStyle = .sansSerif
                    sentenceAlignment = .leading
                case .matchReader:
                    sentencePaperStyle = .matchReader
                    sentenceFontStyle = .matchReader
                    sentenceAlignment = .matchReader
                case .custom:
                    break
                }
            }
            WidgetPreferences.sentencePaperStyle = sentencePaperStyle
            WidgetPreferences.sentenceFontStyle = sentenceFontStyle
            WidgetPreferences.sentenceAlignment = sentenceAlignment
            triggerStyleRefresh(affectedKinds: [WidgetKindID.plainSentence])
        }
    }

    var sentenceTextSize: WidgetSentenceTextSize {
        didSet {
            guard !isBatchUpdating, sentenceTextSize != oldValue else { return }
            WidgetPreferences.sentenceTextSize = sentenceTextSize
            triggerStyleRefresh(affectedKinds: [WidgetKindID.plainSentence])
        }
    }

    var showingBookFilterSheet = false
    var showingQuoteFilterSheet = false
    var isRefreshing = false
    var lastRefreshedAt: Date?

    @ObservationIgnored private var isBatchUpdating = false
    @ObservationIgnored private weak var attachedSession: LibrarySession?
    @ObservationIgnored var onForceRefresh: (() -> Void)?
    @ObservationIgnored var onStyleRefresh: (([String]?) -> Void)?

    init(
        onForceRefresh: (() -> Void)? = nil,
        onStyleRefresh: (([String]?) -> Void)? = nil
    ) {
        let savedBookFilter = WidgetPreferences.bookFilter
        let savedPaper = WidgetPreferences.sentencePaperStyle
        let savedFont = WidgetPreferences.sentenceFontStyle
        let savedAlignment = WidgetPreferences.sentenceAlignment

        self.defaultStyle = WidgetDefaultStylePreference.current()
        self.ratingCeiling = WidgetRatingCeilingPreference.current()
        self.libraryScopeValue = WidgetPreferences.libraryScope.storageValue
        self.bookFilter = savedBookFilter
        self.selectedPreset = WidgetBookPoolPreset.match(savedBookFilter)
        self.onThisDayOnly = WidgetPreferences.onThisDayOnly
        self.quoteField = WidgetPreferences.quoteField
        self.quoteBookFilter = WidgetPreferences.quoteBookFilter
        self.tagMode = WidgetPreferences.tagMode
        self.tagMaxWorkCount = WidgetPreferences.tagMaxWorkCount
        self.rotationCadence = WidgetPreferences.rotationCadence
        self.sentencePaperStyle = savedPaper
        self.sentenceFontStyle = savedFont
        self.sentenceAlignment = savedAlignment
        self.quoteFormatMode = WidgetQuoteFormatMode.infer(
            paper: savedPaper,
            font: savedFont,
            alignment: savedAlignment
        )
        self.sentenceTextSize = WidgetPreferences.sentenceTextSize
        self.onForceRefresh = onForceRefresh
        self.onStyleRefresh = onStyleRefresh
    }

    func attach(session: LibrarySession) {
        attachedSession = session
    }

    func applyBookFilter(_ expression: FilterExpression) {
        withBatchUpdate {
            bookFilter = expression
            selectedPreset = WidgetBookPoolPreset.match(expression)
        }
        WidgetPreferences.bookFilter = expression
        showingBookFilterSheet = false
        triggerForceRefresh()
    }

    func clearBookFilter() {
        let empty = FilterExpression()
        withBatchUpdate {
            bookFilter = empty
            selectedPreset = .entireLibrary
        }
        WidgetPreferences.bookFilter = empty
        showingBookFilterSheet = false
        triggerForceRefresh()
    }

    func applyCurrentLibraryFilterToBooks() {
        guard let active = LibraryRouter.shared.libraryWindowController?.toolbarStateForCommands?.filterExpression else {
            return
        }
        applyBookFilter(active)
    }

    func applyQuoteBookFilter(_ expression: FilterExpression) {
        quoteBookFilter = expression
        WidgetPreferences.quoteBookFilter = expression
        showingQuoteFilterSheet = false
        triggerForceRefresh()
    }

    func clearQuoteBookFilter() {
        let empty = FilterExpression()
        quoteBookFilter = empty
        WidgetPreferences.quoteBookFilter = empty
        showingQuoteFilterSheet = false
        triggerForceRefresh()
    }

    func applyCurrentLibraryFilterToQuotes() {
        guard let active = LibraryRouter.shared.libraryWindowController?.toolbarStateForCommands?.filterExpression else {
            return
        }
        applyQuoteBookFilter(active)
    }

    func refreshNow(session: LibrarySession) {
        isRefreshing = true
        WidgetPreferences.bumpManualRefreshNonce()
        Task {
            await WidgetSnapshotWriter.shared.flushNow(session: session, force: true)
            lastRefreshedAt = Date()
            isRefreshing = false
        }
    }

    private func withBatchUpdate(_ body: () -> Void) {
        let previous = isBatchUpdating
        isBatchUpdating = true
        defer { isBatchUpdating = previous }
        body()
    }

    private func triggerForceRefresh() {
        if let onForceRefresh {
            onForceRefresh()
            return
        }
        guard let session = attachedSession else { return }
        Task {
            await WidgetSnapshotWriter.shared.flushNow(session: session, force: true)
            lastRefreshedAt = Date()
        }
    }

    private func triggerStyleRefresh(affectedKinds: [String]? = nil) {
        if let onStyleRefresh {
            onStyleRefresh(affectedKinds)
            return
        }
        Task {
            await WidgetSnapshotWriter.shared.flushStyleOnly(affectedKinds: affectedKinds, force: true)
            lastRefreshedAt = Date()
        }
    }
}
