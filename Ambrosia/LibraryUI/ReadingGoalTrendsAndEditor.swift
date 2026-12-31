// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import SwiftUI

extension ReadingGoalView {
    // MARK: - Trends & Heatmap Section

    var trendsSection: some View {
        VStack(spacing: 16) {
            heatmapCard
            monthlyVolumeCard
        }
    }

    private var heatmapCard: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let dayWords = dailyWordCounts

        // 52 calendar-aligned weeks ending on the current week
        let weekCount = 52
        let weekday = calendar.component(.weekday, from: today)
        let daysFromWeekStart = (weekday - calendar.firstWeekday + 7) % 7
        let currentWeekStart = calendar.date(byAdding: .day, value: -daysFromWeekStart, to: today) ?? today
        let gridStart = calendar.date(byAdding: .day, value: -(weekCount - 1) * 7, to: currentWeekStart) ?? today

        let days: [Date] = (0..<(weekCount * 7)).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: gridStart)
        }

        let monthHeaders = heatmapMonthHeaders(days: days, weekCount: weekCount, calendar: calendar)
        let weekdaySymbols = calendar.shortWeekdaySymbols
        let cellSize: CGFloat = 9.5
        let cellSpacing: CGFloat = 2
        let colStride = cellSize + cellSpacing
        let maxWords = dayWords.values.max() ?? 1

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Daily Reading Activity")
                        .font(.headline)
                    Text("Last 52 weeks of reading sessions")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 4) {
                    Text("Less").font(.caption2).foregroundStyle(.secondary)
                    ForEach(0..<5) { level in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(heatColor(fraction: Double(level) / 4.0))
                            .frame(width: 9, height: 9)
                    }
                    Text("More").font(.caption2).foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                // Month labels aligned directly above the week column where each month starts
                ZStack(alignment: .leading) {
                    Color.clear.frame(
                        width: CGFloat(weekCount) * colStride - cellSpacing,
                        height: 12
                    )
                    ForEach(monthHeaders, id: \.week) { header in
                        Text(header.label)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .offset(x: CGFloat(header.week) * colStride)
                    }
                }
                .padding(.leading, 26)

                HStack(alignment: .top, spacing: 4) {
                    // Weekday axis aligned with calendar.firstWeekday
                    VStack(alignment: .trailing, spacing: cellSpacing) {
                        ForEach(0..<7, id: \.self) { row in
                            let symIdx = (calendar.firstWeekday - 1 + row) % 7
                            let showLabel = (row == 1 || row == 3 || row == 5)
                            Text(showLabel && weekdaySymbols.indices.contains(symIdx) ? weekdaySymbols[symIdx] : "")
                                .font(.system(size: 8.5))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: cellSize, alignment: .trailing)
                        }
                    }

                    // Grid: 52 columns x 7 rows
                    HStack(spacing: cellSpacing) {
                        ForEach(0..<weekCount, id: \.self) { col in
                            VStack(spacing: cellSpacing) {
                                ForEach(0..<7, id: \.self) { row in
                                    let index = col * 7 + row
                                    if index < days.count {
                                        let day = days[index]
                                        let isFuture = day > today
                                        let key = dayKey(for: day)
                                        let words = isFuture ? 0 : (dayWords[key] ?? 0)
                                        let fraction = maxWords > 0 ? min(1.0, Double(words) / Double(maxWords)) : 0.0

                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(
                                                isFuture
                                                    ? Color.clear
                                                    : heatColor(fraction: fraction, hasActivity: words > 0)
                                            )
                                            .frame(width: cellSize, height: cellSize)
                                            .help(isFuture ? "" : "\(dateFormatter.string(from: day)): \(formatWords(words))")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 4)
        }
        .padding(16)
        .ambrosiaCard(radius: DesignTokens.Radius.lg)
    }

    private func heatmapMonthHeaders(
        days: [Date],
        weekCount: Int,
        calendar: Calendar
    ) -> [(week: Int, label: String)] {
        var headers: [(week: Int, label: String)] = []
        var lastMonth = -1
        var lastLabeledWeek = -10
        for col in 0..<weekCount {
            let idx = col * 7
            guard idx < days.count else { continue }
            let month = calendar.component(.month, from: days[idx])
            if month != lastMonth {
                if col - lastLabeledWeek >= 3 {
                    headers.append((week: col, label: monthShortName(month)))
                    lastLabeledWeek = col
                }
                lastMonth = month
            }
        }
        return headers
    }

    private func heatColor(fraction: Double, hasActivity: Bool = true) -> Color {
        if !hasActivity || fraction <= 0 {
            return Color.secondary.opacity(0.12)
        }
        if fraction < 0.25 {
            return resolvedAccent.opacity(0.35)
        } else if fraction < 0.5 {
            return resolvedAccent.opacity(0.6)
        } else if fraction < 0.75 {
            return resolvedAccent.opacity(0.8)
        } else {
            return resolvedAccent
        }
    }

    private var monthlyVolumeCard: some View {
        let monthlyData = monthlyWordBreakdown
        let maxMonthly = monthlyData.values.max() ?? 1

        return VStack(alignment: .leading, spacing: 12) {
            Text("Monthly Reading Volume (\(Calendar.current.component(.year, from: Date())))")
                .font(.headline)

            HStack(alignment: .bottom, spacing: 8) {
                ForEach(1...12, id: \.self) { month in
                    let words = monthlyData[month] ?? 0
                    let heightFraction = maxMonthly > 0 ? min(1.0, Double(words) / Double(maxMonthly)) : 0.0
                    let barHeight = max(6.0, 100.0 * heightFraction)

                    VStack(spacing: 4) {
                        Text(words > 0 ? formatWords(words) : "")
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(height: 10)

                        RoundedRectangle(cornerRadius: 3)
                            .fill(words > 0 ? resolvedAccent : Color.secondary.opacity(0.15))
                            .frame(height: barHeight)

                        Text(monthShortName(month))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 140)
            .padding(.top, 8)
        }
        .padding(16)
        .ambrosiaCard(radius: DesignTokens.Radius.lg)
    }

    // MARK: - Goal Editor Section

    var goalEditorSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(activeGoal == nil ? "Create a Reading Goal" : "Edit Reading Goal")
                .font(.title3.bold())

            Text("Set your target number of books and timeline. Progress is automatically calculated as you read works in your library.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            // Presets
            HStack(spacing: 8) {
                Button("This Month") {
                    setPreset(months: 1)
                }
                .buttonStyle(.bordered)

                Button("Next 3 Months") {
                    setPreset(months: 3)
                }
                .buttonStyle(.bordered)

                Button("Full Year") {
                    setPreset(months: 12)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)

            Divider()

            // Form inputs
            VStack(spacing: 12) {
                HStack {
                    Label("Target Works:", systemImage: "books.vertical.fill")
                    Spacer()
                    Stepper("\(targetInput) works", value: $targetInput, in: 1...9999)
                        .fixedSize()
                }

                HStack {
                    Label("Start Date:", systemImage: "calendar.badge.clock")
                    Spacer()
                    DatePicker("", selection: $periodStart, displayedComponents: .date)
                        .labelsHidden()
                }

                HStack {
                    Label("End Date:", systemImage: "flag.checkered")
                    Spacer()
                    DatePicker("", selection: $periodEnd, in: periodStart..., displayedComponents: .date)
                        .labelsHidden()
                }
            }
            .padding(14)
            .ambrosiaCard(radius: DesignTokens.Radius.md, bordered: false)

            HStack {
                if let goal = activeGoal {
                    Button("Delete Goal", role: .destructive) {
                        deleteGoal(goal)
                    }
                    .buttonStyle(.borderless)
                }

                Spacer()

                Button("Cancel") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isEditingGoal = false
                    }
                }
                .buttonStyle(.bordered)

                Button(activeGoal == nil ? "Save Goal" : "Update Goal") {
                    saveGoal()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(periodEnd < periodStart)
            }
        }
        .padding(16)
        .ambrosiaCard(radius: DesignTokens.Radius.lg)
    }

}
