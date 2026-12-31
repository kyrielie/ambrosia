// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

extension LibraryHealthView {
    // MARK: - Tab 2: Stale WIPs

    private var wipExportMenuTitle: String {
        let sel = viewModel.selectedWIPCountInFilter
        return sel > 0 ? "Export Selected (\(sel))…" : "Export All (\(viewModel.filteredWIPs.count))…"
    }

    var staleWIPsTab: some View {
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
}
