// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

extension LibraryHealthView {
    // MARK: - Tab 4: Series Sequels

    private var sequelExportMenuTitle: String {
        let sel = viewModel.selectedSequelCountInFilter
        return sel > 0 ? "Export Selected (\(sel))…" : "Export All (\(viewModel.filteredSequelChecks.count))…"
    }

    var seriesSequelsTab: some View {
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
}
