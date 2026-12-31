import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Library Tab

struct LibraryTab: View {
    @Environment(LibrarySession.self) private var session
    @Bindable private var prefs = ReaderPreferences.shared

    var body: some View {
        Form {
            Section {
                libraryHealthInfographicCard
            } header: {
                Label("Library Health & Visibility", systemImage: "heart.text.square").font(.headline)
            }

            Section {
                Toggle("Show AO3 books only", isOn: $prefs.hideNonAO3PublisherBooks)
                Toggle("Hide anthology/merged books", isOn: $prefs.hideAnthologyBooks)
                Toggle("Deduplicate books", isOn: $prefs.hideDuplicateBooks)
                Toggle("Show collection pills in email view", isOn: $prefs.emailPillsShowCollections)
            } header: {
                Label("Filtering & Deduplication", systemImage: "line.3.horizontal.decrease.circle").font(.headline)
            }

            Section {
                Toggle("Group series", isOn: $prefs.groupBySeries)
                Toggle("Show skipped books", isOn: $prefs.showSkippedCollection)
                Toggle("Default searches to relevance descending", isOn: $prefs.defaultSearchSortToRelevance)
            } header: {
                Label("Grouping & Sorting", systemImage: "arrow.up.arrow.down.circle").font(.headline)
            }

            Section {
                Toggle("Hide blacklisted works", isOn: $prefs.hideBlockedBooks)
                Toggle("Keep Liked & Read Later works visible", isOn: $prefs.keepInteractedWorksVisible)
            } header: {
                Label("Visibility Options", systemImage: "eye.slash").font(.headline)
            }

            Section {
                HStack {
                    Text("Export Mode")
                    Spacer()
                    Text("Direct Copy (Archival EPUB)")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)

                Button("Export EPUBs…") {
                    LibraryRouter.shared.libraryWindowController?.triggerEPUBExport()
                }
                .controlSize(.small)
            } header: {
                Label("EPUB Export", systemImage: "square.and.arrow.up").font(.headline)
            }

            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults", role: .destructive) {
                        confirmResetLibraryDefaults()
                    }
                    .disabled(prefs.isLibraryCustomized == false)
                }
            }
        }
        .formStyle(.grouped)
        .padding(.bottom, 8)
        .task(id: session.activePath) {
            await session.refreshCachedHealthSummary()
        }
    }

    private var libraryHealthInfographicCard: some View {
        let total = max(session.totalCount, 0)
        let blocked = session.cachedBlockedIDs.count
        let duplicates = session.cachedDuplicateLoserIDs.count
        let rulesCount = session.cachedVisibilityRules.count
        let protectedCount = session.cachedBlockedProtectedCount
        let clean = max(0, total - blocked - duplicates)
        let denom = max(Double(total), 1.0)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(total.formatted()) indexed works")
                        .font(.callout.weight(.semibold))
                    Text("\(clean.formatted()) visible · \(blocked.formatted()) blacklisted · \(duplicates.formatted()) duplicate copies")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Visibility Rules…") {
                    VisibilityRulesWindowController.show(session: session)
                }
                .controlSize(.small)
                Button("Library Health…") {
                    LibraryHealthWindowController.show(tab: .duplicates)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let cleanW = width * (Double(clean) / denom)
                let blockedW = width * (Double(blocked) / denom)
                let dupW = max(0, width - cleanW - blockedW)
                HStack(spacing: 1) {
                    if clean > 0 {
                        Rectangle().fill(Color.green.opacity(0.75)).frame(width: cleanW)
                    }
                    if blocked > 0 {
                        Rectangle().fill(Color.red.opacity(0.80)).frame(width: max(blockedW, 4))
                    }
                    if duplicates > 0 {
                        Rectangle().fill(Color.orange.opacity(0.80)).frame(width: max(dupW, 4))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4),
                spacing: 8
            ) {
                infographTile(
                    title: "Blacklisted",
                    value: "\(blocked)",
                    subtitle: "\(rulesCount) rules · \(protectedCount) protected",
                    tint: blocked > 0 ? .red : .secondary
                ) {
                    VisibilityRulesWindowController.show(session: session)
                }

                infographTile(
                    title: "Duplicates",
                    value: "\(duplicates)",
                    subtitle: "Backup & clean",
                    tint: duplicates > 0 ? .orange : .secondary
                ) {
                    LibraryHealthWindowController.show(tab: .duplicates)
                }

                let summary = session.cachedHealthSummary
                let isOutdated = session.isHealthSummaryOutdated

                infographTile(
                    title: "Stale WIPs",
                    value: summary.map { "\($0.staleWIPCount)" } ?? "Scan",
                    subtitle: summary == nil
                        ? "Run first scan"
                        : (isOutdated ? "Outdated · update" : "Over 1 year old"),
                    tint: .blue
                ) {
                    LibraryHealthWindowController.show(tab: .staleWIPs)
                }

                infographTile(
                    title: "Series Gaps",
                    value: summary.map { "\($0.seriesGapCount)" } ?? "Scan",
                    subtitle: summary == nil
                        ? "Run first scan"
                        : (isOutdated ? "Outdated · update" : "Missing parts"),
                    tint: .purple
                ) {
                    LibraryHealthWindowController.show(tab: .seriesGaps)
                }
            }

            HStack(spacing: 6) {
                if let summary = session.cachedHealthSummary {
                    Circle()
                        .fill(session.isHealthSummaryOutdated ? Color.orange : Color.green)
                        .frame(width: 6, height: 6)
                    Text(session.isHealthSummaryOutdated
                         ? "Last scanned \(summary.scannedAt.formatted(.relative(presentation: .named))) · Library changed"
                         : "Last scanned \(summary.scannedAt.formatted(.relative(presentation: .named))) · Up to date")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Circle()
                        .fill(Color.secondary.opacity(0.45))
                        .frame(width: 6, height: 6)
                    Text("Not scanned yet · Open Library Health to scan")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }

    private func infographTile(
        title: String,
        value: String,
        subtitle: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(value)
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(tint)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func confirmResetLibraryDefaults() {
        let alert = NSAlert()
        alert.messageText = "Restore Library Defaults?"
        alert.informativeText = "Library visibility and filtering settings will be reset. This can't be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Restore Defaults")
        alert.addButton(withTitle: "Cancel")
        WindowSheetPresenter.presentAlert(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            prefs.resetLibraryToDefaults()
        }
    }
}
