import AppKit
import SwiftUI

extension DataTab {

    @ViewBuilder
    var storageAndMetadataSections: some View {
            Section {
                if knownLibraries.isEmpty {
                    Text("No known libraries")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(knownLibraries) { entry in
                        libraryIndexRow(entry)
                    }
                }

                HStack {
                    Button {
                        LibraryRouter.shared.chooseLibraryFolder()
                    } label: {
                        Label("Open Library…", systemImage: "folder.badge.plus")
                    }

                    if knownLibraries.contains(where: { libraryReachability[$0.hash] == false }) {
                        Spacer()
                        Button("Remove Missing…") {
                            removeMissingLibraries()
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Label("Libraries", systemImage: "externaldrive").font(.headline)
            }

            Section {
                if knownLibraries.count > 1 {
                    Picker("Scope", selection: $storageScope) {
                        Text(activeScopeLabel).tag(StorageScope.active)
                        Text("All Libraries (\(knownLibraries.count))").tag(StorageScope.all)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(.bottom, 2)
                }

                switch storageScope {
                case .active:
                    if let breakdown = storageBreakdown {
                        storageBreakdownView(breakdown, scope: .active)
                    } else if isCalculatingStorage {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Calculating storage footprint…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("No library open to calculate storage.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                case .all:
                    if let breakdown = totalAllLibrariesFootprint {
                        storageBreakdownView(breakdown, scope: .all)
                    } else if knownLibraries.isEmpty {
                        Text("No known libraries to calculate storage.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Calculating total storage across libraries…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

            } header: {
                Label("Storage Footprint", systemImage: "internaldrive").font(.headline)
            } footer: {
                Text(
                    "Full-text search indexes every chapter word for typographic search cards and multi-snippets, " +
                    "which commonly exceeds the compressed EPUB file size."
                )
                .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Use AO3 tag synonyms", isOn: $tagSeedConfig.isEnabled)
                    .onChange(of: tagSeedConfig.isEnabled) { _, _ in
                        refreshTagSeedVisibility()
                    }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        if let path = tagSeedConfig.databasePath, !path.isEmpty {
                            Text(URL(fileURLWithPath: path).lastPathComponent)
                                .font(.callout)
                        } else {
                            Text("No database selected")
                                .font(.callout)
                        }
                        if let path = tagSeedConfig.databasePath, !path.isEmpty {
                            Text(path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer()
                    if let path = tagSeedConfig.databasePath, !path.isEmpty {
                        Button("Reveal in Finder") {
                            let url = URL(fileURLWithPath: path)
                            if FileManager.default.fileExists(atPath: url.path) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            } else {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
                            }
                        }
                        .controlSize(.small)

                        Button("Remove", role: .destructive) {
                            tagSeedConfig.clearDatabase()
                            tagSynonymCacheMessage = "Tag synonym database removed."
                            refreshTagSeedVisibility()
                        }
                        .controlSize(.small)
                    }
                    Button("Choose Database…") {
                        chooseTagSeedDatabase()
                    }
                    .controlSize(.small)
                }

                tagSeedStatusView

                HStack(spacing: 8) {
                    Button(tagSeedConfig.isEnabled ? "Rebuild Synonym Cache" : "Clear Synonym Cache") {
                        clearTagSynonymCache()
                    }
                    .disabled(LibraryRouter.shared.session?.metaDB == nil || isRebuildingSynonyms)

                    if isRebuildingSynonyms {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if let tagSynonymCacheMessage {
                    Text(tagSynonymCacheMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Label("Tag Synonyms", systemImage: "tag").font(.headline)
            } footer: {
                Text("Uses an optional external AO3 tag synonym database. When off or not configured, tag search uses the tags already in your library.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Button("Re-extract AO3 metadata") {
                        confirmReextract()
                    }
                    .disabled(LibraryRouter.shared.session?.isOpen != true)

                    Spacer()

                    Button("View Diagnostics…") {
                        showDiagnosticsSheet = true
                    }
                    .disabled(LibraryRouter.shared.session?.isOpen != true)
                    .controlSize(.small)
                }
                ao3ExtractionStatusView

                Divider()

                HStack {
                    Button {
                        chooseNectarBackupForMetadataImport()
                    } label: {
                        Label("Import AO3 Metadata from Nectar Backup…", systemImage: "square.and.arrow.down")
                    }
                    .disabled(LibraryRouter.shared.session?.isOpen != true || isInspectingNectarBackup)

                    if isInspectingNectarBackup {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Spacer()
                }

                if let nectarImportStatusMessage {
                    Text(nectarImportStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !outdatedEPUBs.isEmpty {
                    HStack {
                        Text("\(outdatedEPUBs.count) local EPUB(s) flagged as outdated against Nectar AO3 metadata")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Copy AO3 URLs") {
                            let urls = outdatedEPUBs.compactMap(\.canonicalAO3URL)
                            if !urls.isEmpty {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(urls.joined(separator: "\n"), forType: .string)
                                nectarImportStatusMessage = "Copied \(urls.count) outdated AO3 URL(s) to clipboard."
                            }
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Label("AO3 Metadata", systemImage: "text.magnifyingglass").font(.headline)
            } footer: {
                Text(
                    "Re-extract rescans local EPUB headers. Importing from a Nectar backup only backfills " +
                    "missing AO3 metadata and flags outdated EPUBs without modifying EPUB files, reading " +
                    "progress, or annotations."
                )
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Fix garbled ampersands (&amp;) from Calibre", isOn: $prefs.correctCalibreAmpEntities)
            } header: {
                Label("Calibre Display Cleanup", systemImage: "wand.and.stars").font(.headline)
            } footer: {
                Text(
                    "Calibre sometimes stores &amp; instead of & in titles and descriptions; " +
                    "turn this on to display it correctly. Applies to displayed titles and " +
                    "descriptions only — stored Calibre metadata is not changed."
                )
                    .font(.caption).foregroundStyle(.secondary)
            }

    }

    func storageBreakdownView(_ breakdown: LibraryStorageBreakdown, scope: StorageScope) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Proportional stacked bar
            GeometryReader { geo in
                let totalWidth = geo.size.width
                let props = breakdown.proportions
                let rawSegments: [(id: String, proportion: Double, color: Color)] = [
                    ("epubs", props.epubs, .blue),
                    ("fts", props.fts, .orange),
                    ("calibre", props.calibre, .purple),
                    ("ambrosia", props.ambrosia, .gray),
                    ("semantic", props.semantic, .indigo),
                    ("passages", props.passages, .teal)
                ]
                let activeSegments = rawSegments.filter { $0.proportion > 0 }
                let widths = Self.storageBarSegmentWidths(
                    proportions: activeSegments.map(\.proportion),
                    totalWidth: totalWidth
                )
                HStack(spacing: 2) {
                    ForEach(Array(activeSegments.enumerated()), id: \.element.id) { index, segment in
                        Rectangle()
                            .fill(segment.color)
                            .frame(width: widths[index])
                    }
                }
                .frame(width: totalWidth, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .frame(height: 12)
            .padding(.vertical, 4)

            // Storage component rows
            storageRow(
                label: "EPUB Books",
                size: breakdown.formattedEpubsSize,
                color: .blue,
                icon: "books.vertical.fill"
            )
            storageRow(
                label: scope == .active ? "Full-Text Search Index" : "Full-Text Search Indexes",
                size: breakdown.formattedFTSDBSize,
                color: .orange,
                icon: "text.magnifyingglass"
            )
            storageRow(
                label: scope == .active ? "Calibre Database (metadata.db)" : "Calibre Databases",
                size: breakdown.formattedCalibreDBSize,
                color: .purple,
                icon: "cylinder.split.1x2"
            )
            storageRow(
                label: "Ambrosia Metadata",
                size: breakdown.formattedAmbrosiaMetaDBSize,
                color: .gray,
                icon: "gearshape"
            )
            if breakdown.semanticVectorsSizeBytes > 0 {
                storageRow(
                    label: scope == .active ? "Semantic Vector Index" : "Semantic Vector Indexes",
                    size: breakdown.formattedSemanticVectorsSize,
                    color: .indigo,
                    icon: "sparkles"
                )
            }
            if breakdown.passageDBSizeBytes > 0 {
                storageRow(
                    label: scope == .active
                        ? "Semantic Passage Database"
                        : "Semantic Passage Databases",
                    size: breakdown.formattedPassageDBSize,
                    color: .teal,
                    icon: "text.quote"
                )
            }

            Divider()

            HStack {
                Text(scope == .active ? "Total Active Storage" : "Total Combined Storage")
                    .font(.callout.weight(.semibold))
                Spacer()
                Text(breakdown.formattedTotal)
                    .font(.callout.weight(.bold))
            }

            if scope == .active, knownLibraries.count > 1, let total = totalAllLibrariesFootprint, total.totalSizeBytes > 0 {
                let pct = percentageOfTotal(activeBytes: breakdown.totalSizeBytes, totalBytes: total.totalSizeBytes)
                Text("Represents \(pct) of \(total.formattedTotal) total across \(knownLibraries.count) libraries.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if scope == .all {
                Text("Combined footprint across \(knownLibraries.count) libraries.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if scope == .active {
                FlowLayout(spacing: 8) {
                    Button(DatabaseMaintenanceCoordinator.shared.isIndexingFTS ? "Indexing…" : "Index Unindexed Works") {
                        indexUnindexedBooks()
                    }
                    .controlSize(.small)
                    .disabled(!session.isOpen || DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                    .help("Scans for unindexed EPUBs in this library and indexes their text in the background, matching Calibre's behavior.")

                    Button(DatabaseMaintenanceCoordinator.shared.isCompacting ? "Compacting…" : "Compact & Vacuum") {
                        compactAndVacuumDatabases()
                    }
                    .controlSize(.small)
                    .disabled(!session.isOpen || DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                    .help("Optimizes search index segment trees, flushes WAL logs, and vacuums databases to reclaim unused disk space.")

                    Button("Clear Search Index…") {
                        showClearFTSConfirmation = true
                    }
                    .controlSize(.small)
                    .disabled(!session.isOpen || DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                    .help("Deletes the full-text search index to reclaim disk space.")

                    if breakdown.passageDBSizeBytes > 0 {
                        Button("Clear Passage DB") {
                            showClearPassageConfirmation = true
                        }
                        .controlSize(.small)
                        .disabled(!session.isOpen || DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                        .help("Deletes the semantic passage database to reclaim disk space.")
                    }

                    Button("Library Health & Duplicates…") {
                        LibraryHealthWindowController.show(tab: .duplicates)
                    }
                    .controlSize(.small)
                    .disabled(DatabaseMaintenanceCoordinator.shared.isMaintenanceInProgress)
                    .help("Reviews version differences across duplicate AO3 works and migrates reading state.")

                    Button("Export Settings…") {
                        exportSettingsJSON()
                    }
                    .controlSize(.small)

                    Button("Import Settings…") {
                        importSettingsJSON()
                    }
                    .controlSize(.small)
                }
                .padding(.top, 4)
            }
        }
    }

    func percentageOfTotal(activeBytes: Int64, totalBytes: Int64) -> String {
        guard totalBytes > 0 else { return "0%" }
        let pct = (Double(activeBytes) / Double(totalBytes)) * 100.0
        return String(format: "%.0f%%", pct)
    }

    func storageRow(label: String, size: String, color: Color, icon: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Label(label, systemImage: icon)
                .font(.callout)
            Spacer()
            Text(size)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    func libraryIndexRow(_ entry: LibraryIndexEntry) -> some View {
        let reachable = libraryReachability[entry.hash] ?? true
        let isActive = (entry.lastKnownPath == session.activePath)
            || (session.activeURL.map { Ambrosia.libraryHash(for: $0) } == entry.hash)
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: reachable ? (isActive ? "checkmark.circle.fill" : "circle") : "exclamationmark.triangle.fill")
                .foregroundStyle(reachable ? (isActive ? Color.green : Color.secondary) : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.displayName)
                        .font(.callout.weight(.medium))
                    if isActive {
                        Text("Active")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
                Text(entry.lastKnownPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("Last opened \(entry.lastOpened)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                if let footprint = libraryFootprints[entry.hash] {
                    Text(
                        "\(footprint.formattedTotal) (EPUBs: \(footprint.formattedEpubsSize) · " +
                        "Search: \(footprint.formattedFTSDBSize) · Calibre: \(footprint.formattedCalibreDBSize))"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 8) {
                if reachable {
                    if !isActive {
                        Button("Switch") {
                            LibraryRouter.shared.openLibraryAtURL(URL(fileURLWithPath: entry.lastKnownPath), activateLibraryWindow: false)
                            reloadKnownLibraries()
                        }
                        .controlSize(.small)
                    }
                } else {
                    Button("Locate…") {
                        relink(entry)
                    }
                    .controlSize(.small)
                }

                Button {
                    confirmRemoval(of: entry)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Remove library from list")
            }
        }
        .contextMenu {
            if reachable {
                Button("Show in Finder") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: entry.lastKnownPath)
                }
                if !isActive {
                    Button("Switch to Library") {
                        LibraryRouter.shared.openLibraryAtURL(URL(fileURLWithPath: entry.lastKnownPath), activateLibraryWindow: false)
                        reloadKnownLibraries()
                    }
                }
                Divider()
            } else {
                Button("Locate Library…") {
                    relink(entry)
                }
                Divider()
            }

            Button("Remove from List…") {
                confirmRemoval(of: entry)
            }
        }
    }

}
