// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Library Health Window Controller

final class LibraryHealthWindowController: ToolWindowController {

    static let shared = LibraryHealthWindowController()

    private var viewModel = LibraryHealthViewModel()

    private init() {
        super.init(
            title: "Library Health & File Management",
            initialSize: NSSize(width: 920, height: 660),
            minSize: NSSize(width: 740, height: 500),
            autosaveName: "AmbrosiaLibraryHealthWindow"
        )
    }

    override func windowWillClose(_ notification: Notification) {
        clearRootView()
    }

    @MainActor
    static func show(tab: LibraryHealthTab? = nil) {
        if let tab {
            shared.viewModel.selectedTab = tab
        }
        if !shared.hasRootView, let session = AppDelegate.shared?.session {
            shared.setRootView(LibraryHealthView(session: session, viewModel: shared.viewModel))
        }
        shared.presentWindow()
    }
}

// MARK: - Main View

struct LibraryHealthView: View {
    let session: LibrarySession
    @Bindable var viewModel: LibraryHealthViewModel
    @Bindable private var prefs = ReaderPreferences.shared

    @State private var showRemoveExactSheet = false
    @State private var showRemoveSupersededSheet = false
    @State private var includeContentMatchesInRemoval = false
    @State private var entryPendingTrash: (entry: AO3DuplicateEntry, cluster: AO3DuplicateCluster)?
    @State private var showMissingCalibreTagSection = false

    private static let dateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .none
        return fmt
    }()

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if viewModel.isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Scanning library metadata, duplicates, WIPs, and series…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                tabContent
            }

            if let msg = viewModel.statusMessage {
                let isFailure = msg.localizedCaseInsensitiveContains("failed")
                    || msg.localizedCaseInsensitiveContains("could not")
                Divider()
                NoticeStripView(
                    tone: isFailure ? .error : .success,
                    message: msg,
                    actionTitle: "Dismiss",
                    action: { viewModel.statusMessage = nil }
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }

            Divider()
            healthFooterBar
        }
        .surfaceBackground(.window, fallback: Color(nsColor: .windowBackgroundColor))
        .appAccentTint()
        .preferredColorScheme(prefs.resolvedLibraryColorScheme)
        .frame(minWidth: 740, minHeight: 500)
        .preventInitialButtonFocus()
        .task(id: session.activePath) {
            await viewModel.loadIfNeeded(session: session)
        }
        .alert("Trash Identical Duplicates (Reversible)", isPresented: $showRemoveExactSheet) {
            Button("Move to \(viewModel.predictedTrashDestination(session: session).displayName)", role: .destructive) {
                Task {
                    await viewModel.trashExactDuplicates(
                        includeContentMatches: includeContentMatchesInRemoval,
                        session: session
                    )
                }
            }
            Button("Copy CLI Command Instead") {
                Task {
                    let count = await viewModel.migrateExactDuplicates(
                        includeContentMatches: includeContentMatchesInRemoval,
                        session: session
                    )
                    let cmd = viewModel.prepareSafeRemovalCommand(
                        includeContentMatches: includeContentMatchesInRemoval,
                        session: session
                    )
                    copyToClipboard(cmd)
                    viewModel.statusMessage = "Migrated state for \(count) duplicate(s) and copied the calibredb remove command."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let exactCount = viewModel.exactMatchLoserCount
            let contentCount = viewModel.contentMatchLoserCount
            let mb = String(format: "%.2f", Double(viewModel.reclaimableExactBytes) / (1024 * 1024))
            let dest = viewModel.predictedTrashDestination(session: session).displayName
            Text(
                "Found \(exactCount) byte-identical (SHA-256) redundant file(s) (\(mb) MB) " +
                "and \(contentCount) content-identical (ZIP CRC-32) file(s). " +
                "Ambrosia will migrate reading progress, annotations, and collections to each winner " +
                "and reversibly move the redundant copies to \(dest)."
            )
        }
        .alert(
            "Trash Superseded Edition (Reversible)?",
            isPresented: Binding(
                get: { entryPendingTrash != nil },
                set: { if !$0 { entryPendingTrash = nil } }
            )
        ) {
            if let pending = entryPendingTrash {
                Button("Move #\(pending.entry.calibreID) to Trash", role: .destructive) {
                    let target = pending
                    entryPendingTrash = nil
                    Task {
                        await viewModel.trashSupersededEntry(
                            entry: target.entry,
                            cluster: target.cluster,
                            session: session
                        )
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                entryPendingTrash = nil
            }
        } message: {
            if let pending = entryPendingTrash {
                let winner = pending.cluster.entries.first(where: { $0.isWinner })
                let winnerWords = winner?.wordCount.map { "\($0.formatted()) words" } ?? "unknown words"
                let loserWords = pending.entry.wordCount.map { "\($0.formatted()) words" } ?? "unknown words"
                let winnerCh = winner?.chapterCurrent.map { "Ch. \($0)" } ?? "unknown ch."
                let loserCh = pending.entry.chapterCurrent.map { "Ch. \($0)" } ?? "unknown ch."
                let dest = viewModel.predictedTrashDestination(session: session).displayName
                let annWarn = pending.entry.annotationCount > 0
                    ? "\n\nWarning: This copy has \(pending.entry.annotationCount) annotation(s). "
                        + "They will transfer to #\(pending.cluster.winnerID), "
                        + "but UTF-16 highlight offsets may not align if chapter text differs."
                    : ""
                Text(
                    "\"\(pending.cluster.title)\"\n" +
                    "Superseded #\(pending.entry.calibreID) (\(loserCh), \(loserWords)) vs. " +
                    "Winner #\(pending.cluster.winnerID) (\(winnerCh), \(winnerWords)).\n\n" +
                    "Ambrosia will archive a timestamped backup first, migrate reading state to the winner, " +
                    "and move #\(pending.entry.calibreID) to \(dest).\(annWarn)"
                )
            }
        }
        .alert("Back Up & Keep Newer / Larger Editions?", isPresented: $showRemoveSupersededSheet) {
            Button("Back Up & Clean (\(viewModel.strictlySupersededLosers.count))", role: .destructive) {
                Task {
                    await viewModel.trashStrictlySuperseded(session: session)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Removes \(viewModel.strictlySupersededLosers.count) older/smaller duplicate copy(s) " +
                "where the Keep winner has strictly more words or chapters. " +
                "Copies with extra words are excluded automatically. Every removed file and its metadata will be backed up before moving to Trash."
            )
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            Picker("Section", selection: $viewModel.selectedTab) {
                ForEach(LibraryHealthTab.allCases) { tab in
                    Text(tabLabel(for: tab)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Spacer()

            Toggle("Include Non-AO3", isOn: $viewModel.includeNonAO3Works)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .fixedSize()
                .disabled(viewModel.isLoading)
                .help("Include non-AO3 Calibre books and series in health scans (opt-in)")
                .onChange(of: viewModel.includeNonAO3Works) { _, _ in
                    Task { await viewModel.reload(session: session) }
                }

            Button {
                let root = DuplicateBackupManager.backupRootURL()
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                NSWorkspace.shared.open(root)
            } label: {
                Label("Backups", systemImage: "archivebox")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .help("Reveal Ambrosia duplicate backups folder in Finder")

            Button {
                Task { await viewModel.reload(session: session) }
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .disabled(viewModel.isLoading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func tabLabel(for tab: LibraryHealthTab) -> String {
        switch tab {
        case .duplicates: return "Duplicates (\(viewModel.clusters.count))"
        case .staleWIPs: return "Stale WIPs (\(viewModel.filteredWIPs.count))"
        case .seriesGaps: return "Series Gaps (\(viewModel.gapReports.count))"
        case .seriesSequels: return "Sequels (\(viewModel.unlinkedSeriesItems.count + viewModel.filteredSequelChecks.count))"
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch viewModel.selectedTab {
        case .duplicates: duplicatesTab
        case .staleWIPs: staleWIPsTab
        case .seriesGaps: seriesGapsTab
        case .seriesSequels: seriesSequelsTab
        }
    }

    private var healthFooterBar: some View {
        HStack(spacing: 8) {
            if viewModel.isLoading {
                Text("Scanning library...")
                    .foregroundStyle(.secondary)
            } else if let scannedAt = viewModel.lastScannedAt ?? session.cachedHealthSummary?.scannedAt {
                let outdated = viewModel.isCurrentScanOutdated || session.isHealthSummaryOutdated
                Circle()
                    .fill(outdated ? Color.orange : Color.green)
                    .frame(width: 6, height: 6)
                Text(outdated
                     ? "Library changed since last scan · Click Rescan to update"
                     : "Cached scan (\(scannedAt.formatted(.relative(presentation: .named)))) · Library unchanged")
                    .foregroundStyle(.secondary)
            } else {
                Text("No saved scan yet")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(max(session.totalCount, 0).formatted()) works indexed")
                .foregroundStyle(.tertiary)
        }
        .font(.caption2)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    // MARK: - Tab 1: Duplicates

    private var duplicatesTab: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Picker("Filter", selection: $viewModel.duplicateFilter) {
                        ForEach(DuplicateFilter.allCases) { filter in
                            Text(filter.rawValue).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()

                    Spacer()

                    if viewModel.isVerifyingExactDuplicates {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Verifying hashes…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize()
                    }

                    Text("\(viewModel.filteredClusters.count) cluster(s)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }

                if !viewModel.clusters.isEmpty {
                    storageSavingsAdvisorBanner
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()

            if viewModel.filteredClusters.isEmpty {
                emptyState(
                    icon: "checkmark.circle.fill",
                    color: .green,
                    title: "No Matching Duplicate Clusters",
                    subtitle: "Merged anthologies are excluded automatically from single-work duplicates."
                )
            } else {
                List(viewModel.filteredClusters) { cluster in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(cluster.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                let clusterAuthors = (cluster.winnerEntry?.authors ?? cluster.entries.first?.authors ?? [])
                                if !clusterAuthors.isEmpty {
                                    Text("by \(clusterAuthors.joined(separator: ", "))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if let url = URL(string: "https://archiveofourown.org/works/\(cluster.workID)") {
                                Link("Open Work Link", destination: url)
                                    .font(.caption)
                            }
                        }

                        ForEach(cluster.entries) { entry in
                            duplicateEntryRow(entry, cluster: cluster)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .scrollContentBackground(.hidden)
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }

    private var storageSavingsAdvisorBanner: some View {
        let totalLosers = viewModel.clusters.flatMap(\.loserEntries).count
        let totalMB = String(format: "%.1f", Double(viewModel.totalReclaimableBytes) / (1024 * 1024))
        let isMinimal = viewModel.isMinimalDiskSavings
        let identicalCount = viewModel.exactMatchLoserCount + viewModel.contentMatchLoserCount
        let supersededCount = viewModel.strictlySupersededLosers.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(
                    isMinimal
                        ? "Minimal Disk Savings: \(totalMB) MB across \(totalLosers) duplicate copy(s)"
                        : "Reclaimable Space: \(totalMB) MB across \(totalLosers) duplicate copy(s)"
                )
                .font(.callout.weight(.semibold))

                Text(isMinimal ? "Low Impact" : "Worth Cleaning")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isMinimal ? Color.orange : Color.green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((isMinimal ? Color.orange : Color.green).opacity(0.14), in: Capsule())

                Spacer()
            }

            Text(
                isMinimal
                    ? "Keeping these files costs very little disk space. You can leave them untouched "
                        + "and let \"Deduplicate books\" hide them safely, or run a backed-up cleanup below. "
                        + "Every removal archives EPUBs and metadata before trashing."
                    : "Removing redundant copies frees meaningful space. Every removal automatically archives "
                        + "the EPUB, metadata.opf, and reading state into a timestamped backup folder "
                        + "before moving files to Trash."
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                if identicalCount > 0 {
                    Button("Back Up & Merge Identical (\(identicalCount))…") {
                        includeContentMatchesInRemoval = true
                        showRemoveExactSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(viewModel.isTrashing)
                }

                if supersededCount > 0 {
                    Button("Keep Newer / Larger (\(supersededCount))…") {
                        showRemoveSupersededSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(viewModel.isTrashing)
                }

                Button("Merge Reading Data Only") {
                    Task { await viewModel.migrateAllClusters(session: session) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.isTrashing)
                .help("Copies reading progress, notes, highlights, and collections to kept copies without removing any files.")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ambrosiaCard(radius: DesignTokens.Radius.md)
    }

    private func duplicateEntryRow(_ entry: AO3DuplicateEntry, cluster: AO3DuplicateCluster) -> some View {
        let wordDelta = entry.isWinner
            ? nil
            : LibraryHealthViewModel.wordCountDelta(for: entry, relativeTo: cluster.winnerEntry)
        let sizeText: String? = entry.fileSizeBytes.map { bytes in
            if bytes >= 1024 * 1024 {
                return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
            }
            return "\(max(1, bytes / 1024)) KB"
        }

        return HStack(spacing: 10) {
            Text(entry.isWinner ? "Keep" : "Duplicate")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(entry.isWinner ? Color.green : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(entry.isWinner ? Color.green.opacity(0.15) : Color.secondary.opacity(0.12))
                .clipShape(Capsule())
                .frame(width: 76, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("#\(entry.calibreID)").font(.caption.monospacedDigit().weight(.medium))
                    if let words = entry.wordCount {
                        Text("\(words.formatted()) words").font(.caption.weight(.medium))
                    }
                    if let delta = wordDelta {
                        let deltaLabel = delta == 0
                            ? "0 words diff"
                            : (delta > 0 ? "+\(delta.formatted()) words vs Keep" : "\(delta.formatted()) words vs Keep")
                        let deltaColor: Color = delta == 0 ? .green : (delta > 0 ? .blue : .orange)
                        Text(deltaLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(deltaColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(deltaColor.opacity(0.14), in: Capsule())
                    }
                    if let curr = entry.chapterCurrent {
                        let tot = entry.chapterTotal.map(String.init) ?? "?"
                        Text("· Ch. \(curr)/\(tot)").font(.caption).foregroundStyle(.secondary)
                    }
                    if let sizeText {
                        Text("· \(sizeText)").font(.caption).foregroundStyle(.secondary)
                    }
                    if let tier = entry.matchTier {
                        Text(tier.rawValue)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(tier == .exactFileMatch ? Color.green : (tier == .contentMatch ? Color.blue : Color.orange))
                    }
                }
                HStack(spacing: 8) {
                    if let upd = entry.updatedDate, !upd.isEmpty {
                        Text("Updated: \(upd)").font(.caption2).foregroundStyle(.secondary)
                    } else if let pub = entry.publishedDate, !pub.isEmpty {
                        Text("Published: \(pub)").font(.caption2).foregroundStyle(.secondary)
                    }
                    if let added = entry.dateAdded {
                        Text("· Added: \(Self.dateFormatter.string(from: added))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if entry.readPercent > 0 {
                        Text("· \(Int(entry.readPercent * 100))% read").font(.caption2)
                    }
                    if entry.annotationCount > 0 {
                        Text("· \(entry.annotationCount) notes").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            if !entry.isWinner {
                Button("Back Up & Remove…") {
                    entryPendingTrash = (entry: entry, cluster: cluster)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(viewModel.isTrashing)
            }

            Menu {
                if !entry.isWinner {
                    Button("Set as Keep Winner") {
                        viewModel.setWinner(clusterID: cluster.workID, newWinnerID: entry.calibreID, session: session)
                    }
                }
                Button("Merge Cluster Reading Data Only") {
                    viewModel.migrateCluster(cluster, session: session)
                }
                Divider()
                Button("Open in Reader") {
                    openInReader(calibreID: entry.calibreID)
                }
                Button("Reveal in Finder") {
                    revealInFinder(calibreID: entry.calibreID)
                }
                Divider()
                Button("Copy Calibre Remove Command") {
                    let cmd = CalibreDuplicateManager.calibrePruneCLICommand(
                        loserIDs: cluster.loserIDs,
                        libraryPath: session.activePath
                    )
                    copyToClipboard(cmd)
                    viewModel.statusMessage = "Copied the calibredb remove command."
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(entry.isWinner ? Color.green.opacity(0.06) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm, style: .continuous))
    }

    // MARK: - Tab 2: Stale WIPs

    private var wipExportMenuTitle: String {
        let sel = viewModel.selectedWIPCountInFilter
        return sel > 0 ? "Export Selected (\(sel))…" : "Export All (\(viewModel.filteredWIPs.count))…"
    }

    private var staleWIPsTab: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Picker("Age", selection: $viewModel.wipAgeFilter) {
                        ForEach(WIPAgeFilter.allCases) { age in
                            Text(age.rawValue).tag(age)
                        }
                    }
                    .frame(width: 145)

                    Picker("By", selection: $viewModel.wipDateBasis) {
                        ForEach(WIPDateBasis.allCases) { basis in
                            Text(basis.rawValue).tag(basis)
                        }
                    }
                    .frame(width: 135)

                    Spacer()

                    AmbrosiaSearchField(
                        placeholder: "Filter WIPs…",
                        text: $viewModel.wipSearchText,
                        style: .compact
                    )
                    .frame(minWidth: 150, maxWidth: 220)

                    Menu(wipExportMenuTitle) {
                        Button("Export Detailed CSV…") {
                            exportWIPCSV()
                        }
                        Divider()
                        Button("Export Series Links (.txt)…") {
                            exportWIPSeriesLinks()
                        }
                        Button("Export Work Links (.txt)…") {
                            exportWIPUpdateManifest()
                        }
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(viewModel.filteredWIPs.isEmpty)
                }

                HStack(spacing: 14) {
                    Toggle("Started / Read Later", isOn: $viewModel.wipOnlyStartedOrReadLater)
                        .toggleStyle(.checkbox)
                        .fixedSize()

                    Toggle("Hide Skipped", isOn: $viewModel.wipHideSkipped)
                        .toggleStyle(.checkbox)
                        .fixedSize()

                    Toggle("Show Dismissed", isOn: $viewModel.wipShowDismissed)
                        .toggleStyle(.checkbox)
                        .fixedSize()

                    Spacer()

                    if !viewModel.filteredWIPs.isEmpty {
                        selectionControls(
                            selectedCount: viewModel.selectedWIPCountInFilter,
                            totalCount: viewModel.filteredWIPs.count,
                            onSelectAll: { viewModel.selectAllFilteredWIPs() },
                            onClear: { viewModel.clearWIPSelection() }
                        )
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()

            if viewModel.filteredWIPs.isEmpty {
                emptyState(
                    icon: "clock",
                    color: .secondary,
                    title: "No Matching WIPs",
                    subtitle: "Try adjusting the age threshold or date basis."
                )
            } else {
                List(viewModel.filteredWIPs) { item in
                    HStack(spacing: 10) {
                        rowCheckbox(isSelected: viewModel.selectedWIPIDs.contains(item.calibreID)) {
                            viewModel.toggleWIPSelection(item.calibreID)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                if let firstSeries = item.seriesEntries.first {
                                    Text(firstSeries.name)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(Color.blue)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.blue.opacity(0.12), in: Capsule())
                                        .lineLimit(1)
                                }
                            }
                            HStack(spacing: 8) {
                                if !item.authors.isEmpty {
                                    Text(item.authors.joined(separator: ", "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let cc = item.chapterCurrent {
                                    let ct = item.chapterTotal.map(String.init) ?? "?"
                                    Text("· Ch. \(cc)/\(ct)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let wc = item.wordCount {
                                    Text("· \(wc.formatted()) words")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            HStack(spacing: 8) {
                                if let upd = item.updatedDate ?? item.publishedDate {
                                    Text("AO3 Updated: \(Self.dateFormatter.string(from: upd))")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                                if let added = item.dateAdded {
                                    Text("· Added: \(Self.dateFormatter.string(from: added))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Spacer()

                        if let wid = item.workID, let url = URL(string: "https://archiveofourown.org/works/\(wid)") {
                            Link("Open Work Link", destination: url)
                                .font(.caption)
                                .fixedSize()
                        }

                        Button { openInReader(calibreID: item.calibreID) } label: { Image(systemName: "book") }
                            .buttonStyle(.borderless)
                            .help("Open in Reader")

                        Button(item.isDismissed ? "Restore" : "Dismiss") {
                            viewModel.toggleDismissWIP(item, session: session)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(.vertical, 3)
                }
                .scrollContentBackground(.hidden)
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }

    // MARK: - Tab 3: Series Gaps

    private var gapExportMenuTitle: String {
        let sel = viewModel.selectedGapCountInFilter
        return sel > 0 ? "Export Selected (\(sel))…" : "Export All (\(viewModel.filteredGapReports.count))…"
    }

    private var seriesGapsTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AmbrosiaSearchField(
                    placeholder: "Filter series…",
                    text: $viewModel.gapSearchText,
                    style: .compact
                )
                .frame(minWidth: 160, maxWidth: 240)

                Spacer()

                if !viewModel.filteredGapReports.isEmpty {
                    selectionControls(
                        selectedCount: viewModel.selectedGapCountInFilter,
                        totalCount: viewModel.filteredGapReports.count,
                        onSelectAll: { viewModel.selectAllFilteredGaps() },
                        onClear: { viewModel.clearGapSelection() }
                    )
                }

                Menu(gapExportMenuTitle) {
                    Button("Export Detailed CSV…") {
                        exportGapCSV()
                    }
                    Divider()
                    Button("Export Series Links (.txt)…") {
                        exportGapSeriesLinks()
                    }
                    Button("Export Existing Works (Skip List)…") {
                        exportGapExistingWorksSkipList()
                    }
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .fixedSize()
                .disabled(viewModel.filteredGapReports.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()

            if viewModel.filteredGapReports.isEmpty {
                emptyState(
                    icon: "list.number",
                    color: .secondary,
                    title: "No Missing Series Parts",
                    subtitle: "All tracked series have contiguous part numbers from Part 1."
                )
            } else {
                List(viewModel.filteredGapReports, id: \.seriesKey) { report in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(report.items, id: \.partIndex) { (item: SeriesGapItem) in
                                HStack(spacing: 8) {
                                    Text("Part \(item.partIndex)")
                                        .font(.caption.monospacedDigit().weight(.medium))
                                        .frame(width: 54, alignment: .leading)
                                    Text(item.title)
                                        .font(.caption)
                                        .foregroundStyle(item.isPresent ? Color.primary : Color.orange)
                                        .lineLimit(1)
                                    if let words = item.wordCount {
                                        Text("· \(words.formatted()) words")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if let cid = item.calibreID {
                                        Button { openInReader(calibreID: cid) } label: { Image(systemName: "book") }
                                            .buttonStyle(.borderless)
                                            .help("Open in Reader")
                                    }
                                    if let url = item.url {
                                        Link(item.isPresent ? "Open Work Link" : "Find on AO3", destination: url)
                                            .font(.caption2)
                                            .fixedSize()
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    } label: {
                        HStack(spacing: 10) {
                            rowCheckbox(isSelected: viewModel.selectedGapKeys.contains(report.seriesKey)) {
                                viewModel.toggleGapSelection(report.seriesKey)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(report.seriesName).font(.subheadline.weight(.semibold))
                                if !report.authors.isEmpty {
                                    Text("by \(report.authors.joined(separator: ", "))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                let missingStr = report.missingIndices.map(String.init).joined(separator: ", ")
                                let updatedSuffix: String = {
                                    if let updated = viewModel.gapExportMetaByKey[report.seriesKey]?.latestUpdatedDate {
                                        return " · Updated \(Self.dateFormatter.string(from: updated))"
                                    }
                                    return ""
                                }()
                                Text("\(report.presentIndices.count) of \(report.totalKnownParts) parts · Missing: \(missingStr)\(updatedSuffix)")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            Spacer()
                            if let ao3SID = report.ao3SeriesID,
                               !ao3SID.isEmpty,
                               let url = URL(string: "https://archiveofourown.org/series/\(ao3SID)") {
                                Link("Open Series Link", destination: url)
                                    .font(.caption)
                                    .fixedSize()
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }

    // MARK: - Tab 4: Series Sequels

    private var sequelExportMenuTitle: String {
        let sel = viewModel.selectedSequelCountInFilter
        return sel > 0 ? "Export Selected (\(sel))…" : "Export All (\(viewModel.filteredSequelChecks.count))…"
    }

    private var seriesSequelsTab: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text("Missing Calibre Series Tag (\(viewModel.filteredUnlinkedSeries.count)) · Sequel Queue (\(viewModel.filteredSequelChecks.count))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    AmbrosiaSearchField(
                        placeholder: "Filter series or works…",
                        text: $viewModel.sequelSearchText,
                        style: .compact
                    )
                    .frame(minWidth: 150, maxWidth: 220)
                    Menu(sequelExportMenuTitle) {
                        Button("Export Detailed CSV…") {
                            exportSequelCSV()
                        }
                        Divider()
                        Button("Export Series Links (.txt)…") {
                            exportSequelSeriesLinks()
                        }
                        Button("Export Existing Works (Skip List)…") {
                            exportSequelExistingWorksSkipList()
                        }
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(viewModel.filteredSequelChecks.isEmpty)
                }

                HStack(spacing: 14) {
                    Toggle("Finished Reading Only", isOn: $viewModel.sequelOnlyFinishedReading)
                        .toggleStyle(.checkbox)
                        .fixedSize()
                    Toggle("Show Dismissed", isOn: $viewModel.sequelShowDismissed)
                        .toggleStyle(.checkbox)
                        .fixedSize()
                    Spacer()
                    if !viewModel.filteredSequelChecks.isEmpty {
                        selectionControls(
                            selectedCount: viewModel.selectedSequelCountInFilter,
                            totalCount: viewModel.filteredSequelChecks.count,
                            onSelectAll: { viewModel.selectAllFilteredSequels() },
                            onClear: { viewModel.clearSequelSelection() }
                        )
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()

            if viewModel.filteredUnlinkedSeries.isEmpty && viewModel.filteredSequelChecks.isEmpty {
                ContentUnavailableView(
                    "No Series Metadata Issues or Sequels",
                    systemImage: "books.vertical",
                    description: Text("All detected AO3 series entries are linked and up to date.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !viewModel.filteredUnlinkedSeries.isEmpty {
                        let expandUnlinked = Binding<Bool>(
                            get: { showMissingCalibreTagSection || viewModel.filteredSequelChecks.isEmpty },
                            set: { showMissingCalibreTagSection = $0 }
                        )
                        DisclosureGroup(isExpanded: expandUnlinked) {
                            ForEach(viewModel.filteredUnlinkedSeries) { item in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title).font(.subheadline.weight(.medium))
                                        if !item.authors.isEmpty {
                                            Text("by \(item.authors.joined(separator: ", "))")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        HStack(spacing: 6) {
                                            Text("AO3 Series:")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            ForEach(Array(item.seriesEntries.enumerated()), id: \.offset) { idx, entry in
                                                if idx > 0 {
                                                    Text("·").font(.caption).foregroundStyle(.tertiary)
                                                }
                                                if let ao3ID = entry.ao3ID,
                                                   !ao3ID.isEmpty,
                                                   let url = URL(string: "https://archiveofourown.org/series/\(ao3ID)") {
                                                    Link("\(entry.name) #\(entry.index)", destination: url)
                                                        .font(.caption)
                                                        .lineLimit(1)
                                                } else {
                                                    Text("\(entry.name) #\(entry.index)")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                            }
                                        }
                                    }
                                    Spacer()
                                    if let wid = item.workID,
                                       !wid.isEmpty,
                                       let url = URL(string: "https://archiveofourown.org/works/\(wid)") {
                                        Link("Open Work Link", destination: url)
                                            .font(.caption)
                                            .fixedSize()
                                    }
                                    Button { openInReader(calibreID: item.calibreID) } label: { Image(systemName: "book") }
                                        .buttonStyle(.borderless)
                                        .help("Open in Reader")
                                    Button { revealInFinder(calibreID: item.calibreID) } label: { Image(systemName: "folder") }
                                        .buttonStyle(.borderless)
                                        .help("Reveal in Finder")
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text("Works Missing Calibre Series Tag (\(viewModel.filteredUnlinkedSeries.count))")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text("AO3 metadata lists a series, but Calibre's series field is blank")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                    }

                    if !viewModel.filteredSequelChecks.isEmpty {
                        Section("Completed / Finished Series (Check AO3 for Sequels)") {
                            ForEach(viewModel.filteredSequelChecks, id: \.seriesKey) { (item: SequelCheckSeriesItem) in
                                HStack(spacing: 10) {
                                    rowCheckbox(isSelected: viewModel.selectedSequelKeys.contains(item.seriesKey)) {
                                        viewModel.toggleSequelSelection(item.seriesKey)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(item.seriesName).font(.subheadline.weight(.medium))
                                            if item.isFinishedReading {
                                                Text("Finished")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(Color.green)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.green.opacity(0.14))
                                                    .clipShape(Capsule())
                                                    .fixedSize()
                                            }
                                            if item.isLatestComplete {
                                                Text("Latest Complete")
                                                    .font(.caption2.weight(.medium))
                                                    .foregroundStyle(Color.blue)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.blue.opacity(0.12))
                                                    .clipShape(Capsule())
                                                    .fixedSize()
                                            }
                                        }
                                        if !item.authors.isEmpty {
                                            Text("by \(item.authors.joined(separator: ", "))")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        let updSuffix = item.latestUpdatedDate.map { " · Updated \(Self.dateFormatter.string(from: $0))" } ?? ""
                                        Text("\(item.presentCount) local part(s) · Latest: \(item.latestTitle)\(updSuffix)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if let url = URL(string: "https://archiveofourown.org/series/\(item.ao3SeriesID)") {
                                        Link("Open Series Link", destination: url)
                                            .font(.caption)
                                            .fixedSize()
                                    }
                                    Button { openInReader(calibreID: item.latestCalibreID) } label: { Image(systemName: "book") }
                                        .buttonStyle(.borderless)
                                        .help("Open Latest Part in Reader")
                                    Button { revealInFinder(calibreID: item.latestCalibreID) } label: { Image(systemName: "folder") }
                                        .buttonStyle(.borderless)
                                        .help("Reveal Latest Part in Finder")
                                    Button(item.isDismissed ? "Restore" : "Dismiss") {
                                        viewModel.toggleDismissSequel(item, session: session)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    .fixedSize()
                                }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }

    // MARK: - Helpers

    private func emptyState(icon: String, color: Color, title: String, subtitle: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 36))
                .foregroundStyle(color)
            Text(title).font(.headline)
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openInReader(calibreID: Int) {
        guard let library = session.library else { return }
        Task { @MainActor in
            let books = await library.booksForIDs([calibreID])
            if let book = books.first {
                AppDelegate.shared?.openReaderWindow(book: book)
            }
        }
    }

    private func revealInFinder(calibreID: Int) {
        guard let library = session.library else { return }
        Task { @MainActor in
            let books = await library.booksForIDs([calibreID])
            if let book = books.first {
                AppDelegate.shared?.revealInFinder(book: book)
            }
        }
    }

    private func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    private func rowCheckbox(isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                .font(.system(size: 13))
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.65))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSelected ? "Deselect row" : "Select row")
    }

    private func selectionControls(
        selectedCount: Int,
        totalCount: Int,
        onSelectAll: @escaping () -> Void,
        onClear: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            if selectedCount > 0 {
                Text("\(selectedCount) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Clear", action: onClear)
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            if selectedCount < totalCount {
                Button("Select All", action: onSelectAll)
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
        .fixedSize()
    }

    private func exportWIPCSV() {
        let targets = viewModel.exportTargetWIPs
        guard !targets.isEmpty else { return }
        let csv = viewModel.buildStaleWIPsCSV(items: targets)
        saveCSVExport(defaultFilename: "stale_wips_report.csv", content: csv)
    }

    private func exportWIPSeriesLinks() {
        let targets = viewModel.exportTargetWIPs
        let result = viewModel.buildStaleWIPsSeriesLinks(items: targets)
        guard result.uniqueCount > 0 else {
            viewModel.statusMessage = "No AO3 series URLs found on the selected WIPs."
            return
        }
        saveTextExport(
            defaultFilename: "stale_wips_series_links.txt",
            header: result.header,
            lines: result.lines
        )
    }

    private func exportWIPUpdateManifest() {
        let targets = viewModel.exportTargetWIPs
        let urls = targets.compactMap { item -> String? in
            item.workID.map { "https://archiveofourown.org/works/\($0)" }
        }
        guard !urls.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "stale_wips_update_check.txt"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let header = "# Stale WIPs Update Manifest (\(urls.count) works)\n# Run with: ao3downloader -f stale_wips_update_check.txt\n\n"
            writeExportContent(header + urls.joined(separator: "\n") + "\n", to: url)
        }
    }

    private func exportGapCSV() {
        let targets = viewModel.exportTargetGapReports
        guard !targets.isEmpty else { return }
        let csv = viewModel.buildSeriesGapsCSV(reports: targets)
        saveCSVExport(defaultFilename: "series_gaps_report.csv", content: csv)
    }

    private func exportGapSeriesLinks() {
        let links: [(comment: String, url: String)] = viewModel.exportTargetGapReports.compactMap { report in
            guard let sid = report.ao3SeriesID, !sid.isEmpty else { return nil }
            return ("# \(report.seriesName) (\(report.presentIndices.count)/\(report.totalKnownParts))",
                    "https://archiveofourown.org/series/\(sid)")
        }
        saveTextExport(
            defaultFilename: "series_gaps_links.txt",
            header: "# Series Gaps Listing Links (\(links.count) series)",
            lines: links.flatMap { [$0.comment, $0.url] }
        )
    }

    private func exportGapExistingWorksSkipList() {
        var lines: [String] = []
        var workCount = 0
        for report in viewModel.exportTargetGapReports {
            let workURLs = report.items.compactMap { item -> String? in
                guard item.isPresent, let wid = item.workID, !wid.isEmpty else { return nil }
                return "https://archiveofourown.org/works/\(wid)"
            }
            guard !workURLs.isEmpty else { continue }
            lines.append("# \(report.seriesName)")
            lines.append(contentsOf: workURLs)
            workCount += workURLs.count
        }
        saveTextExport(
            defaultFilename: "series_gaps_existing_works_skip.txt",
            header: "# Existing Works Skip List for Series Gaps (\(workCount) works)",
            lines: lines
        )
    }

    private func exportSequelCSV() {
        let targets = viewModel.exportTargetSequelChecks
        guard !targets.isEmpty else { return }
        let csv = viewModel.buildSequelChecksCSV(items: targets)
        saveCSVExport(defaultFilename: "sequel_check_report.csv", content: csv)
    }

    private func exportSequelSeriesLinks() {
        let links: [(comment: String, url: String)] = viewModel.exportTargetSequelChecks.compactMap { item in
            guard !item.ao3SeriesID.isEmpty else { return nil }
            return ("# \(item.seriesName) (\(item.presentCount) local parts)",
                    "https://archiveofourown.org/series/\(item.ao3SeriesID)")
        }
        saveTextExport(
            defaultFilename: "sequel_check_series_links.txt",
            header: "# Sequel Check Series Listing Links (\(links.count) series)",
            lines: links.flatMap { [$0.comment, $0.url] }
        )
    }

    private func exportSequelExistingWorksSkipList() {
        var lines: [String] = []
        var workCount = 0
        for item in viewModel.exportTargetSequelChecks {
            let workURLs = item.presentWorkIDs.map { "https://archiveofourown.org/works/\($0)" }
            guard !workURLs.isEmpty else { continue }
            lines.append("# \(item.seriesName)")
            lines.append(contentsOf: workURLs)
            workCount += workURLs.count
        }
        saveTextExport(
            defaultFilename: "sequel_check_existing_works_skip.txt",
            header: "# Existing Works Skip List for Finished Series (\(workCount) works)",
            lines: lines
        )
    }

    private func saveCSVExport(defaultFilename: String, content: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = defaultFilename
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            writeExportContent(content, to: url)
        }
    }

    private func saveTextExport(defaultFilename: String, header: String, lines: [String]) {
        guard !lines.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = defaultFilename
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let body = "\(header)\n\n" + lines.joined(separator: "\n") + "\n"
            writeExportContent(body, to: url)
        }
    }

    private func writeExportContent(_ content: String, to url: URL) {
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            viewModel.statusMessage = "Exported \(url.lastPathComponent)"
        } catch {
            viewModel.statusMessage = "Export failed: \(error.localizedDescription)"
        }
    }
}
