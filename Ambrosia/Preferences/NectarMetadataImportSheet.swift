import AppKit
import SwiftUI

struct NectarMetadataImportSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case matches = "Matches"
        case outdated = "Outdated EPUBs"
        var id: String { rawValue }
    }

    let preview: NectarBackupImporter.NectarMetadataImportPreview
    let onImport: ([NectarBackupImporter.MetadataMatchItem]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: Tab = .matches
    @State private var selectedIDs: Set<String>
    @State private var copiedURLsMessage: String?

    init(
        preview: NectarBackupImporter.NectarMetadataImportPreview,
        onImport: @escaping ([NectarBackupImporter.MetadataMatchItem]) -> Void
    ) {
        self.preview = preview
        self.onImport = onImport
        // Exact matches are selected by default; title+author candidates require explicit opt-in.
        _selectedIDs = State(initialValue: Set(preview.exactMatches.map(\.id)))
    }

    private var allItems: [NectarBackupImporter.MetadataMatchItem] {
        preview.exactMatches + preview.candidateMatches
    }

    private var selectedItems: [NectarBackupImporter.MetadataMatchItem] {
        allItems.filter { selectedIDs.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            summaryStrip
            Picker("Section", selection: $selectedTab) {
                Text("Matches (\(allItems.count))").tag(Tab.matches)
                Text("Outdated EPUBs (\(preview.outdatedItems.count))").tag(Tab.outdated)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch selectedTab {
                case .matches:
                    matchesList
                case .outdated:
                    outdatedList
                }
            }
            .frame(minHeight: 260, maxHeight: 380)

            footerSection
        }
        .padding(18)
        .frame(width: 640)
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Import AO3 Metadata from Nectar Backup")
                .font(.headline)
            HStack(spacing: 8) {
                Text(preview.archiveFilename)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let exportedAt = preview.exportedAt {
                    Text("Exported \(exportedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(
                "Backfills missing AO3 metadata and records remote chapter/word counts to flag outdated EPUBs. " +
                "Local EPUB files, reading progress, and annotations are untouched."
            )
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var summaryStrip: some View {
        HStack(spacing: 16) {
            statBadge(label: "Exact", value: "\(preview.exactMatches.count)")
            statBadge(label: "Candidates", value: "\(preview.candidateMatches.count)")
            statBadge(label: "Outdated EPUBs", value: "\(preview.outdatedItems.count)")
            statBadge(label: "Unmatched", value: "\(preview.unmatchedCount)")
            Spacer()
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func statBadge(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var matchesList: some View {
        Group {
            if allItems.isEmpty {
                ContentUnavailableView(
                    "No Matching Works",
                    systemImage: "tray",
                    description: Text("None of the \(preview.totalWorksInBackup) works in this backup matched the active library.")
                )
            } else {
                List {
                    if !preview.exactMatches.isEmpty {
                        Section("Exact Matches (Calibre ID / AO3 Work ID)") {
                            ForEach(preview.exactMatches) { item in
                                matchRow(item)
                            }
                        }
                    }
                    if !preview.candidateMatches.isEmpty {
                        Section("Title + Author Candidates (Opt-In)") {
                            ForEach(preview.candidateMatches) { item in
                                matchRow(item)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func matchRow(_ item: NectarBackupImporter.MetadataMatchItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle(isOn: Binding(
                get: { selectedIDs.contains(item.id) },
                set: { checked in
                    if checked { selectedIDs.insert(item.id) } else { selectedIDs.remove(item.id) }
                }
            )) {
                EmptyView()
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.bookTitle)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if item.outdatedDelta != nil {
                        Text("Outdated EPUB")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text(item.bookAuthor)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if !item.fieldsToBackfill.isEmpty {
                    Text("Backfill: " + item.fieldsToBackfill.joined(separator: ", "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else if let delta = item.outdatedDelta {
                    Text(delta.summaryDescription)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                } else {
                    Text("Up to date (refreshes remote check timestamp)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var outdatedList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if preview.outdatedItems.isEmpty {
                ContentUnavailableView(
                    "All Matched EPUBs Up to Date",
                    systemImage: "checkmark.circle",
                    description: Text("No matched local EPUBs are behind the Nectar backup's AO3 metadata.")
                )
            } else {
                HStack {
                    Text("\(preview.outdatedItems.count) local EPUB(s) are behind AO3")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let msg = copiedURLsMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("Copy AO3 URLs") {
                        copyOutdatedURLs()
                    }
                    .controlSize(.small)
                }
                List(preview.outdatedItems) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.bookTitle)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        if let delta = item.outdatedDelta {
                            Text(delta.summaryDescription)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        if let url = item.canonicalAO3URL {
                            Text(url)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
    }

    private var footerSection: some View {
        HStack {
            Spacer()
            Button("Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button("Import Metadata (\(selectedItems.count))") {
                onImport(selectedItems)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedItems.isEmpty)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func copyOutdatedURLs() {
        let urls = preview.outdatedItems.compactMap(\.canonicalAO3URL)
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urls.joined(separator: "\n"), forType: .string)
        copiedURLsMessage = "Copied \(urls.count) URL(s)"
    }
}
