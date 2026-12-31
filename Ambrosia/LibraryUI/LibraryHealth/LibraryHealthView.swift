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
        if !shared.hasRootView, let session = LibraryRouter.shared.session {
            shared.setRootView(LibraryHealthView(session: session, viewModel: shared.viewModel))
        }
        shared.presentWindow()
    }
}

// MARK: - Main View

struct LibraryHealthView: View {
    let session: LibrarySession
    @Bindable var viewModel: LibraryHealthViewModel
    @Bindable var prefs = ReaderPreferences.shared

    @State var showRemoveExactSheet = false
    @State var showRemoveSupersededSheet = false
    @State var includeContentMatchesInRemoval = false
    @State var entryPendingTrash: (entry: AO3DuplicateEntry, cluster: AO3DuplicateCluster)?
    @State var showMissingCalibreTagSection = false

    static let dateFormatter: DateFormatter = {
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

    // MARK: - Helpers

    func emptyState(icon: String, color: Color, title: String, subtitle: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 36))
                .foregroundStyle(color)
            Text(title).font(.headline)
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    func openInReader(calibreID: Int) {
        guard let library = session.library else { return }
        Task { @MainActor in
            let books = await library.booksForIDs([calibreID])
            if let book = books.first {
                LibraryRouter.shared.openReaderWindow(book: book)
            }
        }
    }

    func revealInFinder(calibreID: Int) {
        guard let library = session.library else { return }
        Task { @MainActor in
            let books = await library.booksForIDs([calibreID])
            if let book = books.first {
                LibraryRouter.shared.revealInFinder(book: book)
            }
        }
    }

    func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    func rowCheckbox(isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                .font(.system(size: 13))
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.65))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSelected ? "Deselect row" : "Select row")
    }

    func selectionControls(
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

    func exportWIPCSV() {
        let targets = viewModel.exportTargetWIPs
        guard !targets.isEmpty else { return }
        let csv = viewModel.buildStaleWIPsCSV(items: targets)
        saveCSVExport(defaultFilename: "stale_wips_report.csv", content: csv)
    }

    func exportWIPSeriesLinks() {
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

    func exportWIPUpdateManifest() {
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

    func exportGapCSV() {
        let targets = viewModel.exportTargetGapReports
        guard !targets.isEmpty else { return }
        let csv = viewModel.buildSeriesGapsCSV(reports: targets)
        saveCSVExport(defaultFilename: "series_gaps_report.csv", content: csv)
    }

    func exportGapSeriesLinks() {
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

    func exportGapExistingWorksSkipList() {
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

    func exportSequelCSV() {
        let targets = viewModel.exportTargetSequelChecks
        guard !targets.isEmpty else { return }
        let csv = viewModel.buildSequelChecksCSV(items: targets)
        saveCSVExport(defaultFilename: "sequel_check_report.csv", content: csv)
    }

    func exportSequelSeriesLinks() {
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

    func exportSequelExistingWorksSkipList() {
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

    func saveCSVExport(defaultFilename: String, content: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = defaultFilename
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            writeExportContent(content, to: url)
        }
    }

    func saveTextExport(defaultFilename: String, header: String, lines: [String]) {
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

    func writeExportContent(_ content: String, to url: URL) {
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            viewModel.statusMessage = "Exported \(url.lastPathComponent)"
        } catch {
            viewModel.statusMessage = "Export failed: \(error.localizedDescription)"
        }
    }
}
