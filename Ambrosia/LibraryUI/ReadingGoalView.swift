import AmbrosiaShared
import SwiftUI

// MARK: - Reading Goal & Insights View

enum InsightsHorizon: String, CaseIterable, Identifiable {
    case last7Days = "Last 7 Days"
    case last30Days = "Last 30 Days"
    case thisYear = "This Year"
    case allTime = "All Time"

    var id: String { rawValue }
}

enum InsightsMetric: String, CaseIterable, Identifiable {
    case words = "Words"
    case works = "Works"

    var id: String { rawValue }
}

/// Modern macOS reading dashboard conforming to Apple HIG.
/// Combines goal pacing, reading velocity, streaks, day-by-day activity heatmap,
/// monthly reading volume, and StoryGraph reading analytics ported from Nectar.
@MainActor
final class ReadingGoalWindowController: ToolWindowController {
    static let shared = ReadingGoalWindowController()

    private init() {
        super.init(
            title: "Reading Goals & Insights",
            initialSize: NSSize(width: 720, height: 560),
            minSize: NSSize(width: 680, height: 520),
            autosaveName: "AmbrosiaReadingGoalWindow"
        )
    }

    override func windowWillClose(_ notification: Notification) {
        clearRootView()
    }

    static func show(session: LibrarySession) {
        if !shared.hasRootView {
            shared.setRootView(ReadingGoalView().environment(session))
        }
        shared.presentWindow()
    }
}

struct ReadingGoalView: View {
    @Environment(\.dismiss) var dismiss
    @Environment(LibrarySession.self) var session
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.colorScheme) var colorScheme
    @Bindable var themeStore = ThemePaletteStore.shared
    @Bindable var prefs = ReaderPreferences.shared

    var effectiveIsDark: Bool {
        _ = prefs.libraryAppearanceMode
        return AmbrosiaAppearanceScope.library.isDark(systemColorScheme: colorScheme)
    }

    var resolvedAccent: Color {
        themeStore.resolvedAccentColor(isDark: effectiveIsDark)
    }

    var onDismiss: (() -> Void)?

    @State var isEditingGoal = false
    @State var activeGoal: ReadingGoal?
    @State var historyEntries: [ReadingHistoryEntry] = []
    @State var bookTitles: [Int: String] = [:]
    @State var historyReadCount: Int?

    // StoryGraph analytics state
    @State var insightsHorizon: InsightsHorizon = .last30Days
    @State var insightsMetric: InsightsMetric = .words
    @State var insights = ReadingStatsInsights()

    // Goal editor state
    @State var targetInput = 12
    @State var periodStart = Calendar.current.date(
        from: Calendar.current.dateComponents([.year, .month], from: Date())
    ) ?? Date()
    @State var periodEnd: Date = {
        let cal = Calendar.current
        let start = cal.date(from: cal.dateComponents([.year, .month], from: Date())) ?? Date()
        return cal.date(byAdding: DateComponents(month: 1, day: -1), to: start) ?? start
    }()

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentBody
        }
        .frame(minWidth: 680, minHeight: 520)
        .environment(\.ao3TagPillStyle, AO3TagPillStyle.current(store: themeStore, isDark: effectiveIsDark))
        .surfaceBackground(.window, fallback: Color(NSColor.windowBackgroundColor))
        .preventInitialButtonFocus()
        .task {
            await loadData()
        }
        .onChange(of: insightsHorizon) { _, _ in
            Task { await loadData() }
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack {
            Image(systemName: "target")
                .foregroundStyle(resolvedAccent)
                .font(.title3)
            Text("Reading Goals & Insights")
                .font(.headline)

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Content Body

    private var contentBody: some View {
        ScrollView {
            VStack(spacing: 18) {
                heroGoalCard
                if isEditingGoal {
                    goalEditorSection
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                scoperBar
                metricsPlatterGrid
                fandomBreakdownCard
                relationshipsCard
                tropesCard
                trendsSection
                recentSessionsCard
            }
            .padding(20)
        }
    }

    private var scoperBar: some View {
        HStack(spacing: 12) {
            Picker("Period", selection: $insightsHorizon) {
                ForEach(InsightsHorizon.allCases) { horizon in
                    Text(horizon.rawValue).tag(horizon)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Spacer()

            Picker("Metric", selection: $insightsMetric) {
                ForEach(InsightsMetric.allCases) { metric in
                    Text(metric.rawValue).tag(metric)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var heroGoalCard: some View {
        let booksRead = historyReadCount ?? 0
        let target = activeGoal?.targetBooksCount ?? targetInput
        let progress = ReadingGoal.progress(booksRead: booksRead, target: target)
        let pct = ReadingGoal.percentage(booksRead: booksRead, target: target)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(activeGoal == nil ? "Annual Reading Challenge" : "Active Reading Goal")
                            .font(.caption.bold())
                            .foregroundStyle(resolvedAccent)
                            .textCase(.uppercase)
                        if activeGoal == nil {
                            Text("• Default")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("\(booksRead) of \(target) works completed")
                        .font(.title2.bold())
                    Text(goalPacingText(booksRead: booksRead, target: target))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                // Circular Progress Ring
                ZStack {
                    Circle()
                        .stroke(resolvedAccent.opacity(0.15), lineWidth: 9)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(
                            LinearGradient(
                                colors: [
                                    resolvedAccent,
                                    resolvedAccent.opacity(0.8)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            style: StrokeStyle(lineWidth: 9, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 1) {
                        Text("\(pct)%")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                        Text("done")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 68, height: 68)
                .animation(reduceMotion ? nil : .spring(), value: progress)
            }

            ProgressView(value: progress)
                .tint(resolvedAccent)

            HStack {
                if let goal = activeGoal {
                    Text("\(dateFormatter.string(from: goal.periodStart)) – \(dateFormatter.string(from: goal.periodEnd))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isEditingGoal.toggle()
                    }
                } label: {
                    Label(
                        isEditingGoal ? "Hide Editor" : (activeGoal == nil ? "Set Goal" : "Adjust Goal"),
                        systemImage: isEditingGoal ? "chevron.up" : "pencil"
                    )
                    .font(.caption)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(16)
        .ambrosiaCard(radius: DesignTokens.Radius.lg)
    }

    private func goalPacingText(booksRead: Int, target: Int) -> String {
        guard let goal = activeGoal else {
            let left = max(0, target - booksRead)
            return "\(left) work\(left == 1 ? "" : "s") remaining to reach goal"
        }

        let now = Date()
        guard now >= goal.periodStart else { return "Goal starts in the future" }
        let totalSpan = goal.periodEnd.timeIntervalSince(goal.periodStart)
        let elapsed = now.timeIntervalSince(goal.periodStart)
        guard totalSpan > 0 else { return "\(max(0, target - booksRead)) works remaining" }

        let timeFraction = min(1.0, elapsed / totalSpan)
        let expectedRead = Double(target) * timeFraction
        let diff = Double(booksRead) - expectedRead

        let daysRemaining = max(0, Int(goal.periodEnd.timeIntervalSince(now) / 86400))

        if diff >= 1.0 {
            return "🔥 \(Int(diff)) works ahead of pace • \(daysRemaining) days left"
        } else if diff <= -1.0 {
            return "⏳ \(abs(Int(diff))) works behind pace • \(daysRemaining) days left"
        } else {
            return "✨ Exactly on track • \(daysRemaining) days left"
        }
    }

    private let paletteColors: [Color] = [
        .purple,
        .blue,
        .teal,
        .pink,
        .orange,
        .green,
        .indigo
    ]

    private var metricsPlatterGrid: some View {
        let words = insights.totalWords
        let hours = insights.activeSeconds / 3600.0
        let wph = insights.wordsPerHour > 0 ? insights.wordsPerHour : (hours > 0 ? Double(words) / hours : 0.0)
        let streak = currentStreakDays

        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            metricCard(
                title: "Words Read (\(insightsHorizon.rawValue))",
                value: formatWords(words),
                icon: "character.book.closed.fill",
                color: resolvedAccent
            )
            metricCard(
                title: "Reading Velocity",
                value: String(format: "%.0f w/h", wph),
                icon: "speedometer",
                color: .orange
            )
            metricCard(
                title: "Active Time",
                value: String(format: "%.1f hrs", hours),
                icon: "clock.fill",
                color: .blue
            )
            metricCard(
                title: "Current Streak",
                value: streak > 0 ? "\(streak) days" : "0 days",
                icon: "flame.fill",
                color: .red
            )
        }
    }

    private struct PieSlice: Shape {
        let startAngle: Angle
        let endAngle: Angle

        func path(in rect: CGRect) -> Path {
            var path = Path()
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let radius = min(rect.width, rect.height) / 2
            path.move(to: center)
            path.addArc(
                center: center,
                radius: radius,
                startAngle: startAngle - .degrees(90),
                endAngle: endAngle - .degrees(90),
                clockwise: false
            )
            path.closeSubpath()
            return path
        }
    }

    private struct FandomWedge: Identifiable {
        let id: Int
        let name: String
        let value: Int
        let color: Color
        let start: Angle
        let end: Angle
        let percentage: Double
    }

    private var fandomWedges: [FandomWedge] {
        let items = insights.topFandoms
        guard !items.isEmpty else { return [] }
        let rawSlices: [(name: String, value: Int)] = items.map {
            ($0.name, insightsMetric == .words ? $0.words : $0.works)
        }
        let topSlices: [(name: String, value: Int)]
        if rawSlices.count > 4 {
            let top4 = Array(rawSlices.prefix(4))
            let otherValue = rawSlices.dropFirst(4).reduce(0) { $0 + $1.value }
            topSlices = otherValue > 0 ? top4 + [("Other", otherValue)] : top4
        } else {
            topSlices = rawSlices
        }
        let total = max(1, topSlices.reduce(0) { $0 + $1.value })
        var cumulative = 0.0
        return topSlices.enumerated().map { index, slice in
            let fraction = Double(slice.value) / Double(total)
            let start = Angle(degrees: cumulative * 360)
            cumulative += fraction
            let end = Angle(degrees: cumulative * 360)
            let color = paletteColors[index % paletteColors.count]
            return FandomWedge(
                id: index,
                name: slice.name,
                value: slice.value,
                color: color,
                start: start,
                end: end,
                percentage: fraction * 100.0
            )
        }
    }

    private var fandomBreakdownCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Top Fandoms")
                        .font(.headline)
                    Text(insightsMetric == .words ? "Share of total words read" : "Share of completed works")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if fandomWedges.isEmpty {
                Text("No fandom reading data recorded for this time period.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                HStack(spacing: 24) {
                    ZStack {
                        ForEach(fandomWedges) { wedge in
                            PieSlice(startAngle: wedge.start, endAngle: wedge.end)
                                .fill(wedge.color)
                        }
                        Circle()
                            .fill(themeStore.resolvedCardBackground(isDark: effectiveIsDark))
                            .frame(width: 52, height: 52)
                    }
                    .frame(width: 104, height: 104)

                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(fandomWedges) { wedge in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(wedge.color)
                                    .frame(width: 8, height: 8)
                                if wedge.name == "Other" {
                                    Text(wedge.name)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                } else {
                                    AO3TagPill(
                                        label: wedge.name,
                                        role: .fandom,
                                        lineLimit: 1
                                    )
                                }
                                Spacer()
                                Text(insightsMetric == .words ? formatWords(wedge.value) : "\(wedge.value) \(wedge.value == 1 ? "work" : "works")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(String(format: "%.0f%%", wedge.percentage))
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 36, alignment: .trailing)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(16)
        .ambrosiaCard(radius: DesignTokens.Radius.lg)
    }

    private var relationshipBarColor: Color {
        let store = ThemePaletteStore.shared
        if store.badgeColorPalette == .monochrome || store.badgeColorPalette == .semantic {
            return resolvedAccent
        }
        return BadgeColorTable.colors(
            for: "",
            role: .relationship,
            palette: store.badgeColorPalette,
            accent: store.appAccentPalette
        ).foreground
    }

    private var relationshipsCard: some View {
        let rels = insights.topRelationships
        let maxValue = rels.map { insightsMetric == .words ? $0.words : $0.works }.max() ?? 1
        let barColor = relationshipBarColor

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Top Pairings")
                        .font(.headline)
                    Text("Ranked by frequency in reading history")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if rels.isEmpty {
                Text("No pairing metadata recorded for this time period.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 10) {
                    ForEach(Array(rels.prefix(5))) { rel in
                        let value = insightsMetric == .words ? rel.words : rel.works
                        let fraction = maxValue > 0 ? min(1.0, Double(value) / Double(maxValue)) : 0.0

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                AO3TagPill(
                                    label: rel.name,
                                    role: .relationship,
                                    lineLimit: 1
                                )

                                Spacer()

                                Text(insightsMetric == .words ? formatWords(value) : "\(value) \(value == 1 ? "work" : "works")")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            GeometryReader { geo in
                                let clampedFraction = min(1.0, max(0.0, fraction))
                                let fillWidth: CGFloat = clampedFraction > 0
                                    ? min(geo.size.width, max(4, geo.size.width * clampedFraction))
                                    : 0
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Color.secondary.opacity(0.12))
                                        .frame(height: 6)
                                    if fillWidth > 0 {
                                        RoundedRectangle(cornerRadius: 3)
                                            .fill(barColor)
                                            .frame(width: fillWidth, height: 6)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                            }
                            .frame(height: 6)
                        }
                    }
                }
            }
        }
        .padding(16)
        .ambrosiaCard(radius: DesignTokens.Radius.lg)
    }

    private var tropesCard: some View {
        let tags = insights.topTags

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Top Tropes & Themes")
                        .font(.headline)
                    Text("Most frequent story tags in works read")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if tags.isEmpty {
                Text("No tag metadata recorded for this time period.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                FlowLayout(spacing: 8) {
                    ForEach(Array(tags.prefix(12))) { tag in
                        let metricLabel = insightsMetric == .words ? formatWords(tag.words) : "\(tag.works)"
                        AO3TagPill(
                            label: tag.name,
                            role: .freeform,
                            trailingBadge: metricLabel
                        )
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(16)
        .ambrosiaCard(radius: DesignTokens.Radius.lg)
    }

    private func metricCard(title: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
                .frame(width: 36, height: 36)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
            }
            Spacer()
        }
        .padding(14)
        .ambrosiaCard(radius: DesignTokens.Radius.md)
    }

    private var recentSessionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recent Reading Activity")
                    .font(.headline)
                Spacer()
                Text("\(historyEntries.count) sessions recorded")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if historyEntries.isEmpty {
                Text("No recent reading sessions recorded. Open a book to start tracking reading progress.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(historyEntries.prefix(5))) { entry in
                        HStack(spacing: 10) {
                            Circle()
                                .fill(resolvedAccent.opacity(0.7))
                                .frame(width: 6, height: 6)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(bookTitle(for: entry.calibreID))
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(entry.sessionStart, style: .date)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if let words = entry.wordsRead, words > 0 {
                                        Text("•").foregroundStyle(.tertiary)
                                        Text("\(formatWords(words))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            Spacer()
                            if let endPct = entry.percentEnd {
                                Text("\(Int(endPct * 100))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.1), in: Capsule())
                            }
                        }
                        .padding(.vertical, 6)
                        if entry.id != historyEntries.prefix(5).last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
        .padding(14)
        .ambrosiaCard(radius: DesignTokens.Radius.md)
    }

    // MARK: - Computations & Data Helpers

    var totalWordsRead: Int {
        ReadingGoalCalculator.totalWords(from: historyEntries.map(\.wordsRead))
    }

    var totalActiveHours: Double {
        ReadingGoalCalculator.totalActiveHours(
            from: historyEntries.map { (start: $0.sessionStart, end: $0.sessionEnd) }
        )
    }

    var dailyWordCounts: [String: Int] {
        var counts: [String: Int] = [:]
        for entry in historyEntries {
            let key = dayKey(for: entry.sessionStart)
            counts[key, default: 0] += entry.wordsRead ?? 0
        }
        return counts
    }

    var currentStreakDays: Int {
        let calendar = Calendar.current
        let activeDays = Set(
            historyEntries
                .filter { ($0.wordsRead ?? 0) > 0 }
                .map { calendar.startOfDay(for: $0.sessionStart) }
        )
        return ReadingSpeedMath.streakDays(activeDays: activeDays, calendar: calendar)
    }

    var monthlyWordBreakdown: [Int: Int] {
        let calendar = Calendar.current
        let currentYear = calendar.component(.year, from: Date())
        return ReadingGoalCalculator.monthlyWordBreakdown(
            entries: historyEntries.map { (date: $0.sessionStart, words: $0.wordsRead ?? 0) },
            year: currentYear,
            calendar: calendar
        )
    }

    static func makeDayKeyFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    func dayKey(for date: Date) -> String {
        Self.makeDayKeyFormatter().string(from: date)
    }

    var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateStyle = .medium
        return formatter
    }

    func monthShortName(_ month: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        let symbols = formatter.shortMonthSymbols ?? []
        guard !symbols.isEmpty else { return "\(month)" }
        return symbols[max(0, min(symbols.count - 1, month - 1))]
    }

    func formatWords(_ count: Int) -> String {
        WordCountFormatting.short(count)
    }

    func bookTitle(for calibreID: Int) -> String {
        bookTitles[calibreID] ?? "Work #\(calibreID)"
    }

    func setPreset(months: Int) {
        let period = ReadingGoalCalculator.presetPeriod(months: months)
        periodStart = period.start
        periodEnd = period.end
    }

    func doDismiss() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    // MARK: - Database Logic

    func resolveHorizonDates(_ horizon: InsightsHorizon) -> (Date?, Date?) {
        let now = Date()
        let cal = Calendar.current
        switch horizon {
        case .last7Days:
            let start = cal.date(byAdding: .day, value: -7, to: now)
            return (start, now)
        case .last30Days:
            let start = cal.date(byAdding: .day, value: -30, to: now)
            return (start, now)
        case .thisYear:
            let comps = cal.dateComponents([.year], from: now)
            let start = cal.date(from: comps)
            return (start, now)
        case .allTime:
            return (nil, nil)
        }
    }

    func loadData() async {
        guard let metaDB = session.metaDB else { return }
        let goal = await metaDB.readingHistoryStore.currentReadingGoal()
        let history = (try? await metaDB.readingHistoryStore.recentReadingHistory(limit: 5000)) ?? []

        let uniqueBookIDs = Array(Set(history.map(\.calibreID)))
        var titles: [Int: String] = [:]
        if let library = session.library, !uniqueBookIDs.isEmpty {
            let books = await library.booksForIDs(uniqueBookIDs)
            for book in books {
                titles[book.id] = book.displayTitle
            }
        }

        let (startDate, endDate) = resolveHorizonDates(insightsHorizon)
        let newInsights = (try? await metaDB.readingHistoryStore.readingStatsInsights(start: startDate, end: endDate)) ?? ReadingStatsInsights()

        await MainActor.run {
            self.activeGoal = goal
            self.historyEntries = history
            self.bookTitles = titles
            self.insights = newInsights
            if let goal {
                self.targetInput = goal.targetBooksCount
                self.periodStart = goal.periodStart
                self.periodEnd = goal.periodEnd
            }
        }
        await refreshHistoryProgress()
    }

    func refreshHistoryProgress() async {
        guard let goal = activeGoal, let metaDB = session.metaDB else {
            await MainActor.run { historyReadCount = nil }
            return
        }
        let start = goal.periodStart
        let end = Calendar.current.date(
            bySettingHour: 23, minute: 59, second: 59, of: goal.periodEnd
        ) ?? goal.periodEnd

        let count = (try? await metaDB.readingHistoryStore.completedBooksCount(start: start, end: end)) ?? 0
        await MainActor.run {
            self.historyReadCount = count
        }
    }

    func saveGoal() {
        Task {
            guard let metaDB = session.metaDB else { return }
            do {
                try await metaDB.readingHistoryStore.saveReadingGoal(
                    targetBooksCount: targetInput,
                    periodStart: periodStart,
                    periodEnd: periodEnd
                )
                await loadData()
                await MainActor.run {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        self.isEditingGoal = false
                    }
                }
            } catch {
                _ = try? await metaDB.maintenanceStore.logError(subsystem: "ReadingGoal", operation: "saveReadingGoal", message: error.localizedDescription)
                await MainActor.run {
                    let alert = NSAlert()
                    alert.messageText = "Failed to Save Goal"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    WindowSheetPresenter.presentAlert(alert)
                }
            }
        }
    }

    func deleteGoal(_ goal: ReadingGoal) {
        Task {
            guard let metaDB = session.metaDB else { return }
            do {
                try await metaDB.readingHistoryStore.deleteReadingGoal(id: goal.id)
                await MainActor.run {
                    self.activeGoal = nil
                    self.historyReadCount = nil
                    withAnimation(.easeInOut(duration: 0.2)) {
                        self.isEditingGoal = false
                    }
                }
            } catch {
                _ = try? await metaDB.maintenanceStore.logError(subsystem: "ReadingGoal", operation: "deleteReadingGoal", message: error.localizedDescription)
                await MainActor.run {
                    let alert = NSAlert()
                    alert.messageText = "Failed to Delete Goal"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    WindowSheetPresenter.presentAlert(alert)
                }
            }
        }
    }
}
